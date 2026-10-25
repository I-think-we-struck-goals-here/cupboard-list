import Foundation

struct QueuedPlanningCommand: Codable, Equatable, Sendable {
    var command: PlanningCommand
    var dependsOn: String?
}

struct PlanningConflict: Codable, Equatable, Identifiable, Sendable {
    var recordId: String
    var current: PlanningRecord?
    var reason: String?
    var id: String { recordId }
}

struct PlanningLocalState: Codable, Sendable {
    var version = 1
    var revision = 0
    var records: [PlanningRecord] = []
    var outbox: [QueuedPlanningCommand] = []
    var conflicts: [PlanningConflict] = []
    var localCreationRevisions: [String: Int] = [:]
    var lastIssue: String?

    var projectedRecords: [PlanningRecord] {
        var recordsById = Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0) })
        for entry in outbox {
            let command = entry.command
            if command.kind == .delete {
                recordsById.removeValue(forKey: command.recordId)
            } else if let payload = command.payload {
                recordsById[command.recordId] = PlanningRecord(
                    id: command.recordId, payload: payload,
                    revision: recordsById[command.recordId]?.revision ?? 0
                )
            }
        }
        return recordsById.values.filter { !$0.deleted }.sorted { $0.id < $1.id }
    }
}

/// Planning is deliberately isolated from the established SwiftData schema.
/// The remote cache, outbox and conflicts commit together in one atomic file.
actor PlanningStore {
    private var state: PlanningLocalState
    private let url: URL?

    init(url: URL? = nil, initialRecords: [PlanningRecord] = []) throws {
        self.url = url
        if let url, FileManager.default.fileExists(atPath: url.path) {
            state = try JSONDecoder().decode(PlanningLocalState.self, from: Data(contentsOf: url))
            guard state.version == 1 else { throw PlanningError.invalid("This planning store needs a newer app.") }
        } else {
            state = PlanningLocalState()
            state.records = initialRecords
            state.revision = initialRecords.map(\.revision).max() ?? 0
        }
    }

    static func defaultURL() throws -> URL {
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                   appropriateFor: nil, create: true)
        return support.appendingPathComponent("Planning", isDirectory: true).appendingPathComponent("planning-v1.json")
    }

    func snapshot() -> PlanningLocalState { state }

    func enqueue(_ input: PlanningCommand) throws {
        var next = state
        var command = input
        let predecessor = next.outbox.last { $0.command.recordId == command.recordId }?.command.id
        if predecessor == nil, command.baseRevision == nil,
           let ownCreationRevision = next.localCreationRevisions[command.recordId] {
            // An editor can still hold a nil base just after our own create was acknowledged.
            // Use only that exact acknowledgement, never a newer remote edit.
            command.baseRevision = ownCreationRevision
        }
        if predecessor != nil {
            let cachedRevision = next.records.first { $0.id == command.recordId }?.revision
            guard command.baseRevision == cachedRevision else {
                throw PlanningError.invalid("This item changed since you opened it. Your draft is still open. Cancel and reopen the latest item before saving.")
            }
        }
        if command.kind == .delete, command.baseRevision == nil, predecessor == nil {
            throw PlanningError.invalid("This item has no saved version to delete. Refresh and try again.")
        }
        next.outbox.append(QueuedPlanningCommand(command: command, dependsOn: predecessor))
        try commit(next)
    }

    func nextCommand() -> PlanningCommand? {
        state.outbox.first { entry in
            entry.dependsOn == nil && !state.conflicts.contains(where: { $0.recordId == entry.command.recordId })
        }?.command
    }

    func merge(_ snapshot: PlanningSnapshot) throws {
        var next = state
        for record in snapshot.records { Self.merge(record, into: &next) }
        next.revision = max(next.revision, snapshot.revision)
        // A later snapshot refreshes the conflict comparison without losing our draft.
        for index in next.conflicts.indices {
            next.conflicts[index].current = next.records.first { $0.id == next.conflicts[index].recordId }
        }
        try commit(next)
    }

    func apply(_ result: PlanningCommandResult, to command: PlanningCommand) throws {
        var next = state
        next.revision = max(next.revision, result.revision)
        if let record = result.record { Self.merge(record, into: &next) }
        switch result.status {
        case .accepted:
            guard let record = result.record, record.id == command.recordId else {
                throw PlanningError.invalid("The server did not confirm this change. Your change is still saved here.")
            }
            if command.kind == .put && command.baseRevision == nil {
                next.localCreationRevisions[command.recordId] = record.revision
            }
            next.outbox.removeAll { $0.command.id == command.id }
            for index in next.outbox.indices where next.outbox[index].dependsOn == command.id {
                next.outbox[index].dependsOn = nil
                // Only our own acknowledged predecessor is safe to rebase automatically.
                next.outbox[index].command.baseRevision = record.revision
            }
        case .conflict:
            next.conflicts.removeAll { $0.recordId == command.recordId }
            next.conflicts.append(PlanningConflict(recordId: command.recordId, current: result.record))
        }
        try commit(next)
    }

    func setIssue(_ issue: String?) throws {
        var next = state
        next.lastIssue = issue
        try commit(next)
    }

    func recordRejection(_ command: PlanningCommand, message: String) throws {
        var next = state
        next.conflicts.removeAll { $0.recordId == command.recordId }
        next.conflicts.append(PlanningConflict(recordId: command.recordId,
                                              current: next.records.first { $0.id == command.recordId },
                                              reason: message))
        try commit(next)
    }

    func useLatest(recordId: String) throws {
        var next = state
        next.outbox.removeAll { $0.command.recordId == recordId }
        next.conflicts.removeAll { $0.recordId == recordId }
        try commit(next)
    }

    func retryMyChange(recordId: String) throws {
        guard let desired = state.outbox.last(where: { $0.command.recordId == recordId })?.command,
              let conflict = state.conflicts.first(where: { $0.recordId == recordId }) else { return }
        let latest = state.records.first { $0.id == recordId } ?? conflict.current
        if latest?.deleted == true && desired.recordKind == .leaveSettings {
            throw PlanningError.invalid("These settings were removed. Use the latest version and set them up again.")
        }
        var next = state
        next.outbox.removeAll { $0.command.recordId == recordId }
        next.conflicts.removeAll { $0.recordId == recordId }
        // A deletion already achieved remotely needs no further command.
        if desired.kind != .delete || (latest != nil && latest?.deleted != true) {
            let newRecordId = latest?.deleted == true ? UUID().uuidString.lowercased() : recordId
            let retry = PlanningCommand(deviceId: desired.deviceId, deviceName: desired.deviceName,
                                        kind: desired.kind, recordId: newRecordId, recordKind: desired.recordKind,
                                        payload: desired.payload, baseRevision: latest?.deleted == true ? nil : latest?.revision)
            next.outbox.append(QueuedPlanningCommand(command: retry, dependsOn: nil))
        }
        try commit(next)
    }

    private static func merge(_ record: PlanningRecord, into state: inout PlanningLocalState) {
        if let index = state.records.firstIndex(where: { $0.id == record.id }) {
            if record.revision >= state.records[index].revision { state.records[index] = record }
        } else { state.records.append(record) }
    }

    private func commit(_ next: PlanningLocalState) throws {
        if let url {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            try encoder.encode(next).write(to: url, options: .atomic)
        }
        state = next
    }
}

protocol PlanningAPI: Sendable {
    func fetch() async throws -> PlanningSnapshot
    func send(_ command: PlanningCommand) async throws -> PlanningCommandResult
}

struct PlanningAPIRejection: LocalizedError, Sendable {
    var statusCode: Int
    var message: String
    var errorDescription: String? { message }
}

struct HTTPPlanningAPI: PlanningAPI {
    var baseURL = URL(string: "https://cupboard-list-site.vercel.app/api/v2/")!
    var session: URLSession = .shared

    func fetch() async throws -> PlanningSnapshot { try await request("planning", body: nil) }
    func send(_ command: PlanningCommand) async throws -> PlanningCommandResult {
        try await request("planning-command", body: JSONEncoder().encode(command))
    }
    private func request<T: Decodable>(_ path: String, body: Data?) async throws -> T {
        var request = URLRequest(url: baseURL.appendingPathComponent(path))
        request.httpMethod = body == nil ? "GET" : "POST"
        request.httpBody = body
        request.timeoutInterval = 20
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard (200..<300).contains(http.statusCode) || http.statusCode == 409 else {
            let message = (try? JSONDecoder().decode(PlanningAPIErrorBody.self, from: data))?.error
            throw PlanningAPIRejection(statusCode: http.statusCode,
                                       message: message ?? "The shared planner could not save this change. Try again.")
        }
        return try JSONDecoder().decode(T.self, from: data)
    }
}

private struct PlanningAPIErrorBody: Decodable { var error: String }

actor PlanningSyncEngine {
    private let store: PlanningStore
    private let api: any PlanningAPI
    private var running = false
    init(store: PlanningStore, api: any PlanningAPI) { self.store = store; self.api = api }

    func synchronise() async throws {
        guard !running else { return }
        running = true
        defer { running = false }
        do {
            try await store.merge(api.fetch())
            while let command = await store.nextCommand() {
                do {
                    let response = try await api.send(command)
                    try await store.apply(response, to: command)
                } catch let rejection as PlanningAPIRejection where [400, 422].contains(rejection.statusCode) {
                    // Invalid intent stays durable and reviewable, but must not block other records.
                    try await store.recordRejection(command, message: rejection.message)
                }
            }
            try await store.merge(api.fetch())
            try await store.setIssue(nil)
        } catch {
            if Task.isCancelled || error is CancellationError { throw error }
            let message: String
            if error is URLError {
                message = "Can't reach the shared planner. Changes are saved on this iPhone."
            } else { message = error.localizedDescription }
            try? await store.setIssue(message)
            throw PlanningError.invalid(message)
        }
    }
}
