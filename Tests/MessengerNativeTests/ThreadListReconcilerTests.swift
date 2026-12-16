import XCTest
@testable import MessengerNative

final class ThreadListReconcilerTests: XCTestCase {
    func testAppendingLoadedWindowPreservesOrderAndRefreshesExistingItems() {
        let original = [thread("a", snippet: "old"), thread("b")]
        let incoming = [thread("b", snippet: "updated"), thread("c")]

        let merged = ThreadListReconciler.merge(existing: original, incoming: incoming, appendNewItems: true)

        XCTAssertEqual(merged.map(\.id), ["a", "b", "c"])
        XCTAssertEqual(merged[1].snippet, "updated")
    }

    func testRefreshPlacesPreviouslyUnseenChatsAtTop() {
        let merged = ThreadListReconciler.merge(
            existing: [thread("a"), thread("b")],
            incoming: [thread("new"), thread("a")],
            appendNewItems: false
        )

        XCTAssertEqual(merged.map(\.id), ["new", "a", "b"])
    }

    func testEmptySnapshotDoesNotDiscardLoadedChats() {
        let existing = [thread("a"), thread("b")]
        XCTAssertEqual(ThreadListReconciler.merge(existing: existing, incoming: [], appendNewItems: true), existing)
    }

    func testNearEndTriggerUsesThresholdAndRequiresScrollableContent() {
        XCTAssertTrue(ThreadListReconciler.isNearEnd(offset: 890, maxOffset: 1000))
        XCTAssertFalse(ThreadListReconciler.isNearEnd(offset: 879, maxOffset: 1000))
        XCTAssertFalse(ThreadListReconciler.isNearEnd(offset: 0, maxOffset: 0))
    }

    private func thread(_ id: String, snippet: String = "") -> ThreadItem {
        ThreadItem(id: id, href: "/t/\(id)/", title: id, snippet: snippet, timestampText: "")
    }
}
