import Foundation
import SwiftData

@ModelActor
actor MealStore {
    private var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    private var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    func recoverInterruptedCommands() throws {
        for record in try modelContext.fetch(FetchDescriptor<PendingMealCommandRecord>())
        where record.stateRawValue == PendingCommandState.sending.rawValue {
            record.stateRawValue = PendingCommandState.pending.rawValue
            record.lastError = "The app closed while saving this meal. Retrying safely."
        }
        try modelContext.save()
    }

    func projectedMeals() throws -> [ProjectedMeal] {
        let base = try modelContext.fetch(FetchDescriptor<RemoteMealRecord>()).compactMap(\.value)
        let pending = try decodedCommands()
        return Self.project(base, commands: pending)
    }

    func status() throws -> MealStoreStatus {
        let pending = try modelContext.fetch(FetchDescriptor<PendingMealCommandRecord>())
        let metadata = try modelContext.fetch(FetchDescriptor<MealSyncMetadataRecord>()).first
        return MealStoreStatus(
            pendingCount: pending.count,
            householdRevision: metadata?.householdRevision ?? 0,
            lastSuccessfulSync: metadata?.lastSuccessfulSync,
            lastIssue: metadata?.lastIssue
        )
    }

    func slotRevisions() throws -> [String: Int64] {
        Dictionary(
            uniqueKeysWithValues: try modelContext.fetch(FetchDescriptor<RemoteMealRecord>())
                .map { ($0.id, $0.revision) }
        )
    }

    func mergeRemote(_ snapshot: MealSnapshot) throws {
        let metadata = try metadataRecord()
        guard snapshot.householdRevision >= metadata.householdRevision else { return }

        let records = try modelContext.fetch(FetchDescriptor<RemoteMealRecord>())
        var byId = Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0) })
        let remoteIds = Set(snapshot.meals.map(\.id))

        for meal in snapshot.meals {
            if let record = byId.removeValue(forKey: meal.id) {
                record.update(from: meal)
            } else {
                modelContext.insert(RemoteMealRecord(meal: meal))
            }
        }
        for record in records where !remoteIds.contains(record.id) {
            modelContext.delete(record)
        }

        metadata.householdRevision = snapshot.householdRevision
        metadata.lastSuccessfulSync = Date()
        try modelContext.save()
    }

    func enqueue(_ incoming: MealCommand) throws {
        let records = try modelContext.fetch(FetchDescriptor<PendingMealCommandRecord>())
        if let existing = records.first(where: {
            $0.slotId == incoming.slotId &&
            $0.stateRawValue == PendingCommandState.pending.rawValue
        }) {
            var replacement = incoming
            let original = try existing.value(decoder: decoder).command
            replacement.id = original.id
            replacement.baseMealRevision = original.baseMealRevision
            replacement.createdAt = original.createdAt
            try existing.update(command: replacement, encoder: encoder)
            existing.lastError = nil
        } else {
            modelContext.insert(
                try PendingMealCommandRecord(
                    value: PendingMealCommand(
                        command: incoming,
                        state: .pending,
                        attemptCount: 0,
                        lastError: nil
                    ),
                    encoder: encoder
                )
            )
        }
        try modelContext.save()
    }

    func takeNextCommand() throws -> MealCommand? {
        let records = try modelContext.fetch(
            FetchDescriptor<PendingMealCommandRecord>(
                sortBy: [SortDescriptor(\.createdAt, order: .forward)]
            )
        )
        guard let record = records.first(where: {
            $0.stateRawValue == PendingCommandState.pending.rawValue
        }) else { return nil }

        record.stateRawValue = PendingCommandState.sending.rawValue
        record.attemptCount += 1
        record.lastError = nil
        let command = try record.value(decoder: decoder).command
        try modelContext.save()
        return command
    }

    func acknowledge(commandId: String, result: MealCommandResult) throws {
        let records = try modelContext.fetch(FetchDescriptor<PendingMealCommandRecord>())
        guard let record = records.first(where: { $0.id == commandId }) else { return }
        let slotId = record.slotId
        modelContext.delete(record)

        if let meal = result.meal {
            let storedRevision = try remoteMeal(id: slotId)?.revision ?? 0
            if meal.revision >= storedRevision {
                try upsertRemote(meal)
            }
            try rebasePendingCommands(
                for: slotId,
                onto: max(storedRevision, meal.revision),
                excluding: commandId
            )
        }

        let metadata = try metadataRecord()
        metadata.householdRevision = max(metadata.householdRevision, result.householdRevision)
        metadata.lastSuccessfulSync = result.acceptedAt
        try modelContext.save()
    }

    func acceptSharedConflict(commandId: String, result: MealCommandResult) throws {
        let records = try modelContext.fetch(FetchDescriptor<PendingMealCommandRecord>())
        guard let record = records.first(where: { $0.id == commandId }) else { return }
        modelContext.delete(record)
        if let current = result.conflict?.currentMeal {
            try upsertRemote(current)
        }
        let metadata = try metadataRecord()
        metadata.householdRevision = max(metadata.householdRevision, result.householdRevision)
        metadata.lastIssue = result.conflict?.reason ?? "That meal changed on the other iPhone."
        try modelContext.save()
    }

    func markFailed(commandId: String, message: String) throws {
        let records = try modelContext.fetch(FetchDescriptor<PendingMealCommandRecord>())
        guard let record = records.first(where: { $0.id == commandId }) else { return }
        record.stateRawValue = PendingCommandState.pending.rawValue
        record.lastError = message
        try modelContext.save()
    }

    func clearIssue() throws {
        let metadata = try metadataRecord()
        metadata.lastIssue = nil
        try modelContext.save()
    }

    func resetForTesting() throws {
        try modelContext.delete(model: RemoteMealRecord.self)
        try modelContext.delete(model: PendingMealCommandRecord.self)
        try modelContext.delete(model: MealSyncMetadataRecord.self)
        try modelContext.save()
    }

    private func metadataRecord() throws -> MealSyncMetadataRecord {
        if let existing = try modelContext.fetch(FetchDescriptor<MealSyncMetadataRecord>()).first {
            return existing
        }
        let metadata = MealSyncMetadataRecord()
        modelContext.insert(metadata)
        return metadata
    }

    private func remoteMeal(id: String) throws -> MealPlan? {
        try modelContext.fetch(FetchDescriptor<RemoteMealRecord>())
            .first(where: { $0.id == id })?
            .value
    }

    private func upsertRemote(_ meal: MealPlan) throws {
        if let record = try modelContext.fetch(FetchDescriptor<RemoteMealRecord>())
            .first(where: { $0.id == meal.id }) {
            if meal.revision >= record.revision { record.update(from: meal) }
        } else {
            modelContext.insert(RemoteMealRecord(meal: meal))
        }
    }

    private func decodedCommands() throws -> [PendingMealCommand] {
        try modelContext.fetch(
            FetchDescriptor<PendingMealCommandRecord>(
                sortBy: [SortDescriptor(\.createdAt, order: .forward)]
            )
        ).map { try $0.value(decoder: decoder) }
    }

    private func rebasePendingCommands(for slotId: String, onto revision: Int64, excluding commandId: String) throws {
        let records = try modelContext.fetch(FetchDescriptor<PendingMealCommandRecord>())
        for record in records where record.slotId == slotId && record.id != commandId {
            var command = try record.value(decoder: decoder).command
            command.baseMealRevision = revision
            try record.update(command: command, encoder: encoder)
        }
    }

    static func project(_ base: [MealPlan], commands: [PendingMealCommand]) -> [ProjectedMeal] {
        var meals = Dictionary(uniqueKeysWithValues: base.map { ($0.id, $0) })
        var pendingIds = Set<String>()

        for pending in commands.sorted(by: { $0.command.createdAt < $1.command.createdAt }) {
            let command = pending.command
            let id = command.slotId
            pendingIds.insert(id)
            switch command.kind {
            case .setMeal:
                guard let title = command.title, let audience = command.audience else { continue }
                meals[id] = MealPlan(
                    dayKey: command.dayKey,
                    kind: command.mealKind,
                    title: title,
                    audience: audience,
                    recipeURL: command.recipeURL,
                    revision: meals[id]?.revision ?? command.baseMealRevision ?? 0,
                    deletedAt: nil,
                    updatedAt: command.createdAt
                )
            case .clearMeal:
                if var meal = meals[id] {
                    meal.deletedAt = command.createdAt
                    meals[id] = meal
                }
            }
        }

        return meals.values
            .filter { !$0.isDeleted }
            .map { ProjectedMeal(meal: $0, hasPendingChanges: pendingIds.contains($0.id)) }
    }
}
