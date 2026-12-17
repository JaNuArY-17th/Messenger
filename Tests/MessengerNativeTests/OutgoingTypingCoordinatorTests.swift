import XCTest
@testable import MessengerNative

final class OutgoingTypingCoordinatorTests: XCTestCase {
    private var clockNow = Date(timeIntervalSince1970: 1_700_000_000)

    private func makeCoordinator(refreshInterval: TimeInterval = 4) -> OutgoingTypingCoordinator {
        OutgoingTypingCoordinator(refreshInterval: refreshInterval) { self.clockNow }
    }

    private func advance(by seconds: TimeInterval) {
        clockNow = clockNow.addingTimeInterval(seconds)
    }

    func testFirstDraftCharacterStartsIndicator() {
        var coordinator = makeCoordinator()
        XCTAssertEqual(coordinator.draftChanged(isTyping: true), .start)
    }

    func testEmptyDraftFromStartIsSilent() {
        var coordinator = makeCoordinator()
        XCTAssertNil(coordinator.draftChanged(isTyping: false))
        XCTAssertNil(coordinator.draftChanged(isTyping: false))
    }

    func testChangesWithinRefreshIntervalAreThrottled() {
        var coordinator = makeCoordinator(refreshInterval: 4)
        XCTAssertEqual(coordinator.draftChanged(isTyping: true), .start)
        advance(by: 1)
        XCTAssertNil(coordinator.draftChanged(isTyping: true))
        advance(by: 2)
        XCTAssertNil(coordinator.draftChanged(isTyping: true))
    }

    func testStartRefreshesAfterRefreshInterval() {
        var coordinator = makeCoordinator(refreshInterval: 4)
        XCTAssertEqual(coordinator.draftChanged(isTyping: true), .start) // t=0
        advance(by: 3)
        XCTAssertNil(coordinator.draftChanged(isTyping: true)) // t=3, throttled
        advance(by: 1.5)
        XCTAssertEqual(coordinator.draftChanged(isTyping: true), .start) // t=4.5, refresh
        advance(by: 1)
        XCTAssertNil(coordinator.draftChanged(isTyping: true)) // t=5.5, throttled from last start
    }

    func testClearingDraftStopsExactlyOnce() {
        var coordinator = makeCoordinator()
        XCTAssertEqual(coordinator.draftChanged(isTyping: true), .start)
        XCTAssertEqual(coordinator.draftChanged(isTyping: false), .stop)
        XCTAssertNil(coordinator.draftChanged(isTyping: false))
    }

    func testTypingAgainAfterStopStartsAgain() {
        var coordinator = makeCoordinator()
        XCTAssertEqual(coordinator.draftChanged(isTyping: true), .start)
        XCTAssertEqual(coordinator.draftChanged(isTyping: false), .stop)
        XCTAssertEqual(coordinator.draftChanged(isTyping: true), .start)
    }

    func testForcedStopOnlyEmitsWhenActive() {
        var coordinator = makeCoordinator()
        XCTAssertNil(coordinator.forcedStop())
        XCTAssertEqual(coordinator.draftChanged(isTyping: true), .start)
        XCTAssertEqual(coordinator.forcedStop(), .stop)
        XCTAssertNil(coordinator.forcedStop())
    }

    func testForcedStopThenTypingRestartsImmediately() {
        var coordinator = makeCoordinator()
        XCTAssertEqual(coordinator.draftChanged(isTyping: true), .start)
        XCTAssertEqual(coordinator.forcedStop(), .stop)
        // Immediately after a stop, a new start is allowed even inside the old interval.
        XCTAssertEqual(coordinator.draftChanged(isTyping: true), .start)
    }

    func testResetDiscardsStateWithoutEmitting() {
        var coordinator = makeCoordinator()
        XCTAssertEqual(coordinator.draftChanged(isTyping: true), .start)
        coordinator.reset()
        XCTAssertNil(coordinator.draftChanged(isTyping: false))
        XCTAssertEqual(coordinator.draftChanged(isTyping: true), .start)
    }

    func testStopThenStartWithinIntervalRefreshesClock() {
        var coordinator = makeCoordinator(refreshInterval: 4)
        XCTAssertEqual(coordinator.draftChanged(isTyping: true), .start) // t=0
        advance(by: 2)
        XCTAssertEqual(coordinator.draftChanged(isTyping: false), .stop)
        advance(by: 1)
        XCTAssertEqual(coordinator.draftChanged(isTyping: true), .start) // t=3, fresh start
        advance(by: 2)
        XCTAssertNil(coordinator.draftChanged(isTyping: true)) // t=5, throttled from t=3
        advance(by: 2)
        XCTAssertEqual(coordinator.draftChanged(isTyping: true), .start) // t=7, refresh
    }
}
