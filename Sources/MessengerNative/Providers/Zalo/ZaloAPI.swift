import Foundation

enum ZaloError: LocalizedError {
    case unsupported, loginFailed, uncertain
    var errorDescription: String? {
        switch self {
        case .unsupported: "This action is unavailable for Zalo."
        case .loginFailed: "Zalo sign-in failed. Please try again."
        case .uncertain: "Delivery could not be confirmed. Check the conversation before sending again."
        }
    }
}

struct ZaloLogin: Decodable, Sendable {
    let state: String
    let userID: String
    let name: String
    let avatarURL: String
    let image: String
}
struct ZaloThread: Decodable, Sendable {
    let members: [ConversationAvatarMember]?
    let id: String
    let title: String
    let avatarURL: String
    let snippet: String
    let updatedAt: Int64
    let unread: Bool
    let isGroup: Bool
    let muted: Bool
    let pinned: Bool
    var conversation: Conversation {
        Conversation(id: id, href: "", title: title, snippet: snippet,
                     timestampText: InstagramDates.inbox(updatedAt),
                     avatarURL: avatarURL.isEmpty ? nil : avatarURL, avatarMembers: isGroup ? members : nil,
                     isUnread: unread, isMuted: muted,
                     lastActivityTimestampMs: updatedAt)
    }
}
struct ZaloMessage: Decodable, Sendable {
    let id: String
    let senderID: String
    let senderName: String
    let body: String
    let timestamp: Int64
    let outgoing: Bool
    let attachments: [MessageAttachment]
    let replyTo: ReplyPreview?
    func message(previous: Int64?) -> Message {
        let dates = InstagramDates.message(timestamp, previous: previous)
        return Message(id: id, senderName: outgoing ? "You" : senderName, senderID: senderID,
                       isOutgoing: outgoing, text: body, timestampText: dates.time,
                       timestampMs: timestamp > 0 ? timestamp : nil, sectionTimestamp: dates.section, attachments: attachments, replyTo: replyTo)
    }
    static func ordered(_ rows: [Self]) -> [Message] {
        var previous: Int64?
        return rows.reversed().map { row in
            defer { previous = row.timestamp }
            return row.message(previous: previous)
        }
    }
}
struct ZaloPage: Decodable, Sendable {
    let messages: [ZaloMessage]
    let hasMore: Bool
    let hasMoreRemote: Bool?
    let historyState: String?
}
struct ZaloUser: Decodable, Sendable { let userID: String; let title: String; let avatarURL: String }
struct ZaloSend: Decodable, Sendable { let state: String; let messageID: String }
struct ZaloAPI: Sendable {
    let client: BackendAPIClient
    @MainActor init(path: String, account: String? = nil) {
        client = BackendAPIClient(socketPath: path, accountID: account)
    }
    func startQR() async throws {
        let _: BackendMutationResult = try await client.request("POST", path: "/v1/login/qr", body: Data("{}".utf8))
    }
    func status() async throws -> ZaloLogin { try await client.get("/v1/login/status") }
    func restore() async throws -> ZaloLogin {
        try await client.request("POST", path: "/v1/login/restore", body: Data("{}".utf8))
    }
    func logout() async {
        let _: BackendMutationResult? = try? await client.request("POST", path: "/v1/logout", body: Data("{}".utf8))
    }
    func inbox() async throws -> [ZaloThread] {
        let rows: [ZaloThread] = try await client.get("/v1/zalo/inbox")
        for row in rows {
            ZaloMediaLoader.shared.register(row.avatarURL, client: client)
            for member in row.members ?? [] { ZaloMediaLoader.shared.register(member.avatarURL, client: client) }
        }
        return rows
    }
    func history(_ id: String, before: Int64 = 0, beforeID: String = "") async throws -> String {
        struct Request: Encodable { let before: Int64; let beforeID: String }
        struct Result: Decodable { let state: String }
        let result: Result = try await client.request("POST", path: "/v1/zalo/history/" + client.encodedPathSegment(id),
            body: JSONEncoder().encode(Request(before: before, beforeID: beforeID)))
        return result.state
    }
    func messages(_ id: String, before: Int64? = nil, beforeID: String? = nil, fetchRemote: Bool = false) async throws -> ZaloPage {
        var path = "/v1/zalo/messages/" + client.encodedPathSegment(id)
        var params: [String] = []
        if let before, let beforeID {
            params.append("before=\(before)")
            params.append("beforeID=" + client.encodedPathSegment(beforeID))
        }
        if fetchRemote {
            params.append("fetchRemote=1")
        }
        if !params.isEmpty {
            path += "?" + params.joined(separator: "&")
        }
        let page: ZaloPage = try await client.get(path)
        for message in page.messages {
            for attachment in message.attachments { ZaloMediaLoader.shared.register(attachment.url, fallback: attachment.previewURL, client: client) }
        }
        return page
    }
    func search(_ query: String) async throws -> [ZaloUser] {
        let users: [ZaloUser] = try await client.get("/v1/zalo/search?q=" + client.encodedPathSegment(query))
        for user in users { ZaloMediaLoader.shared.register(user.avatarURL, client: client) }
        return users
    }
    func send(_ body: String, thread: String, requestID: String, replyTo: String? = nil, mentions: [MessageMention]? = nil) async throws -> ZaloSend {
        struct Request: Encodable { let requestID: String; let body: String; let replyTo: String?; let mentions: [MessageMention]? }
        return try await client.request("POST", path: "/v1/zalo/send/" + client.encodedPathSegment(thread),
                                        body: JSONEncoder().encode(Request(requestID: requestID, body: body, replyTo: replyTo, mentions: mentions?.isEmpty == false ? mentions : nil)))
    }
    func members(_ thread: String) async throws -> [ThreadParticipant] {
        let members: [ThreadParticipant] = try await client.get("/v1/zalo/threads/\(client.encodedPathSegment(thread))/members")
        for member in members { ZaloMediaLoader.shared.register(member.avatarURL, client: client) }
        return members
    }
    func read(_ id: String) async throws {
        let _: BackendMutationResult = try await client.request("POST", path: "/v1/zalo/read/" + client.encodedPathSegment(id), body: Data("{}".utf8))
    }
    func revision() async throws -> Int64 {
        struct Result: Decodable { let revision: Int64 }
        let result: Result = try await client.get("/v1/zalo/revision")
        return result.revision
    }
    func sync() async throws {
        let _: BackendMutationResult = try await client.request("POST", path: "/v1/zalo/sync", body: Data("{}".utf8))
    }
    func startPhoneSync() async throws -> ZaloPhoneSyncStatus {
        try await client.request("POST", path: "/v1/zalo/phone-sync", body: Data("{}".utf8))
    }
    func cancelPhoneSync() async throws {
        let _: ZaloPhoneSyncStatus = try await client.request("POST", path: "/v1/zalo/phone-sync/cancel", body: Data("{}".utf8))
    }
    func connectionStatus() async throws -> ZaloConnectionStatus {
        try await client.get("/v1/zalo/status")
    }
    func flags(_ id: String, muted: Bool? = nil, pinned: Bool? = nil) async throws {
        struct Request: Encodable { let muted: Bool?; let pinned: Bool? }
        let _: BackendMutationResult = try await client.request("POST", path: "/v1/zalo/flags/" + client.encodedPathSegment(id),
            body: JSONEncoder().encode(Request(muted: muted, pinned: pinned)))
    }
    func outbox() async throws -> [UncertainSend] { try await client.get("/v1/zalo/outbox") }
    func resolve(_ id: String, delivered: Bool) async throws {
        struct Request: Encodable { let delivered: Bool }
        let _: BackendMutationResult = try await client.request("POST", path: "/v1/zalo/outbox/" + client.encodedPathSegment(id),
            body: JSONEncoder().encode(Request(delivered: delivered)))
    }
}

struct ZaloPhoneSyncStatus: Decodable, Sendable {
    let state: String
    let imported: Int?
    let skipped: Int?
    var active: Bool { ["requesting", "awaiting_confirmation", "transferring"].contains(state) }
}
struct ZaloConnectionStatus: Decodable, Sendable {
    let state: String
    let syncState: String?
    let phoneSync: ZaloPhoneSyncStatus?
}
