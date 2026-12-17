import XCTest
@testable import MessengerNative

final class NetworkRecoveryTests: XCTestCase {
    func testNetworkFlapsTriggerOnlyOnTransitions() {
        XCTAssertEqual(NetworkTransition.evaluate(previous: nil, available: true), .unchanged)
        XCTAssertEqual(NetworkTransition.evaluate(previous: nil, available: false), .offline)
        XCTAssertEqual(NetworkTransition.evaluate(previous: false, available: false), .unchanged)
        XCTAssertEqual(NetworkTransition.evaluate(previous: false, available: true), .recovered)
        XCTAssertEqual(NetworkTransition.evaluate(previous: true, available: false), .offline)
        XCTAssertEqual(NetworkTransition.evaluate(previous: true, available: true), .unchanged)
    }

    func testRetryPolicyAndBoundedJitter() {
        XCTAssertTrue(RecoveryRetryPolicy.isTransient(BackendTransportError.httpFailure(502, "upstream")))
        XCTAssertTrue(RecoveryRetryPolicy.isTransient(BackendTransportError.connectionFailed))
        XCTAssertFalse(RecoveryRetryPolicy.isTransient(BackendTransportError.httpFailure(500, "storage")))
        XCTAssertFalse(RecoveryRetryPolicy.isExpired(BackendTransportError.httpFailure(401, "not signed in")))
        XCTAssertTrue(RecoveryRetryPolicy.isExpired(BackendTransportError.httpFailure(401, "Messenger session expired")))
        var backoff = RetryBackoff()
        let delays = (0..<10).map { _ in recoveryDelay(&backoff, jitter: 0) }
        XCTAssertEqual(delays[0], 1, accuracy: 0.001)
        XCTAssertEqual(delays.last!, 30, accuracy: 0.001)
    }

    func testCursorCanResetWhenDatabaseSequenceRestarts() {
        XCTAssertEqual(committedEventCursor(previous: 20, received: 10, reset: false), 20)
        XCTAssertEqual(committedEventCursor(previous: 20, received: 25, reset: false), 25)
        XCTAssertEqual(committedEventCursor(previous: 20, received: 0, reset: true), 0)
    }

    @MainActor
    func testWorkspaceSessionExposesRecoveryState() {
        let store = MessengerStore()
        let session: any AccountSession = store
        store.sessionService.recoveryState = .offline
        XCTAssertEqual(session.recoveryState, .offline)
    }
}
