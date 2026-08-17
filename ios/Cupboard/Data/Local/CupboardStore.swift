import Foundation
import SwiftData

@ModelActor
actor CupboardStore {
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
        for record in try modelContext.fetch(FetchDescriptor<PendingCommandRecord>())
        where record.stateRawValue == PendingCommandState.sending.rawValue {
            record.stateRawValue = PendingCommandState.pending.rawValue
            record.lastError = "The app closed while saving. Retrying safely."
        }
        try modelContext.save()
    }

    func projectedItems() throws -> [ProjectedItem] {
        let baseItems = try modelContext.fetch(FetchDescriptor<RemoteItemRecord>())
        let commands = try decodedCommands()
        return Self.project(baseItems.map(\.value), commands: commands)
    }

    func deletedItems() throws -> [CupboardItem] {
        let commands = try decodedCommands()
        let restoring = Set(
            commands
                .filter { $0.command.kind == .restoreItem }
                .map { $0.command.itemId }
        )
        return try modelContext.fetch(FetchDescriptor<RemoteItemRecord>())
            .map(\.value)
            .filter { $0.isDeleted && !restoring.contains($0.id) }
            .sorted { ($0.deletedAt ?? .distantPast) > ($1.deletedAt ?? .distantPast) }
    }

    func status() throws -> StoreStatus {
        let records = try modelContext.fetch(FetchDescriptor<PendingCommandRecord>())
        let metadata = try modelContext.fetch(FetchDescriptor<SyncMetadataRecord>()).first
        return StoreStatus(
            pendingCount: records.filter { $0.stateRawValue != PendingCommandState.conflict.rawValue }.count,
            conflictCount: records.filter { $0.stateRawValue == PendingCommandState.conflict.rawValue }.count,
            householdRevision: metadata?.householdRevision ?? 0,
            lastSuccessfulSync: metadata?.lastSuccessfulSync
        )
    }

    func mergeRemote(_ snapshot: SyncSnapshot) throws {
        let metadata = try metadataRecord()
        guard snapshot.householdRevision >= metadata.householdRevision else { return }

        let records = try modelContext.fetch(FetchDescriptor<RemoteItemRecord>())
        var recordsById = Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0) })
        let remoteIds = Set(snapshot.items.map(\.id))

        for item in snapshot.items {
            if let record = recordsById.removeValue(forKey: item.id) {
                record.update(from: item)
            } else {
                modelContext.insert(RemoteItemRecord(item: item))
            }
        }

        for record in records where !remoteIds.contains(record.id) {
            modelContext.delete(record)
        }

        metadata.householdRevision = snapshot.householdRevision
        metadata.lastSuccessfulSync = Date()
        try modelContext.save()
    }

    func enqueue(_ command: SyncCommand) throws {
        let records = try modelContext.fetch(FetchDescriptor<PendingCommandRecord>())
        if let existing = records.first(where: {
            $0.itemId == command.itemId &&
            $0.stateRawValue == PendingCommandState.pending.rawValue &&
            canCoalesce(existing: $0, incoming: command)
        }) {
            let combined = try coalesced(existing: existing, incoming: command)
            if combined.kind == .adjustQuantity,
               combined.payload.deltaMilliunits == 0 {
                modelContext.delete(existing)
            } else {
                try existing.update(command: combined, encoder: encoder)
                existing.lastError = nil
            }
        } else {
            let pending = PendingCommand(
                command: command,
                state: .pending,
                attemptCount: 0,
                lastError: nil
            )
            modelContext.insert(try PendingCommandRecord(value: pending, encoder: encoder))
        }
        try modelContext.save()
    }

    func takeNextCommand() throws -> SyncCommand? {
        let records = try modelContext.fetch(
            FetchDescriptor<PendingCommandRecord>(
                sortBy: [SortDescriptor(\.createdAt, order: .forward)]
            )
        )
        guard let record = records.first(where: {
            $0.stateRawValue == PendingCommandState.pending.rawValue
        }) else {
            return nil
        }

        record.stateRawValue = PendingCommandState.sending.rawValue
        record.attemptCount += 1
        record.lastError = nil
        let value = try record.value(decoder: decoder).command
        try modelContext.save()
        return value
    }

    func acknowledge(commandId: String, result: CommandResult) throws {
        let records = try modelContext.fetch(FetchDescriptor<PendingCommandRecord>())
        guard let acknowledged = records.first(where: { $0.id == commandId }) else { return }
        let itemId = acknowledged.itemId
        modelContext.delete(acknowledged)

        if let item = result.item {
            let storedRevision = try remoteItem(id: itemId)?.revision ?? 0
            if item.revision >= storedRevision {
                try upsertRemote(item)
            }
            try rebasePendingCommands(
                for: itemId,
                onto: max(storedRevision, item.revision),
                excluding: commandId
            )
        }

        let metadata = try metadataRecord()
        metadata.householdRevision = max(metadata.householdRevision, result.householdRevision)
        metadata.lastSuccessfulSync = result.acceptedAt
        try modelContext.save()
    }

    func markConflict(commandId: String, result: CommandResult) throws {
        let records = try modelContext.fetch(FetchDescriptor<PendingCommandRecord>())
        guard let record = records.first(where: { $0.id == commandId }) else { return }
        record.stateRawValue = PendingCommandState.conflict.rawValue
        record.lastError = result.conflict?.reason ?? "This item changed on the other iPhone."
        if let item = result.conflict?.currentItem {
            try upsertRemote(item)
        }
        let metadata = try metadataRecord()
        metadata.householdRevision = max(metadata.householdRevision, result.householdRevision)
        try modelContext.save()
    }

    func markFailed(commandId: String, message: String) throws {
        let records = try modelContext.fetch(FetchDescriptor<PendingCommandRecord>())
        guard let record = records.first(where: { $0.id == commandId }) else { return }
        record.stateRawValue = PendingCommandState.pending.rawValue
        record.lastError = message
        try modelContext.save()
    }

    func conflicts() throws -> [SyncConflictPresentation] {
        let records = try modelContext.fetch(FetchDescriptor<PendingCommandRecord>())
        let base = try modelContext.fetch(FetchDescriptor<RemoteItemRecord>()).map(\.value)
        let allCommands = try decodedCommands()
        let projected = Dictionary(
            uniqueKeysWithValues: Self.project(base, commands: allCommands).map { ($0.id, $0.item) }
        )
        let shared = Dictionary(uniqueKeysWithValues: base.map { ($0.id, $0) })

        return try records
            .filter { $0.stateRawValue == PendingCommandState.conflict.rawValue }
            .map { record in
                let command = try record.value(decoder: decoder).command
                return SyncConflictPresentation(
                    command: command,
                    localItem: projected[command.itemId],
                    sharedItem: shared[command.itemId],
                    reason: record.lastError ?? "This item changed on the other iPhone."
                )
            }
    }

    func resolveConflict(commandId: String, keepLocal: Bool, deviceId: String) throws {
        let records = try modelContext.fetch(FetchDescriptor<PendingCommandRecord>())
        guard let record = records.first(where: { $0.id == commandId }) else { return }
        let original = try record.value(decoder: decoder).command
        let current = try remoteItem(id: original.itemId)
        modelContext.delete(record)

        if keepLocal, SyncConflictPresentation(
            command: original,
            localItem: nil,
            sharedItem: current,
            reason: record.lastError ?? ""
        ).canKeepLocal {
            var replacement = original
            replacement.id = UUID().uuidString.lowercased()
            replacement.deviceId = deviceId
            replacement.baseItemRevision = current?.revision
            replacement.createdAt = Date()
            let pending = PendingCommand(
                command: replacement,
                state: .pending,
                attemptCount: 0,
                lastError: nil
            )
            modelContext.insert(try PendingCommandRecord(value: pending, encoder: encoder))
        }
        try modelContext.save()
    }

    func cancelPendingCommand(_ commandId: String) throws -> Bool {
        let records = try modelContext.fetch(FetchDescriptor<PendingCommandRecord>())
        guard let record = records.first(where: {
            $0.id == commandId && $0.stateRawValue == PendingCommandState.pending.rawValue
        }) else {
            return false
        }
        modelContext.delete(record)
        try modelContext.save()
        return true
    }

    func resetForTesting() throws {
        try modelContext.delete(model: RemoteItemRecord.self)
        try modelContext.delete(model: PendingCommandRecord.self)
        try modelContext.delete(model: SyncMetadataRecord.self)
        try modelContext.save()
    }

    private func metadataRecord() throws -> SyncMetadataRecord {
        if let existing = try modelContext.fetch(FetchDescriptor<SyncMetadataRecord>()).first {
            return existing
        }
        let metadata = SyncMetadataRecord()
        modelContext.insert(metadata)
        return metadata
    }

    private func remoteItem(id: String) throws -> CupboardItem? {
        try modelContext.fetch(FetchDescriptor<RemoteItemRecord>())
            .first(where: { $0.id == id })?
            .value
    }

    private func upsertRemote(_ item: CupboardItem) throws {
        if let record = try modelContext.fetch(FetchDescriptor<RemoteItemRecord>())
            .first(where: { $0.id == item.id }) {
            record.update(from: item)
        } else {
            modelContext.insert(RemoteItemRecord(item: item))
        }
    }

    private func decodedCommands() throws -> [PendingCommand] {
        try modelContext.fetch(
            FetchDescriptor<PendingCommandRecord>(
                sortBy: [SortDescriptor(\.createdAt, order: .forward)]
            )
        ).map { try $0.value(decoder: decoder) }
    }

    private func canCoalesce(existing: PendingCommandRecord, incoming: SyncCommand) -> Bool {
        guard let value = try? existing.value(decoder: decoder) else { return false }
        return value.command.kind == incoming.kind &&
            [.patchItem, .setQuantity, .adjustQuantity].contains(incoming.kind)
    }

    private func coalesced(existing: PendingCommandRecord, incoming: SyncCommand) throws -> SyncCommand {
        var command = try existing.value(decoder: decoder).command
        switch incoming.kind {
        case .patchItem:
            let old = command.payload.patch ?? ItemPatch()
            let new = incoming.payload.patch ?? ItemPatch()
            command.payload = .patch(
                ItemPatch(
                    name: new.name ?? old.name,
                    quantityMilliunits: new.quantityMilliunits ?? old.quantityMilliunits,
                    lowLevelMilliunits: new.lowLevelMilliunits ?? old.lowLevelMilliunits,
                    category: new.category ?? old.category
                )
            )
        case .setQuantity:
            command.payload = incoming.payload
        case .adjustQuantity:
            command.payload = .delta(
                (command.payload.deltaMilliunits ?? 0) + (incoming.payload.deltaMilliunits ?? 0)
            )
        default:
            break
        }
        return command
    }

    private func rebasePendingCommands(for itemId: String, onto revision: Int64, excluding commandId: String) throws {
        let records = try modelContext.fetch(FetchDescriptor<PendingCommandRecord>())
        for record in records where record.itemId == itemId && record.id != commandId {
            var command = try record.value(decoder: decoder).command
            guard command.kind != .adjustQuantity else { continue }
            command.baseItemRevision = revision
            try record.update(command: command, encoder: encoder)
        }
    }

    static func project(_ base: [CupboardItem], commands: [PendingCommand]) -> [ProjectedItem] {
        var items = Dictionary(uniqueKeysWithValues: base.map { ($0.id, $0) })
        var pendingIds = Set<String>()
        var conflictIds = Set<String>()

        for pending in commands.sorted(by: { $0.command.createdAt < $1.command.createdAt }) {
            let command = pending.command
            pendingIds.insert(command.itemId)
            if pending.state == .conflict {
                conflictIds.insert(command.itemId)
            }

            switch command.kind {
            case .createItem:
                if let item = command.payload.item {
                    items[item.id] = item
                }
            case .adjustQuantity:
                if var item = items[command.itemId] {
                    item.quantityMilliunits = max(
                        0,
                        item.quantityMilliunits + (command.payload.deltaMilliunits ?? 0)
                    )
                    items[item.id] = item
                }
            case .setQuantity:
                if var item = items[command.itemId], let value = command.payload.quantityMilliunits {
                    item.quantityMilliunits = value
                    items[item.id] = item
                }
            case .patchItem:
                if var item = items[command.itemId], let patch = command.payload.patch {
                    item.name = patch.name ?? item.name
                    item.quantityMilliunits = patch.quantityMilliunits ?? item.quantityMilliunits
                    item.lowLevelMilliunits = patch.lowLevelMilliunits ?? item.lowLevelMilliunits
                    item.category = patch.category ?? item.category
                    items[item.id] = item
                }
            case .deleteItem:
                if var item = items[command.itemId] {
                    item.deletedAt = command.createdAt
                    items[item.id] = item
                }
            case .restoreItem:
                if var item = items[command.itemId] {
                    item.deletedAt = nil
                    items[item.id] = item
                }
            }
        }

        return items.values
            .filter { !$0.isDeleted }
            .map {
                ProjectedItem(
                    item: $0,
                    hasPendingChanges: pendingIds.contains($0.id),
                    hasConflict: conflictIds.contains($0.id)
                )
            }
    }
}
