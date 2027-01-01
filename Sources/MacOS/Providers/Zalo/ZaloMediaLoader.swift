import Foundation
import CryptoKit

/// Loads public Zalo CDN URLs returned by the signed-in session without sharing cookies.
final class ZaloMediaLoader: @unchecked Sendable {
    static let shared = ZaloMediaLoader()
    private let lock = NSLock()
    private static let maxRegisteredPerSocket = 2000
    private static let maxFilesPerSocket = 1000
    private var registered: Set<String> = []
    private var localFiles: Set<String> = []
    private var registeredBySocket: [String: Set<String>] = [:]
    private var registeredOrderBySocket: [String: [String]] = [:]
    private var filesBySocket: [String: Set<String>] = [:]
    private var fileOrderBySocket: [String: [String]] = [:]
    private var fallbacks: [String: String] = [:]
    private let session: URLSession

    private init() {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = URLCache(memoryCapacity: 32 * 1024 * 1024, diskCapacity: 0, diskPath: nil)
        session = URLSession(configuration: config, delegate: ZaloRedirectDelegate(), delegateQueue: nil)
    }
    static func accepts(_ url: URL) -> Bool {
        guard url.scheme == "https", url.user == nil, url.password == nil,
              url.port == nil || url.port == 443, let host = url.host?.lowercased() else { return false }
        return ["zadn.vn", "zdn.vn", "zaloapp.com", "zalo.me", "zalo.vn", "dlmd.me", "dlfl.vn"].contains { host == $0 || host.hasSuffix("." + $0) }
    }
    private func recordBounded(_ value: String, socket: String, setBySocket: inout [String: Set<String>], orderBySocket: inout [String: [String]], global: inout Set<String>, limit: Int, pruneFallbacks: Bool) {
        var set = setBySocket[socket, default: []]
        var order = orderBySocket[socket, default: []]
        if set.contains(value) {
            if let idx = order.firstIndex(of: value) { order.remove(at: idx) }
            order.append(value)
            orderBySocket[socket] = order
            return
        }
        set.insert(value)
        order.append(value)
        var evicted: [String] = []
        while order.count > limit {
            let old = order.removeFirst()
            set.remove(old)
            evicted.append(old)
        }
        setBySocket[socket] = set
        orderBySocket[socket] = order
        global.insert(value)
        for old in evicted where !setBySocket.values.contains(where: { $0.contains(old) }) {
            global.remove(old)
        }
        if pruneFallbacks && !evicted.isEmpty {
            fallbacks = fallbacks.filter { global.contains($0.key) && global.contains($0.value) }
        }
    }
    func register(_ raw: String, fallback: String? = nil, client: BackendAPIClient) {
        guard let url = URL(string: raw), Self.accepts(url) else { return }
        let preview = fallback.flatMap { URL(string: $0) }.flatMap { Self.accepts($0) ? $0 : nil }
        lock.withLock {
            recordBounded(url.absoluteString, socket: client.socketPath, setBySocket: &registeredBySocket, orderBySocket: &registeredOrderBySocket, global: &registered, limit: Self.maxRegisteredPerSocket, pruneFallbacks: true)
            if let preview, preview != url {
                recordBounded(preview.absoluteString, socket: client.socketPath, setBySocket: &registeredBySocket, orderBySocket: &registeredOrderBySocket, global: &registered, limit: Self.maxRegisteredPerSocket, pruneFallbacks: true)
                fallbacks[url.absoluteString] = preview.absoluteString
            }
        }
    }
    func registerImportedFile(_ raw: String, client: BackendAPIClient) {
        guard let url = URL(string: raw), url.isFileURL,
              let account = client.accountID, !account.isEmpty,
              !client.socketPath.isEmpty else { return }
        let digest = SHA256.hash(data: Data(account.utf8)).map { String(format: "%02x", $0) }.joined()
        guard let dataDirectory = client.dataDirectory else { return }
        let root = dataDirectory
            .appendingPathComponent("ImportedMedia").appendingPathComponent(digest)
            .resolvingSymlinksInPath().standardizedFileURL
        let file = url.resolvingSymlinksInPath().standardizedFileURL
        let name = file.deletingPathExtension().lastPathComponent
        guard file.deletingLastPathComponent().path == root.path,
              url.standardizedFileURL.path == file.path,
              name.count == 64, name.allSatisfy({ $0.isHexDigit }),
              (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return }
        lock.withLock {
            recordBounded(url.absoluteString, socket: client.socketPath, setBySocket: &filesBySocket, orderBySocket: &fileOrderBySocket, global: &localFiles, limit: Self.maxFilesPerSocket, pruneFallbacks: false)
        }
    }
    func isImportedFile(_ url: URL) -> Bool {
        url.isFileURL && lock.withLock { localFiles.contains(url.absoluteString) }
    }
    func importedImageData(_ url: URL) throws -> Data {
        guard isImportedFile(url),
              let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size > 0, size <= 30 * 1024 * 1024 else { throw BackendTransportError.invalidResponse }
        return try Data(contentsOf: url)
    }
    func contains(_ url: URL) -> Bool { lock.withLock { registered.contains(url.absoluteString) } }
    func clear(client: BackendAPIClient) {
        lock.withLock {
            registeredBySocket.removeValue(forKey: client.socketPath)
            registeredOrderBySocket.removeValue(forKey: client.socketPath)
            filesBySocket.removeValue(forKey: client.socketPath)
            fileOrderBySocket.removeValue(forKey: client.socketPath)
            registered = registeredBySocket.values.reduce(into: Set<String>()) { $0.formUnion($1) }
            localFiles = filesBySocket.values.reduce(into: Set<String>()) { $0.formUnion($1) }
            fallbacks = fallbacks.filter { registered.contains($0.key) && registered.contains($0.value) }
        }
    }
    func clear() {
        lock.withLock {
            registered.removeAll(); fallbacks.removeAll(); localFiles.removeAll()
            registeredBySocket.removeAll(); registeredOrderBySocket.removeAll()
            filesBySocket.removeAll(); fileOrderBySocket.removeAll()
        }
    }
    func clearNetworkCache() {
        session.configuration.urlCache?.removeAllCachedResponses()
    }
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
    func downloadVideo(from url: URL) async throws -> URL {
        guard Self.accepts(url), contains(url) else { throw BackendTransportError.invalidResponse }
        let (temporary, response) = try await session.download(from: url)
        defer { try? FileManager.default.removeItem(at: temporary) }
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let size = try? temporary.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size > 0, size <= 1024 * 1024 * 1024 else { throw BackendTransportError.invalidResponse }
        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent("zalo-video-" + UUID().uuidString).appendingPathExtension("mp4")
        try FileManager.default.copyItem(at: temporary, to: destination)
        return destination
    }
    private func fetch(_ url: URL) async throws -> Data {
        let (data, response) = try await session.data(from: url)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              data.count <= 30 * 1024 * 1024 else { throw BackendTransportError.invalidResponse }
        return data
    }
}

private final class ZaloRedirectDelegate: NSObject, URLSessionDownloadDelegate, Sendable {
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {}
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        if totalBytesWritten > 1024 * 1024 * 1024 || totalBytesExpectedToWrite > 1024 * 1024 * 1024 {
            downloadTask.cancel()
        }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        guard let url = request.url, ZaloMediaLoader.accepts(url) else { return nil }
        return request
    }
}
