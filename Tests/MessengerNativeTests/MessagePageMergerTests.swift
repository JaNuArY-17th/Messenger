import XCTest
@testable import MessengerNative

final class MessagePageMergerTests: XCTestCase {
    func testOlderPageIsPrependedAndDuplicateUsesFetchedVersion() {
        let older = [message("a", text: "old a"), message("b", text: "new b")]
        let existing = [message("b", text: "stale b"), message("c", text: "new c")]

        let result = MessageReconciler.prependOlderPage(older, to: existing)

        XCTAssertEqual(result.map(\.id), ["a", "b", "c"])
        XCTAssertEqual(result.map(\.text), ["old a", "new b", "new c"])
        XCTAssertLessThan(result.count, older.count + existing.count, "An overlapping page must take the full grouping rebuild path")
    }

    func testEmptyOlderPageLeavesLoadedWindowUntouched() {
        let existing = [message("a", text: "a"), message("b", text: "b")]

        XCTAssertEqual(MessageReconciler.prependOlderPage([], to: existing), existing)
    }

    private func message(_ id: String, text: String) -> ChatMessage {
        ChatMessage(id: id, senderName: "Test", isOutgoing: false, text: text)
    }
}
