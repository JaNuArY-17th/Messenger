import Foundation

struct TelegramAPI: Sendable {
    let client: BackendAPIClient

    @MainActor init(path: String, account: String? = nil) {
        client = BackendAPIClient(socketPath: path, accountID: account, allowSharedFallback: false)
    }

    // MARK: - Helpers

    private func encode<T: Encodable>(_ value: T) throws -> Data {
        try JSONEncoder().encode(value)
    }

    private func queryString(_ items: [(String, String?)]) -> String {
        let pairs = items.compactMap { key, value -> String? in
            guard let value, !value.isEmpty else { return nil }
            let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
            let encoded = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
            return "\(key)=\(encoded)"
        }
        return pairs.isEmpty ? "" : "?" + pairs.joined(separator: "&")
    }

    private func threadPath(_ id: String) -> String {
        "/v1/telegram/threads/\(client.encodedPathSegment(id))"
    }

    // MARK: - Public Health & Auth

    func health() async throws -> TelegramHealth {
        try await client.get("/v1/health")
    }

    func status() async throws -> TelegramStatus {
        try await client.get("/v1/telegram/status")
    }

    func configureCredentials(apiId: Int, apiHash: String) async throws -> TelegramStatus {
        struct Request: Encodable { let apiId: Int; let apiHash: String }
        return try await client.request("POST", path: "/v1/telegram/auth/config", body: try encode(Request(apiId: apiId, apiHash: apiHash)))
    }

    func startPhoneAuth(phone: String, apiId: Int? = nil, apiHash: String? = nil) async throws -> TelegramStatus {
        struct Request: Encodable { let phone: String; let apiId: Int?; let apiHash: String? }
        return try await client.request("POST", path: "/v1/telegram/auth/phone", body: try encode(Request(phone: phone, apiId: apiId, apiHash: apiHash)))
    }

    func submitCode(_ code: String) async throws -> TelegramStatus {
        struct Request: Encodable { let code: String }
        return try await client.request("POST", path: "/v1/telegram/auth/code", body: try encode(Request(code: code)))
    }

    func submitPassword(_ password: String) async throws -> TelegramStatus {
        struct Request: Encodable { let password: String }
        return try await client.request("POST", path: "/v1/telegram/auth/password", body: try encode(Request(password: password)))
    }

    func startQRAuth() async throws -> TelegramQRStart {
        try await client.request("POST", path: "/v1/telegram/auth/qr/start", body: Data("{}".utf8))
    }

    func pollQRAuth() async throws -> TelegramStatus {
        try await client.request("POST", path: "/v1/telegram/auth/qr/poll", body: Data("{}".utf8))
    }

    func cancelAuth() async throws -> TelegramStatus {
        try await client.request("POST", path: "/v1/telegram/auth/cancel", body: Data("{}".utf8))
    }

    func logout() async throws {
        struct Empty: Decodable {}
        let _: Empty = try await client.request("POST", path: "/v1/logout", body: Data("{}".utf8))
    }

    // MARK: - Core Sync, Inbox, Search

    func revision() async throws -> Int64 {
        let result: TelegramRevision = try await client.get("/v1/telegram/revision")
        return result.revision
    }

    func inbox(folderId: Int? = nil, limit: Int = 50, cursor: String? = nil) async throws -> TelegramInboxPage {
        let q = queryString([
            ("folderId", folderId.map(String.init)),
            ("limit", String(limit)),
            ("cursor", cursor)
        ])
        return try await client.get("/v1/telegram/inbox" + q)
    }

    func search(query: String, limit: Int = 30) async throws -> TelegramSearchResult {
        let q = queryString([("q", query), ("limit", String(limit))])
        return try await client.get("/v1/telegram/search" + q)
    }

    func resolve(username: String) async throws -> TelegramThread {
        let clean = username.hasPrefix("@") ? String(username.dropFirst()) : username
        let q = queryString([("username", clean)])
        return try await client.get("/v1/telegram/resolve" + q)
    }

    // MARK: - Messages & Actions

    func messages(threadId: String, topicId: Int? = nil, limit: Int = 50, beforeId: String? = nil, afterId: String? = nil) async throws -> TelegramMessagePage {
        let q = queryString([
            ("topicId", topicId.map(String.init)),
            ("limit", String(limit)),
            ("beforeId", beforeId),
            ("afterId", afterId)
        ])
        return try await client.get(threadPath(threadId) + "/messages" + q)
    }

    func sendMessage(
        threadId: String,
        text: String,
        replyToId: String? = nil,
        topicId: Int? = nil,
        silent: Bool = false,
        spoiler: Bool = false,
        scheduleDate: Int64? = nil,
        parseMode: String? = nil
    ) async throws -> TelegramMessage {
        struct Request: Encodable {
            let text: String
            let replyToId: Int64?
            let topicId: Int?
            let silent: Bool?
            let spoiler: Bool?
            let scheduleDate: Int64?
            let parseMode: String?
        }
        let body = Request(
            text: text,
            replyToId: replyToId.flatMap(Int64.init),
            topicId: topicId,
            silent: silent ? true : nil,
            spoiler: spoiler ? true : nil,
            scheduleDate: scheduleDate,
            parseMode: parseMode
        )
        return try await client.request("POST", path: threadPath(threadId) + "/send", body: try encode(body))
    }

    func editMessage(threadId: String, messageId: String, text: String, spoiler: Bool? = nil) async throws -> TelegramMessage {
        struct Request: Encodable { let text: String; let spoiler: Bool? }
        return try await client.request(
            "POST",
            path: threadPath(threadId) + "/messages/\(client.encodedPathSegment(messageId))/edit",
            body: try encode(Request(text: text, spoiler: spoiler))
        )
    }

    func deleteMessage(threadId: String, messageId: String, revoke: Bool = true) async throws {
        struct Empty: Decodable {}
        let q = queryString([("revoke", revoke ? "true" : "false")])
        let _: Empty = try await client.request(
            "DELETE",
            path: threadPath(threadId) + "/messages/\(client.encodedPathSegment(messageId))" + q,
            body: nil
        )
    }

    func react(threadId: String, messageId: String, emoji: String, isCustom: Bool = false) async throws {
        struct Request: Encodable { let emoji: String; let isCustom: Bool? }
        struct Empty: Decodable {}
        let _: Empty = try await client.request(
            "POST",
            path: threadPath(threadId) + "/messages/\(client.encodedPathSegment(messageId))/react",
            body: try encode(Request(emoji: emoji, isCustom: isCustom ? true : nil))
        )
    }

    func pinMessage(threadId: String, messageId: String, unpin: Bool = false, silent: Bool = false) async throws {
        struct Request: Encodable { let unpin: Bool?; let silent: Bool? }
        struct Empty: Decodable {}
        let _: Empty = try await client.request(
            "POST",
            path: threadPath(threadId) + "/messages/\(client.encodedPathSegment(messageId))/pin",
            body: try encode(Request(unpin: unpin ? true : nil, silent: silent ? true : nil))
        )
    }

    func forward(toThreadId: String, fromThreadId: String, messageIds: [String], dropAuthor: Bool = false, silent: Bool = false) async throws {
        struct Request: Encodable {
            let fromThreadId: String
            let messageIds: [Int64]
            let dropAuthor: Bool?
            let silent: Bool?
        }
        struct Empty: Decodable {}
        let numericIDs = messageIds.compactMap(Int64.init)
        let _: Empty = try await client.request(
            "POST",
            path: threadPath(toThreadId) + "/forward",
            body: try encode(Request(fromThreadId: fromThreadId, messageIds: numericIDs, dropAuthor: dropAuthor ? true : nil, silent: silent ? true : nil))
        )
    }

    func markRead(threadId: String, maxMessageId: String? = nil, topicId: Int? = nil) async throws {
        struct Request: Encodable { let maxMessageId: Int64?; let topicId: Int? }
        struct Empty: Decodable {}
        let _: Empty = try await client.request("POST", path: threadPath(threadId) + "/read", body: try encode(Request(maxMessageId: maxMessageId.flatMap(Int64.init), topicId: topicId)))
    }

    func typing(threadId: String, action: String = "typing", topicId: Int? = nil) async throws {
        struct Request: Encodable { let action: String?; let topicId: Int? }
        struct Empty: Decodable {}
        let _: Empty = try await client.request("POST", path: threadPath(threadId) + "/typing", body: try encode(Request(action: action, topicId: topicId)))
    }

    func mediaURL(threadId: String, messageId: String) -> String {
        threadPath(threadId) + "/media/\(client.encodedPathSegment(messageId))"
    }

    func mute(threadId: String, muted: Bool) async throws {
        struct Request: Encodable { let muted: Bool }
        struct Empty: Decodable {}
        let _: Empty = try await client.request("POST", path: threadPath(threadId) + "/mute", body: try encode(Request(muted: muted)))
    }

    func pinThread(threadId: String, pinned: Bool) async throws {
        struct Request: Encodable { let pinned: Bool }
        struct Empty: Decodable {}
        let _: Empty = try await client.request("POST", path: threadPath(threadId) + "/pin", body: try encode(Request(pinned: pinned)))
    }

    func archive(threadId: String, archived: Bool) async throws {
        struct Request: Encodable { let archived: Bool }
        struct Empty: Decodable {}
        let _: Empty = try await client.request("POST", path: threadPath(threadId) + "/archive", body: try encode(Request(archived: archived)))
    }

    func members(threadId: String) async throws -> [TelegramMember] {
        let res: TelegramMembersResponse = try await client.get(threadPath(threadId) + "/members")
        return res.members
    }

    func stickers() async throws -> [TelegramStickerPack] {
        let res: TelegramStickersResponse = try await client.get("/v1/telegram/stickers")
        return res.packs
    }

    // MARK: - Telegram-Exclusive Endpoints

    func savedMessages() async throws -> TelegramThread {
        try await client.get("/v1/telegram/saved")
    }

    func folders() async throws -> [TelegramFolder] {
        let res: TelegramFoldersResponse = try await client.get("/v1/telegram/folders")
        return res.folders
    }

    func topics(threadId: String) async throws -> [TelegramTopic] {
        let res: TelegramTopicsResponse = try await client.get(threadPath(threadId) + "/topics")
        return res.topics
    }

    func createTopic(threadId: String, title: String, iconEmoji: String? = nil) async throws -> TelegramTopic {
        struct Request: Encodable { let title: String; let iconEmoji: String? }
        return try await client.request("POST", path: threadPath(threadId) + "/topics", body: try encode(Request(title: title, iconEmoji: iconEmoji)))
    }

    func closeTopic(threadId: String, topicId: Int, closed: Bool) async throws {
        struct Request: Encodable { let closed: Bool }
        struct Empty: Decodable {}
        let _: Empty = try await client.request("POST", path: threadPath(threadId) + "/topics/\(topicId)/close", body: try encode(Request(closed: closed)))
    }

    func scheduledMessages(threadId: String) async throws -> [TelegramScheduledMessage] {
        let res: TelegramScheduledResponse = try await client.get(threadPath(threadId) + "/scheduled")
        return res.messages
    }

    func deleteScheduledMessage(threadId: String, messageId: String) async throws {
        struct Empty: Decodable {}
        let _: Empty = try await client.request("DELETE", path: threadPath(threadId) + "/scheduled/\(client.encodedPathSegment(messageId))", body: nil)
    }

    func sendScheduledNow(threadId: String, messageId: String) async throws {
        struct Empty: Decodable {}
        let _: Empty = try await client.request("POST", path: threadPath(threadId) + "/scheduled/\(client.encodedPathSegment(messageId))/send-now", body: Data("{}".utf8))
    }

    func setTTL(threadId: String, seconds: Int) async throws -> TelegramTTLResponse {
        try await client.request("PUT", path: threadPath(threadId) + "/ttl", body: try encode(TelegramTTLResponse(seconds: seconds)))
    }

    func createPoll(
        threadId: String,
        question: String,
        options: [String],
        isQuiz: Bool = false,
        isMultiple: Bool = false,
        isAnonymous: Bool = true,
        correctOptionIndex: Int? = nil,
        explanation: String? = nil
    ) async throws -> TelegramMessage {
        struct Request: Encodable {
            let question: String
            let options: [String]
            let isQuiz: Bool?
            let isMultiple: Bool?
            let isAnonymous: Bool?
            let correctOptionIndex: Int?
            let explanation: String?
        }
        let body = Request(
            question: question,
            options: options,
            isQuiz: isQuiz ? true : nil,
            isMultiple: isMultiple ? true : nil,
            isAnonymous: isAnonymous,
            correctOptionIndex: correctOptionIndex,
            explanation: explanation
        )
        return try await client.request("POST", path: threadPath(threadId) + "/polls", body: try encode(body))
    }

    func votePoll(threadId: String, messageId: String, optionIndices: [Int]) async throws -> TelegramPoll {
        struct Request: Encodable { let optionIndices: [Int] }
        return try await client.request(
            "POST",
            path: threadPath(threadId) + "/messages/\(client.encodedPathSegment(messageId))/poll-vote",
            body: try encode(Request(optionIndices: optionIndices))
        )
    }

    func comments(threadId: String, messageId: String) async throws -> TelegramCommentsPage {
        try await client.get(threadPath(threadId) + "/messages/\(client.encodedPathSegment(messageId))/comments")
    }

    func botCommands(threadId: String) async throws -> [TelegramBotCommand] {
        let res: TelegramBotCommandsResponse = try await client.get(threadPath(threadId) + "/bot-commands")
        return res.commands
    }

    func triggerBotCallback(threadId: String, messageId: String, data: String) async throws -> TelegramCallbackResponse {
        struct Request: Encodable { let data: String }
        return try await client.request(
            "POST",
            path: threadPath(threadId) + "/messages/\(client.encodedPathSegment(messageId))/callback",
            body: try encode(Request(data: data))
        )
    }
}
