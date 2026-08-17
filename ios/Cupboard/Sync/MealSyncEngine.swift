import Foundation

actor MealSyncEngine {
    private let store: MealStore
    private let api: any MealAPI
    private var isRunning = false

    init(store: MealStore, api: any MealAPI) {
        self.store = store
        self.api = api
    }

    func synchronise() async throws -> MealStoreStatus {
        if isRunning { return try await store.status() }
        isRunning = true
        defer { isRunning = false }

        let initial = try await api.fetchSnapshot()
        try await store.mergeRemote(initial)
        while let command = try await store.takeNextCommand() {
            do {
                let result = try await api.send(command)
                switch result.status {
                case .accepted, .duplicate:
                    try await store.acknowledge(commandId: command.id, result: result)
                case .conflict:
                    try await store.acceptSharedConflict(commandId: command.id, result: result)
                }
            } catch {
                try await store.markFailed(commandId: command.id, message: error.localizedDescription)
                throw error
            }
        }
        let final = try await api.fetchSnapshot()
        try await store.mergeRemote(final)
        return try await store.status()
    }
}
