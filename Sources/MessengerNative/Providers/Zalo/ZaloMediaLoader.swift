import Foundation

/// Loads public Zalo CDN URLs returned by the signed-in session without sharing cookies.
final class ZaloMediaLoader: @unchecked Sendable {
    static let shared = ZaloMediaLoader()
    private let lock = NSLock()
    private var registered: Set<String> = []
    private var fallbacks: [String: String] = [:]
    private let session: URLSession

    private init() {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        session = URLSession(configuration: config, delegate: ZaloRedirectDelegate(), delegateQueue: nil)
    }
    static func accepts(_ url: URL) -> Bool {
        guard url.scheme == "https", url.user == nil, url.password == nil,
              url.port == nil || url.port == 443, let host = url.host?.lowercased() else { return false }
        return ["zadn.vn", "zdn.vn", "zaloapp.com", "zalo.me", "zalo.vn", "dlmd.me", "dlfl.vn"].contains { host == $0 || host.hasSuffix("." + $0) }
    }
    func register(_ raw: String, fallback: String? = nil, client: BackendAPIClient) {
        guard let url = URL(string: raw), Self.accepts(url) else { return }
        let preview = fallback.flatMap { URL(string: $0) }.flatMap { Self.accepts($0) ? $0 : nil }
        lock.withLock {
            registered.insert(url.absoluteString)
            if let preview, preview != url {
                registered.insert(preview.absoluteString)
                fallbacks[url.absoluteString] = preview.absoluteString
            }
        }
    }
    func contains(_ url: URL) -> Bool { lock.withLock { registered.contains(url.absoluteString) } }
    func clear() { lock.withLock { registered.removeAll(); fallbacks.removeAll() } }
    func data(from url: URL) async throws -> Data {
        guard Self.accepts(url), contains(url) else { throw BackendTransportError.invalidResponse }
        do {
            return try await fetch(url)
        } catch {
            try Task.checkCancellation()
            guard let raw = lock.withLock({ fallbacks[url.absoluteString] }),
                  let preview = URL(string: raw), Self.accepts(preview), contains(preview) else { throw error }
            return try await fetch(preview)
        }
    }
    private func fetch(_ url: URL) async throws -> Data {
        let (data, response) = try await session.data(from: url)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              data.count <= 30 * 1024 * 1024 else { throw BackendTransportError.invalidResponse }
        return data
    }
}

private final class ZaloRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        guard let url = request.url, ZaloMediaLoader.accepts(url) else { return nil }
        return request
    }
}
