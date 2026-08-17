import Foundation

actor FixtureCupboardAPI: CupboardAPI {
    private var items: [String: CupboardItem]
    private var householdRevision: Int64
    private var resultsByCommandId: [String: CommandResult] = [:]
    private var acceptedHistory: [(command: SyncCommand, resultingRevision: Int64)] = []
    private var activity: [ActivityEntry] = []
    private var isOffline: Bool

    init(
        items: [CupboardItem] = FixtureCupboardAPI.defaultItems,
        isOffline: Bool = false
    ) {
        self.items = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
        householdRevision = items.map(\.revision).max() ?? 0
        self.isOffline = isOffline
    }

    func setOffline(_ value: Bool) {
        isOffline = value
    }

    func fetchSnapshot() async throws -> SyncSnapshot {
        try ensureOnline()
        return SyncSnapshot(
            householdRevision: householdRevision,
            items: Array(items.values),
            serverTime: Date()
        )
    }

    func send(_ command: SyncCommand) async throws -> CommandResult {
        try ensureOnline()
        if var duplicate = resultsByCommandId[command.id] {
            duplicate.status = duplicate.status == .accepted ? .duplicate : duplicate.status
            return duplicate
        }

        let now = Date()
        let current = items[command.itemId]
        let conflictReason = validate(command, current: current)
        if let conflictReason {
            let result = CommandResult(
                status: .conflict,
                commandId: command.id,
                householdRevision: householdRevision,
                item: current,
                conflict: CommandConflict(reason: conflictReason, currentItem: current),
                acceptedAt: now
            )
            resultsByCommandId[command.id] = result
            recordActivity(command, result: result)
            return result
        }

        householdRevision += 1
        var changed = apply(command, current: current, now: now)
        changed?.revision = (current?.revision ?? 0) + 1
        changed?.updatedAt = now
        if let changed {
            items[changed.id] = changed
        }

        let result = CommandResult(
            status: .accepted,
            commandId: command.id,
            householdRevision: householdRevision,
            item: changed,
            conflict: nil,
            acceptedAt: now
        )
        resultsByCommandId[command.id] = result
        if let changed {
            acceptedHistory.append((command, changed.revision))
        }
        recordActivity(command, result: result)
        return result
    }

    func fetchActivity(limit: Int) async throws -> [ActivityEntry] {
        try ensureOnline()
        return Array(activity.prefix(limit))
    }

    private func ensureOnline() throws {
        if isOffline {
            throw URLError(.notConnectedToInternet)
        }
    }

    private func validate(_ command: SyncCommand, current: CupboardItem?) -> String? {
        switch command.kind {
        case .createItem:
            return current == nil ? nil : "That item already exists."
        case .adjustQuantity:
            return current?.isDeleted == false ? nil : "This item was deleted on the other iPhone."
        case .setQuantity, .patchItem:
            guard let current, !current.isDeleted else {
                return "This item no longer exists in the shared cupboard."
            }
            guard current.revision != command.baseItemRevision else { return nil }
            return hasOverlappingChange(command, current: current)
                ? "This item changed on the other iPhone."
                : nil
        case .deleteItem:
            guard let current, !current.isDeleted else {
                return "This item no longer exists in the shared cupboard."
            }
            return current.revision == command.baseItemRevision ? nil : "This item changed on the other iPhone."
        case .restoreItem:
            guard let current, current.isDeleted else {
                return "This item is not currently deleted."
            }
            return current.revision == command.baseItemRevision
                ? nil
                : "The deleted item changed before it could be restored."
        }
    }

    private func hasOverlappingChange(_ command: SyncCommand, current: CupboardItem) -> Bool {
        guard let baseRevision = command.baseItemRevision, baseRevision < current.revision else {
            return true
        }
        let intervening = acceptedHistory.filter {
            $0.command.itemId == command.itemId && $0.resultingRevision > baseRevision
        }
        guard Int64(intervening.count) == current.revision - baseRevision else {
            return true
        }

        switch command.kind {
        case .setQuantity:
            return intervening.contains { entry in
                entry.command.kind == .adjustQuantity ||
                    entry.command.kind == .setQuantity ||
                    entry.command.kind == .deleteItem ||
                    entry.command.kind == .restoreItem ||
                    entry.command.payload.patch?.quantityMilliunits != nil
            }
        case .patchItem:
            guard let patch = command.payload.patch else { return true }
            return intervening.contains { entry in
                if [.deleteItem, .restoreItem].contains(entry.command.kind) { return true }
                if patch.quantityMilliunits != nil,
                   [.adjustQuantity, .setQuantity].contains(entry.command.kind) {
                    return true
                }
                guard let other = entry.command.payload.patch else { return false }
                return (patch.name != nil && other.name != nil) ||
                    (patch.quantityMilliunits != nil && other.quantityMilliunits != nil) ||
                    (patch.lowLevelMilliunits != nil && other.lowLevelMilliunits != nil) ||
                    (patch.category != nil && other.category != nil)
            }
        default:
            return true
        }
    }

    private func apply(_ command: SyncCommand, current: CupboardItem?, now: Date) -> CupboardItem? {
        switch command.kind {
        case .createItem:
            return command.payload.item
        case .adjustQuantity:
            guard var item = current else { return nil }
            item.quantityMilliunits = max(0, item.quantityMilliunits + (command.payload.deltaMilliunits ?? 0))
            return item
        case .setQuantity:
            guard var item = current, let value = command.payload.quantityMilliunits else { return nil }
            item.quantityMilliunits = max(0, value)
            return item
        case .patchItem:
            guard var item = current, let patch = command.payload.patch else { return nil }
            item.name = patch.name ?? item.name
            item.quantityMilliunits = patch.quantityMilliunits ?? item.quantityMilliunits
            item.lowLevelMilliunits = patch.lowLevelMilliunits ?? item.lowLevelMilliunits
            item.category = patch.category ?? item.category
            return item
        case .deleteItem:
            guard var item = current else { return nil }
            item.deletedAt = now
            return item
        case .restoreItem:
            guard var item = current else { return nil }
            item.deletedAt = nil
            return item
        }
    }

    private func recordActivity(_ command: SyncCommand, result: CommandResult) {
        let entry = ActivityEntry(
            id: command.id,
            deviceId: command.deviceId,
            deviceName: command.deviceName,
            kind: command.kind,
            itemId: command.itemId,
            itemName: result.item?.name,
            status: result.status,
            householdRevision: result.householdRevision,
            acceptedAt: result.acceptedAt
        )
        activity.insert(entry, at: 0)
    }

    static let defaultItems: [CupboardItem] = [
        CupboardItem(
            id: "fixture-spaghetti",
            name: "Spaghetti",
            quantityMilliunits: 2_000,
            lowLevelMilliunits: 1_000,
            category: "Grains & Pasta",
            revision: 1,
            deletedAt: nil,
            updatedAt: Date()
        ),
        CupboardItem(
            id: "fixture-chickpeas",
            name: "Chickpeas",
            quantityMilliunits: 1_000,
            lowLevelMilliunits: 1_000,
            category: "Canned Goods",
            revision: 2,
            deletedAt: nil,
            updatedAt: Date()
        ),
        CupboardItem(
            id: "fixture-miso",
            name: "Miso paste",
            quantityMilliunits: 3_000,
            lowLevelMilliunits: 1_000,
            category: "Spices & Seasonings",
            revision: 3,
            deletedAt: nil,
            updatedAt: Date()
        )
    ]
}
