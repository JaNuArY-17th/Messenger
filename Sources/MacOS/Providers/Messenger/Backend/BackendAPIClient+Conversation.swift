import Foundation

extension BackendAPIClient {
    func forwardTargets(messageID: String, query: String) async throws -> [ForwardTarget] {
        let allowed = CharacterSet.urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&=+#"))
        let encoded = query.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
        return try await get("/v1/messages/\(encodedPathSegment(messageID))/forward-targets?q=\(encoded)")
    }

    func forwardMessage(messageID: String, targetThreadID: String, requestID: String) async throws -> String {
        struct Request: Encodable { let clientRequestID: String; let targetThreadID: String }
        struct Response: Decodable { let state: String }
        let body = try JSONEncoder().encode(Request(clientRequestID: requestID, targetThreadID: targetThreadID))
        let result: Response = try await request("POST", path: "/v1/messages/\(encodedPathSegment(messageID))/forward", body: body)
        return result.state
    }

    func messages(threadID: String, before: Int64? = nil, beforeMessageID: String? = nil, around: Int64? = nil, aroundMessageID: String? = nil, limit: Int = 50, fetchRemote: Bool = false) async throws -> BackendMessagesPage {
        guard (1...100).contains(limit) else { throw BackendTransportError.invalidResponse }
        let encodedThreadID = encodedPathSegment(threadID)
        guard !encodedThreadID.isEmpty else { throw BackendTransportError.requestFailed }
        var path = "/v1/threads/\(encodedThreadID)/messages?limit=\(limit)"
        if let before { path += "&before=\(before)" }
        if let beforeMessageID {
            let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
            path += "&beforeID=\(beforeMessageID.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")"
        }
        if let around { path += "&around=\(around)" }
        if let aroundMessageID {
            let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
            path += "&aroundID=\(aroundMessageID.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")"
        }
        if fetchRemote { path += "&fetchRemote=1" }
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
        let encodedThreadID = encodedPathSegment(threadID)
        guard !encodedThreadID.isEmpty else { throw BackendTransportError.requestFailed }
        let payload = try JSONEncoder().encode(HistoryRequest(beforeMessageID: beforeMessageID ?? ""))
        return try await request(
            "POST",
            path: "/v1/threads/\(encodedThreadID)/history",
            body: payload
        )
    }

    @discardableResult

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

    func events(after cursor: Int64, limit: Int = 250) async throws -> BackendSyncEventBatch {
        guard limit > 0 && limit <= 1000 else { throw BackendTransportError.invalidResponse }
        return try await get("/v1/events?after=\(max(cursor, 0))&limit=\(limit)&wait=20")
    }

    func currentEventCursor() async throws -> Int64 {
        let result: BackendEventCursor = try await get("/v1/events/cursor")
        return result.cursor
    }

    func outboxState(requestID: String) async throws -> String {
        let encoded = requestID.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        let result: BackendOutboxState = try await get("/v1/outbox/\(encoded)")
        return result.state
    }

    func uncertainSends() async throws -> [UncertainSend] {
        try await get("/v1/outbox/uncertain")
    }

    func confirmSendWasDelivered(_ requestID: String) async throws {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        let encoded = requestID.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
        let _: BackendMutationResult = try await request("POST", path: "/v1/outbox/\(encoded)/confirm-sent", body: Data("{}".utf8))
    }

    func sendText(threadID: String, clientRequestID: String, body: String, replyToMessageID: String? = nil, mentions: [MessageMention]? = nil) async throws -> BackendSendResult {
        let payload = try JSONEncoder().encode(SendTextRequest(
            clientRequestID: clientRequestID,
            threadID: threadID,
            body: body,
            replyToMessageID: replyToMessageID,
            mentions: mentions?.isEmpty == false ? mentions : nil
        ))
        return try await request("POST", path: "/v1/messages", body: payload)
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
}
