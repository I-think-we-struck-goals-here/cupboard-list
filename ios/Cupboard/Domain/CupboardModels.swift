import Foundation

struct CupboardItem: Codable, Hashable, Identifiable, Sendable {
    var id: String
    var name: String
    var quantityMilliunits: Int64
    var lowLevelMilliunits: Int64
    var category: String
    var revision: Int64
    var deletedAt: Date?
    var updatedAt: Date?

    var isDeleted: Bool { deletedAt != nil }

    var isRunningLow: Bool {
        lowLevelMilliunits >= 0 && quantityMilliunits <= lowLevelMilliunits
    }
}

struct EditableItem: Equatable, Sendable {
    var name: String
    var quantityText: String
    var lowLevelText: String
    var category: String
}

struct ItemPatch: Codable, Equatable, Sendable {
    var name: String?
    var quantityMilliunits: Int64?
    var lowLevelMilliunits: Int64?
    var category: String?

    init(
        name: String? = nil,
        quantityMilliunits: Int64? = nil,
        lowLevelMilliunits: Int64? = nil,
        category: String? = nil
    ) {
        self.name = name
        self.quantityMilliunits = quantityMilliunits
        self.lowLevelMilliunits = lowLevelMilliunits
        self.category = category
    }

    var isEmpty: Bool {
        name == nil && quantityMilliunits == nil && lowLevelMilliunits == nil && category == nil
    }
}

enum CommandKind: String, Codable, Sendable {
    case createItem
    case adjustQuantity
    case setQuantity
    case patchItem
    case deleteItem
    case restoreItem
}

struct CommandPayload: Codable, Equatable, Sendable {
    var item: CupboardItem?
    var patch: ItemPatch?
    var deltaMilliunits: Int64?
    var quantityMilliunits: Int64?

    static func create(_ item: CupboardItem) -> Self {
        .init(item: item, patch: nil, deltaMilliunits: nil, quantityMilliunits: nil)
    }

    static func patch(_ patch: ItemPatch) -> Self {
        .init(item: nil, patch: patch, deltaMilliunits: nil, quantityMilliunits: nil)
    }

    static func delta(_ value: Int64) -> Self {
        .init(item: nil, patch: nil, deltaMilliunits: value, quantityMilliunits: nil)
    }

    static func quantity(_ value: Int64) -> Self {
        .init(item: nil, patch: nil, deltaMilliunits: nil, quantityMilliunits: value)
    }

    static let empty = Self(item: nil, patch: nil, deltaMilliunits: nil, quantityMilliunits: nil)
}

struct SyncCommand: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var deviceId: String
    var deviceName: String
    var kind: CommandKind
    var itemId: String
    var baseItemRevision: Int64?
    var payload: CommandPayload
    var createdAt: Date
}

enum PendingCommandState: String, Codable, Sendable {
    case pending
    case sending
    case conflict
}

struct PendingCommand: Codable, Equatable, Identifiable, Sendable {
    var command: SyncCommand
    var state: PendingCommandState
    var attemptCount: Int
    var lastError: String?

    var id: String { command.id }
}

struct SyncSnapshot: Codable, Equatable, Sendable {
    var householdRevision: Int64
    var items: [CupboardItem]
    var serverTime: Date
}

enum CommandResultStatus: String, Codable, Sendable {
    case accepted
    case duplicate
    case conflict
}

struct CommandConflict: Codable, Equatable, Sendable {
    var reason: String
    var currentItem: CupboardItem?
}

struct CommandResult: Codable, Equatable, Sendable {
    var status: CommandResultStatus
    var commandId: String
    var householdRevision: Int64
    var item: CupboardItem?
    var conflict: CommandConflict?
    var acceptedAt: Date
}

struct ActivityEntry: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var deviceId: String
    var deviceName: String?
    var kind: CommandKind
    var itemId: String
    var itemName: String?
    var status: CommandResultStatus
    var householdRevision: Int64
    var acceptedAt: Date
}

struct ProjectedItem: Identifiable, Equatable, Sendable {
    var item: CupboardItem
    var hasPendingChanges: Bool
    var hasConflict: Bool

    var id: String { item.id }
}

struct SyncConflictPresentation: Identifiable, Equatable, Sendable {
    var command: SyncCommand
    var localItem: CupboardItem?
    var sharedItem: CupboardItem?
    var reason: String

    var id: String { command.id }

    var canKeepLocal: Bool {
        guard let sharedItem else { return false }
        switch command.kind {
        case .createItem:
            return false
        case .adjustQuantity, .setQuantity, .patchItem, .deleteItem:
            return !sharedItem.isDeleted
        case .restoreItem:
            return sharedItem.isDeleted
        }
    }
}

struct StoreStatus: Equatable, Sendable {
    var pendingCount: Int
    var conflictCount: Int
    var householdRevision: Int64
    var lastSuccessfulSync: Date?
}

enum SyncPresentationState: Equatable, Sendable {
    case loading
    case synced(lastSync: Date?)
    case syncing(pendingCount: Int)
    case offline(pendingCount: Int)
    case failed(message: String, pendingCount: Int)
    case needsAttention(conflictCount: Int, pendingCount: Int)

    var shouldShowBanner: Bool {
        switch self {
        case .offline, .failed, .needsAttention:
            true
        case .loading, .synced, .syncing:
            false
        }
    }
}
