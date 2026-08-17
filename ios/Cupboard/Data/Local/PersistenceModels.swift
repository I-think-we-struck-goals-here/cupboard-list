import Foundation
import SwiftData

@Model
final class RemoteItemRecord {
    @Attribute(.unique) var id: String
    var name: String
    var quantityMilliunits: Int64
    var lowLevelMilliunits: Int64
    var category: String
    var revision: Int64
    var deletedAt: Date?
    var updatedAt: Date?

    init(item: CupboardItem) {
        id = item.id
        name = item.name
        quantityMilliunits = item.quantityMilliunits
        lowLevelMilliunits = item.lowLevelMilliunits
        category = item.category
        revision = item.revision
        deletedAt = item.deletedAt
        updatedAt = item.updatedAt
    }

    var value: CupboardItem {
        CupboardItem(
            id: id,
            name: name,
            quantityMilliunits: quantityMilliunits,
            lowLevelMilliunits: lowLevelMilliunits,
            category: category,
            revision: revision,
            deletedAt: deletedAt,
            updatedAt: updatedAt
        )
    }

    func update(from item: CupboardItem) {
        name = item.name
        quantityMilliunits = item.quantityMilliunits
        lowLevelMilliunits = item.lowLevelMilliunits
        category = item.category
        revision = item.revision
        deletedAt = item.deletedAt
        updatedAt = item.updatedAt
    }
}

@Model
final class PendingCommandRecord {
    @Attribute(.unique) var id: String
    var itemId: String
    var createdAt: Date
    var stateRawValue: String
    var attemptCount: Int
    var lastError: String?
    @Attribute(.externalStorage) var commandData: Data

    init(value: PendingCommand, encoder: JSONEncoder) throws {
        id = value.id
        itemId = value.command.itemId
        createdAt = value.command.createdAt
        stateRawValue = value.state.rawValue
        attemptCount = value.attemptCount
        lastError = value.lastError
        commandData = try encoder.encode(value.command)
    }

    func value(decoder: JSONDecoder) throws -> PendingCommand {
        let command = try decoder.decode(SyncCommand.self, from: commandData)
        return PendingCommand(
            command: command,
            state: PendingCommandState(rawValue: stateRawValue) ?? .pending,
            attemptCount: attemptCount,
            lastError: lastError
        )
    }

    func update(command: SyncCommand, encoder: JSONEncoder) throws {
        itemId = command.itemId
        createdAt = command.createdAt
        commandData = try encoder.encode(command)
    }
}

@Model
final class SyncMetadataRecord {
    @Attribute(.unique) var key: String
    var householdRevision: Int64
    var lastSuccessfulSync: Date?

    init(key: String = "shared", householdRevision: Int64 = 0, lastSuccessfulSync: Date? = nil) {
        self.key = key
        self.householdRevision = householdRevision
        self.lastSuccessfulSync = lastSuccessfulSync
    }
}

