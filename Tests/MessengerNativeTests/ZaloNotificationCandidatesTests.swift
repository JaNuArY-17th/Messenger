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

    @Test @MainActor func deliversNotificationUnlessAppActiveAndThreadSelected() {
        #expect(NotificationManager.shouldDeliverMessageNotification(isAppActive: false, isSelectedThread: true))
        #expect(NotificationManager.shouldDeliverMessageNotification(isAppActive: false, isSelectedThread: false))
        #expect(NotificationManager.shouldDeliverMessageNotification(isAppActive: true, isSelectedThread: false))
        #expect(!NotificationManager.shouldDeliverMessageNotification(isAppActive: true, isSelectedThread: true))
    }

    @Test @MainActor func formatsGroupNotificationWithSenderAndSubtitle() {
        let group = NotificationManager.resolveMessageContent(
            threadTitle: "8==========D~",
            senderName: "Mới xem Mordekaiser trên tiktok",
            isGroup: true,
            body: "nhà nào chả cao",
            fallbackBody: "Sent an attachment"
        )
        #expect(group.title == "Mới xem Mordekaiser trên tiktok")
        #expect(group.subtitle == "To 8==========D~")
        #expect(group.body == "nhà nào chả cao")

        let deduped = NotificationManager.resolveMessageContent(
            threadTitle: "Nhóm Dev",
            senderName: "An",
            isGroup: true,
            body: "An: Xin chào",
            fallbackBody: "Tin nhắn mới",
            accountSuffix: "Zalo",
            formatGroupSubtitle: { "Đến \($0)" }
        )
        #expect(deduped.title == "An")
        #expect(deduped.subtitle == "Đến Nhóm Dev · Zalo")
        #expect(deduped.body == "Xin chào")

        let direct = NotificationManager.resolveMessageContent(
            threadTitle: "Bình",
            senderName: "Bình Nguyễn",
            isGroup: false,
            body: "",
            fallbackBody: "Sent an attachment"
        )
        #expect(direct.title == "Bình")
        #expect(direct.subtitle == "")
        #expect(direct.body == "Sent an attachment")
    }
}
