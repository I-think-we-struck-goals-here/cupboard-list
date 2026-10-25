import Foundation
import SwiftData

@Model
final class RemoteMealRecord {
    @Attribute(.unique) var id: String
    var dayKey: String
    var mealKindRawValue: String
    var title: String
    var audienceRawValue: String
    var recipeURL: String?
    var revision: Int64
    var deletedAt: Date?
    var updatedAt: Date?

    init(meal: MealPlan) {
        id = meal.id
        dayKey = meal.dayKey
        mealKindRawValue = meal.kind.rawValue
        title = meal.title
        audienceRawValue = meal.audience.rawValue
        recipeURL = meal.recipeURL
        revision = meal.revision
        deletedAt = meal.deletedAt
        updatedAt = meal.updatedAt
    }

    var value: MealPlan? {
        guard let kind = MealSlotKind(rawValue: mealKindRawValue),
              let audience = MealAudience(rawValue: audienceRawValue) else { return nil }
        return MealPlan(
            dayKey: dayKey,
            kind: kind,
            title: title,
            audience: audience,
            recipeURL: recipeURL,
            revision: revision,
            deletedAt: deletedAt,
            updatedAt: updatedAt
        )
    }

    func update(from meal: MealPlan) {
        dayKey = meal.dayKey
        mealKindRawValue = meal.kind.rawValue
        title = meal.title
        audienceRawValue = meal.audience.rawValue
        recipeURL = meal.recipeURL
        revision = meal.revision
        deletedAt = meal.deletedAt
        updatedAt = meal.updatedAt
    }
}

@Model
final class PendingMealCommandRecord {
    @Attribute(.unique) var id: String
    var slotId: String
    var createdAt: Date
    var stateRawValue: String
    var attemptCount: Int
    var lastError: String?
    @Attribute(.externalStorage) var commandData: Data

    init(value: PendingMealCommand, encoder: JSONEncoder) throws {
        id = value.command.id
        slotId = value.command.slotId
        createdAt = value.command.createdAt
        stateRawValue = value.state.rawValue
        attemptCount = value.attemptCount
        lastError = value.lastError
        commandData = try encoder.encode(value.command)
    }

    func value(decoder: JSONDecoder) throws -> PendingMealCommand {
        PendingMealCommand(
            command: try decoder.decode(MealCommand.self, from: commandData),
            state: PendingCommandState(rawValue: stateRawValue) ?? .pending,
            attemptCount: attemptCount,
            lastError: lastError
        )
    }

    func update(command: MealCommand, encoder: JSONEncoder) throws {
        slotId = command.slotId
        createdAt = command.createdAt
        commandData = try encoder.encode(command)
    }
}

@Model
final class MealSyncMetadataRecord {
    @Attribute(.unique) var key: String
    var householdRevision: Int64
    var lastSuccessfulSync: Date?
    var lastIssue: String?

    init(
        key: String = "shared-meals",
        householdRevision: Int64 = 0,
        lastSuccessfulSync: Date? = nil,
        lastIssue: String? = nil
    ) {
        self.key = key
        self.householdRevision = householdRevision
        self.lastSuccessfulSync = lastSuccessfulSync
        self.lastIssue = lastIssue
    }
}
