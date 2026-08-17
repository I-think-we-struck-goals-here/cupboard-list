import Foundation

struct SyncOutcome: Sendable {
    var status: StoreStatus
    var conflicts: [SyncConflictPresentation]
}

actor SyncEngine {
    private let store: CupboardStore
    private let api: any CupboardAPI
    private var isRunning = false

    init(store: CupboardStore, api: any CupboardAPI) {
        self.store = store
        self.api = api
    }

    func synchronise() async throws -> SyncOutcome {
        if isRunning {
            return try await currentOutcome()
        }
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
                    try await store.markConflict(commandId: command.id, result: result)
                }
            } catch {
                try await store.markFailed(commandId: command.id, message: error.localizedDescription)
                throw error
            }
        }

        let final = try await api.fetchSnapshot()
        try await store.mergeRemote(final)
        return try await currentOutcome()
    }

    func currentOutcome() async throws -> SyncOutcome {
        SyncOutcome(
            status: try await store.status(),
            conflicts: try await store.conflicts()
        )
    }

    func activity(limit: Int = 100) async throws -> [ActivityEntry] {
        try await api.fetchActivity(limit: limit)
    }
}

