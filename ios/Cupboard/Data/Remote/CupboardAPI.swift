import Foundation

protocol CupboardAPI: Sendable {
    func fetchSnapshot() async throws -> SyncSnapshot
    func send(_ command: SyncCommand) async throws -> CommandResult
    func fetchActivity(limit: Int) async throws -> [ActivityEntry]
}

enum CupboardAPIError: LocalizedError, Equatable {
    case invalidResponse
    case server(statusCode: Int, message: String)

    var errorDescription: String? {
        switch self {
        case .invalidResponse:
            "The shared cupboard returned an invalid response."
        case let .server(_, message):
            message
        }
    }
}

struct HTTPCupboardAPI: CupboardAPI {
    private let baseURL: URL
    private let session: URLSession
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    init(
        baseURL: URL = URL(string: "https://cupboard-list-site.vercel.app/api/v2")!,
        session: URLSession = .shared
    ) {
        self.baseURL = baseURL
        self.session = session

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        self.encoder = encoder

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        self.decoder = decoder
    }

    func fetchSnapshot() async throws -> SyncSnapshot {
        try await request(path: "cupboard", method: "GET", body: Optional<Data>.none)
    }

    func send(_ command: SyncCommand) async throws -> CommandResult {
        let data = try encoder.encode(command)
        return try await request(path: "cupboard-command", method: "POST", body: data)
    }

    func fetchActivity(limit: Int) async throws -> [ActivityEntry] {
        try await request(path: "cupboard-activity?limit=\(max(1, min(limit, 200)))", method: "GET", body: Optional<Data>.none)
    }

    private func request<Response: Decodable>(path: String, method: String, body: Data?) async throws -> Response {
        guard let url = URL(string: path, relativeTo: baseURL.appendingPathComponent("")) else {
            throw CupboardAPIError.invalidResponse
        }

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 20
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw CupboardAPIError.invalidResponse
        }

        guard (200..<300).contains(http.statusCode) || http.statusCode == 409 else {
            let message = (try? decoder.decode(APIErrorBody.self, from: data).error)
                ?? "The shared cupboard could not save this change."
            throw CupboardAPIError.server(statusCode: http.statusCode, message: message)
        }

        do {
            return try decoder.decode(Response.self, from: data)
        } catch {
            throw CupboardAPIError.invalidResponse
        }
    }
}

private struct APIErrorBody: Decodable {
    var error: String
}

