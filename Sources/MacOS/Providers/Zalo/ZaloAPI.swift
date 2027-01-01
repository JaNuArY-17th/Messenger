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
    let error: String?
}
struct ZaloThread: Decodable, Sendable {
    let hiddenLocal: Bool?
    let category: String?
    let priority: Int?
    let categories: [ZaloCategory]?
    let isStranger: Bool?
    let members: [ConversationAvatarMember]?
    let memberCount: Int?
    let id: String
    let title: String
    let avatarURL: String
    let snippet: String
    let lastMessageOutgoing: Bool?
    let lastSenderName: String?
    let lastMessageKind: String?
    let lastAttachmentName: String?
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
                     lastMessageOutgoing: lastMessageOutgoing ?? false, lastSenderName: lastSenderName,
                     lastMessageKind: lastMessageKind, lastAttachmentName: lastAttachmentName)
    }
}
struct ZaloCategory: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var name: String
    var color: String
    var position: Int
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
    let readReceipts: [MessageReadReceipt]?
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
                       attachments: attachments, reactions: mappedReactions, replyTo: replyTo,
                       readReceipts: readReceipts ?? [], poll: poll, mentions: mentions ?? [])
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
    func startPasswordLogin(phone: String, password: String, iso: String) async throws {
        struct Request: Encodable { let phone: String; let password: String; let iso: String }
        let _: BackendMutationResult = try await client.request("POST", path: "/v1/login/password",
            body: JSONEncoder().encode(Request(phone: phone, password: password, iso: iso)))
    }
    func status() async throws -> ZaloLogin { try await client.get("/v1/login/status") }
    func restore() async throws -> ZaloLogin {
        try await client.request("POST", path: "/v1/login/restore", body: Data("{}".utf8))
    }
    func logout(wipeLocalData: Bool = false) async throws {
        struct Request: Encodable { let wipeLocalData: Bool }
        let _: BackendMutationResult = try await client.request("POST", path: "/v1/logout",
            body: JSONEncoder().encode(Request(wipeLocalData: wipeLocalData)))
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
            if let attachment = message.replyTo?.attachment {
                ZaloMediaLoader.shared.register(attachment.url, fallback: attachment.previewURL, client: client)
                if let sprite = attachment.playableURL { ZaloMediaLoader.shared.register(sprite, client: client) }
                ZaloMediaLoader.shared.registerImportedFile(attachment.url, client: client)
                if let preview = attachment.previewURL { ZaloMediaLoader.shared.registerImportedFile(preview, client: client) }
            }
            for attachment in message.attachments {
                ZaloMediaLoader.shared.register(attachment.url, fallback: attachment.previewURL, client: client)
                if attachment.kind == "sticker", let spriteURL = attachment.playableURL {
                    ZaloMediaLoader.shared.register(spriteURL, client: client)
                }
                ZaloMediaLoader.shared.registerImportedFile(attachment.url, client: client)
                if let preview = attachment.previewURL {
                    ZaloMediaLoader.shared.registerImportedFile(preview, client: client)
                }
            }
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
    private struct EmptyDecodableResponse: Decodable {}
    func createPoll(groupID: String, question: String, options: [String]) async throws {
        struct Request: Encodable { let question: String; let options: [String] }
        let _: EmptyDecodableResponse = try await client.request("POST", path: "/v1/zalo/groups/" + client.encodedPathSegment(groupID) + "/polls",
            body: JSONEncoder().encode(Request(question: question, options: options)))
    }
    func votePoll(pollID: Int, optionIDs: [Int]) async throws {
        struct Request: Encodable { let optionIDs: [Int] }
        let _: EmptyDecodableResponse = try await client.request("POST", path: "/v1/zalo/polls/\(pollID)/vote",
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
    func importLegacyHistory(path: String, account: String, pc: Bool = false, key: String = "") async throws -> ZaloBackupResult {
        struct Request: Encodable { let path: String; let confirmAccount: String; let format: String; let key: String }
        return try await client.request("POST", path: "/v1/zalo/backup/import-legacy",
            body: JSONEncoder().encode(Request(path: path, confirmAccount: account, format: pc ? "zalo-pc" : "", key: key)))
    }
    func backupImportStatus(_ id: String? = nil) async throws -> ZaloBackupResult {
        let suffix = id.map { "/" + client.encodedPathSegment($0) } ?? ""
        return try await client.get("/v1/zalo/backup/import" + suffix)
    }
    func cancelBackupImport(_ id: String) async throws -> ZaloBackupResult {
        try await client.request("POST", path: "/v1/zalo/backup/import/" + client.encodedPathSegment(id) + "/cancel", body: Data("{}".utf8))
    }
    func stickerPacks() async throws -> [StickerPack] {
        let packs: [StickerPack] = try await client.get("/v1/zalo/stickers/packs")
        for pack in packs {
            if let iconURL = pack.iconURL { registerStickerMediaURL(iconURL) }
        }
        return packs
    }
    func stickerPack(_ id: String) async throws -> [PackSticker] {
        let items: [PackSticker] = try await client.get("/v1/zalo/stickers/packs/" + client.encodedPathSegment(id))
        for item in items { registerStickerMedia(item) }
        return items
    }
    func recentStickers() async throws -> [StickerItem] {
        let items: [StickerItem] = try await client.get("/v1/zalo/stickers/recent")
        for item in items { registerStickerMedia(item) }
        return items
    }
    func searchStickers(_ query: String) async throws -> StickerSearchResult {
        let result: StickerSearchResult = try await client.get("/v1/zalo/stickers?q=" + client.encodedPathSegment(query))
        for item in result.items { registerStickerMedia(item) }
        return result
    }
    func registerStickerMediaURL(_ rawURL: String) {
        ZaloMediaLoader.shared.register(rawURL, client: client)
    }
    func registerStickerMedia(_ item: PackSticker) {
        registerStickerMediaURL(item.url)
        if let spriteURL = item.spriteURL { registerStickerMediaURL(spriteURL) }
    }
    func registerStickerMedia(_ item: StickerItem) {
        if let url = item.url { registerStickerMediaURL(url) }
        if let spriteURL = item.spriteURL { registerStickerMediaURL(spriteURL) }
    }
    func sendSticker(thread: String, id: Int, cateID: Int, type: Int, url: String?, spriteURL: String?, totalFrames: Int?, frameDurationMs: Int?, replyTo: String? = nil) async throws -> ZaloSend {
        struct Request: Encodable {
            let id: Int; let cateID: Int; let type: Int
            let url: String?; let spriteURL: String?; let totalFrames: Int?; let frameDurationMs: Int?
            let replyTo: String?
        }
        return try await client.request("POST", path: "/v1/zalo/stickers/send/" + client.encodedPathSegment(thread),
            body: JSONEncoder().encode(Request(id: id, cateID: cateID, type: type, url: url, spriteURL: spriteURL, totalFrames: totalFrames, frameDurationMs: frameDurationMs, replyTo: replyTo)))
    }
    func sendCustomSticker(thread: String, filePath: String, width: Int, height: Int) async throws -> ZaloSend {
        struct Request: Encodable { let filePath: String; let width: Int; let height: Int }
        return try await client.request("POST", path: "/v1/zalo/stickers/custom/send/" + client.encodedPathSegment(thread),
            body: JSONEncoder().encode(Request(filePath: filePath, width: width, height: height)))
    }
    func sendPhoto(thread: String, filePath: String, caption: String) async throws -> ZaloSend {
        struct Request: Encodable { let filePath: String; let caption: String }
        return try await client.request("POST", path: "/v1/zalo/threads/" + client.encodedPathSegment(thread) + "/photos",
            body: JSONEncoder().encode(Request(filePath: filePath, caption: caption)))
    }
    func sendAttachment(thread: String, filePath: String) async throws -> ZaloSend {
        struct Request: Encodable { let filePath: String }
        return try await client.request("POST", path: "/v1/zalo/threads/" + client.encodedPathSegment(thread) + "/files",
            body: JSONEncoder().encode(Request(filePath: filePath)))
    }
    func lookupPhone(_ phone: String) async throws -> ZaloPhoneLookupResult {
        try await client.get("/v1/zalo/lookup-phone?phone=" + client.encodedPathSegment(phone))
    }
    func friendRequests() async throws -> ZaloFriendRequestsResult {
        try await client.get("/v1/zalo/friend-requests")
    }
    func groupInvitations() async throws -> ZaloDirectoryResponse {
        try await client.get("/v1/zalo/group-invitations")
    }
    func blockedContacts(page: Int) async throws -> ZaloDirectoryResponse {
        try await client.get("/v1/zalo/blocklist?page=\(page)")
    }
    func joinGroupInvitation(_ id: String) async throws {
        let _: BackendMutationResult = try await client.request("POST",
            path: "/v1/zalo/group-invitations/" + client.encodedPathSegment(id) + "/join", body: nil)
    }
    func rejectGroupInvitation(_ id: String, blockFuture: Bool = false) async throws {
        let suffix = blockFuture ? "?block=1" : ""
        let _: BackendMutationResult = try await client.request("DELETE",
            path: "/v1/zalo/group-invitations/" + client.encodedPathSegment(id) + suffix, body: nil)
    }
    func contacts(refresh: Bool = false) async throws -> [ZaloContactChoice] {
        let suffix = refresh ? "?refresh=1" : ""
        return try await client.get("/v1/zalo/friends" + suffix)
    }
    func groups(refresh: Bool = false) async throws -> [ZaloGroupDirectoryItem] {
        let suffix = refresh ? "?refresh=1" : ""
        return try await client.get("/v1/zalo/groups" + suffix)
    }
    func leaveGroup(groupID: String) async throws {
        let _: BackendMutationResult = try await client.request(
            "POST",
            path: "/v1/zalo/groups/" + client.encodedPathSegment(groupID) + "/leave",
            body: Data("{}".utf8)
        )
    }
    func sendContact(thread: String, contactID: String) async throws {
        struct Request: Encodable { let contactID: String }
        let _: BackendMutationResult = try await client.request("POST",
            path: "/v1/zalo/threads/" + client.encodedPathSegment(thread) + "/contact",
            body: JSONEncoder().encode(Request(contactID: contactID)))
    }
    func canModerate(thread: String) async throws -> Bool {
        struct Response: Decodable, Sendable { let allowed: Bool }
        let result: Response = try await client.get("/v1/zalo/threads/" + client.encodedPathSegment(thread) + "/moderation")
        return result.allowed
    }
    func deleteForGroup(thread: String, messageID: String) async throws {
        struct Request: Encodable { let messageID: String }
        let _: BackendMutationResult = try await client.request("POST",
            path: "/v1/zalo/threads/" + client.encodedPathSegment(thread) + "/moderation",
            body: JSONEncoder().encode(Request(messageID: messageID)))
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
        let _: String = try await client.request("DELETE", path: "/v1/zalo/groups/\(client.encodedPathSegment(groupID))/link", body: Data("{}".utf8))
    }
    func createGroupNote(groupID: String, title: String, pin: Bool) async throws {
        struct Request: Encodable { let title: String; let pin: Bool }
        let _: EmptyDecodableResponse = try await client.request(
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
    let message: String?
    let time: Int64?
    var id: String { userId ?? UUID().uuidString }
    var title: String {
        [displayName, zaloName, userId].compactMap { $0 }.first { !$0.isEmpty } ?? "Người dùng Zalo"
    }
}
struct ZaloContactChoice: Decodable, Identifiable, Sendable {
    let userID: String
    let title: String
    let avatarURL: String
    let phoneNumber: String?
    let categories: [ZaloCategory]?
    var id: String { userID }
}
struct ZaloGroupDirectoryItem: Decodable, Identifiable, Sendable {
    let groupID: String
    let name: String
    let avatarURL: String
    let memberCount: Int
    let updatedAt: Int64
    let isAdminOrCreator: Bool?
    let members: [ConversationAvatarMember]?
    let categories: [ZaloCategory]?
    var id: String { groupID }
    var title: String { name.isEmpty ? groupID : name }
}
struct ZaloDirectoryItem: Decodable, Identifiable, Sendable {
    let id: String
    let name: String
    let avatar: String
    var title: String { name.isEmpty ? id : name }
}
struct ZaloDirectoryResponse: Decodable, Sendable {
    let items: [ZaloDirectoryItem]
    let partial: Bool
}
struct ZaloFriendRequestsResult: Decodable, Sendable {
    let sent: [ZaloFriendRequestUser]?
    let received: [ZaloFriendRequestUser]?
    let recommendations: [ZaloFriendRequestUser]?
    let partial: Bool?
}
struct ZaloGroupLinkResult: Decodable, Sendable {
    let link: String?
    let enabled: Int?
}

struct ZaloSearchHit: Decodable, Sendable {
    let threadID: String
    let messageID: String
    let senderID: String?
    let senderName: String
    let senderAvatarURL: String?
    let body: String
    let timestamp: Int64
    let outgoing: Bool?
}
struct ZaloScheduledMessage: Decodable, Identifiable, Sendable {
    let id: String
    let threadID: String
    let body: String
    let sendAt: Int64
    let state: String
    let error: String?
}
struct ZaloReminder: Decodable, Identifiable, Sendable {
    let id: String
    let title: String
    let startTime: Int64
}
struct ZaloSavedMessage: Decodable, Identifiable, Sendable {
    let id: String
    let body: String
    let timestamp: Int64
    let starred: Bool
    let pinned: Bool
}
struct ZaloThreadPreferences: Decodable, Sendable {
    let category: String
    let priority: Int
    let wallpaper: String
    let hiddenLocal: Bool
    let draft: String
}
struct ZaloQuickMessage: Decodable, Identifiable, Sendable {
    struct Content: Decodable, Sendable { let title: String; let params: String? }
    struct Media: Decodable, Sendable {
        struct Item: Decodable, Sendable { let type: Int }
        let items: [Item]
    }
    let id: Int
    let keyword: String
    let type: Int
    let message: Content
    let media: Media?
}

struct ZaloLocalQuickReply: Codable, Identifiable, Sendable {
    var id: String
    var shortcut: String
    var text: String
}

struct ZaloLocalReminder: Codable, Identifiable, Sendable {
    var id: String
    var threadID: String
    var title: String
    var remindAt: Int64
    var completed: Bool
}

extension ZaloAPI {
    func categories() async throws -> [ZaloCategory] {
        try await client.get("/v1/zalo/categories")
    }
    func saveCategory(_ category: ZaloCategory) async throws -> ZaloCategory {
        let method = category.id.isEmpty ? "POST" : "PUT"
        let path = category.id.isEmpty ? "/v1/zalo/categories" : "/v1/zalo/categories/" + client.encodedPathSegment(category.id)
        return try await client.request(method, path: path, body: JSONEncoder().encode(category))
    }
    func deleteCategory(_ id: String) async throws {
        struct Result: Decodable { let state: String }
        let _: Result = try await client.request("DELETE", path: "/v1/zalo/categories/" + client.encodedPathSegment(id), body: nil)
    }
    func threadCategories(_ thread: String) async throws -> [ZaloCategory] {
        try await client.get("/v1/zalo/threads/" + client.encodedPathSegment(thread) + "/categories")
    }
    func setThreadCategories(_ thread: String, categoryIDs: [String]) async throws {
        struct Request: Encodable { let categoryIDs: [String] }
        // The backend returns the updated category list after a successful mutation.
        let _: [ZaloCategory] = try await client.request("PUT", path: "/v1/zalo/threads/" + client.encodedPathSegment(thread) + "/categories",
            body: JSONEncoder().encode(Request(categoryIDs: categoryIDs)))
    }
    func allLocalReminders() async throws -> [ZaloLocalReminder] {
        try await client.get("/v1/zalo/local-reminders")
    }
    func localReminders(thread: String) async throws -> [ZaloLocalReminder] {
        try await client.get("/v1/zalo/threads/" + client.encodedPathSegment(thread) + "/local-reminders")
    }
    func saveLocalReminder(_ item: ZaloLocalReminder) async throws -> ZaloLocalReminder {
        try await client.request("PUT", path: "/v1/zalo/local-reminders", body: JSONEncoder().encode(item))
    }
    func deleteLocalReminder(thread: String, id: String) async throws {
        struct Result: Decodable, Sendable { let state: String }
        let _: Result = try await client.request("DELETE", path: "/v1/zalo/threads/" + client.encodedPathSegment(thread) +
            "/local-reminders/" + client.encodedPathSegment(id), body: nil)
    }
    func localQuickReplies() async throws -> [ZaloLocalQuickReply] {
        try await client.get("/v1/zalo/quick-replies")
    }
    func saveLocalQuickReply(_ reply: ZaloLocalQuickReply) async throws -> ZaloLocalQuickReply {
        try await client.request("PUT", path: "/v1/zalo/quick-replies", body: JSONEncoder().encode(reply))
    }
    func deleteLocalQuickReply(_ id: String) async throws {
        struct Result: Decodable, Sendable { let state: String }
        let _: Result = try await client.request("DELETE", path: "/v1/zalo/quick-replies/" + client.encodedPathSegment(id), body: nil)
    }
}

extension ZaloAPI {
    func sqliteBackup(to url: URL, importing: Bool) async throws {
        struct Request: Encodable { let path: String }
        struct Response: Decodable, Sendable { let state: String }
        let _: Response = try await client.request(importing ? "PUT" : "POST", path: "/v1/zalo/data/sqlite-backup",
            body: JSONEncoder().encode(Request(path: url.path)))
    }
    func savedMessages(threadID: String) async throws -> [ZaloSavedMessage] {
        try await client.get("/v1/zalo/threads/" + client.encodedPathSegment(threadID) + "/saved")
    }
    func setMessageFlag(threadID: String, messageID: String, starred: Bool? = nil, pinned: Bool? = nil) async throws {
        struct Request: Encodable { let messageID: String; let starred: Bool?; let localPinned: Bool? }
        struct Response: Decodable, Sendable {}
        let _: Response = try await client.request("POST", path: "/v1/zalo/threads/" + client.encodedPathSegment(threadID) + "/flags/message",
            body: JSONEncoder().encode(Request(messageID: messageID, starred: starred, localPinned: pinned)))
    }
    func setWallpaper(_ id: String, value: String) async throws {
        struct Request: Encodable { let wallpaper: String }
        let _: BackendMutationResult = try await client.request("PUT", path: "/v1/zalo/threads/" + client.encodedPathSegment(id) + "/prefs",
            body: JSONEncoder().encode(Request(wallpaper: value)))
    }
    func setHiddenLocally(_ id: String, hidden: Bool) async throws {
        struct Request: Encodable { let hiddenLocal: Bool }
        let _: BackendMutationResult = try await client.request("PUT", path: "/v1/zalo/threads/" + client.encodedPathSegment(id) + "/prefs",
            body: JSONEncoder().encode(Request(hiddenLocal: hidden)))
    }
    struct StorageStats: Decodable, Sendable {
        let messages: Int
        let threads: Int
        let reactions: Int
        let importedMediaBytes: Int64?
        let importedMediaFiles: Int?
    }
    func storageStats() async throws -> StorageStats { try await client.get("/v1/zalo/data/storage") }
    func exportHistory(to url: URL) async throws {
        struct Request: Encodable { let path: String }
        let _: BackendMutationResult = try await client.request("POST", path: "/v1/zalo/data/export",
            body: JSONEncoder().encode(Request(path: url.path)))
    }
    func requestTwoFactor(enabled: Bool, otp: String? = nil) async throws {
        struct Request: Encodable { let enable: Bool; let submitOTP: Bool; let otp: String? }
        let _: BackendMutationResult = try await client.request("POST", path: "/v1/zalo/settings/2fa",
            body: JSONEncoder().encode(Request(enable: enabled, submitOTP: otp != nil, otp: otp)))
    }
    func privacySettings() async throws -> [String: Int] {
        try await client.get("/v1/zalo/settings")
    }
    func updatePrivacySetting(_ key: String, value: Int) async throws -> [String: Int] {
        struct Request: Encodable { let type: String; let value: Int }
        return try await client.request("PUT", path: "/v1/zalo/settings",
            body: JSONEncoder().encode(Request(type: key, value: value)))
    }
    func threadPreferences(_ id: String) async throws -> ZaloThreadPreferences {
        try await client.get("/v1/zalo/threads/" + client.encodedPathSegment(id) + "/prefs")
    }
    func updateThreadCategory(_ id: String, category: String, priority: Int) async throws {
        struct Request: Encodable { let category: String; let priority: Int }
        let _: BackendMutationResult = try await client.request("PUT", path: "/v1/zalo/threads/" + client.encodedPathSegment(id) + "/prefs",
            body: JSONEncoder().encode(Request(category: category, priority: priority)))
    }
    func reminders(threadID: String) async throws -> [ZaloReminder] {
        try await client.get("/v1/zalo/threads/" + client.encodedPathSegment(threadID) + "/reminders")
    }
    func createReminder(threadID: String, title: String, date: Date) async throws {
        struct Request: Encodable { let title: String; let emoji: String; let startTime: Int64 }
        struct Response: Decodable, Sendable {}
        let _: Response = try await client.request("POST", path: "/v1/zalo/threads/" + client.encodedPathSegment(threadID) + "/reminders",
            body: JSONEncoder().encode(Request(title: title, emoji: "📅", startTime: Int64(date.timeIntervalSince1970 * 1000))))
    }
    func removeReminder(threadID: String, id: String) async throws {
        let _: BackendMutationResult = try await client.request("DELETE", path: "/v1/zalo/threads/" + client.encodedPathSegment(threadID) + "/reminders/" + client.encodedPathSegment(id), body: nil)
    }
    func quickMessages() async throws -> [ZaloQuickMessage] {
        struct Response: Decodable, Sendable { let items: [ZaloQuickMessage] }
        let response: Response = try await client.get("/v1/zalo/quick-messages")
        return response.items
    }

    func sendQuickMedia(thread: String, id: Int) async throws -> (sent: Int, failed: Int) {
        struct Request: Encodable { let id: Int }
        struct Response: Decodable, Sendable { let sent: Int; let failed: Int }
        let response: Response = try await client.request("POST",
            path: "/v1/zalo/threads/" + client.encodedPathSegment(thread) + "/quick-media",
            body: JSONEncoder().encode(Request(id: id)))
        return (response.sent, response.failed)
    }
    func scheduledMessages() async throws -> [ZaloScheduledMessage] {
        try await client.get("/v1/zalo/scheduled")
    }
    func scheduleMessage(threadID: String, body: String, date: Date) async throws -> ZaloScheduledMessage {
        struct Request: Encodable { let threadID: String; let body: String; let sendAt: Int64 }
        return try await client.request("POST", path: "/v1/zalo/scheduled",
            body: JSONEncoder().encode(Request(threadID: threadID, body: body, sendAt: Int64(date.timeIntervalSince1970 * 1000))))
    }
    func cancelScheduledMessage(_ id: String) async throws {
        let _: BackendMutationResult = try await client.request("DELETE", path: "/v1/zalo/scheduled/" + client.encodedPathSegment(id), body: nil)
    }
}
struct ZaloBackupResult: Decodable, Sendable {
    let id: String
    let state: String
    let imported: Int
    let skipped: Int
    let mediaLinked: Int?
    let bytes: Int64?
    let total: Int64?
    let message: String?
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
