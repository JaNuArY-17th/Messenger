import AppKit
import SwiftUI
import XCTest
@testable import MessengerNative

final class ChatRowHeightCalculatorTests: XCTestCase {
    @MainActor
    func testPrecomputedHeightsScaleWithContentAndCacheInO1() {
        let cache = ChatRowHeightCache()
        let config = ChatTableRenderConfig(
            threadID: "t1",
            isGroup: true,
            headerTitle: "Group",
            headerAvatarURL: nil,
            maxBubbleWidth: 320,
            accentColor: .blue,
            themeGradient: [],
            themeIncoming: nil,
            themeOutgoingText: nil,
            themeIncomingText: nil,
            fontSize: 14,
            fontID: AppFontManager.defaultFontID,
            cornerRadius: 18,
            isCompact: false,
            isVietnamese: false,
            capabilities: .messenger,
            colorScheme: .light,
            liquidGlassEnabled: false
        )

        let shortMsg = Message(id: "m1", senderName: "Alice", isOutgoing: false, text: "Hi")
        let longMsg = Message(id: "m2", senderName: "Alice", isOutgoing: false, text: String(repeating: "Hello world message text ", count: 16))
        let photoMsg = Message(
            id: "m3",
            senderName: "Alice",
            isOutgoing: false,
            text: "",
            attachments: [MessageAttachment(id: "a1", kind: "image", url: "https://example.com/a.jpg", aspectRatio: 1.0)]
        )
        let grouping = MessageGroupInfo(position: .single, samePrev: false, sameNext: false, isThreadFinal: false)

        let hShort = cache.height(for: .message(id: "m1", message: shortMsg, grouping: grouping, isFirstMessage: true, isHighlighted: false), config: config)
        let hLong = cache.height(for: .message(id: "m2", message: longMsg, grouping: grouping, isFirstMessage: false, isHighlighted: false), config: config)
        let hPhoto = cache.height(for: .message(id: "m3", message: photoMsg, grouping: grouping, isFirstMessage: false, isHighlighted: false), config: config)

        XCTAssertGreaterThan(hLong, hShort * 2)
        XCTAssertGreaterThan(hPhoto, 250)
        XCTAssertEqual(cache.height(for: .historyHeader(.loading), config: config), OlderMessagesSkeletonView.height)
        XCTAssertEqual(cache.height(for: .historyHeader(.spacer), config: config), 36)
        XCTAssertTrue(FastTextMessageCellView.canRender(shortMsg))
        XCTAssertFalse(FastTextMessageCellView.canRender(photoMsg))
    }

    @MainActor
    func testFastTextCellIsFlippedAndCornerRadiiMatchMessageBubbleView() {
        let cell = FastTextMessageCellView(identifier: NSUserInterfaceItemIdentifier("test"))
        XCTAssertTrue(cell.isFlipped)

        let bounds = CGRect(x: 0, y: 0, width: 120, height: 36)
        let outTop = FastTextMessageCellView.bubbleCornerRadii(isOutgoing: true, position: .top, fullRadius: 18, bounds: bounds)
        XCTAssertEqual(outTop, .init(topLeft: 18, topRight: 18, bottomLeft: 18, bottomRight: 4))

        let outMiddle = FastTextMessageCellView.bubbleCornerRadii(isOutgoing: true, position: .middle, fullRadius: 18, bounds: bounds)
        XCTAssertEqual(outMiddle, .init(topLeft: 18, topRight: 4, bottomLeft: 18, bottomRight: 4))

        let outBottom = FastTextMessageCellView.bubbleCornerRadii(isOutgoing: true, position: .bottom, fullRadius: 18, bounds: bounds)
        XCTAssertEqual(outBottom, .init(topLeft: 18, topRight: 4, bottomLeft: 18, bottomRight: 18))

        let inTop = FastTextMessageCellView.bubbleCornerRadii(isOutgoing: false, position: .top, fullRadius: 18, bounds: bounds)
        XCTAssertEqual(inTop, .init(topLeft: 18, topRight: 18, bottomLeft: 4, bottomRight: 18))

        let inMiddle = FastTextMessageCellView.bubbleCornerRadii(isOutgoing: false, position: .middle, fullRadius: 18, bounds: bounds)
        XCTAssertEqual(inMiddle, .init(topLeft: 4, topRight: 18, bottomLeft: 4, bottomRight: 18))

        let inBottom = FastTextMessageCellView.bubbleCornerRadii(isOutgoing: false, position: .bottom, fullRadius: 18, bounds: bounds)
        XCTAssertEqual(inBottom, .init(topLeft: 4, topRight: 18, bottomLeft: 18, bottomRight: 18))
    }

    @MainActor
    func testHoverTimestampOnlyStartsWhenHoveringBubbleAndResetsImmediately() async {
        let controller = FastTextHoverController()
        controller.activate(messageID: "m1")
        try? await Task.sleep(for: .milliseconds(550))
        // Hovering toolbar / row margin without hovering bubble must NOT show timestamp.
        XCTAssertFalse(controller.showTimestamp)

        controller.setHoveringBubble(true)
        try? await Task.sleep(for: .milliseconds(560))
        XCTAssertTrue(controller.showTimestamp)

        controller.setHoveringBubble(false)
        XCTAssertFalse(controller.showTimestamp)
    }

    @MainActor
    func testBottomSpacerHeightIsReserved() {
        let cache = ChatRowHeightCache()
        let config = ChatTableRenderConfig(
            threadID: "t1",
            isGroup: false,
            headerTitle: "Alice",
            headerAvatarURL: nil,
            maxBubbleWidth: 320,
            accentColor: .blue,
            themeGradient: [],
            themeIncoming: nil,
            themeOutgoingText: nil,
            themeIncomingText: nil,
            fontSize: 14,
            fontID: AppFontManager.defaultFontID,
            cornerRadius: 18,
            isCompact: false,
            isVietnamese: false,
            capabilities: .messenger,
            colorScheme: .dark,
            liquidGlassEnabled: true
        )
        XCTAssertEqual(cache.height(for: .bottomSpacer, config: config), 14)
    }
}
