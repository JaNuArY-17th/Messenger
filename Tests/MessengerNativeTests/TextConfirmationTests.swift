import XCTest
@testable import MessengerNative

final class TextConfirmationTests: XCTestCase {
    func testRepeatedTextSettlesByRequestEvenWhenEchoArrivesFirst() {
        let pending = ["opt_text_a", "opt_text_b"].map {
            ChatMessage(id: $0, senderName: "You", isOutgoing: true, text: "hello",
                        isOptimistic: true, optimisticCreatedAt: Date(timeIntervalSinceNow: -20))
        }
        let echo = ChatMessage(id: "server_b", senderName: "You", isOutgoing: true, text: "hello")
        let page = MessengerStore.mergeLatestPage([echo], with: pending)
        let first = MessengerStore.confirmText(page, optimisticID: "opt_text_b", serverID: echo.id)
        XCTAssertEqual(first.map(\.id), ["server_b", "opt_text_a"])
        let second = MessengerStore.confirmText(first, optimisticID: "opt_text_a", serverID: "server_a")
        XCTAssertEqual(second.map(\.id), ["server_b", "server_a"])
        XCTAssertEqual(second.last?.deliveryStatus, "sent")
        XCTAssertFalse(second.contains(where: \.isOptimistic))
    }

    func testTimeoutSurvivesReloadAndLateConfirmation() {
        let unknown = ChatMessage(id: "uncertain_opt_text_a", senderName: "You", isOutgoing: true, text: "x")
        let page = MessengerStore.mergeLatestPage([], with: [unknown])
        XCTAssertEqual(page, [unknown])
        XCTAssertEqual(MessengerStore.confirmText(page, optimisticID: "opt_text_a", serverID: "ack").map(\.id), ["ack"])
    }

    func testReconcilerDoesNotRegressDeliveredStatusToSent() {
        let existing = [
            ChatMessage(id: "m1", senderName: "You", isOutgoing: true, text: "hi", timestampMs: 1000, deliveryStatus: "delivered")
        ]
        let staleIncoming = [
            ChatMessage(id: "m1", senderName: "You", isOutgoing: true, text: "hi", timestampMs: 1000, deliveryStatus: "sent")
        ]
        let merged = MessageReconciler.reconcileMessages(existing: existing, incoming: staleIncoming)
        XCTAssertEqual(merged.first?.deliveryStatus, "delivered")

        let windowed = MessageReconciler.mergeMessageWindow(existing: existing, incoming: staleIncoming)
        XCTAssertEqual(windowed.first?.deliveryStatus, "delivered")
    }

    func testInThreadSearchFormatting() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let twoWeeksAgo = Int64((now.timeIntervalSince1970 - 14 * 86400) * 1000)
        XCTAssertEqual(InThreadSearchFormatting.relativeTime(timestampMs: twoWeeksAgo, isVietnamese: true, now: now), "2 tuần")
        XCTAssertEqual(InThreadSearchFormatting.relativeTime(timestampMs: twoWeeksAgo, isVietnamese: false, now: now), "2w")

        let longBody = String(repeating: "abc ", count: 30) + "từ khóa mục tiêu " + String(repeating: "xyz ", count: 10)
        let snippet = InThreadSearchFormatting.snippet(body: longBody, query: "mục tiêu", maxLength: 50)
        XCTAssertTrue(snippet.contains("mục tiêu"))
        XCTAssertTrue(snippet.hasPrefix("…"))
    }

    func testConversationFormattedSnippetWithSenderPrefixes() {
        let outgoing = Conversation(id: "1", href: "", title: "Trung Hiếu", snippet: "b đi đi", timestampText: "16:58", lastMessageOutgoing: true)
        XCTAssertEqual(outgoing.formattedSnippet(youLabel: "Bạn", fallback: "Tap"), "Bạn: b đi đi")

        let alreadyPrefixed = Conversation(id: "2", href: "", title: "Trung Hiếu", snippet: "Bạn: ok", timestampText: "16:58", lastMessageOutgoing: true)
        XCTAssertEqual(alreadyPrefixed.formattedSnippet(youLabel: "Bạn", fallback: "Tap"), "Bạn: ok")

        let groupIncoming = Conversation(id: "3", href: "", title: "Group", snippet: "check nhé", timestampText: "10:56", lastMessageOutgoing: false, lastSenderName: "Emm")
        XCTAssertEqual(groupIncoming.formattedSnippet(youLabel: "Bạn", fallback: "Tap"), "Emm: check nhé")

        let dmIncoming = Conversation(id: "4", href: "", title: "Thanh Thủy", snippet: "c vào click", timestampText: "16:56", lastMessageOutgoing: false)
        XCTAssertEqual(dmIncoming.formattedSnippet(youLabel: "Bạn", fallback: "Tap"), "c vào click")
    }

    func testDraftPreviewFormatterNormalizesMultilineAndIgnoresWhitespace() {
        XCTAssertNil(DraftPreviewFormatter.normalize(nil))
        XCTAssertNil(DraftPreviewFormatter.normalize("   \n\t  "))
        XCTAssertEqual(DraftPreviewFormatter.normalize("  tuất\nnhé  "), "tuất nhé")
    }
}
