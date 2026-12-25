import Foundation

enum ZaloNotificationCandidates {
    static func newMessages(previous: [Conversation], current: [Conversation], now: Date = Date()) -> [Conversation] {
        guard !previous.isEmpty else { return [] }
        let old = Dictionary(previous.map { ($0.id, $0.lastActivityTimestampMs ?? 0) }, uniquingKeysWith: max)
        let nowMs = Int64(now.timeIntervalSince1970 * 1000)
        return current.filter { thread in
            guard thread.isUnread, !thread.isMuted, !thread.lastMessageOutgoing,
                  let timestamp = thread.lastActivityTimestampMs, timestamp > 0,
                  timestamp <= nowMs + 30_000, timestamp >= nowMs - 300_000 else { return false }
            return timestamp > (old[thread.id] ?? 0)
        }
    }
}
