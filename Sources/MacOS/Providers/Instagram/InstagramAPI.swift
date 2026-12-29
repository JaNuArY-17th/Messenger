import Foundation

enum InstagramError: LocalizedError {
    case unsupported, invalidSession, uncertainSend
    var errorDescription: String? {
        switch self {
        case .unsupported: "This action is unavailable for Instagram."
        case .invalidSession: "Sign in to Instagram again."
        case .uncertainSend: "Instagram could not confirm delivery. Check the conversation before sending again."
        }
    }
}

struct InstagramLogin: Decodable, Sendable {
    let userID: Int64
    let name: String
    let username: String
    let avatarURL: String
}
struct InstagramThread: Decodable, Sendable {
    let id: String
    let urlID: String
    let title: String
    let snippet: String
    let lastMessageOutgoing: Bool?
    let lastSenderName: String?
    let lastMessageKind: String?
    let lastAttachmentName: String?
    let avatarURL: String
    let avatarMembers: [ConversationAvatarMember]?
    let updatedAt: Int64
    let unread: Bool
    let muted: Bool
    let pinned: Bool
    let isGroup: Bool
    let folder: String
    let blocked: Bool?
    var conversation: Conversation {
        Conversation(id: id, href: "https://www.instagram.com/direct/t/\(urlID)/",
                     title: title, snippet: snippet, timestampText: InstagramDates.inbox(updatedAt),
                     avatarURL: avatarURL.isEmpty ? nil : avatarURL, avatarMembers: isGroup ? avatarMembers : nil, isUnread: unread,
                     isMuted: muted, lastActivityTimestampMs: updatedAt, folder: folder.isEmpty ? nil : folder,
                     lastMessageOutgoing: lastMessageOutgoing ?? false, lastSenderName: lastSenderName,
                     lastMessageKind: lastMessageKind, lastAttachmentName: lastAttachmentName)
    }
}
struct InstagramInboxPage: Decodable, Sendable {
    let threads: [InstagramThread]
    let nextCursor: String
    let hasMore: Bool
}
struct InstagramMessage: Decodable, Sendable {
    let id: String
    let threadID: String
    let senderID: String
    let senderName: String
    let body: String
    let timestamp: Int64
    let outgoing: Bool
    let attachments: [MessageAttachment]
    let reactions: [MessageReaction]
    let replyTo: ReplyPreview?
    let edited: Bool
    let poll: PollContent?
    let canForward: Bool?
    let mentions: [MessageMention]?
    var message: Message { message(previousTimestamp: nil) }
    func message(previousTimestamp: Int64?) -> Message {
        let dates = InstagramDates.message(timestamp, previous: previousTimestamp)
        return Message(id: id, senderName: outgoing ? "You" : senderName, senderID: senderID, isOutgoing: outgoing,
                text: body, timestampText: dates.time, timestampMs: timestamp > 0 ? timestamp : nil,
                sectionTimestamp: dates.section, attachments: attachments, reactions: reactions, replyTo: replyTo, isEdited: edited, canForward: canForward == true, poll: poll, mentions: mentions)
    }
    static func orderedMessages(_ rows: [InstagramMessage]) -> [Message] {
        var previous: Int64?
        return rows.reversed().map { row in
            defer { if row.timestamp > 0 { previous = row.timestamp } }
            return row.message(previousTimestamp: previous)
        }
    }
}
struct InstagramMessagePage: Decodable, Sendable {
    let messages: [InstagramMessage]
    let nextCursor: String
    let hasMore: Bool
}
struct InstagramSendResult: Decodable, Sendable {
    let state: String
    let messageID: String?
    let threadID: String?
}
struct InstagramUser: Decodable, Sendable {
    let userID: String
    let title: String
    let avatarURL: String
}
struct InstagramStickerSection: Decodable, Sendable {
    let id: String
    let name: String
    let items: [PackSticker]
}
struct InstagramAPI: Sendable {
    let client: BackendAPIClient
    @MainActor init(path: String, account: String? = nil) {
        client = BackendAPIClient(socketPath: path, accountID: account)
    }
    func login(_ cookies: [String: String]) async throws -> InstagramLogin {
        struct Request: Encodable { let cookies: [String: String] }
        let result: InstagramLogin = try await client.request("POST", path: "/v1/login/cookies", body: JSONEncoder().encode(Request(cookies: cookies)))
        InstagramCDNLoader.register(result.avatarURL)
        return result
    }
    private func query(_ cursor: String?) -> String {
        guard let cursor, !cursor.isEmpty else { return "" }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        return "?cursor=" + (cursor.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")
    }
    func inbox(cursor: String? = nil, requests: Bool = false) async throws -> InstagramInboxPage {
        let suffix = requests ? (cursor == nil ? "?folder=PENDING" : "?folder=PENDING&" + String(query(cursor).dropFirst())) : query(cursor)
        let page: InstagramInboxPage = try await client.get("/v1/instagram/inbox" + suffix)
        for thread in page.threads {
            InstagramCDNLoader.register(thread.avatarURL)
            for member in thread.avatarMembers ?? [] { InstagramCDNLoader.register(member.avatarURL) }
        }
        return page
    }
    func messages(_ id: String, cursor: String? = nil, refresh: Bool = false) async throws -> InstagramMessagePage {
        var suffix = query(cursor)
        if refresh && cursor == nil {
            suffix = "?refresh=1"
        }
        let page: InstagramMessagePage = try await client.get("/v1/instagram/threads/\(client.encodedPathSegment(id))/messages" + suffix)
        for message in page.messages {
            if let attachment = message.replyTo?.attachment {
                InstagramCDNLoader.register(attachment.url)
                if let preview = attachment.previewURL { InstagramCDNLoader.register(preview) }
            }
            for attachment in message.attachments {
                if attachment.kind != "link" { InstagramCDNLoader.register(attachment.url) }
                if let preview = attachment.previewURL { InstagramCDNLoader.register(preview) }
            }
        }
        return page
    }
    func send(_ body: String, thread: String, requestID: String, replyTo: String? = nil, forwardFrom: String? = nil, forwardOwn: Bool = false, mentions: [MessageMention]? = nil) async throws -> InstagramSendResult {
        struct Request: Encodable { let requestID: String; let body: String; let replyTo: String?; let forwardFrom: String?; let forwardOwn: Bool; let mentions: [MessageMention]? }
        let result: InstagramSendResult = try await client.request("POST", path: "/v1/instagram/threads/\(client.encodedPathSegment(thread))/send",
                                                       body: JSONEncoder().encode(Request(requestID: requestID, body: body, replyTo: replyTo, forwardFrom: forwardFrom, forwardOwn: forwardOwn, mentions: mentions?.isEmpty == false ? mentions : nil)))
        return result
    }
    func unreadCount() async throws -> Int {
        struct Result: Decodable { let count: Int }
        let result: Result = try await client.get("/v1/instagram/unread")
        return result.count
    }
    func read(_ thread: String, message: String, timestamp: Int64) async throws {
        struct Request: Encodable { let messageID: String; let timestamp: Int64 }
        struct Result: Decodable { let state: String }
        let _: Result = try await client.request("POST", path: "/v1/instagram/threads/\(client.encodedPathSegment(thread))/read",
                                                  body: JSONEncoder().encode(Request(messageID: message, timestamp: timestamp)))
    }
    func mute(_ thread: String, muted: Bool) async throws {
        struct Request: Encodable { let muted: Bool }
        struct Result: Decodable { let muted: Bool }
        let _: Result = try await client.request("POST", path: "/v1/instagram/threads/\(client.encodedPathSegment(thread))/mute",
                                                  body: JSONEncoder().encode(Request(muted: muted)))
    }
    func pin(_ thread: String, pinned: Bool) async throws {
        struct Request: Encodable { let pinned: Bool }
        struct Result: Decodable { let pinned: Bool }
        let _: Result = try await client.request("POST", path: "/v1/instagram/threads/\(client.encodedPathSegment(thread))/pin",
            body: JSONEncoder().encode(Request(pinned: pinned)))
    }
    func typing(_ thread: String) async throws -> Bool {
        struct Result: Decodable { let typing: Bool }
        let result: Result = try await client.get("/v1/instagram/threads/\(client.encodedPathSegment(thread))/typing")
        return result.typing
    }
    func setTyping(_ thread: String, typing: Bool) async throws {
        struct Request: Encodable { let typing: Bool }
        struct Result: Decodable { let typing: Bool }
        let _: Result = try await client.request("POST", path: "/v1/instagram/threads/\(client.encodedPathSegment(thread))/typing",
            body: JSONEncoder().encode(Request(typing: typing)))
    }
    func members(_ thread: String) async throws -> [ThreadParticipant] {
        let members: [ThreadParticipant] = try await client.get("/v1/instagram/threads/\(client.encodedPathSegment(thread))/members")
        for member in members { InstagramCDNLoader.register(member.avatarURL) }
        return members
    }
    func stickers() async throws -> [InstagramStickerSection] {
        let sections: [InstagramStickerSection] = try await client.get("/v1/instagram/stickers")
        for section in sections { for item in section.items { InstagramCDNLoader.register(item.url) } }
        return sections
    }
    func sendSticker(_ sticker: String, thread: String, requestID: String, replyTo: String? = nil) async throws -> String {
        struct Request: Encodable { let stickerID: String; let requestID: String; let replyTo: String? }
        struct Result: Decodable { let state: String }
        let result: Result = try await client.request("POST", path: "/v1/instagram/threads/\(client.encodedPathSegment(thread))/sticker",
            body: JSONEncoder().encode(Request(stickerID: sticker, requestID: requestID, replyTo: replyTo)))
        return result.state
    }
    func accept(_ thread: String) async throws {
        struct Result: Decodable { let state: String }
        let _: Result = try await client.request("POST", path: "/v1/instagram/threads/\(client.encodedPathSegment(thread))/accept", body: Data("{}".utf8))
    }
    func delete(_ thread: String) async throws {
        struct Result: Decodable { let state: String }
        let _: Result = try await client.request("POST", path: "/v1/instagram/threads/\(client.encodedPathSegment(thread))/delete", body: Data("{}".utf8))
    }
    func block(_ thread: String, blocked: Bool) async throws {
        struct Request: Encodable { let blocked: Bool }
        struct Result: Decodable { let blocked: Bool }
        let _: Result = try await client.request("POST", path: "/v1/instagram/threads/\(client.encodedPathSegment(thread))/block",
            body: JSONEncoder().encode(Request(blocked: blocked)))
    }
    func profileURL(_ thread: String) async throws -> URL {
        struct Result: Decodable { let url: URL }
        let result: Result = try await client.get("/v1/instagram/threads/\(client.encodedPathSegment(thread))/profile")
        return result.url
    }
    func manageGroup(_ thread: String, action: String, target: String) async throws {
        struct Request: Encodable { let action: String; let target: String }
        struct Result: Decodable { let state: String }
        let _: Result = try await client.request("POST", path: "/v1/instagram/threads/\(client.encodedPathSegment(thread))/members",
            body: JSONEncoder().encode(Request(action: action, target: target)))
    }
    func action(_ action: String, thread: String, message: String, text: String = "") async throws {
        struct Request: Encodable { let action: String; let messageID: String; let text: String }
        struct Result: Decodable { let state: String }
        let _: Result = try await client.request("POST", path: "/v1/instagram/threads/\(client.encodedPathSegment(thread))/action",
            body: JSONEncoder().encode(Request(action: action, messageID: message, text: text)))
    }
    func forwardMedia(source: String, target: String, attachment: String, own: Bool, requestID: String) async throws -> String {
        struct Request: Encodable { let requestID: String; let source: String; let attachment: String; let own: Bool }
        struct Result: Decodable { let state: String }
        let result: Result = try await client.request("POST", path: "/v1/instagram/threads/\(client.encodedPathSegment(target))/forward-media",
            body: JSONEncoder().encode(Request(requestID: requestID, source: source, attachment: attachment, own: own)))
        return result.state
    }
    func sendMedia(_ data: Data, filename: String, mime: String, thread: String, requestID: String, replyTo: String? = nil) async throws -> String {
        struct Request: Encodable { let requestID: String; let filename: String; let mime: String; let data: Data; let replyTo: String? }
        struct Result: Decodable { let state: String }
        let result: Result = try await client.request("POST", path: "/v1/instagram/threads/\(client.encodedPathSegment(thread))/media",
            body: JSONEncoder().encode(Request(requestID: requestID, filename: filename, mime: mime, data: data, replyTo: replyTo)))
        return result.state
    }
    func search(_ query: String) async throws -> [InstagramUser] {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        let users: [InstagramUser] = try await client.get("/v1/instagram/search?q=" + (query.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""))
        for user in users { InstagramCDNLoader.register(user.avatarURL) }
        return users
    }
    func resolve(_ user: String) async throws -> String {
        struct Result: Decodable { let threadID: String }
        let result: Result = try await client.request("POST", path: "/v1/instagram/resolve/\(client.encodedPathSegment(user))", body: Data("{}".utf8))
        return result.threadID
    }
    func createGroup(_ users: [String]) async throws -> String {
        struct Request: Encodable { let userIDs: [String] }
        struct Result: Decodable { let threadID: String }
        let result: Result = try await client.request("POST", path: "/v1/instagram/groups",
            body: JSONEncoder().encode(Request(userIDs: users)))
        return result.threadID
    }
    func cookies() async throws -> [String: String] {
        struct Result: Decodable { let cookies: [String: String] }
        let result: Result = try await client.get("/v1/instagram/session")
        return result.cookies
    }
    func revision() async throws -> Int64 {
        struct Result: Decodable { let revision: Int64 }
        let result: Result = try await client.get("/v1/instagram/revision")
        return result.revision
    }
    func status() async throws -> String {
        struct Result: Decodable { let status: String }
        let result: Result = try await client.get("/v1/instagram/status")
        return result.status
    }
    func outbox() async throws -> [UncertainSend] { try await client.get("/v1/instagram/outbox") }
    func resolveSend(_ id: String, delivered: Bool) async throws {
        struct Request: Encodable { let delivered: Bool }
        struct Result: Decodable { let state: String }
        let _: Result = try await client.request("POST", path: "/v1/instagram/outbox/\(client.encodedPathSegment(id))/resolve",
            body: JSONEncoder().encode(Request(delivered: delivered)))
    }
}
