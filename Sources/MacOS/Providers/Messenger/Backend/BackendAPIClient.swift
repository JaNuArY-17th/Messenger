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
        BackendAPIClient(socketPath: socketPath, accountID: accountID, dataDirectory: dataDirectory)
    }

    func get<Value: Decodable & Sendable>(_ path: String) async throws -> Value {
        try await request("GET", path: path, body: nil)
    }

    func encodedPathSegment(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))) ?? ""
    }

    private static let ioQueue = DispatchQueue(label: "messenger.backend.unix-io", qos: .userInitiated, attributes: .concurrent)

    func request<Value: Decodable & Sendable>(_ method: String, path: String, body: Data?) async throws -> Value {
        let socketPath = self.socketPath
        let accountID = self.accountID
        return try await withCheckedThrowingContinuation { continuation in
            Self.ioQueue.async {
                do {
                    try Task.checkCancellation()
                    let response = try UnixHTTPTransport(socketPath: socketPath).request(method, path: path, body: body, accountID: accountID)
                    let decoded = try JSONDecoder().decode(Value.self, from: response)
                    continuation.resume(returning: decoded)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }
}
