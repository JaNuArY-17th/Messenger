struct MessageStream {
    enum Outcome { case ignore, recover, apply([ChatMessage]) }
    private var session: String?
    private var threadID: String?
    private var revision = 0
    private var window: [String: ChatMessage] = [:]
    private var retired = Set<String>()

    mutating func consume(_ payload: BridgePayload, thread: String, rows: [ChatMessage]) -> Outcome {
        guard let token = payload.messageSession, let next = payload.revision else {
            return payload.event == .messages ? .apply(rows) : .recover
        }
        if retired.contains(token) || (session == token && next <= revision) { return .ignore }
        if payload.event == .messageDelta {
            guard token == session, thread == threadID, next == revision + 1,
                  let order = payload.messageOrder, Set(order).count == order.count else { return .recover }
            var updated = window
            for row in rows { updated[row.id] = row }
            let values = order.compactMap { updated[$0] }
            guard values.count == order.count else { return .recover }
            window = Dictionary(uniqueKeysWithValues: values.map { ($0.id, $0) })
            revision = next
            return .apply(values)
        }
        if let session, session != token { retired.insert(session) }
        session = token
        threadID = thread
        revision = next
        window = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        return .apply(rows)
    }
}
