import Foundation

extension BackendAPIClient {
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

    func threads(folder: InboxFolder, ids: [String]) async throws -> [BackendThread] {
        guard !ids.isEmpty, ids.count <= 200,
              ids.allSatisfy({ Int64($0).map { $0 > 0 } ?? false }) else { return [] }
        let page: BackendThreadPage = try await get("/v1/threads/page?folder=\(folder.rawValue)&limit=200&ids=\(ids.joined(separator: ","))")
        return page.threads
    }

    func threadNicknames(threadID: String) async throws -> ThreadNicknames {
        try await get("/v1/threads/\(encodedPathSegment(threadID))/nicknames")
    }

    func refreshThreadNicknames(threadID: String) async throws -> Bool {
        struct Response: Decodable, Sendable { let changed: Bool }
        let result: Response = try await request("POST", path: "/v1/threads/\(encodedPathSegment(threadID))/nicknames/refresh", body: Data("{}".utf8))
        return result.changed
    }

    func setThreadNickname(threadID: String, contactID: String, nickname: String) async throws {
        struct Request: Encodable { let nickname: String }
        struct Response: Decodable, Sendable { let state: String; let nickname: String }
        let result: Response = try await request("PUT", path: "/v1/threads/\(encodedPathSegment(threadID))/nicknames/\(encodedPathSegment(contactID))",
            body: JSONEncoder().encode(Request(nickname: nickname)))
        guard result.state == "updated", result.nickname == nickname else { throw BackendTransportError.invalidResponse }
    }

    func setThreadEmoji(threadID: String, emoji: String) async throws {
        struct Request: Encodable { let emoji: String }
        struct Response: Decodable { let state: String; let emoji: String }
        let result: Response = try await request("PUT", path: "/v1/threads/\(encodedPathSegment(threadID))/emoji",
                                                 body: JSONEncoder().encode(Request(emoji: emoji)))
        guard result.state == "updated", result.emoji == emoji else { throw BackendTransportError.invalidResponse }
    }

    func refreshThreadEmoji(threadID: String) async throws -> ThreadEmojiResponse {
        try await request("POST", path: "/v1/threads/\(encodedPathSegment(threadID))/emoji/refresh", body: Data("{}".utf8))
    }

    func directPeer(threadID: String) async throws -> String {
        struct Peer: Decodable { let peerID: String }
        let peer: Peer = try await get("/v1/threads/\(encodedPathSegment(threadID))/peer")
        return peer.peerID
    }

    func setBlocked(threadID: String, blocked: Bool) async throws {
        struct Request: Encodable { let blocked: Bool }
        struct Response: Decodable { let blocked: Bool }
        let _: Response = try await request("POST", path: "/v1/threads/\(encodedPathSegment(threadID))/block",
                                            body: JSONEncoder().encode(Request(blocked: blocked)))
    }

    func searchThreads(_ query: String) async throws -> [ForwardTarget] {
        let allowed = CharacterSet.urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&=+#"))
        let encoded = query.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
        return try await get("/v1/search/threads?q=\(encoded)")
    }

    func searchMessagesInThread(threadID: String, query: String, limit: Int = 50) async throws -> [InThreadMessageMatch] {
        let allowed = CharacterSet.urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&=+#"))
        let encoded = query.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
        return try await get("/v1/threads/\(encodedPathSegment(threadID))/messages/search?q=\(encoded)&limit=\(limit)")
    }

    func searchUsers(_ query: String) async throws -> [BackendUserSearchResult] {
        let allowed = CharacterSet.urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&=+#"))
        let encoded = query.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
        return try await get("/v1/search/users?q=\(encoded)")
    }

    func fetchContacts(refresh: Bool = false) async throws -> MessengerContactsDirectory {
        try await get(refresh ? "/v1/contacts?refresh=1" : "/v1/contacts")
    }

    func openChat(userID: String) async throws -> String {
        let payload = try JSONEncoder().encode(OpenChatRequest(userID: userID))
        let response: OpenChatResult = try await request("POST", path: "/v1/chats", body: payload)
        return response.threadID
    }

    func markThreadRead(threadID: String) async throws -> Bool {
        let encodedThreadID = encodedPathSegment(threadID)
        guard !encodedThreadID.isEmpty else { throw BackendTransportError.requestFailed }
        let result: BackendMutationResult = try await request(
            "POST",
            path: "/v1/threads/\(encodedThreadID)/read",
            body: Data("{}".utf8)
        )
        return result.state == "read"
    }

    func setMuted(threadID: String, muted: Bool) async throws {
        let encodedThreadID = encodedPathSegment(threadID)
        guard !encodedThreadID.isEmpty else { throw BackendTransportError.requestFailed }
        let payload = try JSONEncoder().encode(MuteRequest(muted: muted))
        let _: BackendMuteResult = try await request(
            "POST",
            path: "/v1/threads/\(encodedThreadID)/mute",
            body: payload
        )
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
}

struct ThreadEmojiResponse: Decodable, Sendable {
    let customEmoji: String
    let customEmojiImageURL: String
    let theme: ConversationTheme?
}
