import XCTest
@testable import MessengerNative

final class ReplyQuoteTests: XCTestCase {
    func testTextAndMediaQuotes() {
        let text = ChatMessage(id: "1", senderName: "A", isOutgoing: false, text: "Hello")
        XCTAssertEqual(text.replyQuoteSnippet, "Hello")
        for (kind, expected) in [("image", "[Photo]"), ("sticker", "[Sticker]"),
                                 ("video", "[Video]"), ("gif", "[GIF]"),
                                 ("audio", "[Audio]"), ("file", "[File]")] {
            let message = ChatMessage(id: kind, senderName: "A", isOutgoing: false, text: "",
                                      attachments: [MessageAttachment(id: kind, kind: kind, url: "")])
            XCTAssertEqual(message.replyQuoteSnippet, expected)
        }
    }

    func testCaptionTakesPrecedenceOverMediaLabel() {
        let message = ChatMessage(id: "1", senderName: "A", isOutgoing: true, text: "Caption",
                                  attachments: [MessageAttachment(kind: "image", url: "")])
        XCTAssertEqual(message.replyQuoteSnippet, "Caption")
    }
}
