import Foundation
import Observation

/// Loads WhatsApp media attachments over the WhatsApp helper's Unix socket with X-Account-ID.
/// Keeps WhatsApp socket/account state isolated from `BackendProcess.shared`.
final class WhatsAppMediaLoader: @unchecked Sendable {
    static let shared = WhatsAppMediaLoader()
    static let scheme = "messengernative-whatsapp"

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

    static func mediaURL(threadId: String, messageId: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        let t = threadId.addingPercentEncoding(withAllowedCharacters: allowed) ?? threadId
        let m = messageId.addingPercentEncoding(withAllowedCharacters: allowed) ?? messageId
        return "\(scheme)://media?thread=\(t)&msg=\(m)"
    }

    static func extractTarget(from url: URL) -> (threadId: String, messageId: String)? {
        guard accepts(url),
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let items = components.queryItems else {
            return nil
        }
        guard let thread = items.first(where: { $0.name == "thread" })?.value, !thread.isEmpty,
              let msg = items.first(where: { $0.name == "msg" })?.value, !msg.isEmpty else {
            return nil
        }
        return (thread, msg)
    }

    /// Converts relative Go paths like `/v1/whatsapp/threads/{id}/media/{msgId}`
    /// (including unescaped `@`) into the custom socket-backed scheme.
    static func normalizedURLString(_ raw: String?, threadId: String, messageId: String) -> String {
        guard let raw, !raw.isEmpty else {
            return mediaURL(threadId: threadId, messageId: messageId)
        }
        let lower = raw.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("\(scheme)://") {
            return raw
        }
        if raw.hasPrefix("/v1/whatsapp/threads/") {
            let trimmed = String(raw.dropFirst("/v1/whatsapp/threads/".count))
            let pathOnly: String
            if let sepIdx = trimmed.firstIndex(where: { $0 == "?" || $0 == "#" }) {
                pathOnly = String(trimmed[..<sepIdx])
            } else {
                pathOnly = trimmed
            }
            let parts = pathOnly.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            if parts.count >= 3, parts[1] == "media" {
                let decodedThread = parts[0].removingPercentEncoding ?? parts[0]
                let decodedMsg = parts[2].removingPercentEncoding ?? parts[2]
                if !decodedThread.isEmpty && !decodedMsg.isEmpty {
                    return mediaURL(threadId: decodedThread, messageId: decodedMsg)
                }
            }
            return mediaURL(threadId: threadId, messageId: messageId)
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
        guard let target = Self.extractTarget(from: url),
              let session = sessionSnapshot() else {
            throw BackendTransportError.invalidResponse
        }
        return try await Self.fetchMedia(
            socketPath: session.socketPath,
            accountID: session.accountID,
            threadId: target.threadId,
            messageId: target.messageId
        )
    }

    static func fetchMedia(
        socketPath: String,
        accountID: String?,
        threadId: String,
        messageId: String
    ) async throws -> Data {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        let encodedThread = threadId.addingPercentEncoding(withAllowedCharacters: allowed) ?? threadId
        let encodedMsg = messageId.addingPercentEncoding(withAllowedCharacters: allowed) ?? messageId
        let path = "/v1/whatsapp/threads/\(encodedThread)/media/\(encodedMsg)"
        return try await Task.detached(priority: .userInitiated) {
            try UnixHTTPTransport(socketPath: socketPath).request("GET", path: path, body: nil, accountID: accountID)
        }.value
    }
}

/// Observable per-message metadata registry used by `MessageBubbleView` to render
/// WhatsApp-unique pills/cards without altering `NativeMessageTableView` or other providers.
@MainActor @Observable
final class WhatsAppMessageMetaStore {
    static let shared = WhatsAppMessageMetaStore()
    static let maxCachedMessages = 1000

    private(set) var rawMessagesByID: [String: WhatsAppMessage] = [:]
    private(set) var revealedViewOnceURLByID: [String: String] = [:]
    private(set) var unavailableViewOnceIDs: Set<String> = []
    @ObservationIgnored private var messageOrder: [String] = []
    @ObservationIgnored weak var activeStore: WhatsAppStore?

    private init() {}

    func attach(store: WhatsAppStore) {
        activeStore = store
    }

    func update(messages: [WhatsAppMessage]) {
        for msg in messages {
            let isNew = (rawMessagesByID[msg.id] == nil)
            rawMessagesByID[msg.id] = msg
            if isNew {
                messageOrder.append(msg.id)
            }
        }
        pruneIfNeeded()
    }

    private func pruneIfNeeded() {
        let excess = rawMessagesByID.count - Self.maxCachedMessages
        guard excess > 0 else { return }
        var removed = 0
        var idx = 0
        while removed < excess && idx < messageOrder.count {
            let id = messageOrder[idx]
            idx += 1
            if rawMessagesByID.removeValue(forKey: id) != nil {
                removed += 1
            }
        }
        if idx > 0 {
            messageOrder.removeFirst(idx)
        }
    }

    func setRevealedViewOnce(messageId: String, url: String) {
        revealedViewOnceURLByID[messageId] = url
        unavailableViewOnceIDs.remove(messageId)
    }

    func markViewOnceUnavailable(messageId: String) {
        unavailableViewOnceIDs.insert(messageId)
    }

    func message(for id: String) -> WhatsAppMessage? {
        rawMessagesByID[id]
    }

    func revealedURL(for id: String) -> String? {
        revealedViewOnceURLByID[id]
    }

    func isUnavailable(for id: String) -> Bool {
        unavailableViewOnceIDs.contains(id)
    }

    func revealViewOnce(threadId: String, messageId: String) {
        guard let store = activeStore else { return }
        Task { await store.revealViewOnce(threadId: threadId, messageId: messageId) }
    }

    func startChat(phone: String) {
        guard let store = activeStore else { return }
        store.openNewChat()
        store.searchNewChatRecipients(phone)
    }

    func clear() {
        rawMessagesByID.removeAll()
        messageOrder.removeAll()
        revealedViewOnceURLByID.removeAll()
        unavailableViewOnceIDs.removeAll()
    }
}
