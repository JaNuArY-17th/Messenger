import Foundation

struct BackendAPIClient: Sendable {
    let socketPath: String
    let accountID: String?
    let dataDirectory: URL?

    @MainActor
    init(socketPath: String, accountID: String? = nil, dataDirectory: URL? = nil) {
        self.socketPath = socketPath
        self.accountID = accountID ?? BackendProcess.shared.activeAccountID
        self.dataDirectory = dataDirectory ?? BackendProcess.dataDirectoriesBySocket[socketPath]
    }

    @MainActor

    func scoped(to accountID: String) -> BackendAPIClient {
        BackendAPIClient(socketPath: socketPath, accountID: accountID)
    }

    func get<Value: Decodable & Sendable>(_ path: String) async throws -> Value {
        try await request("GET", path: path, body: nil)
    }

    func encodedPathSegment(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))) ?? ""
    }

    func request<Value: Decodable & Sendable>(_ method: String, path: String, body: Data?) async throws -> Value {
        try await Task.detached(priority: .userInitiated) {
            let response = try UnixHTTPTransport(socketPath: socketPath).request(method, path: path, body: body, accountID: accountID)
            return try JSONDecoder().decode(Value.self, from: response)
        }.value
    }
}
