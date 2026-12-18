import XCTest
@testable import MessengerNative

final class MessageHistoryScrollTests: XCTestCase {
    func testOnePagePerVisitToTop() {
        var gate = HistoryScrollGate()
        let first = UUID()
        let second = UUID()
        XCTAssertFalse(gate.observe(offset: 2, gesture: first, upward: true, canLoad: true))
        XCTAssertTrue(gate.observe(offset: 1, gesture: first, upward: true, canLoad: true))
        for offset in [CGFloat(0), 20, 72, 150, 180] {
            XCTAssertFalse(gate.observe(offset: offset, gesture: first, upward: true, canLoad: true))
        }
        XCTAssertFalse(gate.observe(offset: 40, gesture: second, upward: false, canLoad: true))
        XCTAssertFalse(gate.observe(offset: 0, gesture: first, upward: true, canLoad: true))
        XCTAssertTrue(gate.observe(offset: 0, gesture: second, upward: true, canLoad: true))
        XCTAssertFalse(gate.observe(offset: 0, gesture: UUID(), upward: true, canLoad: true))
    }

    func testUnavailablePageDoesNotConsumeVisit() {
        var gate = HistoryScrollGate()
        let gesture = UUID()
        XCTAssertFalse(gate.observe(offset: 0, gesture: gesture, upward: true, canLoad: false))
        XCTAssertTrue(gate.observe(offset: 0, gesture: gesture, upward: true, canLoad: true))
        gate.consume()
        XCTAssertFalse(gate.observe(offset: 0, gesture: gesture, upward: true, canLoad: true))
    }

    func testAnchorPreservesReadingPositionWhileUserScrolls() {
        var anchor = HistoryRowAnchor(id: "message", y: -12, scrollOffset: 30)
        anchor.userScrolled(to: 50)
        XCTAssertEqual(anchor.y, -32)
        XCTAssertEqual(anchor.correction(for: CGRect(x: 0, y: 568, width: 100, height: 60)), 600)
        anchor.didCorrectScroll(to: 650)
        anchor.userScrolled(to: 660)
        XCTAssertEqual(anchor.y, -42)
        XCTAssertEqual(anchor.correction(for: CGRect(x: 0, y: -42, width: 100, height: 90)), 0)
    }
}
