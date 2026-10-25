import Foundation
import SwiftData
import UIKit

struct AppEnvironment {
    let modelContainer: ModelContainer
    let store: CupboardStore
    let syncEngine: SyncEngine
    let mealStore: MealStore
    let mealSyncEngine: MealSyncEngine
    let planningStore: PlanningStore
    let planningSyncEngine: PlanningSyncEngine
    let deviceId: String
    let deviceName: String
    let isUITesting: Bool
    let connectivityMonitor: ConnectivityMonitor?
    let mealConnectivityMonitor: ConnectivityMonitor?

    @MainActor
    static func make() throws -> AppEnvironment {
        let arguments = ProcessInfo.processInfo.arguments
        let isUITesting = arguments.contains("-UITestMode")
        let planningAPIOverride: URL?
        #if DEBUG
        if isUITesting, let index = arguments.firstIndex(of: "-UITestPlanningAPIURL"), arguments.indices.contains(index + 1) {
            guard let url = URL(string: arguments[index + 1]),
                  ["http", "https"].contains(url.scheme ?? ""),
                  ["127.0.0.1", "localhost", "::1", "[::1]"].contains(url.host ?? "") else {
                throw PlanningError.invalid("The planning UI test URL must use loopback.")
            }
            planningAPIOverride = url
        } else { planningAPIOverride = nil }
        #else
        planningAPIOverride = nil
        #endif
        let schema = Schema([
            RemoteItemRecord.self,
            PendingCommandRecord.self,
            SyncMetadataRecord.self,
            RemoteMealRecord.self,
            PendingMealCommandRecord.self,
            MealSyncMetadataRecord.self
        ])
        let configuration = ModelConfiguration(
            "Cupboard",
            schema: schema,
            isStoredInMemoryOnly: isUITesting,
            groupContainer: .none,
            cloudKitDatabase: .none
        )
        let container = try ModelContainer(for: schema, configurations: [configuration])
        let store = CupboardStore(modelContainer: container)
        let mealStore = MealStore(modelContainer: container)
        let planningStore = try PlanningStore(url: isUITesting ? nil : PlanningStore.defaultURL(),
                                              initialRecords: isUITesting && planningAPIOverride == nil ? PlanningFixtures.records : [])

        let api: any CupboardAPI = isUITesting
            ? FixtureCupboardAPI(isOffline: arguments.contains("-UITestOffline"))
            : HTTPCupboardAPI()
        let mealAPI: any MealAPI = isUITesting
            ? FixtureMealAPI(isOffline: arguments.contains("-UITestOffline"))
            : HTTPMealAPI()
        let planningAPI: any PlanningAPI
        if let planningAPIOverride {
            planningAPI = HTTPPlanningAPI(baseURL: planningAPIOverride)
        } else {
            planningAPI = isUITesting ? FixturePlanningAPI(isOffline: arguments.contains("-UITestOffline")) : HTTPPlanningAPI()
        }

        let defaults = UserDefaults.standard
        let deviceKey = "cupboard-device-id-v1"
        let deviceId: String
        if let existing = defaults.string(forKey: deviceKey), !existing.isEmpty {
            deviceId = existing
        } else {
            deviceId = UUID().uuidString.lowercased()
            defaults.set(deviceId, forKey: deviceKey)
        }

        return AppEnvironment(
            modelContainer: container,
            store: store,
            syncEngine: SyncEngine(store: store, api: api),
            mealStore: mealStore,
            mealSyncEngine: MealSyncEngine(store: mealStore, api: mealAPI),
            planningStore: planningStore,
            planningSyncEngine: PlanningSyncEngine(store: planningStore, api: planningAPI),
            deviceId: deviceId,
            deviceName: UIDevice.current.name,
            isUITesting: isUITesting,
            connectivityMonitor: isUITesting ? nil : ConnectivityMonitor(),
            mealConnectivityMonitor: isUITesting ? nil : ConnectivityMonitor()
        )
    }
}
