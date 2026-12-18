import XCTest
@testable import MessengerNative

final class MessageReadVisibilityTests: XCTestCase {
    func testOnlyActiveWindowAtLatestCanAcknowledge() {
        func target(active: Bool = true, following: Bool = true, height: CGFloat = 400,
                    distance: CGFloat = 0, unread: Bool = true, thread: String? = "t",
                    message: String? = "m", timestamp: Int64? = 100) -> MessageReadVisibility? {
            .resolve(windowActive: active, followingLatest: following, visibleHeight: height,
                     distanceFromBottom: distance, threadID: thread, unread: unread,
                     messageID: message, timestamp: timestamp)
        }
        XCTAssertEqual(target()?.messageID, "m")
        XCTAssertNotNil(target(distance: 48))
        XCTAssertNil(target(active: false))
        XCTAssertNil(target(following: false))
        XCTAssertNil(target(distance: 49))
        XCTAssertNil(target(height: 0))
        XCTAssertNil(target(unread: false))
        XCTAssertNil(target(thread: nil))
        XCTAssertNil(target(message: nil))
        XCTAssertNil(target(timestamp: nil))
        XCTAssertNil(target(timestamp: 0))
    }
}
