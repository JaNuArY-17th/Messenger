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
}
