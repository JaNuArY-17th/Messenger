import Foundation

struct WhatsAppAPI: Sendable {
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
        "/v1/whatsapp/threads/\(client.encodedPathSegment(id))"
    }

    private func groupPath(_ id: String) -> String {
        "/v1/whatsapp/groups/\(client.encodedPathSegment(id))"
    }

    private func newsletterPath(_ id: String) -> String {
        "/v1/whatsapp/newsletters/\(client.encodedPathSegment(id))"
    }

    func mediaURL(threadId: String, messageId: String) -> String {
        "/v1/whatsapp/threads/\(client.encodedPathSegment(threadId))/media/\(client.encodedPathSegment(messageId))"
    }

    func downloadMedia(threadId: String, messageId: String) async throws -> Data {
        try await WhatsAppMediaLoader.fetchMedia(
            socketPath: client.socketPath,
            accountID: client.accountID,
            threadId: threadId,
            messageId: messageId
        )
    }

    // MARK: - Public Health & Auth

    func health() async throws -> WhatsAppHealth {
        try await client.get("/v1/health")
    }

    func status() async throws -> WhatsAppStatus {
        try await client.get("/v1/whatsapp/status")
    }

    func startQRAuth() async throws -> WhatsAppQRStart {
        try await client.request("POST", path: "/v1/whatsapp/auth/qr/start", body: Data("{}".utf8))
    }

    func pollQRAuth() async throws -> WhatsAppStatus {
        try await client.request("POST", path: "/v1/whatsapp/auth/qr/poll", body: Data("{}".utf8))
    }

    func pairPhone(phone: String, showPushNotification: Bool? = true) async throws -> WhatsAppPairPhoneResponse {
        struct Request: Encodable {
            let phone: String
            let showPushNotification: Bool?
        }
        return try await client.request(
            "POST",
            path: "/v1/whatsapp/auth/pair-phone",
            body: try encode(Request(phone: phone, showPushNotification: showPushNotification))
        )
    }

    func cancelAuth() async throws -> WhatsAppCancelAuthResponse {
        try await client.request("POST", path: "/v1/whatsapp/auth/cancel", body: Data("{}".utf8))
    }

    func logout() async throws {
        struct Empty: Decodable {}
        let _: Empty = try await client.request("POST", path: "/v1/logout", body: Data("{}".utf8))
    }

    // MARK: - Revision, Inbox, Search, History Sync

    func revision() async throws -> Int64 {
        let res: WhatsAppRevision = try await client.get("/v1/whatsapp/revision")
        return res.revision
    }

    func inbox(
        filter: String? = "all",
        labelId: String? = nil,
        limit: Int = 50,
        cursor: String? = nil
    ) async throws -> WhatsAppInboxPage {
        let q = queryString([
            ("filter", filter),
            ("labelId", labelId),
            ("limit", String(limit)),
            ("cursor", cursor)
        ])
        return try await client.get("/v1/whatsapp/inbox" + q)
    }

    func search(query: String, limit: Int = 30) async throws -> WhatsAppSearchResult {
        let q = queryString([("q", query), ("limit", String(limit))])
        return try await client.get("/v1/whatsapp/search" + q)
    }

    func syncStatus() async throws -> WhatsAppHistorySync {
        try await client.get("/v1/whatsapp/sync-status")
    }

    func requestOlderHistory(
        threadId: String,
        oldestMessageId: String? = nil,
        oldestMessageTimestamp: Int64? = nil,
        fromMe: Bool = false,
        count: Int = 50
    ) async throws {
        struct Request: Encodable {
            let threadId: String
            let oldestMessageId: String?
            let oldestMessageTimestamp: Int64?
            let fromMe: Bool
            let count: Int
        }
        struct Empty: Decodable {}
        let _: Empty = try await client.request(
            "POST",
            path: "/v1/whatsapp/history/request",
            body: try encode(Request(
                threadId: threadId,
                oldestMessageId: oldestMessageId,
                oldestMessageTimestamp: oldestMessageTimestamp,
                fromMe: fromMe,
                count: count
            ))
        )
    }

    func refreshAvatars(jids: [String] = []) async throws {
        struct Request: Encodable { let jids: [String] }
        struct Empty: Decodable {}
        let _: Empty = try await client.request(
            "POST",
            path: "/v1/whatsapp/avatars/refresh",
            body: try encode(Request(jids: jids))
        )
    }

    // MARK: - Messages & Actions

    func messages(
        threadId: String,
        limit: Int = 50,
        beforeId: String? = nil,
        beforeTs: Int64? = nil,
        afterId: String? = nil
    ) async throws -> WhatsAppMessagePage {
        let q = queryString([
            ("limit", String(limit)),
            ("beforeId", beforeId),
            ("beforeTs", beforeTs.map(String.init)),
            ("afterId", afterId)
        ])
        return try await client.get(threadPath(threadId) + "/messages" + q)
    }

    struct SendRequest: Encodable, Sendable {
        var text: String?
        var replyToId: String?
        var mentions: [String]?
        var viewOnce: Bool?
        var ephemeralSeconds: Int?
        var mediaType: String?
        var mediaBase64: String?
        var mimeType: String?
        var fileName: String?
        var caption: String?
        var isVoiceNote: Bool?
        var isVideoNote: Bool?
        var location: WhatsAppLocation?
        var contacts: [WhatsAppContactCard]?
        var event: WhatsAppEventPayload?
    }

    func sendMessage(threadId: String, request: SendRequest) async throws -> WhatsAppMessage {
        try await client.request("POST", path: threadPath(threadId) + "/send", body: try encode(request))
    }

    func editMessage(threadId: String, messageId: String, text: String) async throws -> WhatsAppMessage {
        struct Request: Encodable { let text: String }
        return try await client.request(
            "POST",
            path: threadPath(threadId) + "/messages/\(client.encodedPathSegment(messageId))/edit",
            body: try encode(Request(text: text))
        )
    }

    func deleteMessage(threadId: String, messageId: String, forEveryone: Bool = true) async throws {
        struct Empty: Decodable {}
        let q = queryString([("forEveryone", forEveryone ? "true" : "false")])
        let _: Empty = try await client.request(
            "DELETE",
            path: threadPath(threadId) + "/messages/\(client.encodedPathSegment(messageId))" + q,
            body: nil
        )
    }

    func react(threadId: String, messageId: String, emoji: String) async throws {
        struct Request: Encodable { let emoji: String }
        struct Empty: Decodable {}
        let _: Empty = try await client.request(
            "POST",
            path: threadPath(threadId) + "/messages/\(client.encodedPathSegment(messageId))/react",
            body: try encode(Request(emoji: emoji))
        )
    }

    func star(threadId: String, messageId: String, starred: Bool) async throws {
        struct Request: Encodable { let starred: Bool }
        struct Empty: Decodable {}
        let _: Empty = try await client.request(
            "POST",
            path: threadPath(threadId) + "/messages/\(client.encodedPathSegment(messageId))/star",
            body: try encode(Request(starred: starred))
        )
    }

    func keep(threadId: String, messageId: String, keep: Bool) async throws {
        struct Request: Encodable { let keep: Bool }
        struct Empty: Decodable {}
        let _: Empty = try await client.request(
            "POST",
            path: threadPath(threadId) + "/messages/\(client.encodedPathSegment(messageId))/keep",
            body: try encode(Request(keep: keep))
        )
    }

    func revealViewOnce(threadId: String, messageId: String) async throws -> WhatsAppViewOnceRevealResponse {
        try await client.request(
            "POST",
            path: threadPath(threadId) + "/messages/\(client.encodedPathSegment(messageId))/view-once/reveal",
            body: Data("{}".utf8)
        )
    }

    func receipts(threadId: String, messageId: String) async throws -> [WhatsAppMessageReceipt] {
        let res: WhatsAppReceiptsResponse = try await client.get(
            threadPath(threadId) + "/messages/\(client.encodedPathSegment(messageId))/receipts"
        )
        return res.receipts
    }

    func forward(toThreadId: String, fromThreadId: String, messageIds: [String]) async throws {
        struct Request: Encodable {
            let fromThreadId: String
            let messageIds: [String]
        }
        struct Empty: Decodable {}
        let _: Empty = try await client.request(
            "POST",
            path: threadPath(toThreadId) + "/forward",
            body: try encode(Request(fromThreadId: fromThreadId, messageIds: messageIds))
        )
    }

    func markRead(threadId: String, messageIds: [String]? = nil, played: Bool? = nil) async throws {
        struct Request: Encodable {
            let messageIds: [String]?
            let played: Bool?
        }
        struct Empty: Decodable {}
        let _: Empty = try await client.request(
            "POST",
            path: threadPath(threadId) + "/read",
            body: try encode(Request(messageIds: messageIds, played: played))
        )
    }

    func typing(threadId: String, typing: Bool, media: String? = nil) async throws {
        struct Request: Encodable {
            let typing: Bool
            let media: String?
        }
        struct Empty: Decodable {}
        let _: Empty = try await client.request(
            "POST",
            path: threadPath(threadId) + "/typing",
            body: try encode(Request(typing: typing, media: media))
        )
    }

    // MARK: - Thread Management & Profile

    func mute(threadId: String, muted: Bool, durationSeconds: Int? = nil) async throws {
        struct Request: Encodable {
            let muted: Bool
            let durationSeconds: Int?
        }
        struct Empty: Decodable {}
        let _: Empty = try await client.request(
            "POST",
            path: threadPath(threadId) + "/mute",
            body: try encode(Request(muted: muted, durationSeconds: durationSeconds))
        )
    }

    func pinThread(threadId: String, pinned: Bool) async throws {
        struct Request: Encodable { let pinned: Bool }
        struct Empty: Decodable {}
        let _: Empty = try await client.request(
            "POST",
            path: threadPath(threadId) + "/pin",
            body: try encode(Request(pinned: pinned))
        )
    }

    func archive(threadId: String, archived: Bool) async throws {
        struct Request: Encodable { let archived: Bool }
        struct Empty: Decodable {}
        let _: Empty = try await client.request(
            "POST",
            path: threadPath(threadId) + "/archive",
            body: try encode(Request(archived: archived))
        )
    }

    func setUnread(threadId: String, unread: Bool) async throws {
        struct Request: Encodable { let unread: Bool }
        struct Empty: Decodable {}
        let _: Empty = try await client.request(
            "POST",
            path: threadPath(threadId) + "/unread",
            body: try encode(Request(unread: unread))
        )
    }

    func deleteThread(threadId: String) async throws {
        struct Empty: Decodable {}
        let _: Empty = try await client.request("POST", path: threadPath(threadId) + "/delete", body: Data("{}".utf8))
    }

    func setLabel(threadId: String, labelId: String, labeled: Bool) async throws {
        struct Request: Encodable {
            let labelId: String
            let labeled: Bool
        }
        struct Empty: Decodable {}
        let _: Empty = try await client.request(
            "POST",
            path: threadPath(threadId) + "/label",
            body: try encode(Request(labelId: labelId, labeled: labeled))
        )
    }

    func members(threadId: String) async throws -> [WhatsAppMember] {
        let res: WhatsAppMembersResponse = try await client.get(threadPath(threadId) + "/members")
        return res.members
    }

    func profile(threadId: String) async throws -> WhatsAppProfileInfo {
        try await client.get(threadPath(threadId) + "/profile")
    }

    // MARK: - Disappearing Messages & Starred

    func setDisappearing(threadId: String, seconds: Int) async throws -> WhatsAppDisappearingResponse {
        struct Request: Encodable { let seconds: Int }
        return try await client.request(
            "PUT",
            path: threadPath(threadId) + "/disappearing",
            body: try encode(Request(seconds: seconds))
        )
    }

    func defaultDisappearing() async throws -> Int {
        let res: WhatsAppDisappearingResponse = try await client.get("/v1/whatsapp/settings/disappearing")
        return res.seconds
    }

    func setDefaultDisappearing(seconds: Int) async throws -> Int {
        struct Request: Encodable { let seconds: Int }
        let res: WhatsAppDisappearingResponse = try await client.request(
            "PUT",
            path: "/v1/whatsapp/settings/disappearing",
            body: try encode(Request(seconds: seconds))
        )
        return res.seconds
    }

    func starred(limit: Int = 50) async throws -> [WhatsAppMessage] {
        let q = queryString([("limit", String(limit))])
        let res: WhatsAppStarredResponse = try await client.get("/v1/whatsapp/starred" + q)
        return res.messages
    }

    // MARK: - Polls

    func createPoll(threadId: String, question: String, options: [String], selectableCount: Int = 1) async throws -> WhatsAppMessage {
        struct Request: Encodable {
            let question: String
            let options: [String]
            let selectableCount: Int
        }
        return try await client.request(
            "POST",
            path: threadPath(threadId) + "/polls",
            body: try encode(Request(question: question, options: options, selectableCount: selectableCount))
        )
    }

    func votePoll(threadId: String, messageId: String, selectedOptions: [String]) async throws {
        struct Request: Encodable { let selectedOptions: [String] }
        struct Empty: Decodable {}
        let _: Empty = try await client.request(
            "POST",
            path: threadPath(threadId) + "/messages/\(client.encodedPathSegment(messageId))/poll-vote",
            body: try encode(Request(selectedOptions: selectedOptions))
        )
    }

    // MARK: - Group Admin & Safety Controls

    func createGroup(name: String, participants: [String]) async throws -> WhatsAppThread {
        struct Request: Encodable {
            let name: String
            let participants: [String]
        }
        return try await client.request("POST", path: "/v1/whatsapp/groups", body: try encode(Request(name: name, participants: participants)))
    }

    func setGroupTopic(groupId: String, topic: String) async throws {
        struct Request: Encodable { let topic: String }
        struct Empty: Decodable {}
        let _: Empty = try await client.request("PUT", path: groupPath(groupId) + "/topic", body: try encode(Request(topic: topic)))
    }

    func updateGroupSettings(groupId: String, settings: WhatsAppGroupSettings) async throws {
        struct Empty: Decodable {}
        let _: Empty = try await client.request("PUT", path: groupPath(groupId) + "/settings", body: try encode(settings))
    }

    func inviteLink(groupId: String) async throws -> WhatsAppInviteLinkResponse {
        try await client.get(groupPath(groupId) + "/invite-link")
    }

    func revokeInviteLink(groupId: String) async throws -> WhatsAppInviteLinkResponse {
        try await client.request("POST", path: groupPath(groupId) + "/invite-link/revoke", body: Data("{}".utf8))
    }

    func joinGroup(inviteLinkOrCode: String) async throws -> WhatsAppThread {
        struct Request: Encodable { let inviteLinkOrCode: String }
        return try await client.request("POST", path: "/v1/whatsapp/groups/join", body: try encode(Request(inviteLinkOrCode: inviteLinkOrCode)))
    }

    func joinRequests(groupId: String) async throws -> [WhatsAppJoinRequest] {
        let res: WhatsAppJoinRequestsResponse = try await client.get(groupPath(groupId) + "/requests")
        return res.requests
    }

    func decideJoinRequests(groupId: String, participants: [String], action: String) async throws {
        struct Request: Encodable {
            let participants: [String]
            let action: String
        }
        struct Empty: Decodable {}
        let _: Empty = try await client.request(
            "POST",
            path: groupPath(groupId) + "/requests/decision",
            body: try encode(Request(participants: participants, action: action))
        )
    }

    func updateParticipants(groupId: String, participants: [String], action: String) async throws {
        struct Request: Encodable {
            let participants: [String]
            let action: String
        }
        struct Empty: Decodable {}
        let _: Empty = try await client.request(
            "POST",
            path: groupPath(groupId) + "/participants",
            body: try encode(Request(participants: participants, action: action))
        )
    }

    func leaveGroup(groupId: String) async throws {
        struct Empty: Decodable {}
        let _: Empty = try await client.request("POST", path: groupPath(groupId) + "/leave", body: Data("{}".utf8))
    }

    // MARK: - Communities

    func communities() async throws -> [WhatsAppCommunity] {
        let res: WhatsAppCommunitiesResponse = try await client.get("/v1/whatsapp/communities")
        return res.communities
    }

    func communitySubgroups(communityId: String) async throws -> [WhatsAppCommunitySubgroup] {
        let res: WhatsAppSubgroupsResponse = try await client.get(
            "/v1/whatsapp/communities/\(client.encodedPathSegment(communityId))/subgroups"
        )
        return res.subgroups
    }

    // MARK: - Newsletters

    func newsletters() async throws -> [WhatsAppNewsletter] {
        let res: WhatsAppNewslettersResponse = try await client.get("/v1/whatsapp/newsletters")
        return res.newsletters
    }

    func followNewsletter(id: String) async throws {
        struct Empty: Decodable {}
        let _: Empty = try await client.request("POST", path: newsletterPath(id) + "/follow", body: Data("{}".utf8))
    }

    func unfollowNewsletter(id: String) async throws {
        struct Empty: Decodable {}
        let _: Empty = try await client.request("POST", path: newsletterPath(id) + "/unfollow", body: Data("{}".utf8))
    }

    func muteNewsletter(id: String, muted: Bool) async throws {
        struct Request: Encodable { let muted: Bool }
        struct Empty: Decodable {}
        let _: Empty = try await client.request("POST", path: newsletterPath(id) + "/mute", body: try encode(Request(muted: muted)))
    }

    func newsletterMessages(id: String, limit: Int = 30, beforeServerId: Int? = nil) async throws -> [WhatsAppMessage] {
        let q = queryString([
            ("limit", String(limit)),
            ("beforeServerId", beforeServerId.map(String.init))
        ])
        let res: WhatsAppNewsletterMessagesResponse = try await client.get(newsletterPath(id) + "/messages" + q)
        return res.messages
    }

    func reactNewsletter(id: String, messageId: String, emoji: String, serverId: Int) async throws {
        struct Request: Encodable {
            let emoji: String
            let serverId: Int
        }
        struct Empty: Decodable {}
        let _: Empty = try await client.request(
            "POST",
            path: newsletterPath(id) + "/messages/\(client.encodedPathSegment(messageId))/react",
            body: try encode(Request(emoji: emoji, serverId: serverId))
        )
    }

    // MARK: - Status / Stories & Broadcasts

    func statusUpdates() async throws -> [WhatsAppStatusUpdate] {
        let res: WhatsAppStatusUpdatesResponse = try await client.get("/v1/whatsapp/status-updates")
        return res.updates
    }

    func postStatusUpdate(
        text: String? = nil,
        backgroundHex: String? = nil,
        mediaBase64: String? = nil,
        mimeType: String? = nil
    ) async throws -> WhatsAppStatusUpdate {
        struct Request: Encodable {
            let text: String?
            let backgroundHex: String?
            let mediaBase64: String?
            let mimeType: String?
        }
        return try await client.request(
            "POST",
            path: "/v1/whatsapp/status-updates",
            body: try encode(Request(text: text, backgroundHex: backgroundHex, mediaBase64: mediaBase64, mimeType: mimeType))
        )
    }

    func broadcasts() async throws -> [WhatsAppThread] {
        let res: WhatsAppBroadcastsResponse = try await client.get("/v1/whatsapp/broadcasts")
        return res.broadcasts
    }

    // MARK: - Privacy, Blocklist, Presence, Lookup, Identity, Labels

    func privacy() async throws -> WhatsAppPrivacySettings {
        try await client.get("/v1/whatsapp/privacy")
    }

    func updatePrivacy(_ settings: WhatsAppPrivacySettings) async throws -> WhatsAppPrivacySettings {
        try await client.request("PUT", path: "/v1/whatsapp/privacy", body: try encode(settings))
    }

    func updatePrivacy(key: String, value: String) async throws -> WhatsAppPrivacySettings {
        try await client.request("PUT", path: "/v1/whatsapp/privacy", body: try encode([key: value]))
    }

    func blocklist() async throws -> [String] {
        let res: WhatsAppBlocklistResponse = try await client.get("/v1/whatsapp/blocklist")
        return res.jids
    }

    func updateBlocklist(jid: String, action: String) async throws {
        struct Request: Encodable {
            let jid: String
            let action: String
        }
        struct Empty: Decodable {}
        let _: Empty = try await client.request("POST", path: "/v1/whatsapp/blocklist", body: try encode(Request(jid: jid, action: action)))
    }

    func setPresence(available: Bool) async throws {
        struct Request: Encodable { let available: Bool }
        struct Empty: Decodable {}
        let _: Empty = try await client.request("POST", path: "/v1/whatsapp/presence", body: try encode(Request(available: available)))
    }

    func subscribePresence(jid: String) async throws {
        struct Request: Encodable { let jid: String }
        struct Empty: Decodable {}
        let _: Empty = try await client.request("POST", path: "/v1/whatsapp/presence/subscribe", body: try encode(Request(jid: jid)))
    }

    func checkNumbers(_ phones: [String]) async throws -> [WhatsAppNumberCheckResult] {
        struct Request: Encodable { let phones: [String] }
        let res: WhatsAppCheckNumbersResponse = try await client.request(
            "POST",
            path: "/v1/whatsapp/check-numbers",
            body: try encode(Request(phones: phones))
        )
        return res.results
    }

    func resolveIdentity(jid: String) async throws -> WhatsAppResolvedIdentity {
        let q = queryString([("jid", jid)])
        return try await client.get("/v1/whatsapp/identity/resolve" + q)
    }

    func devices() async throws -> [WhatsAppDevice] {
        let res: WhatsAppDevicesResponse = try await client.get("/v1/whatsapp/identity/devices")
        return res.devices
    }

    func labels() async throws -> [WhatsAppLabel] {
        let res: WhatsAppLabelsResponse = try await client.get("/v1/whatsapp/labels")
        return res.labels
    }
}
