import XCTest
@testable import MessengerNative

final class ChatScrollTests: XCTestCase {
    @MainActor func testDurationsAndCancellation() {
        XCTAssertEqual([0.5, 2, 4, 10].map { ChatScrollCoordinator.seconds(pages: CGFloat($0)) }, [0.18,0.24,0.3,0.36])
        let scroll = ChatScrollCoordinator()
        scroll.phase = .jumpingToLatest
        scroll.userScroll(500, 1300, store: MessengerStore(autoStart: false))
        XCTAssertFalse(scroll.following)
        scroll.reset()
        XCTAssertTrue(scroll.following)
    }

    func testStreamGapAndLateSession() {
        var stream = MessageStream()
        let row = ChatMessage(id: "1", domIndex: 0, senderName: "A", isOutgoing: false, text: "A")
        func event(_ session: String, _ n: Int, _ full: Bool = false) -> BridgePayload {
            var payload = BridgePayload(event: full ? .messages : .messageDelta)
            payload.messageSession = session
            payload.revision = n
            payload.messageOrder = ["1"]
            return payload
        }
        guard case .apply = stream.consume(event("a",1,true), thread: "1", rows: [row]),
              case .apply(let rows) = stream.consume(event("a",2), thread: "1", rows: []),
              case .recover = stream.consume(event("a",4), thread: "1", rows: []),
              case .apply = stream.consume(event("b",1,true), thread: "2", rows: [row]),
              case .ignore = stream.consume(event("a",5,true), thread: "1", rows: [row]) else {
            return XCTFail("Unexpected revision handling")
        }
        XCTAssertEqual(rows, [row])
    }

    func testLongHistory() {
        for count in [100,500,1000,5000] {
            let rows = (0...count).map { ChatMessage(id: String($0), domIndex: $0, senderName: "A", isOutgoing: false, text: "test") }
            let merged = MessageReconciler.mergeMessageWindow(existing: Array(rows.dropFirst(10)), incoming: Array(rows.prefix(20)))
            XCTAssertEqual(merged, rows)
            XCTAssertEqual(MessageGrouping.compute(for: merged).count, rows.count)
        }
    }

    @MainActor func testSingleBatchGateRequiresLeavingTopBeforeNextLoad() {
        let store = MessengerStore(autoStart: false)
        let scroll = ChatScrollCoordinator()
        scroll.phase = .readingHistory
        scroll.load(store)
        XCTAssertTrue(scroll.requiresDepartureFromTop)
        XCTAssertEqual(scroll.phase, .loadingOlder)

        scroll.finishOlderLoad()
        XCTAssertEqual(scroll.phase, .readingHistory)
        // Still near top (<= 48px) must NOT re-trigger load immediately
        scroll.userScroll(20, 1000, store: store)
        XCTAssertTrue(scroll.requiresDepartureFromTop)
        XCTAssertEqual(scroll.phase, .readingHistory)

        // Once prepended content shifts offset > 120px, gate re-arms
        scroll.userScroll(300, 1000, store: store)
        XCTAssertFalse(scroll.requiresDepartureFromTop)
    }
}
