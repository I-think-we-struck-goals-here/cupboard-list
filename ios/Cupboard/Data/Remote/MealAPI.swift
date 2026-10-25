import Foundation

protocol MealAPI: Sendable {
    func fetchSnapshot() async throws -> MealSnapshot
    func send(_ command: MealCommand) async throws -> MealCommandResult
}

struct HTTPMealAPI: MealAPI {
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

    func fetchSnapshot() async throws -> MealSnapshot {
        try await request(path: "meals", method: "GET", body: nil)
    }

    func send(_ command: MealCommand) async throws -> MealCommandResult {
        try await request(path: "meal-command", method: "POST", body: encoder.encode(command))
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
            let message = (try? decoder.decode(MealAPIErrorBody.self, from: data).error)
                ?? "The shared meal plan could not save this change."
            throw CupboardAPIError.server(statusCode: http.statusCode, message: message)
        }
        guard let result = try? decoder.decode(Response.self, from: data) else {
            throw CupboardAPIError.invalidResponse
        }
        return result
    }
}

private struct MealAPIErrorBody: Decodable {
    var error: String
}
