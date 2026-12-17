import AppKit
import XCTest
@testable import MessengerNative

@MainActor
final class ComposerImageClipboardTests: XCTestCase {
    func testMultipleImageItemsPreserveOrder() throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let first = NSPasteboardItem()
        let second = NSPasteboardItem()
        first.setData(Data([1, 2]), forType: .png)
        second.setData(Data([3, 4]), forType: .png)
        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.writeObjects([first, second]))
        let images = ComposerImageClipboard.images(from: pasteboard)
        XCTAssertEqual(images.map(\.data), [Data([1, 2]), Data([3, 4])])
        XCTAssertEqual(images.map(\.mimeType), ["image/png", "image/png"])
        XCTAssertNotEqual(images[0].requestID, images[1].requestID)
    }

    func testTextClipboardProducesNoImages() {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString("Hello", forType: .string)
        XCTAssertTrue(ComposerImageClipboard.images(from: pasteboard).isEmpty)
    }
}
