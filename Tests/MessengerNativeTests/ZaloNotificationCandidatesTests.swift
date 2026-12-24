import Foundation
import Testing
@testable import MessengerNative

struct ZaloNotificationCandidatesTests {
    @Test func onlyNotifiesFreshIncomingUnmutedMessages() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let ms: Int64 = 1_700_000_000_000
        func thread(_ id: String, _ timestamp: Int64, muted: Bool = false, outgoing: Bool = false, unread: Bool = true) -> Conversation {
            Conversation(id: id, href: "", title: id, snippet: "hello", timestampText: "",
                         isUnread: unread, isMuted: muted, lastActivityTimestampMs: timestamp, lastMessageOutgoing: outgoing)
        }
        let old = [thread("a", ms - 5000), thread("b", ms - 1000)]
        let fresh = [thread("a", ms), thread("b", ms - 1000), thread("muted", ms, muted: true),
                     thread("sent", ms, outgoing: true), thread("read", ms, unread: false),
                     thread("history", ms - 600_000), thread("new", ms)]
        #expect(ZaloNotificationCandidates.newMessages(previous: [], current: fresh, now: now).isEmpty)
        #expect(ZaloNotificationCandidates.newMessages(previous: old, current: fresh, now: now).map(\.id) == ["a", "new"])
        #expect(ZaloNotificationCandidates.newMessages(previous: fresh, current: fresh, now: now).isEmpty)
    }
}
