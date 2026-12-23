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
    let memberCount: Int?
    let id: String
    let title: String
    let avatarURL: String
    let snippet: String
    let lastMessageOutgoing: Bool?
    let lastSenderName: String?
    let updatedAt: Int64
    let unread: Bool
    let isGroup: Bool
    let muted: Bool
    let pinned: Bool
    var conversation: Conversation {
        Conversation(id: id, href: "", title: title, snippet: snippet,
                     timestampText: InstagramDates.inbox(updatedAt),
                     avatarURL: avatarURL.isEmpty ? nil : avatarURL, avatarMembers: isGroup ? members : nil,
                     memberCount: isGroup ? memberCount : nil,
                     isUnread: unread, isMuted: muted,
                     lastActivityTimestampMs: updatedAt,
                     lastMessageOutgoing: lastMessageOutgoing ?? false, lastSenderName: lastSenderName)
    }
}
struct ZaloMessage: Decodable, Sendable {
    let id: String
    let senderID: String
    let senderName: String
    let senderAvatarURL: String?
    let body: String
    let timestamp: Int64
    let outgoing: Bool
    let attachments: [MessageAttachment]
    let replyTo: ReplyPreview?
    let reactions: [ZaloReactionSummary]?
    let poll: PollContent?
    let mentions: [MessageMention]?
    func message(previous: Int64?) -> Message {
        let dates = InstagramDates.message(timestamp, previous: previous)
        let displayBody = attachments.contains { $0.kind == "link" && $0.title == body } ? "" : body
        let mappedReactions = (reactions ?? []).map {
            MessageReaction(emoji: $0.emoji, count: $0.count, actorIDs: $0.userIDs ?? [])
        }
        let avatar = (senderAvatarURL?.isEmpty == false) ? senderAvatarURL : nil
        return Message(id: id, senderName: outgoing ? "You" : senderName, senderID: senderID, senderAvatarURL: avatar,
                       isOutgoing: outgoing, text: displayBody, timestampText: dates.time,
                       timestampMs: timestamp > 0 ? timestamp : nil, sectionTimestamp: dates.section,
                       attachments: attachments, reactions: mappedReactions, replyTo: replyTo, poll: poll, mentions: mentions ?? [])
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
    let typing: [String]?
}
struct ZaloReactionSummary: Decodable, Sendable {
    let emoji: String
    let count: Int
    let me: Bool
    let userIDs: [String]?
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
    func startPhoneSyncV2() async throws -> ZaloPhoneSyncV2StartResult {
        try await client.request("POST", path: "/v1/zalo/phone-sync/v2/start", body: Data("{}".utf8))
    }
    func phoneSyncV2Status() async throws -> ZaloPhoneSyncV2Status {
        try await client.get("/v1/zalo/phone-sync/v2/status")
    }
    func cancelPhoneSyncV2() async throws {
        let _: BackendMutationResult = try await client.request("POST", path: "/v1/zalo/phone-sync/v2/cancel", body: Data("{}".utf8))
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
    func react(thread: String, messageID: String, emoji: String) async throws {
        struct Request: Encodable { let messageID: String; let emoji: String }
        let _: BackendMutationResult = try await client.request("POST", path: "/v1/zalo/react/" + client.encodedPathSegment(thread),
            body: JSONEncoder().encode(Request(messageID: messageID, emoji: emoji)))
    }
    func unsend(thread: String, messageID: String) async throws {
        struct Request: Encodable { let messageID: String }
        let _: BackendMutationResult = try await client.request("POST", path: "/v1/zalo/unsend/" + client.encodedPathSegment(thread),
            body: JSONEncoder().encode(Request(messageID: messageID)))
    }
    func deleteForMe(thread: String, messageID: String) async throws {
        struct Request: Encodable { let messageID: String }
        let _: BackendMutationResult = try await client.request("POST", path: "/v1/zalo/delete/" + client.encodedPathSegment(thread),
            body: JSONEncoder().encode(Request(messageID: messageID)))
    }
    func sendTyping(thread: String) async {
        let _: BackendMutationResult? = try? await client.request("POST", path: "/v1/zalo/typing/" + client.encodedPathSegment(thread), body: Data("{}".utf8))
    }
    func forward(fromThread: String, messageID: String, toThreads: [String]) async throws -> Int {
        struct Request: Encodable { let fromThread: String; let messageID: String; let toThreads: [String] }
        struct Response: Decodable { let succeeded: Int }
        let res: Response = try await client.request("POST", path: "/v1/zalo/forward",
            body: JSONEncoder().encode(Request(fromThread: fromThread, messageID: messageID, toThreads: toThreads)))
        return res.succeeded
    }
    func createGroup(name: String, members: [String]) async throws -> String? {
        struct Request: Encodable { let name: String; let members: [String] }
        struct Response: Decodable { let groupId: String? }
        let res: Response = try await client.request("POST", path: "/v1/zalo/groups",
            body: JSONEncoder().encode(Request(name: name, members: members)))
        return res.groupId
    }
    func manageGroupMembers(groupID: String, action: String, members: [String]) async throws {
        struct Request: Encodable { let action: String; let members: [String] }
        let _: BackendMutationResult = try await client.request("POST", path: "/v1/zalo/groups/" + client.encodedPathSegment(groupID) + "/members",
            body: JSONEncoder().encode(Request(action: action, members: members)))
    }
    func renameGroup(groupID: String, name: String) async throws {
        struct Request: Encodable { let name: String }
        let _: BackendMutationResult = try await client.request("PUT", path: "/v1/zalo/groups/" + client.encodedPathSegment(groupID) + "/name",
            body: JSONEncoder().encode(Request(name: name)))
    }
    func createPoll(groupID: String, question: String, options: [String]) async throws {
        struct Request: Encodable { let question: String; let options: [String] }
        let _: BackendMutationResult = try await client.request("POST", path: "/v1/zalo/groups/" + client.encodedPathSegment(groupID) + "/polls",
            body: JSONEncoder().encode(Request(question: question, options: options)))
    }
    func votePoll(pollID: Int, optionIDs: [Int]) async throws {
        struct Request: Encodable { let optionIDs: [Int] }
        let _: BackendMutationResult = try await client.request("POST", path: "/v1/zalo/polls/\(pollID)/vote",
            body: JSONEncoder().encode(Request(optionIDs: optionIDs)))
    }
    func searchHistory(_ query: String, threadID: String? = nil) async throws -> [ZaloSearchHit] {
        var path = "/v1/zalo/messages/search?q=" + client.encodedPathSegment(query)
        if let threadID, !threadID.isEmpty {
            path += "&thread=" + client.encodedPathSegment(threadID)
        }
        return try await client.get(path)
    }
    func importBackup(path: String, key: String) async throws -> ZaloBackupResult {
        struct Request: Encodable { let path: String; let key: String }
        return try await client.request("POST", path: "/v1/zalo/backup/import",
            body: JSONEncoder().encode(Request(path: path, key: key)))
    }
    func stickerPacks() async throws -> [StickerPack] {
        try await client.get("/v1/zalo/stickers/packs")
    }
    func stickerPack(_ id: String) async throws -> [PackSticker] {
        try await client.get("/v1/zalo/stickers/packs/" + client.encodedPathSegment(id))
    }
    func recentStickers() async throws -> [StickerItem] {
        try await client.get("/v1/zalo/stickers/recent")
    }
    func searchStickers(_ query: String) async throws -> StickerSearchResult {
        try await client.get("/v1/zalo/stickers?q=" + client.encodedPathSegment(query))
    }
    func sendSticker(thread: String, id: Int, cateID: Int, type: Int, url: String?, spriteURL: String?, totalFrames: Int?, frameDurationMs: Int?) async throws -> ZaloSend {
        struct Request: Encodable {
            let id: Int; let cateID: Int; let type: Int
            let url: String?; let spriteURL: String?; let totalFrames: Int?; let frameDurationMs: Int?
        }
        return try await client.request("POST", path: "/v1/zalo/stickers/send/" + client.encodedPathSegment(thread),
            body: JSONEncoder().encode(Request(id: id, cateID: cateID, type: type, url: url, spriteURL: spriteURL, totalFrames: totalFrames, frameDurationMs: frameDurationMs)))
    }
    func sendPhoto(thread: String, filePath: String, caption: String) async throws -> ZaloSend {
        struct Request: Encodable { let filePath: String; let caption: String }
        return try await client.request("POST", path: "/v1/zalo/threads/" + client.encodedPathSegment(thread) + "/photos",
            body: JSONEncoder().encode(Request(filePath: filePath, caption: caption)))
    }
    func lookupPhone(_ phone: String) async throws -> ZaloPhoneLookupResult {
        try await client.get("/v1/zalo/lookup-phone?phone=" + client.encodedPathSegment(phone))
    }
    func friendRequests() async throws -> ZaloFriendRequestsResult {
        try await client.get("/v1/zalo/friend-requests")
    }
    func friendAction(userID: String, action: String) async throws {
        let _: BackendMutationResult = try await client.request(
            "POST",
            path: "/v1/zalo/friends/\(client.encodedPathSegment(userID))/\(client.encodedPathSegment(action))",
            body: Data("{}".utf8)
        )
    }
    func setThreadUnread(threadID: String, unread: Bool) async throws {
        struct Request: Encodable { let unread: Bool }
        let _: BackendMutationResult = try await client.request(
            "POST",
            path: "/v1/zalo/threads/\(client.encodedPathSegment(threadID))/unread",
            body: JSONEncoder().encode(Request(unread: unread))
        )
    }
    func deleteThread(threadID: String) async throws {
        let _: BackendMutationResult = try await client.request(
            "DELETE",
            path: "/v1/zalo/threads/\(client.encodedPathSegment(threadID))",
            body: Data("{}".utf8)
        )
    }
    func groupLinkDetail(groupID: String) async throws -> ZaloGroupLinkResult {
        try await client.get("/v1/zalo/groups/\(client.encodedPathSegment(groupID))/link")
    }
    func enableGroupLink(groupID: String) async throws -> ZaloGroupLinkResult {
        try await client.request("POST", path: "/v1/zalo/groups/\(client.encodedPathSegment(groupID))/link", body: Data("{}".utf8))
    }
    func disableGroupLink(groupID: String) async throws {
        let _: BackendMutationResult = try await client.request("DELETE", path: "/v1/zalo/groups/\(client.encodedPathSegment(groupID))/link", body: Data("{}".utf8))
    }
    func createGroupNote(groupID: String, title: String, pin: Bool) async throws {
        struct Request: Encodable { let title: String; let pin: Bool }
        let _: BackendMutationResult = try await client.request(
            "POST",
            path: "/v1/zalo/groups/\(client.encodedPathSegment(groupID))/notes",
            body: JSONEncoder().encode(Request(title: title, pin: pin))
        )
    }
}

struct ZaloPhoneLookupResult: Decodable, Sendable {
    let uid: String?
    let displayName: String?
    let zaloName: String?
    let avatar: String?
    let phoneNumber: String?
}
struct ZaloFriendRequestUser: Decodable, Identifiable, Sendable {
    let userId: String?
    let displayName: String?
    let zaloName: String?
    let avatar: String?
    var id: String { userId ?? UUID().uuidString }
}
struct ZaloFriendRequestsResult: Decodable, Sendable {
    let sent: [ZaloFriendRequestUser]?
    let received: [ZaloFriendRequestUser]?
    let partial: Bool?
}
struct ZaloGroupLinkResult: Decodable, Sendable {
    let link: String?
    let enabled: Int?
}

struct ZaloSearchHit: Decodable, Sendable {
    let threadID: String
    let messageID: String
    let senderName: String
    let body: String
    let timestamp: Int64
}
struct ZaloBackupResult: Decodable, Sendable {
    let state: String
    let imported: Int
    let skipped: Int
}

struct ZaloPhoneSyncStatus: Decodable, Sendable {
    let state: String
    let imported: Int?
    let skipped: Int?
    var entriesTotal: Int? = nil
    var entriesMatched: Int? = nil
    var detail: String? = nil
    var active: Bool { ["requesting", "awaiting_confirmation", "transferring"].contains(state) }
}
struct ZaloPhoneSyncV2StartResult: Decodable, Sendable {
    let state: String
    let requests: Int
    let partitions: Int?
    let skipped: Int?
}
struct ZaloPhoneSyncV2RequestState: Decodable, Sendable {
    let syncID: String
    let ussidx: Int
    let batches: Int
    let imported: Int
    let partitions: Int
    let lastSeen: Bool
}
struct ZaloPhoneSyncV2Status: Decodable, Sendable {
    let requests: [ZaloPhoneSyncV2RequestState]
}
struct ZaloConnectionStatus: Decodable, Sendable {
    let state: String
    let syncState: String?
    let phoneSync: ZaloPhoneSyncStatus?
}
