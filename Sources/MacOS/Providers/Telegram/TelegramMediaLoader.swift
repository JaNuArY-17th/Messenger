import Foundation

/// Loads Telegram avatars and media over the Telegram helper's isolated Unix socket with X-Account-ID.
/// Keeps Telegram socket/account state separate from `BackendProcess.shared`.
final class TelegramMediaLoader: @unchecked Sendable {
    static let shared = TelegramMediaLoader()
    static let scheme = "messengernative-telegram"

    private let lock = NSLock()
    private var socketPath: String?
    private var accountID: String?

    private init() {}

    var activeAccountKey: String {
        lock.withLock {
            "\(socketPath ?? "")|\(accountID ?? "")"
        }
    }

    static func accepts(_ url: URL) -> Bool {
        url.scheme?.lowercased() == scheme
    }

    static func avatarURL(peerID: String, photoID: String? = nil) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        let encodedPeer = peerID.addingPercentEncoding(withAllowedCharacters: allowed) ?? peerID
        if let photoID, !photoID.isEmpty, photoID != "0" {
            let encodedPhoto = photoID.addingPercentEncoding(withAllowedCharacters: allowed) ?? photoID
            return "\(scheme)://avatar?peer=\(encodedPeer)&v=\(encodedPhoto)"
        }
        return "\(scheme)://avatar?peer=\(encodedPeer)"
    }

    static func extractAvatarTarget(from url: URL) -> (peerID: String, photoID: String?)? {
        guard accepts(url),
              url.host?.lowercased() == "avatar",
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let items = components.queryItems else {
            return nil
        }
        guard let peer = items.first(where: { $0.name == "peer" })?.value, !peer.isEmpty else {
            return nil
        }
        let photo = items.first(where: { $0.name == "v" })?.value.flatMap { $0.isEmpty ? nil : $0 }
        return (peer, photo)
    }

    /// Converts relative Go paths like `/v1/telegram/avatars/{peerId}?v={photoId}`
    /// into the isolated socket-backed `messengernative-telegram://` scheme.
    static func normalizedURLString(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty else { return nil }
        let lower = raw.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("\(scheme)://") {
            return raw
        }
        if raw.hasPrefix("/v1/telegram/avatars/") {
            let trimmed = String(raw.dropFirst("/v1/telegram/avatars/".count))
            let components = URLComponents(string: "http://local/" + trimmed)
            let rawPeer = (components?.path ?? trimmed).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let peerID = rawPeer.removingPercentEncoding ?? rawPeer
            guard !peerID.isEmpty else { return nil }
            let photoID = components?.queryItems?.first(where: { $0.name == "v" })?.value
            return avatarURL(peerID: peerID, photoID: photoID)
        }
        return raw
    }

    func registerSession(socketPath: String, accountID: String?) {
        lock.withLock {
            self.socketPath = socketPath
            self.accountID = accountID
        }
    }

    func clearSession(socketPath: String? = nil) {
        lock.withLock {
            if let socketPath, self.socketPath != socketPath { return }
            self.socketPath = nil
            self.accountID = nil
        }
    }

    func sessionSnapshot() -> (socketPath: String, accountID: String?)? {
        lock.withLock {
            guard let socketPath, !socketPath.isEmpty else { return nil }
            return (socketPath, accountID)
        }
    }

    func data(from url: URL) async throws -> Data {
        guard let target = Self.extractAvatarTarget(from: url),
              let session = sessionSnapshot() else {
            throw BackendTransportError.invalidResponse
        }
        return try await Self.fetchAvatar(
            socketPath: session.socketPath,
            accountID: session.accountID,
            peerID: target.peerID,
            photoID: target.photoID
        )
    }

    static func fetchAvatar(
        socketPath: String,
        accountID: String?,
        peerID: String,
        photoID: String?
    ) async throws -> Data {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        let encodedPeer = peerID.addingPercentEncoding(withAllowedCharacters: allowed) ?? peerID
        let path: String
        if let photoID, !photoID.isEmpty, photoID != "0" {
            let encodedPhoto = photoID.addingPercentEncoding(withAllowedCharacters: allowed) ?? photoID
            path = "/v1/telegram/avatars/\(encodedPeer)?v=\(encodedPhoto)"
        } else {
            path = "/v1/telegram/avatars/\(encodedPeer)"
        }
        return try await Task.detached(priority: .userInitiated) {
            try UnixHTTPTransport(socketPath: socketPath).request("GET", path: path, body: nil, accountID: accountID)
        }.value
    }
}
