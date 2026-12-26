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
            fallbackBody: "Sent an attachment",
            platformPrefix: "Messenger"
        )
        #expect(group.title == "Messenger • Mới xem Mordekaiser trên tiktok")
        #expect(group.subtitle == "To 8==========D~")
        #expect(group.body == "nhà nào chả cao")

        let deduped = NotificationManager.resolveMessageContent(
            threadTitle: "Nhóm Dev",
            senderName: "An",
            isGroup: true,
            body: "An: Xin chào",
            fallbackBody: "Tin nhắn mới",
            platformPrefix: "Zalo",
            formatGroupSubtitle: { "Đến \($0)" }
        )
        #expect(deduped.title == "Zalo • An")
        #expect(deduped.subtitle == "Đến Nhóm Dev")
        #expect(deduped.body == "Xin chào")

        let zaloDirect = NotificationManager.resolveMessageContent(
            threadTitle: "Nguyễn Quỳnh Nga",
            senderName: "Nguyễn Quỳnh Nga",
            isGroup: false,
            body: "Tuần trc e vẽ 7 luồng",
            fallbackBody: "Tin nhắn mới",
            platformPrefix: "Zalo"
        )
        #expect(zaloDirect.title == "Zalo • Nguyễn Quỳnh Nga")
        #expect(zaloDirect.subtitle == "")
        #expect(zaloDirect.body == "Tuần trc e vẽ 7 luồng")

        let instagramDirect = NotificationManager.resolveMessageContent(
            threadTitle: "Bình",
            senderName: "Bình Nguyễn",
            isGroup: false,
            body: "",
            fallbackBody: "Sent an attachment",
            platformPrefix: "Instagram"
        )
        #expect(instagramDirect.title == "Instagram • Bình")
        #expect(instagramDirect.subtitle == "")
        #expect(instagramDirect.body == "Sent an attachment")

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
