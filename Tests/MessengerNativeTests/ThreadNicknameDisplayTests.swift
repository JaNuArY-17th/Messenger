import XCTest
@testable import MessengerNative

final class ThreadNicknameDisplayTests: XCTestCase {
    func testUpdatesNamesAndRepliesByID() {
        let member = ThreadParticipant(contactID: "8", name: "Alice", nickname: "Bee", avatarURL: "", isAdmin: nil, isSelf: false)
        let messages = [
            Message(id: "a", senderName: "Alice", senderID: "8", isOutgoing: false, text: "Hi"),
            Message(id: "b", senderName: "Alice", senderID: "9", isOutgoing: false, text: "Reply",
                    replyTo: ReplyPreview(senderName: "Alice", snippet: "Hi", targetID: "a")),
            Message(id: "c", senderName: "You", senderID: "7", isOutgoing: true, text: "Mine")
        ]
        let updated = ThreadNicknameDisplay.apply([member], to: messages)
        XCTAssertEqual(updated[0].senderName, "Bee")
        XCTAssertEqual(updated[1].senderName, "Alice")
        XCTAssertEqual(updated[1].replyTo?.senderName, "Bee")
        XCTAssertEqual(updated[2].senderName, "You")
        let cleared = ThreadParticipant(contactID: "8", name: "Alice", nickname: "", avatarURL: "", isAdmin: nil, isSelf: false)
        XCTAssertEqual(ThreadNicknameDisplay.apply([cleared], to: updated)[0].senderName, "Alice")
    }
}
