import XCTest
@testable import MessengerNative

final class MessageHistoryTests: XCTestCase {
    private func message(_ id: String, _ index: Int, _ text: String? = nil, optimistic: Bool = false) -> ChatMessage {
        ChatMessage(
            id: id,
            domIndex: index,
            senderName: "A",
            isOutgoing: false,
            text: text ?? id,
            isOptimistic: optimistic
        )
    }

    func testOlderPageIsInsertedAtSharedBoundaryAndDuplicateIDsAreUpdatedOnce() throws {
        let existing = [message("m3", 0), message("m4", 1), message("m5", 2)]
        let incoming = [
            message("m1", 0), message("m2", 1), message("m3", 2, "updated"),
            message("m3", 3, "latest update"), message("m4", 4)
        ]

        let merged = try XCTUnwrap(MessageReconciler.mergeOlderMessageWindow(
            existing: existing,
            incoming: incoming,
            oldestID: "m3"
        ))

        XCTAssertEqual(merged.map(\.id), ["m1", "m2", "m3", "m4", "m5"])
        XCTAssertEqual(merged[2].text, "latest update")
    }

    func testOlderPageRejectsMissingOrNonOlderBoundary() {
        let existing = [message("m3", 0), message("m4", 1)]

        XCTAssertNil(MessageReconciler.mergeOlderMessageWindow(
            existing: existing,
            incoming: [message("m1", 0), message("m2", 1)],
            oldestID: "m3"
        ))
        XCTAssertNil(MessageReconciler.mergeOlderMessageWindow(
            existing: existing,
            incoming: [message("m3", 0), message("m4", 1)],
            oldestID: "m3"
        ))
    }

    func testOlderPageDoesNotPersistOptimisticRowsAsHistory() throws {
        let existing = [message("m3", 0), message("opt_1", 1, "sending", optimistic: true)]
        let incoming = [message("m1", 0), message("m2", 1), message("m3", 2)]

        let merged = try XCTUnwrap(MessageReconciler.mergeOlderMessageWindow(
            existing: existing,
            incoming: incoming,
            oldestID: "m3"
        ))
        XCTAssertEqual(merged.map(\.id), ["m1", "m2", "m3"])
    }
}
