import Foundation

/// Public CDN URLs returned by Instagram can be loaded without sharing session cookies.
final class InstagramCDNLoader: Sendable {
    static let shared = InstagramCDNLoader()
    private static let registry = InstagramCDNRegistry()
    private let session: URLSession
    private init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        session = URLSession(configuration: configuration, delegate: InstagramCDNRedirectDelegate(), delegateQueue: nil)
    }

    static func accepts(_ url: URL) -> Bool {
        guard url.scheme == "https", url.user == nil, url.password == nil,
              url.port == nil || url.port == 443, let host = url.host?.lowercased() else { return false }
        return ["cdninstagram.com", "fbcdn.net"].contains { host == $0 || host.hasSuffix("." + $0) }
    }
    static func register(_ value: String) {
        guard let url = URL(string: value), accepts(url) else { return }
        registry.insert(url.absoluteString)
    }
    static func isRegistered(_ url: URL) -> Bool {
        accepts(url) && registry.contains(url.absoluteString)
    }
    static func clearRegisteredURLs() { registry.clear() }
    func data(from url: URL) async throws -> Data {
        guard Self.accepts(url) else { throw BackendTransportError.invalidResponse }
        let (data, response) = try await session.data(from: url)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              data.count <= 30 * 1024 * 1024 else { throw BackendTransportError.invalidResponse }
        return data
    }
}

private final class InstagramCDNRegistry: @unchecked Sendable {
    private let lock = NSLock()
    private var urls: Set<String> = []
    func insert(_ url: String) { lock.withLock { _ = urls.insert(url) } }
    func contains(_ url: String) -> Bool { lock.withLock { urls.contains(url) } }
    func clear() { lock.withLock { urls.removeAll() } }
}

private final class InstagramCDNRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        guard let url = request.url, InstagramCDNLoader.accepts(url) else { return nil }
        return request
    }
}
