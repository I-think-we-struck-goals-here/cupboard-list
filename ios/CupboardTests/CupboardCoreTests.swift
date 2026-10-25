import SwiftData
import XCTest
@testable import Cupboard

final class CupboardCoreTests: XCTestCase {
    func testOnlyActionableSyncProblemsShowABanner() {
        XCTAssertFalse(SyncPresentationState.loading.shouldShowBanner)
        XCTAssertFalse(SyncPresentationState.synced(lastSync: nil).shouldShowBanner)
        XCTAssertFalse(SyncPresentationState.syncing(pendingCount: 1).shouldShowBanner)
        XCTAssertTrue(SyncPresentationState.offline(pendingCount: 0).shouldShowBanner)
        XCTAssertTrue(SyncPresentationState.failed(message: "Failed", pendingCount: 0).shouldShowBanner)
        XCTAssertTrue(SyncPresentationState.needsAttention(conflictCount: 1, pendingCount: 0).shouldShowBanner)
    }

    func testQuantityRoundTripsWithoutFloatingPointLoss() {
        XCTAssertEqual(QuantityFormat.parse("1.25", locale: Locale(identifier: "en_GB")), 1_250)
        XCTAssertEqual(QuantityFormat.parse("0,4", locale: Locale(identifier: "de_DE")), 400)
        XCTAssertEqual(QuantityFormat.string(1_250), "1.25")
        XCTAssertEqual(QuantityFormat.string(-1_000), "-1")
        XCTAssertNil(QuantityFormat.parse("-1"))
    }

    func testProjectionKeepsPendingPatchOverRemoteBase() {
        let base = item(name: "Pasta", quantity: 1_000, revision: 4)
        let patch = command(
            kind: .patchItem,
            item: base,
            baseRevision: 4,
            payload: .patch(ItemPatch(name: "Spaghetti"))
        )
        let projected = CupboardStore.project(
            [base],
            commands: [PendingCommand(command: patch, state: .pending, attemptCount: 0, lastError: nil)]
        )

        XCTAssertEqual(projected.first?.item.name, "Spaghetti")
        XCTAssertEqual(projected.first?.item.quantityMilliunits, 1_000)
        XCTAssertEqual(projected.first?.hasPendingChanges, true)
    }

    func testTwoQuantityDeltasAreAdditive() async throws {
        let original = item(quantity: 1_000, revision: 1)
        let api = FixtureCupboardAPI(items: [original])
        let first = command(kind: .adjustQuantity, item: original, baseRevision: nil, payload: .delta(1_000))
        let second = command(kind: .adjustQuantity, item: original, baseRevision: nil, payload: .delta(1_000))

        _ = try await api.send(first)
        _ = try await api.send(second)
        let snapshot = try await api.fetchSnapshot()

        XCTAssertEqual(snapshot.items.first?.quantityMilliunits, 3_000)
    }

    func testRetryWithSameCommandIdAppliesExactlyOnce() async throws {
        let original = item(quantity: 1_000, revision: 1)
        let api = FixtureCupboardAPI(items: [original])
        let adjustment = command(
            id: "stable-command-id",
            kind: .adjustQuantity,
            item: original,
            baseRevision: nil,
            payload: .delta(1_000)
        )

        let first = try await api.send(adjustment)
        let second = try await api.send(adjustment)
        let snapshot = try await api.fetchSnapshot()

        XCTAssertEqual(first.status, .accepted)
        XCTAssertEqual(second.status, .duplicate)
        XCTAssertEqual(snapshot.items.first?.quantityMilliunits, 2_000)
    }

    func testStaleMetadataEditReturnsConflict() async throws {
        let original = item(name: "Pasta", revision: 5)
        let api = FixtureCupboardAPI(items: [original])
        let stale = command(
            kind: .patchItem,
            item: original,
            baseRevision: 4,
            payload: .patch(ItemPatch(name: "Spaghetti"))
        )

        let result = try await api.send(stale)
        let snapshot = try await api.fetchSnapshot()

        XCTAssertEqual(result.status, .conflict)
        XCTAssertEqual(snapshot.items.first?.name, "Pasta")
        XCTAssertEqual(snapshot.items.first?.revision, 5)
    }

    func testInterruptedSendingCommandIsRecoveredForRetry() async throws {
        let schema = Schema([RemoteItemRecord.self, PendingCommandRecord.self, SyncMetadataRecord.self])
        let configuration = ModelConfiguration("Test", schema: schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        let store = CupboardStore(modelContainer: container)
        let original = item()
        let adjustment = command(
            id: "recover-me",
            kind: .adjustQuantity,
            item: original,
            baseRevision: nil,
            payload: .delta(1_000)
        )

        try await store.enqueue(adjustment)
        let firstTake = try await store.takeNextCommand()
        XCTAssertEqual(firstTake?.id, "recover-me")
        let noCommand = try await store.takeNextCommand()
        XCTAssertNil(noCommand)

        try await store.recoverInterruptedCommands()
        let retried = try await store.takeNextCommand()
        XCTAssertEqual(retried?.id, "recover-me")
    }

    func testOlderSnapshotCannotReplaceNewerLocalBase() async throws {
        let store = try makeStore()
        let current = item(name: "Current", quantity: 2_000, revision: 5)
        try await store.mergeRemote(snapshot(revision: 5, items: [current]))

        let stale = item(name: "Stale", quantity: 1_000, revision: 4)
        try await store.mergeRemote(snapshot(revision: 4, items: [stale]))

        let projected = try await store.projectedItems()
        XCTAssertEqual(projected.first?.item.name, "Current")
        XCTAssertEqual(projected.first?.item.quantityMilliunits, 2_000)
    }

    func testRemotePullReprojectsPendingDeltaInsteadOfErasingIt() async throws {
        let store = try makeStore()
        let original = item(quantity: 1_000, revision: 1)
        try await store.mergeRemote(snapshot(revision: 1, items: [original]))
        try await store.enqueue(
            command(kind: .adjustQuantity, item: original, baseRevision: nil, payload: .delta(1_000))
        )

        let spouseUpdate = item(quantity: 2_000, revision: 2)
        try await store.mergeRemote(snapshot(revision: 2, items: [spouseUpdate]))

        let projected = try await store.projectedItems()
        XCTAssertEqual(projected.first?.item.quantityMilliunits, 3_000)
        XCTAssertEqual(projected.first?.hasPendingChanges, true)
    }

    func testCommittedButDroppedResponseRetriesExactlyOnce() async throws {
        let original = item(quantity: 1_000, revision: 1)
        let upstream = FixtureCupboardAPI(items: [original])
        let api = DropFirstCommandResponseAPI(upstream: upstream)
        let store = try makeStore()
        let engine = SyncEngine(store: store, api: api)
        let adjustment = command(
            id: "stable-lost-response",
            kind: .adjustQuantity,
            item: original,
            baseRevision: nil,
            payload: .delta(1_000)
        )
        try await store.enqueue(adjustment)

        do {
            _ = try await engine.synchronise()
            XCTFail("The first response should be dropped.")
        } catch let error as URLError {
            XCTAssertEqual(error.code, .networkConnectionLost)
        }
        let pendingAfterDrop = try await store.status().pendingCount
        XCTAssertEqual(pendingAfterDrop, 1)

        _ = try await engine.synchronise()
        let remote = try await upstream.fetchSnapshot()
        XCTAssertEqual(remote.items.first?.quantityMilliunits, 2_000)
        let pendingAfterRetry = try await store.status().pendingCount
        XCTAssertEqual(pendingAfterRetry, 0)
    }

    func testConcurrentDeviceAdjustmentsAreBothKept() async throws {
        let original = item(quantity: 1_000, revision: 1)
        let api = FixtureCupboardAPI(items: [original])
        let first = command(
            id: "phone-one-plus",
            kind: .adjustQuantity,
            item: original,
            baseRevision: nil,
            payload: .delta(1_000)
        )
        var second = command(
            id: "phone-two-plus",
            kind: .adjustQuantity,
            item: original,
            baseRevision: nil,
            payload: .delta(1_000)
        )
        second.deviceId = "second-test-device"

        async let firstResult = api.send(first)
        async let secondResult = api.send(second)
        _ = try await (firstResult, secondResult)

        let remote = try await api.fetchSnapshot()
        XCTAssertEqual(remote.items.first?.quantityMilliunits, 3_000)
    }

    func testNameEditAfterQuantityDeltaPreservesBothChanges() async throws {
        let original = item(name: "Pasta", quantity: 1_000, revision: 1)
        let api = FixtureCupboardAPI(items: [original])
        let delta = command(
            kind: .adjustQuantity,
            item: original,
            baseRevision: nil,
            payload: .delta(1_000)
        )
        let rename = command(
            kind: .patchItem,
            item: original,
            baseRevision: 1,
            payload: .patch(ItemPatch(name: "Spaghetti"))
        )

        _ = try await api.send(delta)
        let renameResult = try await api.send(rename)
        let remote = try await api.fetchSnapshot()

        XCTAssertEqual(renameResult.status, .accepted)
        XCTAssertEqual(remote.items.first?.name, "Spaghetti")
        XCTAssertEqual(remote.items.first?.quantityMilliunits, 2_000)
    }

    func testDeleteTombstoneRejectsStaleEdit() async throws {
        let original = item(revision: 1)
        let api = FixtureCupboardAPI(items: [original])
        let deletion = command(
            kind: .deleteItem,
            item: original,
            baseRevision: 1,
            payload: .empty
        )
        let staleEdit = command(
            kind: .patchItem,
            item: original,
            baseRevision: 1,
            payload: .patch(ItemPatch(name: "Resurrected"))
        )

        _ = try await api.send(deletion)
        let editResult = try await api.send(staleEdit)
        let remote = try await api.fetchSnapshot()

        XCTAssertEqual(editResult.status, .conflict)
        XCTAssertEqual(remote.items.first?.isDeleted, true)
        XCTAssertEqual(remote.items.first?.name, "Pasta")
    }

    func testOpposingPendingAdjustmentsCancelBeforeNetwork() async throws {
        let store = try makeStore()
        let original = item()
        try await store.enqueue(
            command(kind: .adjustQuantity, item: original, baseRevision: nil, payload: .delta(1_000))
        )
        try await store.enqueue(
            command(kind: .adjustQuantity, item: original, baseRevision: nil, payload: .delta(-1_000))
        )

        let status = try await store.status()
        let nextCommand = try await store.takeNextCommand()
        XCTAssertEqual(status.pendingCount, 0)
        XCTAssertNil(nextCommand)
    }

    func testSendingCommandSurvivesAFullStoreRelaunch() async throws {
        let schema = Schema([RemoteItemRecord.self, PendingCommandRecord.self, SyncMetadataRecord.self])
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("cupboard-relaunch-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let databaseURL = directory.appendingPathComponent("Cupboard.store")
        let adjustment = command(
            id: "persisted-in-flight-command",
            kind: .adjustQuantity,
            item: item(),
            baseRevision: nil,
            payload: .delta(1_000)
        )

        do {
            let configuration = ModelConfiguration(
                "RelaunchTest",
                schema: schema,
                url: databaseURL,
                cloudKitDatabase: .none
            )
            let container = try ModelContainer(for: schema, configurations: [configuration])
            let store = CupboardStore(modelContainer: container)
            try await store.enqueue(adjustment)
            let inFlight = try await store.takeNextCommand()
            XCTAssertEqual(inFlight?.id, adjustment.id)
        }

        do {
            let configuration = ModelConfiguration(
                "RelaunchTest",
                schema: schema,
                url: databaseURL,
                cloudKitDatabase: .none
            )
            let container = try ModelContainer(for: schema, configurations: [configuration])
            let relaunchedStore = CupboardStore(modelContainer: container)
            try await relaunchedStore.recoverInterruptedCommands()
            let retried = try await relaunchedStore.takeNextCommand()
            XCTAssertEqual(retried?.id, adjustment.id)
        }
    }

    func testPendingPresentationStateDoesNotBlockNetworkSync() async throws {
        let schema = Schema([RemoteItemRecord.self, PendingCommandRecord.self, SyncMetadataRecord.self])
        let configuration = ModelConfiguration("ViewModelSyncTest", schema: schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        let store = CupboardStore(modelContainer: container)
        let original = item()
        let api = FixtureCupboardAPI(items: [original])
        let mealSchema = Schema([RemoteMealRecord.self, PendingMealCommandRecord.self, MealSyncMetadataRecord.self])
        let mealConfiguration = ModelConfiguration("MealViewModelSyncTest", schema: mealSchema, isStoredInMemoryOnly: true)
        let mealContainer = try ModelContainer(for: mealSchema, configurations: [mealConfiguration])
        let mealStore = MealStore(modelContainer: mealContainer)
        let planningStore = try PlanningStore()
        let environment = AppEnvironment(
            modelContainer: container,
            store: store,
            syncEngine: SyncEngine(store: store, api: api),
            mealStore: mealStore,
            mealSyncEngine: MealSyncEngine(store: mealStore, api: FixtureMealAPI()),
            planningStore: planningStore,
            planningSyncEngine: PlanningSyncEngine(store: planningStore, api: FixturePlanningAPI(records: [])),
            deviceId: "view-model-test-device",
            deviceName: "Test iPhone",
            isUITesting: true,
            connectivityMonitor: nil,
            mealConnectivityMonitor: nil
        )
        let model = await MainActor.run { CupboardViewModel(environment: environment) }

        await model.start()
        let row = try await MainActor.run {
            try XCTUnwrap(model.rows.first)
        }
        await model.adjustQuantity(row, delta: 1_000)
        try await Task.sleep(for: .milliseconds(50))

        let pendingState = await MainActor.run { model.syncState }
        guard case .syncing = pendingState else {
            return XCTFail("A durable pending command should be presented as syncing.")
        }

        await model.synchronise()

        let remote = try await api.fetchSnapshot()
        let finalStatus = try await store.status()
        XCTAssertEqual(remote.items.first?.quantityMilliunits, 2_000)
        XCTAssertEqual(finalStatus.pendingCount, 0)
    }

    func testHistoricalDuplicateAcknowledgementCannotRollBackNewerSharedItem() async throws {
        let store = try makeStore()
        let original = item(name: "Pasta", quantity: 1_000, revision: 1)
        try await store.mergeRemote(snapshot(revision: 1, items: [original]))

        let first = command(
            id: "response-was-lost",
            kind: .adjustQuantity,
            item: original,
            baseRevision: nil,
            payload: .delta(1_000)
        )
        let second = command(
            id: "later-local-patch",
            kind: .patchItem,
            item: original,
            baseRevision: 1,
            payload: .patch(ItemPatch(name: "Spaghetti"))
        )
        try await store.enqueue(first)
        let takenFirst = try await store.takeNextCommand()
        XCTAssertEqual(takenFirst?.id, first.id)
        try await store.enqueue(second)

        let newerShared = item(name: "Pasta", quantity: 3_000, revision: 3)
        try await store.mergeRemote(snapshot(revision: 3, items: [newerShared]))

        let historicalResult = CommandResult(
            status: .duplicate,
            commandId: first.id,
            householdRevision: 2,
            item: item(name: "Pasta", quantity: 2_000, revision: 2),
            conflict: nil,
            acceptedAt: Date(timeIntervalSince1970: 2_500)
        )
        try await store.acknowledge(commandId: first.id, result: historicalResult)

        let projected = try await store.projectedItems()
        XCTAssertEqual(projected.first?.item.quantityMilliunits, 3_000)
        XCTAssertEqual(projected.first?.item.name, "Spaghetti")
        let rebased = try await store.takeNextCommand()
        XCTAssertEqual(rebased?.id, second.id)
        XCTAssertEqual(rebased?.baseItemRevision, 3)
    }

    func testKeepMineIsOnlyOfferedForResolvableConflicts() {
        let active = item(revision: 4)
        var deleted = active
        deleted.deletedAt = Date(timeIntervalSince1970: 2_500)

        let create = command(
            kind: .createItem,
            item: active,
            baseRevision: nil,
            payload: .create(active)
        )
        let patch = command(
            kind: .patchItem,
            item: active,
            baseRevision: 3,
            payload: .patch(ItemPatch(name: "Mine"))
        )
        let restore = command(
            kind: .restoreItem,
            item: active,
            baseRevision: 4,
            payload: .empty
        )

        XCTAssertFalse(conflict(command: create, sharedItem: active).canKeepLocal)
        XCTAssertTrue(conflict(command: patch, sharedItem: active).canKeepLocal)
        XCTAssertFalse(conflict(command: patch, sharedItem: deleted).canKeepLocal)
        XCTAssertTrue(conflict(command: restore, sharedItem: deleted).canKeepLocal)
        XCTAssertFalse(conflict(command: restore, sharedItem: active).canKeepLocal)
        XCTAssertFalse(conflict(command: patch, sharedItem: nil).canKeepLocal)
    }

    func testMealOutboxProjectsImmediatelyAndDrainsExactlyOnce() async throws {
        let store = try makeMealStore()
        let api = FixtureMealAPI()
        let engine = MealSyncEngine(store: store, api: api)
        let command = mealCommand(id: "stable-meal-command")

        try await store.enqueue(command)
        let optimistic = try await store.projectedMeals()
        XCTAssertEqual(optimistic.first?.meal.title, "Miso chicken")
        XCTAssertEqual(optimistic.first?.meal.recipeURL, "https://example.com/miso-chicken")
        XCTAssertEqual(optimistic.first?.hasPendingChanges, true)

        _ = try await engine.synchronise()
        let status = try await store.status()
        let snapshot = try await api.fetchSnapshot()
        let duplicate = try await api.send(command)
        XCTAssertEqual(status.pendingCount, 0)
        XCTAssertEqual(snapshot.meals.first?.title, "Miso chicken")
        XCTAssertEqual(snapshot.meals.first?.recipeURL, "https://example.com/miso-chicken")
        XCTAssertEqual(duplicate.status, .duplicate)
    }

    func testRecipeLinksAreOptionalAndNormalised() {
        XCTAssertNil(MealRecipeLink.normalized(""))
        XCTAssertNil(MealRecipeLink.normalized("not a link"))
        XCTAssertEqual(
            MealRecipeLink.normalized("bbcgoodfood.com/recipes/pizza"),
            "https://bbcgoodfood.com/recipes/pizza"
        )
        XCTAssertEqual(
            MealRecipeLink.normalized("https://example.com/miso chicken"),
            "https://example.com/miso%20chicken"
        )
    }

    func testConcurrentSameMealEditsDoNotSilentlyOverwrite() async throws {
        let api = FixtureMealAPI()
        let first = mealCommand(id: "phone-one-meal")
        var second = mealCommand(id: "phone-two-meal")
        second.title = "Pizza"
        second.deviceId = "phone-two"

        let firstResult = try await api.send(first)
        XCTAssertEqual(firstResult.status, .accepted)
        let result = try await api.send(second)
        XCTAssertEqual(result.status, .conflict)
        XCTAssertEqual(result.conflict?.currentMeal?.title, "Miso chicken")
    }

    private func makeStore() throws -> CupboardStore {
        let schema = Schema([RemoteItemRecord.self, PendingCommandRecord.self, SyncMetadataRecord.self])
        let configuration = ModelConfiguration("Test", schema: schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        return CupboardStore(modelContainer: container)
    }

    private func makeMealStore() throws -> MealStore {
        let schema = Schema([RemoteMealRecord.self, PendingMealCommandRecord.self, MealSyncMetadataRecord.self])
        let configuration = ModelConfiguration("MealTest", schema: schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        return MealStore(modelContainer: container)
    }

    private func mealCommand(id: String) -> MealCommand {
        MealCommand(
            id: id,
            deviceId: "test-device",
            deviceName: "Test iPhone",
            kind: .setMeal,
            dayKey: "2026-08-17",
            mealKind: .dinner,
            baseMealRevision: nil,
            title: "Miso chicken",
            audience: .both,
            recipeURL: "https://example.com/miso-chicken",
            createdAt: Date(timeIntervalSince1970: 2_000)
        )
    }

    private func snapshot(revision: Int64, items: [CupboardItem]) -> SyncSnapshot {
        SyncSnapshot(
            householdRevision: revision,
            items: items,
            serverTime: Date(timeIntervalSince1970: 3_000)
        )
    }

    private func item(
        name: String = "Pasta",
        quantity: Int64 = 1_000,
        revision: Int64 = 1
    ) -> CupboardItem {
        CupboardItem(
            id: "item-1",
            name: name,
            quantityMilliunits: quantity,
            lowLevelMilliunits: 1_000,
            category: "Grains & Pasta",
            revision: revision,
            deletedAt: nil,
            updatedAt: Date(timeIntervalSince1970: 1_000)
        )
    }

    private func command(
        id: String = UUID().uuidString,
        kind: CommandKind,
        item: CupboardItem,
        baseRevision: Int64?,
        payload: CommandPayload
    ) -> SyncCommand {
        SyncCommand(
            id: id,
            deviceId: "test-device",
            deviceName: "Test iPhone",
            kind: kind,
            itemId: item.id,
            baseItemRevision: baseRevision,
            payload: payload,
            createdAt: Date(timeIntervalSince1970: 2_000)
        )
    }

    private func conflict(
        command: SyncCommand,
        sharedItem: CupboardItem?
    ) -> SyncConflictPresentation {
        SyncConflictPresentation(
            command: command,
            localItem: nil,
            sharedItem: sharedItem,
            reason: "Test conflict"
        )
    }
}

private actor DropFirstCommandResponseAPI: CupboardAPI {
    let upstream: FixtureCupboardAPI
    private var shouldDrop = true

    init(upstream: FixtureCupboardAPI) {
        self.upstream = upstream
    }

    func fetchSnapshot() async throws -> SyncSnapshot {
        try await upstream.fetchSnapshot()
    }

    func send(_ command: SyncCommand) async throws -> CommandResult {
        let result = try await upstream.send(command)
        if shouldDrop {
            shouldDrop = false
            throw URLError(.networkConnectionLost)
        }
        return result
    }

    func fetchActivity(limit: Int) async throws -> [ActivityEntry] {
        try await upstream.fetchActivity(limit: limit)
    }
}
