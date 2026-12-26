import XCTest
@testable import MessengerNative

final class TypingIndicatorDisplayTests: XCTestCase {
    func testBackendTypingStatusDecodesLegacyAndSenderPayloads() throws {
        let legacy = try JSONDecoder().decode(
            BackendTypingStatus.self,
            from: Data(#"{"isTyping":true}"#.utf8)
        )
        XCTAssertTrue(legacy.isTyping)
        XCTAssertNil(legacy.senders)

        let rich = try JSONDecoder().decode(
            BackendTypingStatus.self,
            from: Data(#"{"isTyping":true,"senders":[{"id":"u1","name":"Alice","avatarURL":"https://cdn.example/a.jpg"},{"id":"u2","name":"Bob"}]}"#.utf8)
        )
        XCTAssertTrue(rich.isTyping)
        XCTAssertEqual(rich.senders?.count, 2)
        XCTAssertEqual(rich.senders?[0].avatarURL, "https://cdn.example/a.jpg")
        XCTAssertNil(rich.senders?[1].avatarURL)
    }

    func testResolvedSendersNeverFallsBackToGroupHeader() {
        let emptyGroup = TypingIndicatorDisplay.resolvedSenders(
            [],
            messages: [],
            isGroup: true,
            fallbackAvatarURL: nil,
            fallbackTitle: "EY Group"
        )
        XCTAssertTrue(emptyGroup.isEmpty)

        let directFallback = TypingIndicatorDisplay.resolvedSenders(
            [],
            messages: [],
            isGroup: false,
            fallbackAvatarURL: "https://cdn.example/peer.jpg",
            fallbackTitle: "Alice"
        )
        XCTAssertEqual(directFallback.first?.name, "Alice")
        XCTAssertEqual(directFallback.first?.avatarURL, "https://cdn.example/peer.jpg")
    }

    func testResolvedSendersEnrichesMissingNameAndAvatarFromCachedMessages() {
        let msg = Message(
            id: "m1",
            senderName: "Alice Nguyen",
            senderID: "u1",
            senderAvatarURL: "https://cdn.example/alice.jpg",
            isOutgoing: false,
            text: "hi",
            timestampText: "10:00"
        )
        let resolved = TypingIndicatorDisplay.resolvedSenders(
            [TypingSender(id: "u1", name: "u1", avatarURL: nil)],
            messages: [msg],
            isGroup: true,
            fallbackAvatarURL: nil,
            fallbackTitle: "EY Group"
        )
        XCTAssertEqual(resolved.first?.name, "Alice Nguyen")
        XCTAssertEqual(resolved.first?.avatarURL, "https://cdn.example/alice.jpg")
    }

    func testHeaderSubtitleFormatsMultipleTypersInBothLanguages() {
        let s1 = TypingSender(id: "u1", name: "Alice")
        let s2 = TypingSender(id: "u2", name: "Bob")
        let s3 = TypingSender(id: "u3", name: "Charlie")

        XCTAssertEqual(
            TypingIndicatorDisplay.headerSubtitle(senders: [s1], isGroup: true, isVietnamese: true, defaultLabel: "Đang nhập…"),
            "Alice đang nhập…"
        )
        XCTAssertEqual(
            TypingIndicatorDisplay.headerSubtitle(senders: [s1, s2], isGroup: true, isVietnamese: true, defaultLabel: "Đang nhập…"),
            "Alice, Bob đang nhập…"
        )
        XCTAssertEqual(
            TypingIndicatorDisplay.headerSubtitle(senders: [s1, s2, s3], isGroup: true, isVietnamese: true, defaultLabel: "Đang nhập…"),
            "Alice, Bob và 1 người khác đang nhập…"
        )
        XCTAssertEqual(
            TypingIndicatorDisplay.headerSubtitle(senders: [s1, s2, s3], isGroup: true, isVietnamese: false, defaultLabel: "Typing…"),
            "Alice, Bob and 1 other are typing…"
        )
        XCTAssertEqual(
            TypingIndicatorDisplay.headerSubtitle(senders: [s1], isGroup: false, isVietnamese: true, defaultLabel: "Đang nhập…"),
            "Đang nhập…"
        )
    }
}
