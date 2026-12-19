import XCTest
@testable import MessengerNative

final class QuickChatEmojiTests: XCTestCase {
    func testFallbackAndCustomEmoji() {
        XCTAssertEqual(QuickChatEmoji.resolve(nil), "👍")
        XCTAssertEqual(QuickChatEmoji.resolve("  "), "👍")
        XCTAssertEqual(QuickChatEmoji.resolve(" 🍄 "), "🍄")
        XCTAssertEqual(QuickChatEmoji.resolve("❤️"), "❤️")
    }

    func testThreadEmojiSurvivesMapping() throws {
        let json = #"{"id":"42","title":"Chat","snippet":"","updatedAt":1,"unread":false,"muted":false,"customEmoji":"🍄","customEmojiImageURL":"https://example.com/emoji.png"}"#
        let row = try JSONDecoder().decode(BackendThread.self, from: Data(json.utf8))
        let thread = ThreadPageMerger.mapThread(row)
        XCTAssertEqual(thread.customEmoji, "🍄")
        XCTAssertEqual(thread.customEmojiImageURL, "https://example.com/emoji.png")
    }
}
