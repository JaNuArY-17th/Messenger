import AppKit
import XCTest
@testable import MessengerNative

@MainActor
final class ComposerImageClipboardTests: XCTestCase {
    func testNativeImageClipboardReachesComposer() {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let image = NSImage(size: NSSize(width: 12, height: 12), flipped: false) { rect in
            NSColor.systemBlue.setFill()
            rect.fill()
            return true
        }
        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.writeObjects([image]))

        let composer = ComposerNSTextView()
        var received: [PastedChatImage] = []
        composer.onPasteImages = { received = $0 }
        XCTAssertTrue(composer.handleImagePaste(from: pasteboard))
        XCTAssertEqual(received.count, 1)
        XCTAssertFalse(received.first?.data.isEmpty ?? true)
    }

    func testReadOnlyComposerDoesNotConsumeImage() {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let item = NSPasteboardItem()
        item.setData(Data([1, 2]), forType: .png)
        pasteboard.clearContents()
        pasteboard.writeObjects([item])
        let composer = ComposerNSTextView()
        composer.isEditable = false
        composer.onPasteImages = { _ in XCTFail("Read-only composer received an image") }
        XCTAssertFalse(composer.handleImagePaste(from: pasteboard))
    }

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
