import Foundation
import SwiftUI

@MainActor
final class CupboardViewModel: ObservableObject {
    @Published private(set) var rows: [ProjectedItem] = []
    @Published private(set) var syncState: SyncPresentationState = .loading
    @Published private(set) var conflicts: [SyncConflictPresentation] = []
    @Published private(set) var activity: [ActivityEntry] = []
    @Published private(set) var recoverableItems: [CupboardItem] = []
    @Published var searchText = ""
    @Published var selectedFilter = "All"
    @Published var editor: ItemEditorContext?
    @Published var showingActivity = false
    @Published var showingSyncDetails = false
    @Published var showingConflicts = false
    @Published var undoItem: UndoItem?

    let builtInCategories = [
        "Canned Goods",
        "Grains & Pasta",
        "Legumes & Flours",
        "Sauces & Condiments",
        "Spices & Seasonings",
        "Stock & Gravy",
        "Other"
    ]

    private let store: CupboardStore
    private let syncEngine: SyncEngine
    private let deviceId: String
    private let deviceName: String
    private let connectivityMonitor: ConnectivityMonitor?
    private var syncTask: Task<Void, Never>?
    private var isSynchronising = false

    init(environment: AppEnvironment) {
        store = environment.store
        syncEngine = environment.syncEngine
        deviceId = environment.deviceId
        deviceName = environment.deviceName
        connectivityMonitor = environment.connectivityMonitor
    }

    deinit {
        syncTask?.cancel()
    }

    var filteredGroups: [(category: String, items: [ProjectedItem])] {
        let query = searchText.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
        let filtered = rows.filter { row in
            let matchesFilter = selectedFilter == "All" ||
                (selectedFilter == "Running Low" && row.item.isRunningLow) ||
                row.item.category == selectedFilter
            guard matchesFilter else { return false }
            guard !query.isEmpty else { return true }
            let haystack = "\(row.item.name) \(row.item.category)"
                .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            return haystack.contains(query)
        }

        return Dictionary(grouping: filtered, by: { $0.item.category })
            .map { category, items in
                (
                    category,
                    items.sorted { $0.item.name.localizedStandardCompare($1.item.name) == .orderedAscending }
                )
            }
            .sorted { $0.category.localizedStandardCompare($1.category) == .orderedAscending }
    }

    var categories: [String] {
        Array(Set(builtInCategories + rows.map { $0.item.category }))
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    var filterOptions: [String] {
        ["All", "Running Low"] + categories
    }

    func start() async {
        do {
            try await store.recoverInterruptedCommands()
            try await reloadProjection()
        } catch {
            syncState = .failed(message: error.localizedDescription, pendingCount: 0)
        }
        await synchronise()
    }

    func synchronise() async {
        guard !isSynchronising else { return }
        isSynchronising = true
        defer { isSynchronising = false }

        let pending = (try? await store.status().pendingCount) ?? 0
        if !syncState.shouldShowBanner {
            syncState = .syncing(pendingCount: pending)
        }

        do {
            let outcome = try await syncEngine.synchronise()
            conflicts = outcome.conflicts
            try await reloadProjection()
            syncState = presentation(for: outcome.status)
        } catch {
            try? await reloadProjection()
            let status = try? await store.status()
            let pendingCount = status?.pendingCount ?? 0
            if let urlError = error as? URLError,
               [.notConnectedToInternet, .networkConnectionLost, .timedOut].contains(urlError.code) {
                syncState = .offline(pendingCount: pendingCount)
            } else {
                syncState = .failed(message: error.localizedDescription, pendingCount: pendingCount)
            }
        }
    }

    func scheduleSynchronise() {
        syncTask?.cancel()
        syncTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            await self?.synchronise()
        }
    }

    func periodicSynchronise() async {
        var retrySeconds = 5
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(retrySeconds))
            guard !Task.isCancelled else { return }
            await synchronise()
            switch syncState {
            case .offline, .failed:
                retrySeconds = min(retrySeconds * 2, 60)
            default:
                retrySeconds = 5
            }
        }
    }

    func monitorConnectivity() async {
        guard let connectivityMonitor else { return }
        for await isOnline in connectivityMonitor.updates {
            guard !Task.isCancelled else { return }
            if isOnline {
                await synchronise()
            } else if let status = try? await store.status(), status.conflictCount == 0 {
                syncState = .offline(pendingCount: status.pendingCount)
            }
        }
    }

    func adjustQuantity(_ row: ProjectedItem, delta: Int64) async {
        let command = makeCommand(
            kind: .adjustQuantity,
            item: row.item,
            baseRevision: nil,
            payload: .delta(delta)
        )
        await enqueue(command)
    }

    func setQuantity(_ row: ProjectedItem, value: Int64) async {
        let command = makeCommand(
            kind: .setQuantity,
            item: row.item,
            baseRevision: row.item.revision,
            payload: .quantity(value)
        )
        await enqueue(command)
    }

    func addItem(_ draft: EditableItem) async throws {
        guard let quantity = QuantityFormat.parse(draft.quantityText),
              let lowLevel = QuantityFormat.parse(draft.lowLevelText) else {
            throw ItemValidationError.invalidQuantity
        }
        let now = Date()
        let item = CupboardItem(
            id: UUID().uuidString.lowercased(),
            name: try validatedName(draft.name),
            quantityMilliunits: quantity,
            lowLevelMilliunits: lowLevel,
            category: try validatedCategory(draft.category),
            revision: 0,
            deletedAt: nil,
            updatedAt: now
        )
        let command = makeCommand(
            kind: .createItem,
            item: item,
            baseRevision: nil,
            payload: .create(item)
        )
        try await store.enqueue(command)
        try await reloadProjection()
        editor = nil
        updateSavingState()
        scheduleSynchronise()
    }

    func editItem(original: CupboardItem, draft: EditableItem) async throws {
        guard let quantity = QuantityFormat.parse(draft.quantityText),
              let lowLevel = QuantityFormat.parse(draft.lowLevelText) else {
            throw ItemValidationError.invalidQuantity
        }

        let name = try validatedName(draft.name)
        let category = try validatedCategory(draft.category)
        let patch = ItemPatch(
            name: name == original.name ? nil : name,
            quantityMilliunits: quantity == original.quantityMilliunits ? nil : quantity,
            lowLevelMilliunits: lowLevel == original.lowLevelMilliunits ? nil : lowLevel,
            category: category == original.category ? nil : category
        )
        guard !patch.isEmpty else {
            editor = nil
            return
        }

        let command = makeCommand(
            kind: .patchItem,
            item: original,
            baseRevision: original.revision,
            payload: .patch(patch)
        )
        try await store.enqueue(command)
        try await reloadProjection()
        editor = nil
        updateSavingState()
        scheduleSynchronise()
    }

    func deleteItem(_ item: CupboardItem) async {
        let command = makeCommand(
            kind: .deleteItem,
            item: item,
            baseRevision: item.revision,
            payload: .empty
        )
        do {
            try await store.enqueue(command)
            undoItem = UndoItem(item: item, commandId: command.id)
            try await reloadProjection()
            updateSavingState()
            scheduleSynchronise()
        } catch {
            syncState = .failed(message: error.localizedDescription, pendingCount: 1)
        }
    }

    func undoDelete() async {
        guard let undoItem else { return }
        do {
            if try await store.cancelPendingCommand(undoItem.commandId) {
                self.undoItem = nil
                try await reloadProjection()
                updateSavingState()
                return
            }

            let command = makeCommand(
                kind: .restoreItem,
                item: undoItem.item,
                baseRevision: undoItem.item.revision + 1,
                payload: .empty
            )
            try await store.enqueue(command)
            self.undoItem = nil
            try await reloadProjection()
            updateSavingState()
            scheduleSynchronise()
        } catch {
            syncState = .failed(message: error.localizedDescription, pendingCount: 1)
        }
    }

    func restoreDeletedItem(_ item: CupboardItem) async {
        let command = makeCommand(
            kind: .restoreItem,
            item: item,
            baseRevision: item.revision,
            payload: .empty
        )
        await enqueue(command)
    }

    func resolveConflict(_ conflict: SyncConflictPresentation, keepLocal: Bool) async {
        do {
            try await store.resolveConflict(
                commandId: conflict.id,
                keepLocal: keepLocal,
                deviceId: deviceId
            )
            conflicts = try await store.conflicts()
            try await reloadProjection()
            showingConflicts = !conflicts.isEmpty
            updateSavingState()
            if keepLocal { scheduleSynchronise() }
        } catch {
            syncState = .failed(message: error.localizedDescription, pendingCount: 1)
        }
    }

    func loadActivity() async {
        do {
            activity = try await syncEngine.activity()
        } catch {
            activity = []
        }
    }

    func beginAdding() {
        editor = .add(
            EditableItem(name: "", quantityText: "1", lowLevelText: "0", category: "Other")
        )
    }

    func beginEditing(_ item: CupboardItem) {
        editor = .edit(
            original: item,
            draft: EditableItem(
                name: item.name,
                quantityText: QuantityFormat.string(item.quantityMilliunits),
                lowLevelText: QuantityFormat.string(item.lowLevelMilliunits),
                category: item.category
            )
        )
    }

    private func enqueue(_ command: SyncCommand) async {
        do {
            try await store.enqueue(command)
            try await reloadProjection()
            updateSavingState()
            scheduleSynchronise()
        } catch {
            syncState = .failed(message: error.localizedDescription, pendingCount: 1)
        }
    }

    private func reloadProjection() async throws {
        rows = try await store.projectedItems()
        recoverableItems = try await store.deletedItems()
        conflicts = try await store.conflicts()
    }

    private func makeCommand(
        kind: CommandKind,
        item: CupboardItem,
        baseRevision: Int64?,
        payload: CommandPayload
    ) -> SyncCommand {
        SyncCommand(
            id: UUID().uuidString.lowercased(),
            deviceId: deviceId,
            deviceName: deviceName,
            kind: kind,
            itemId: item.id,
            baseItemRevision: baseRevision,
            payload: payload,
            createdAt: Date()
        )
    }

    private func updateSavingState() {
        Task { [weak self] in
            guard let self, let status = try? await store.status() else { return }
            syncState = presentation(for: status)
        }
    }

    private func presentation(for status: StoreStatus) -> SyncPresentationState {
        if status.conflictCount > 0 {
            return .needsAttention(
                conflictCount: status.conflictCount,
                pendingCount: status.pendingCount
            )
        }
        if status.pendingCount > 0 {
            return .syncing(pendingCount: status.pendingCount)
        }
        return .synced(lastSync: status.lastSuccessfulSync)
    }

    private func validatedName(_ value: String) throws -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 120 else { throw ItemValidationError.invalidName }
        return trimmed
    }

    private func validatedCategory(_ value: String) throws -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 80 else { throw ItemValidationError.invalidCategory }
        return trimmed
    }
}

struct UndoItem: Equatable, Sendable {
    var item: CupboardItem
    var commandId: String
}

enum ItemEditorContext: Identifiable, Equatable {
    case add(EditableItem)
    case edit(original: CupboardItem, draft: EditableItem)

    var id: String {
        switch self {
        case .add:
            "add"
        case let .edit(original, _):
            original.id
        }
    }
}

enum ItemValidationError: LocalizedError {
    case invalidName
    case invalidQuantity
    case invalidCategory

    var errorDescription: String? {
        switch self {
        case .invalidName:
            "Enter an item name."
        case .invalidQuantity:
            "Enter valid quantities, such as 1 or 0.5."
        case .invalidCategory:
            "Choose or enter a category."
        }
    }
}
