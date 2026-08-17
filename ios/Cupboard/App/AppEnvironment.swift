import Foundation
import SwiftData
import UIKit

struct AppEnvironment {
    let modelContainer: ModelContainer
    let store: CupboardStore
    let syncEngine: SyncEngine
    let mealStore: MealStore
    let mealSyncEngine: MealSyncEngine
    let deviceId: String
    let deviceName: String
    let isUITesting: Bool
    let connectivityMonitor: ConnectivityMonitor?
    let mealConnectivityMonitor: ConnectivityMonitor?

    @MainActor
    static func make() throws -> AppEnvironment {
        let arguments = ProcessInfo.processInfo.arguments
        let isUITesting = arguments.contains("-UITestMode")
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

        let api: any CupboardAPI = isUITesting
            ? FixtureCupboardAPI(isOffline: arguments.contains("-UITestOffline"))
            : HTTPCupboardAPI()
        let mealAPI: any MealAPI = isUITesting
            ? FixtureMealAPI(isOffline: arguments.contains("-UITestOffline"))
            : HTTPMealAPI()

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
            deviceId: deviceId,
            deviceName: UIDevice.current.name,
            isUITesting: isUITesting,
            connectivityMonitor: isUITesting ? nil : ConnectivityMonitor(),
            mealConnectivityMonitor: isUITesting ? nil : ConnectivityMonitor()
        )
    }
}
