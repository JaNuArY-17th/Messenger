import Foundation
import Darwin

struct BackendThread: Decodable, Identifiable, Sendable {
    let id: String
    let title: String
    let snippet: String
    let avatarURL: String?
    let updatedAt: Int64
    let unread: Bool
    let muted: Bool
    let isGroup: Bool?
    let isE2EE: Bool?

    init(
        id: String,
        title: String,
        snippet: String,
        avatarURL: String? = nil,
        updatedAt: Int64,
        unread: Bool,
        muted: Bool,
        isGroup: Bool? = nil,
        isE2EE: Bool? = nil
    ) {
        self.id = id
        self.title = title
        self.snippet = snippet
        self.avatarURL = avatarURL
        self.updatedAt = updatedAt
        self.unread = unread
        self.muted = muted
        self.isGroup = isGroup
        self.isE2EE = isE2EE
    }
}

struct BackendThreadPageCursor: Decodable, Sendable {
    let updatedAt: Int64
    let threadID: String
}

struct BackendThreadPage: Decodable, Sendable {
    let threads: [BackendThread]
    let nextCursor: BackendThreadPageCursor?
    let hasMore: Bool
    let unreadCount: Int
}

struct BackendThreadBackfillSettings: Codable, Sendable, Equatable {
    let batchCount: Int
    let batchDelayMs: Int
    let status: String
    let regularCompleted: Bool
    let e2eeCompleted: Bool
    let regularPagesLoaded: Int
    let e2eePagesLoaded: Int
}

struct BackendFetchMoreThreadsResult: Decodable, Sendable {
    let state: String
    let threadsFetched: Int
    let hasMore: Bool
}

struct BackendThreadSearchResult: Decodable, Sendable {
    let threadID: String
    let title: String
    let snippet: String
    let avatarURL: String?
}

struct BackendUserSearchResult: Decodable, Sendable {
    let userID: String
    let title: String
    let avatarURL: String?
}

/// A locally synced group member. `isAdmin == nil` means Messenger has not
/// reported the admin role for this member yet — the UI must not guess.
public struct ThreadParticipant: Decodable, Identifiable, Sendable {
    public let contactID: String
    public let name: String
    public let nickname: String
    public let avatarURL: String
    public let isAdmin: Bool?
    public let isSelf: Bool

    public init(contactID: String, name: String, nickname: String, avatarURL: String, isAdmin: Bool?, isSelf: Bool) {
        self.contactID = contactID
        self.name = name
        self.nickname = nickname
        self.avatarURL = avatarURL
        self.isAdmin = isAdmin
        self.isSelf = isSelf
    }

    public var id: String { contactID }

    public var displayName: String {
        if !nickname.isEmpty { return nickname }
        if !name.isEmpty { return name }
        return contactID
    }
}

struct ThreadParticipantList: Decodable, Sendable {
    let threadID: String
    let participants: [ThreadParticipant]
}

struct BackendMessage: Decodable, Identifiable, Sendable {
    let id: String
    let threadID: String
    let senderID: String
    let senderName: String?
    let senderAvatarURL: String?
    let body: String
    let timestamp: Int64
    let outgoing: Bool
    let deliveryStatus: String?
    let replyTo: ReplyPreview?
    let readReceipts: [MessageReadReceipt]?
    let reactions: [BackendReaction]
    let reactionDetails: [MessageReactionDetail]?
    let attachments: [MessageAttachment]
    let poll: PollContent?
}

struct BackendMessagesPage: Decodable, Sendable {
    let theme: ConversationTheme?
    let messages: [BackendMessage]
    let hasMoreCached: Bool
    let historyState: String
    let hasMoreBefore: Bool?
    let connectionStatus: String
}

struct BackendHistoryLoadResult: Decodable, Sendable {
    let state: String
    let historyState: String
    let hasMoreBefore: Bool?
    let messagesFetched: Int
}

struct BackendReaction: Decodable, Sendable {
    let emoji: String
    let count: Int
    let actorIDs: [String]?
}

struct BackendHealth: Decodable, Sendable {
    let status: String
    let connectionStatus: String
    let protocolVersion: Int
}

struct BackendTypingStatus: Decodable, Sendable {
    let isTyping: Bool
}

struct BackendTypingAck: Decodable, Sendable {
    let typing: Bool
    let encrypted: Bool?
}

struct BackendHistoryStatus: Decodable, Sendable {
    let available: Bool
    let enrolled: Bool
    let backfillState: String
    let state: String
}

struct BackendHistoryRestoreResult: Decodable, Sendable {
    let available: Bool?
    let enrolled: Bool?
    let backfillState: String?
    let state: String
    let error: String?
    let attemptsRemaining: Int?
}

struct BackendSyncEvent: Decodable, Sendable {
    let sequence: Int64
    let threadID: String
}

struct BackendSyncEventBatch: Decodable, Sendable {
    let cursor: Int64
    let resetRequired: Bool
    let connectionStatus: String?
    let events: [BackendSyncEvent]
}

struct BackendEventCursor: Decodable, Sendable {
    let cursor: Int64
}

struct BackendSessionCredentials: Decodable, Sendable {
    let userID: Int64
    let platform: String
    let cookies: [String: String]
    let nativeSession: StoredNativeSession?
}

struct BackendLoginResult: Decodable, Sendable {
    let status: String
    let userID: Int64
    let name: String
    let username: String
    let avatarURL: String?
    let initialTableLoaded: Bool
}

struct BackendNativeLoginResponse: Decodable, Sendable {
    let state: String
    let step: NativeLoginStep?
    let userID: Int64?
    let name: String?
    let username: String?
    let avatarURL: String?
    let platform: String?
    let cookies: [String: String]?
    let nativeSession: StoredNativeSession?
}

struct NativeLoginStep: Decodable, Sendable {
    let type: String
    let stepID: String?
    let txnID: String?
    private let instructionText: NativeDisplayText?
    var instructions: String? { instructionText?.text }
    let userInput: NativeLoginUserInput?
    let displayAndWait: NativeLoginDisplayAndWait?

    enum CodingKeys: String, CodingKey {
        case type
        case instructionText = "instructions"
        case stepID = "step_id"
        case txnID = "txn_id"
        case userInput = "user_input"
        case displayAndWait = "display_and_wait"
    }

    var displayInstructions: String {
        instructions ?? ""
    }

    var inputFields: [NativeLoginField] {
        userInput?.fields ?? []
    }

    var inputAttachments: [NativeLoginAttachment] {
        userInput?.attachments ?? []
    }

    var hasNativeInputFields: Bool {
        type == "user_input" && !inputFields.isEmpty
    }

    var canCancelStep: Bool {
        if type == "display_and_wait" {
            return displayAndWait?.canCancel == true
        }
        return userInput?.canCancel == true
    }

    var stepIdentity: String {
        let fieldIDs = inputFields.map(\.id).joined(separator: ",")
        return [type, stepID ?? "", txnID ?? "", fieldIDs, displayInstructions].joined(separator: "|")
    }
}

struct NativeLoginDisplayAndWait: Decodable, Sendable {
    let type: String?
    let data: String?
    let imageURL: String?
    let canCancel: Bool?

    enum CodingKeys: String, CodingKey {
        case type, data
        case imageURL = "image_url"
        case canCancel = "can_cancel"
    }
}

struct NativeLoginUserInput: Decodable, Sendable {
    let fields: [NativeLoginField]?
    let attachments: [NativeLoginAttachment]?
    let canCancel: Bool?

    enum CodingKeys: String, CodingKey {
        case fields, attachments
        case canCancel = "can_cancel"
    }
}

struct NativeLoginAttachment: Decodable, Sendable {
    let type: String?
    let filename: String?
    let content: Data?
    let info: NativeLoginAttachmentInfo?
}

struct NativeLoginAttachmentInfo: Decodable, Sendable {
    let mimetype: String?
    let width: Int?
    let height: Int?
    let size: Int?

    enum CodingKeys: String, CodingKey {
        case mimetype, size
        case width = "w"
        case height = "h"
    }
}

struct NativeLoginField: Decodable, Identifiable, Sendable {
    let id: String
    private let nameText: NativeDisplayText
    var name: String { nameText.text }
    let type: String
    private let descriptionText: NativeDisplayText?
    var description: String? { descriptionText?.text }
    let defaultValue: String?
    let optional: Bool?
    let pattern: String?
    let minLength: Int?
    let maxLength: Int?
    let options: [NativeLoginOption]?

    enum CodingKeys: String, CodingKey {
        case id, type, options, optional, pattern
        case nameText = "name"
        case descriptionText = "description"
        case defaultValue = "default_value"
        case minLength = "min_length"
        case maxLength = "max_length"
    }
}

struct BackendSendResult: Decodable, Sendable {
    let clientRequestID: String
    let state: String
    let offlineThreadingID: String?
    let messageID: String?
    let attachmentID: String?
}

public struct BackendStickerItem: Decodable, Identifiable, Sendable {
    public let stickerID: String
    public let attachmentID: String
    public let mimeType: String?
    public let width: Int64?
    public let height: Int64?
    public let updatedAt: Int64?

    public var id: String { stickerID }

    public var aspectRatio: Double? {
        guard let width, let height, width > 0, height > 0 else { return nil }
        return Double(width) / Double(height)
    }
}

struct BackendStickerPack: Decodable, Identifiable, Sendable {
    let id: String
    let name: String
}

struct BackendPackSticker: Decodable, Identifiable, Sendable {
    let packID: String
    let stickerID: String
    let label: String
    let url: String
    let width: Int
    let height: Int

    var id: String { stickerID }
    var aspectRatio: Double? {
        guard width > 0, height > 0 else { return nil }
        return Double(width) / Double(height)
    }
}

struct BackendStickerSearch: Decodable, Sendable {
    let items: [BackendPackSticker]
    let partial: Bool
}

struct BackendGiphyGIF: Decodable, Identifiable, Sendable {
    let id: String
    let title: String
    let width: Int
    let height: Int

    var aspectRatio: Double? {
        guard width > 0, height > 0 else { return nil }
        return Double(width) / Double(height)
    }

    var previewURL: String { "messengernative-giphy://gif/\(id)" }
}

public struct BackendGifItem: Decodable, Identifiable, Sendable {
    public let attachmentID: String
    public let filename: String?
    public let mimeType: String?
    public let width: Int64?
    public let height: Int64?
    public let fileSize: Int64?
    public let hasLocalData: Bool?
    public let updatedAt: Int64?

    public var id: String { attachmentID }

    public var aspectRatio: Double? {
        guard let width, let height, width > 0, height > 0 else { return nil }
        return Double(width) / Double(height)
    }
}

struct BackendUncertainSend: Decodable, Identifiable, Sendable {
    let clientRequestID: String
    let threadID: String
    let body: String
    let createdAt: Int64

    var id: String { clientRequestID }
}

struct BackendDraft: Decodable, Sendable {
    let body: String
}

struct BackendAPIClient: Sendable {
    let socketPath: String
    let accountID: String?

    @MainActor
    init(socketPath: String, accountID: String? = nil) {
        self.socketPath = socketPath
        self.accountID = accountID ?? BackendProcess.shared.activeAccountID
    }

    @MainActor
    func scoped(to accountID: String) -> BackendAPIClient {
        BackendAPIClient(socketPath: socketPath, accountID: accountID)
    }

    func profile(refresh: Bool = false) async throws -> BackendProfile {
        try await request("GET", path: refresh ? "/v1/profile?refresh=1" : "/v1/profile", body: nil)
    }

    func health() async throws -> BackendHealth {
        try await get("/v1/health")
    }

    func sessionCredentials() async throws -> BackendSessionCredentials {
        try await get("/v1/session/credentials")
    }

    func login(cookies: [String: String], platform: String = "messenger", nativeSession: StoredNativeSession? = nil) async throws -> BackendLoginResult {
        let payload = try JSONEncoder().encode(LoginRequest(platform: platform, cookies: cookies, nativeSession: nativeSession))
        return try await request("POST", path: "/v1/login/cookies", body: payload)
    }

    func nativeLogin(userInput: [String: String], reset: Bool = false) async throws -> BackendNativeLoginResponse {
        let payload = try JSONEncoder().encode(NativeLoginRequest(userInput: userInput, reset: reset))
        return try await request("POST", path: "/v1/login/native/steps", body: payload)
    }

    func stepBackNativeLogin() async throws -> BackendNativeLoginResponse {
        try await request("POST", path: "/v1/login/native/back", body: Data("{}".utf8))
    }

    func cancelNativeLogin() async throws {
        let _: BackendMutationResult = try await request("POST", path: "/v1/login/native/cancel", body: Data("{}".utf8))
    }

    func historyStatus() async throws -> BackendHistoryStatus {
        try await get("/v1/history/status")
    }

    func restoreHistory(pin: String?, recoveryCode: String?) async throws -> BackendHistoryRestoreResult {
        let payload = try JSONEncoder().encode(HistoryRestoreRequest(pin: pin, recoveryCode: recoveryCode))
        return try await request("POST", path: "/v1/history/restore", body: payload)
    }

    func threadPage(folder: InboxFolder = .chats, cursor: BackendThreadPageCursor? = nil, unreadOnly: Bool = false, limit: Int = 50) async throws -> BackendThreadPage {
        guard (1...200).contains(limit) else { throw BackendTransportError.invalidResponse }
        var path = "/v1/threads/page?folder=\(folder.rawValue)&limit=\(limit)"
        if unreadOnly { path += "&unreadOnly=true" }
        if let cursor {
            let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
            let encodedID = cursor.threadID.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
            path += "&beforeUpdatedAt=\(cursor.updatedAt)&beforeID=\(encodedID)"
        }
        return try await get(path)
    }

    func searchThreads(_ query: String) async throws -> [BackendThreadSearchResult] {
        let allowed = CharacterSet.urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&=+#"))
        let encoded = query.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
        return try await get("/v1/search/threads?q=\(encoded)")
    }

    func media(attachmentID: String) async throws -> Data {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        let encoded = attachmentID.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
        return try await Task.detached(priority: .userInitiated) {
            try UnixHTTPTransport(socketPath: socketPath).request("GET", path: "/v1/media/\(encoded)", body: nil, accountID: accountID)
        }.value
    }

    func media(url: String) async throws -> Data {
        var components = URLComponents()
        components.path = "/v1/media/proxy"
        components.queryItems = [URLQueryItem(name: "url", value: url)]
        guard let path = components.string else { throw BackendTransportError.invalidResponse }
        return try await Task.detached(priority: .userInitiated) {
            try UnixHTTPTransport(socketPath: socketPath).request("GET", path: path, body: nil, accountID: accountID)
        }.value
    }

    func searchUsers(_ query: String) async throws -> [BackendUserSearchResult] {
        let allowed = CharacterSet.urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&=+#"))
        let encoded = query.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
        return try await get("/v1/search/users?q=\(encoded)")
    }

    func openChat(userID: String) async throws -> String {
        let payload = try JSONEncoder().encode(OpenChatRequest(userID: userID))
        let response: OpenChatResult = try await request("POST", path: "/v1/chats", body: payload)
        return response.threadID
    }

    func messages(threadID: String, before: Int64? = nil, beforeMessageID: String? = nil, limit: Int = 50) async throws -> BackendMessagesPage {
        guard (1...100).contains(limit) else { throw BackendTransportError.invalidResponse }
        var path = "/v1/threads/\(threadID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? threadID)/messages?limit=\(limit)"
        if let before { path += "&before=\(before)" }
        if let beforeMessageID {
            let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
            path += "&beforeID=\(beforeMessageID.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")"
        }
        return try await get(path)
    }

    func typingIndicator(threadID: String) async throws -> BackendTypingStatus {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        let encodedID = threadID.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
        return try await get("/v1/threads/\(encodedID)/typing")
    }

    func sendTyping(threadID: String, typing: Bool) async throws -> BackendTypingAck {
        let payload = try JSONEncoder().encode(TypingRequest(typing: typing))
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        let encodedID = threadID.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
        return try await request(
            "POST",
            path: "/v1/threads/\(encodedID)/typing",
            body: payload
        )
    }

    func loadOlderMessages(threadID: String, beforeMessageID: String?) async throws -> BackendHistoryLoadResult {
        let payload = try JSONEncoder().encode(HistoryRequest(beforeMessageID: beforeMessageID ?? ""))
        return try await request(
            "POST",
            path: "/v1/threads/\(threadID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? threadID)/history",
            body: payload
        )
    }

    func markThreadRead(threadID: String) async throws {
        let _: BackendMutationResult = try await request(
            "POST",
            path: "/v1/threads/\(threadID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? threadID)/read",
            body: Data("{}".utf8)
        )
    }

    func draft(threadID: String) async throws -> BackendDraft {
        try await get("/v1/threads/\(encodedPathSegment(threadID))/draft")
    }

    func saveDraft(threadID: String, body: String) async throws {
        let payload = try JSONEncoder().encode(DraftRequest(body: body))
        let _: BackendMutationResult = try await request(
            "PUT",
            path: "/v1/threads/\(encodedPathSegment(threadID))/draft",
            body: payload
        )
    }

    func setMuted(threadID: String, muted: Bool) async throws {
        let payload = try JSONEncoder().encode(MuteRequest(muted: muted))
        let _: BackendMuteResult = try await request(
            "POST",
            path: "/v1/threads/\(threadID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? threadID)/mute",
            body: payload
        )
    }

    func quickReact(threadID: String) async throws {
        let _: BackendMutationResult = try await request("POST", path: "/v1/threads/\(threadID)/quick-reaction", body: Data("{}".utf8))
    }

    func forceSync() async throws {
        let _: BackendMutationResult = try await request("POST", path: "/v1/sync", body: Data("{}".utf8))
    }

    func threadBackfillSettings() async throws -> BackendThreadBackfillSettings {
        try await get("/v1/settings/thread-backfill")
    }

    func updateThreadBackfillSettings(batchCount: Int, batchDelayMs: Int) async throws -> BackendThreadBackfillSettings {
        let payload = try JSONEncoder().encode(ThreadBackfillUpdateRequest(batchCount: batchCount, batchDelayMs: batchDelayMs))
        return try await request("PUT", path: "/v1/settings/thread-backfill", body: payload)
    }

    func fetchMoreRemoteThreads() async throws -> BackendFetchMoreThreadsResult {
        try await request("POST", path: "/v1/threads/fetch-more", body: Data("{}".utf8))
    }

    func events(after cursor: Int64, limit: Int = 250) async throws -> BackendSyncEventBatch {
        guard limit > 0 && limit <= 1000 else { throw BackendTransportError.invalidResponse }
        return try await get("/v1/events?after=\(max(cursor, 0))&limit=\(limit)&wait=20")
    }

    func currentEventCursor() async throws -> Int64 {
        let result: BackendEventCursor = try await get("/v1/events/cursor")
        return result.cursor
    }

    func logout() async throws {
        let _: BackendMutationResult = try await request("POST", path: "/v1/logout", body: Data("{}".utf8))
    }

    func uncertainSends() async throws -> [BackendUncertainSend] {
        try await get("/v1/outbox/uncertain")
    }

    func confirmSendWasDelivered(_ requestID: String) async throws {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        let encoded = requestID.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
        let _: BackendMutationResult = try await request("POST", path: "/v1/outbox/\(encoded)/confirm-sent", body: Data("{}".utf8))
    }

    func sendText(threadID: String, clientRequestID: String, body: String, replyToMessageID: String? = nil) async throws -> BackendSendResult {
        let payload = try JSONEncoder().encode(SendTextRequest(
            clientRequestID: clientRequestID,
            threadID: threadID,
            body: body,
            replyToMessageID: replyToMessageID
        ))
        return try await request("POST", path: "/v1/messages", body: payload)
    }

    func sendFile(threadID: String, clientRequestID: String, fileURL: URL, filename: String, mimeType: String, stagingDirectory: URL) async throws -> BackendSendResult {
        let ext = fileURL.pathExtension
        let stagedName = ext.isEmpty ? UUID().uuidString : "\(UUID().uuidString).\(ext)"
        let stagedURL = stagingDirectory.appendingPathComponent(stagedName)
        let didStartAccess = fileURL.startAccessingSecurityScopedResource()
        defer {
            if didStartAccess { fileURL.stopAccessingSecurityScopedResource() }
            try? FileManager.default.removeItem(at: stagedURL)
        }
        try await Task.detached(priority: .userInitiated) {
            try FileManager.default.copyItem(at: fileURL, to: stagedURL)
        }.value
        let payload = try JSONEncoder().encode(SendFileRequest(
            clientRequestID: clientRequestID,
            threadID: threadID,
            stagingPath: stagedURL.path,
            filename: filename,
            mimeType: mimeType
        ))
        return try await request("POST", path: "/v1/messages/media", body: payload)
    }

    func stickers() async throws -> [BackendStickerItem] {
        try await get("/v1/stickers")
    }

    func stickerPacks() async throws -> [BackendStickerPack] {
        try await get("/v1/sticker-packs")
    }

    func stickerPack(_ id: String) async throws -> [BackendPackSticker] {
        try await get("/v1/sticker-packs/\(encodedPathSegment(id))")
    }

    func searchStickers(_ query: String) async throws -> BackendStickerSearch {
        var components = URLComponents()
        components.path = "/v1/sticker-search"
        components.queryItems = [URLQueryItem(name: "q", value: query)]
        guard let path = components.string else { throw BackendTransportError.invalidResponse }
        return try await get(path)
    }

    func giphyEnabled() async throws -> Bool {
        struct Status: Decodable, Sendable { let enabled: Bool }
        let status: Status = try await get("/v1/giphy/status")
        return status.enabled
    }

    func searchGiphy(_ query: String) async throws -> [BackendGiphyGIF] {
        var components = URLComponents()
        components.path = "/v1/giphy/search"
        components.queryItems = [URLQueryItem(name: "q", value: query)]
        guard let path = components.string else { throw BackendTransportError.invalidResponse }
        return try await get(path)
    }

    func giphyPreview(id: String) async throws -> Data {
        let encoded = encodedPathSegment(id)
        return try await Task.detached(priority: .utility) {
            try UnixHTTPTransport(socketPath: socketPath).request("GET", path: "/v1/giphy/gifs/\(encoded)/preview", body: nil, accountID: accountID)
        }.value
    }

    func gifs() async throws -> [BackendGifItem] {
        try await get("/v1/gifs")
    }

    func sendSticker(threadID: String, clientRequestID: String, stickerID: String, packID: String? = nil) async throws -> BackendSendResult {
        struct StickerRequest: Encodable, Sendable {
            let clientRequestID: String
            let stickerID: String
            let packID: String?
        }
        let payload = try JSONEncoder().encode(StickerRequest(clientRequestID: clientRequestID, stickerID: stickerID, packID: packID))
        return try await request("POST", path: "/v1/threads/\(encodedPathSegment(threadID))/stickers", body: payload)
    }

    func sendGif(threadID: String, clientRequestID: String, attachmentID: String) async throws -> BackendSendResult {
        struct GifRequest: Encodable, Sendable {
            let clientRequestID: String
            let attachmentID: String
        }
        let payload = try JSONEncoder().encode(GifRequest(clientRequestID: clientRequestID, attachmentID: attachmentID))
        return try await request("POST", path: "/v1/threads/\(encodedPathSegment(threadID))/gifs", body: payload)
    }

    func react(threadID: String, messageID: String, emoji: String) async throws {
        let payload = try JSONEncoder().encode(ReactionRequest(
            threadID: threadID,
            messageID: messageID,
            emoji: emoji
        ))
        let _: BackendMutationResult = try await request("POST", path: "/v1/reactions", body: payload)
    }


    func editMessage(threadID: String, messageID: String, text: String) async throws {
        let payload = try JSONEncoder().encode(EditMessageRequest(
            threadID: threadID,
            text: text
        ))
        let _: BackendMutationResult = try await request("POST", path: "/v1/messages/\(encodedPathSegment(messageID))/edit", body: payload)
    }

    func unsendMessage(threadID: String, messageID: String, scope: String = "everyone") async throws {
        let payload = try JSONEncoder().encode(UnsendMessageRequest(
            threadID: threadID,
            scope: scope
        ))
        let _: BackendMutationResult = try await request("POST", path: "/v1/messages/\(encodedPathSegment(messageID))/unsend", body: payload)
    }

    func archiveThread(threadID: String, removeType: Int = 1) async throws {
        struct RemoveRequest: Encodable, Sendable { let removeType: Int }
        let payload = try JSONEncoder().encode(RemoveRequest(removeType: removeType))
        let _: BackendMutationResult = try await request("DELETE", path: "/v1/threads/\(encodedPathSegment(threadID))", body: payload)
    }

    func renameThread(threadID: String, name: String) async throws {
        struct RenameRequest: Encodable, Sendable { let name: String }
        let payload = try JSONEncoder().encode(RenameRequest(name: name))
        let _: BackendMutationResult = try await request("PUT", path: "/v1/threads/\(encodedPathSegment(threadID))/name", body: payload)
    }

    func acceptMessageRequest(threadID: String) async throws {
        let _: BackendMutationResult = try await request("POST", path: "/v1/threads/\(encodedPathSegment(threadID))/accept-request", body: Data("{}".utf8))
    }

    // MARK: - Polls (group threads only, per pinned mautrix-meta ROADMAP)

    func createPoll(threadID: String, question: String, options: [String]) async throws {
        struct PollRequest: Encodable, Sendable { let question: String; let options: [String] }
        let payload = try JSONEncoder().encode(PollRequest(question: question, options: options))
        let _: BackendMutationResult = try await request("POST", path: "/v1/threads/\(encodedPathSegment(threadID))/polls", body: payload)
    }

    func votePoll(pollID: Int64, optionIDs: [Int64]) async throws {
        struct VoteRequest: Encodable, Sendable { let optionIDs: [Int64] }
        let payload = try JSONEncoder().encode(VoteRequest(optionIDs: optionIDs))
        let _: BackendMutationResult = try await request("POST", path: "/v1/polls/\(encodedPathSegment(String(pollID)))/vote", body: payload)
    }

    func refreshPoll(pollID: Int64) async throws {
        let _: BackendMutationResult = try await request("POST", path: "/v1/polls/\(encodedPathSegment(String(pollID)))/refresh", body: Data("{}".utf8))
    }

    // MARK: - Groups and participants

    func createGroup(participantIDs: [Int64]) async throws -> String {
        struct GroupRequest: Encodable, Sendable { let participantIDs: [Int64] }
        struct GroupResponse: Decodable, Sendable { let threadID: String }
        let payload = try JSONEncoder().encode(GroupRequest(participantIDs: participantIDs))
        let response: GroupResponse = try await request("POST", path: "/v1/groups", body: payload)
        return response.threadID
    }

    func listParticipants(threadID: String) async throws -> [ThreadParticipant] {
        let response: ThreadParticipantList = try await get("/v1/threads/\(encodedPathSegment(threadID))/participants")
        return response.participants
    }

    func addParticipants(threadID: String, contactIDs: [Int64]) async throws {
        struct ParticipantsRequest: Encodable, Sendable { let contactIDs: [Int64] }
        let payload = try JSONEncoder().encode(ParticipantsRequest(contactIDs: contactIDs))
        let _: BackendMutationResult = try await request("POST", path: "/v1/threads/\(encodedPathSegment(threadID))/participants", body: payload)
    }

    func removeParticipant(threadID: String, contactID: Int64) async throws {
        let _: BackendMutationResult = try await request("DELETE", path: "/v1/threads/\(encodedPathSegment(threadID))/participants/\(encodedPathSegment(String(contactID)))", body: Data("{}".utf8))
    }

    func updateParticipantAdmin(threadID: String, contactID: Int64, isAdmin: Bool) async throws {
        struct AdminRequest: Encodable, Sendable { let isAdmin: Bool }
        let payload = try JSONEncoder().encode(AdminRequest(isAdmin: isAdmin))
        let _: BackendMutationResult = try await request("PUT", path: "/v1/threads/\(encodedPathSegment(threadID))/participants/\(encodedPathSegment(String(contactID)))/admin", body: payload)
    }

    func setUserBlock(userID: String, block: Bool) async throws {
        struct BlockRequest: Encodable, Sendable { let block: Bool }
        let payload = try JSONEncoder().encode(BlockRequest(block: block))
        let _: BackendMutationResult = try await request("POST", path: "/v1/users/\(encodedPathSegment(userID))/block", body: payload)
    }
    private func get<Value: Decodable & Sendable>(_ path: String) async throws -> Value {
        try await request("GET", path: path, body: nil)
    }

    private func encodedPathSegment(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))) ?? ""
    }

    private func request<Value: Decodable & Sendable>(_ method: String, path: String, body: Data?) async throws -> Value {
        try await Task.detached(priority: .userInitiated) {
            let response = try UnixHTTPTransport(socketPath: socketPath).request(method, path: path, body: body, accountID: accountID)
            return try JSONDecoder().decode(Value.self, from: response)
        }.value
    }
}

private struct LoginRequest: Encodable, Sendable {
    let platform: String
    let cookies: [String: String]
    let nativeSession: StoredNativeSession?
}

private struct NativeLoginRequest: Encodable, Sendable {
    let userInput: [String: String]
    let reset: Bool
}

private struct SendTextRequest: Encodable, Sendable {
    let clientRequestID: String
    let threadID: String
    let body: String
    let replyToMessageID: String?
}

private struct TypingRequest: Encodable, Sendable {
    let typing: Bool
}

private struct DraftRequest: Encodable, Sendable {
    let body: String
}

private struct SendFileRequest: Encodable, Sendable {
    let clientRequestID: String
    let threadID: String
    let stagingPath: String
    let filename: String
    let mimeType: String
}

private struct ReactionRequest: Encodable, Sendable {
    let threadID: String
    let messageID: String
    let emoji: String
}


private struct EditMessageRequest: Encodable, Sendable {
    let threadID: String
    let text: String
}

private struct UnsendMessageRequest: Encodable, Sendable {
    let threadID: String
    let scope: String
}
private struct HistoryRequest: Encodable, Sendable {
    let beforeMessageID: String
}

private struct HistoryRestoreRequest: Encodable, Sendable {
    let pin: String?
    let recoveryCode: String?
}

private struct MuteRequest: Encodable, Sendable {
    let muted: Bool
}

private struct ThreadBackfillUpdateRequest: Encodable, Sendable {
    let batchCount: Int
    let batchDelayMs: Int
}

private struct OpenChatRequest: Encodable, Sendable {
    let userID: String
}

private struct BackendMutationResult: Decodable, Sendable {
    let state: String
}

private struct BackendMuteResult: Decodable, Sendable {
    let muted: Bool
}

private struct OpenChatResult: Decodable, Sendable {
    let threadID: String
}

enum BackendTransportError: LocalizedError {
    case invalidSocketPath
    case connectionFailed
    case requestFailed
    case invalidResponse
    case httpFailure(Int, String)

    var errorDescription: String? {
        switch self {
        case .invalidSocketPath: return "The local backend socket path is invalid."
        case .connectionFailed: return "Could not connect to the local Messenger backend."
        case .requestFailed: return "The local backend request failed."
        case .invalidResponse: return "The local backend returned an invalid response."
        case let .httpFailure(status, message):
            let detail = message.trimmingCharacters(in: .whitespacesAndNewlines)
            return detail.isEmpty ? "The local backend returned HTTP \(status)." : detail
        }
    }
}

enum BackendAPIError: LocalizedError {
    case notReady
    case invalidLoginResponse
    case fileSendUncertain

    var errorDescription: String? {
        switch self {
        case .notReady:
            "The local Messenger backend did not become ready."
        case .invalidLoginResponse:
            "The backend returned an incomplete sign-in response."
        case .fileSendUncertain:
            "The backend could not confirm that Messenger sent the attachment. Check the conversation before retrying."
        }
    }
}

private struct UnixHTTPTransport: Sendable {
    let socketPath: String

    func request(_ method: String, path: String, body: Data?, accountID: String?) throws -> Data {
        guard socketPath.utf8.count < MemoryLayout.size(ofValue: sockaddr_un().sun_path) else {
            throw BackendTransportError.invalidSocketPath
        }

        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw BackendTransportError.connectionFailed }
        defer { close(descriptor) }

        var timeout = timeval(tv_sec: 90, tv_usec: 0)
        let receiveTimeout = withUnsafePointer(to: &timeout) {
            setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, $0, socklen_t(MemoryLayout<timeval>.size))
        }
        guard receiveTimeout == 0 else { throw BackendTransportError.connectionFailed }
        let sendTimeout = withUnsafePointer(to: &timeout) {
            setsockopt(descriptor, SOL_SOCKET, SO_SNDTIMEO, $0, socklen_t(MemoryLayout<timeval>.size))
        }
        guard sendTimeout == 0 else { throw BackendTransportError.connectionFailed }

        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { pathBuffer in
            pathBuffer.initializeMemory(as: CChar.self, repeating: 0)
            _ = socketPath.withCString { source in
                strlcpy(pathBuffer.baseAddress!.assumingMemoryBound(to: CChar.self), source, pathBuffer.count)
            }
        }

        let connectResult = withUnsafePointer(to: &address) { addressPointer in
            addressPointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connectResult == 0 else { throw BackendTransportError.connectionFailed }

        let requestID = UUID().uuidString
        var request = "\(method) \(path) HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\nX-Request-ID: \(requestID)\r\n"
        if let accountID {
            request += "X-Account-ID: \(accountID)\r\n"
        }
        if let body {
            request += "Content-Type: application/json\r\nContent-Length: \(body.count)\r\n"
        }
        request += "\r\n"
        var requestData = Data(request.utf8)
        if let body { requestData.append(body) }
        var sent = 0
        while sent < requestData.count {
            let written = requestData.withUnsafeBytes { bytes in
                write(descriptor, bytes.baseAddress!.advanced(by: sent), bytes.count - sent)
            }
            if written < 0 && errno == EINTR { continue }
            guard written > 0 else { throw BackendTransportError.requestFailed }
            sent += written
        }

        var response = Data()
        var buffer = [UInt8](repeating: 0, count: 16 * 1024)
        while true {
            let count = read(descriptor, &buffer, buffer.count)
            if count == 0 { break }
            if count < 0 && errno == EINTR { continue }
            guard count > 0 else { throw BackendTransportError.requestFailed }
            response.append(contentsOf: buffer.prefix(count))
            guard response.count <= 64 * 1024 * 1024 else { throw BackendTransportError.invalidResponse }
        }

        guard let separator = response.range(of: Data("\r\n\r\n".utf8)),
              let headerText = String(data: response[..<separator.lowerBound], encoding: .utf8),
              let statusLine = headerText.components(separatedBy: "\r\n").first,
              let status = statusLine.split(separator: " ").dropFirst().first.flatMap({ Int($0) }) else {
            throw BackendTransportError.invalidResponse
        }
        var responseHeaders: [String: String] = [:]
        for line in headerText.components(separatedBy: "\r\n").dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespacesAndNewlines)
            if let existing = responseHeaders[name] {
                responseHeaders[name] = existing + ", " + value
            } else {
                responseHeaders[name] = value
            }
        }
        let responseBody = try decodeHTTPResponseBody(Data(response[separator.upperBound...]), headers: responseHeaders)
        guard (200..<300).contains(status) else {
            throw BackendTransportError.httpFailure(status, backendHTTPErrorMessage(status: status, body: responseBody))
        }
        return responseBody
    }
}

func decodeHTTPResponseBody(_ framedBody: Data, headers: [String: String]) throws -> Data {
    let normalizedHeaders = Dictionary(headers.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { _, latest in latest })
    if let transferEncoding = normalizedHeaders["transfer-encoding"]?.lowercased() {
        let encodings = transferEncoding.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard encodings.last == "chunked" else { throw BackendTransportError.invalidResponse }
        return try decodeChunkedBody(framedBody)
    }
    if let contentLength = normalizedHeaders["content-length"] {
        guard let expectedLength = Int(contentLength), expectedLength >= 0, expectedLength <= 64 * 1024 * 1024,
              framedBody.count >= expectedLength else {
            throw BackendTransportError.invalidResponse
        }
        return Data(framedBody.prefix(expectedLength))
    }
    return framedBody
}

private func decodeChunkedBody(_ body: Data) throws -> Data {
    let crlf = Data("\r\n".utf8)
    var cursor = 0
    var decoded = Data()
    while cursor <= body.count {
        guard let lineEnd = body.range(of: crlf, in: cursor..<body.count),
              let sizeLine = String(data: body[cursor..<lineEnd.lowerBound], encoding: .ascii),
              let sizeToken = sizeLine.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false).first,
              let chunkSize = Int(sizeToken.trimmingCharacters(in: .whitespacesAndNewlines), radix: 16),
              chunkSize >= 0 else {
            throw BackendTransportError.invalidResponse
        }
        cursor = lineEnd.upperBound
        if chunkSize == 0 {
            while cursor <= body.count {
                guard let trailerEnd = body.range(of: crlf, in: cursor..<body.count) else {
                    throw BackendTransportError.invalidResponse
                }
                if trailerEnd.lowerBound == cursor { return decoded }
                cursor = trailerEnd.upperBound
            }
            throw BackendTransportError.invalidResponse
        }
        guard chunkSize <= 64 * 1024 * 1024 - decoded.count,
              body.count - cursor >= chunkSize + crlf.count else {
            throw BackendTransportError.invalidResponse
        }
        let chunkEnd = cursor + chunkSize
        decoded.append(body[cursor..<chunkEnd])
        guard body[chunkEnd..<chunkEnd + crlf.count] == crlf else {
            throw BackendTransportError.invalidResponse
        }
        cursor = chunkEnd + crlf.count
    }
    throw BackendTransportError.invalidResponse
}

func backendHTTPErrorMessage(status: Int, body: Data) -> String {
    if let envelope = try? JSONDecoder().decode(BackendHTTPErrorEnvelope.self, from: body) {
        let requestID = envelope.error.requestID.map { " (request ID: \($0))" } ?? ""
        return "\(envelope.error.code): \(envelope.error.message)\(requestID)"
    }
    let legacyMessage = String(data: body, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    return legacyMessage.isEmpty ? "The local backend returned HTTP \(status)." : legacyMessage
}

private struct BackendHTTPErrorEnvelope: Decodable {
    let error: Detail

    struct Detail: Decodable {
        let code: String
        let message: String
        let requestID: String?
    }
}

struct NativeLoginOption: Decodable, Sendable {
 let value: String
 let label: String
 init(from decoder: Decoder) throws {
 let c = try decoder.singleValueContainer()
 if let s = try? c.decode(String.self) { value = s; label = s; return }
 let obj = try decoder.container(keyedBy: Keys.self)
 value = try obj.decode(String.self, forKey: .value)
 label = (try? obj.decode(NativeDisplayText.self, forKey: .label).text) ?? value
 }
 enum Keys: String, CodingKey { case value, label }
}

struct NativeDisplayText: Decodable, Sendable {
 let text: String
 init(from decoder: Decoder) throws {
  let c = try decoder.singleValueContainer()
  if let value = try? c.decode(String.self) { text = value; return }
  let obj = try decoder.container(keyedBy: Keys.self)
  text = try obj.decode(String.self, forKey: .text)
 }
 enum Keys: String, CodingKey { case text }
}

struct BackendProfile: Decodable, Sendable {
    let accountID: String
    let name: String
    let avatarURL: String
}
