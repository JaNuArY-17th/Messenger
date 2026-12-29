import Foundation
import Testing
@testable import MessengerNative

@Suite("Message Trailing Empty Line Trimming")
struct MessageTrailingLineTrimTests {
    @Test("Trims trailing empty and whitespace-only lines while preserving middle and non-empty lines")
    func trimsTrailingEmptyLines() {
        #expect("".trimmingTrailingEmptyLines() == "")
        #expect("   \n\t\r\n ".trimmingTrailingEmptyLines() == "")
        #expect("hello ".trimmingTrailingEmptyLines() == "hello ")
        #expect("  hello\nworld".trimmingTrailingEmptyLines() == "  hello\nworld")
        #expect("hello\n".trimmingTrailingEmptyLines() == "hello")
        #expect("hello\r\n   ".trimmingTrailingEmptyLines() == "hello")
        #expect("a\n\nb\n\n  \t".trimmingTrailingEmptyLines() == "a\n\nb")
    }

    @Test("Message init and Codable decoding normalize trailing empty lines and clamp mentions")
    func messageInitAndDecoding() throws {
        let mentionValid = MessageMention(userID: "1", offset: 0, length: 4, type: "person")
        let mentionOnTrailingLine = MessageMention(userID: "2", offset: 8, length: 2, type: "person")
        let msg = Message(
            id: "m1",
            senderName: "Alice",
            isOutgoing: false,
            text: "line\n\n  ",
            mentions: [mentionValid, mentionOnTrailingLine]
        )
        #expect(msg.text == "line")
        #expect(msg.mentions == [mentionValid])

        let json = #"{"id":"m2","senderName":"Bob","isOutgoing":true,"text":"first\n\nsecond\r\n  "}"#
        let decoded = try JSONDecoder().decode(Message.self, from: Data(json.utf8))
        #expect(decoded.text == "first\n\nsecond")
    }
}
