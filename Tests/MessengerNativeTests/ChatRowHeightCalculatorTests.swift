import AppKit
import SwiftUI
import XCTest
@testable import MessengerNative

final class ChatRowHeightCalculatorTests: XCTestCase {
    @MainActor
    func testLinkPreviewReservesCardHeightAndUpdatesForChangedMetadata() throws {
        let config = ChatTableRenderConfig(
            threadID: "t1", isGroup: false, headerTitle: "Alice", headerAvatarURL: nil,
            maxBubbleWidth: 280, accentColor: .blue, themeGradient: [], themeIncoming: nil,
            themeOutgoingText: nil, themeIncomingText: nil, fontSize: 14,
            fontID: AppFontManager.defaultFontID, cornerRadius: 18, isCompact: false,
            isVietnamese: true, capabilities: .messenger, colorScheme: .dark, liquidGlassEnabled: false
        )
        let cache = ChatRowHeightCache()
        let grouping = MessageGroupInfo(position: .single, samePrev: false, sameNext: false, isThreadFinal: true)
        func row(_ attachment: MessageAttachment) -> ChatTableRow {
            let message = Message(id: "link", senderName: "Alice", isOutgoing: false, text: "...", attachments: [attachment])
            return .message(id: message.id, message: message, grouping: grouping, isFirstMessage: true, isHighlighted: false)
        }
        let portrait = MessageAttachment(id: "a", kind: "link", url: "https://example.com/article",
                                         aspectRatio: 0.5, title: "Article", previewURL: "https://example.com/image")
        let textOnly = MessageAttachment(id: "a", kind: "link", url: "https://example.com/article",
                                         title: "Article", previewDescription: "A longer description for the article.")
        let imageLayout = try XCTUnwrap(LinkPreviewLayout(attachment: portrait, width: 280))
        let textLayout = try XCTUnwrap(LinkPreviewLayout(attachment: textOnly, width: 280))
        XCTAssertEqual(imageLayout.imageSize, CGSize(width: 140, height: 280))
        XCTAssertEqual(textLayout.imageSize, .zero)
        XCTAssertEqual(cache.height(for: row(portrait), config: config), ceil(imageLayout.height + 3))
        XCTAssertEqual(cache.height(for: row(textOnly), config: config), ceil(textLayout.height + 3))
        XCTAssertGreaterThan(imageLayout.height, textLayout.height)
        XCTAssertNil(LinkPreviewLayout(attachment: MessageAttachment(kind: "link", url: "file:///tmp/a"), width: 280))
    }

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

    func testReactionBadgeStylePlacesBothSidesAtBottomRightAndClampsShortIncoming() {
        let incomingBubble = CGRect(x: 50, y: 10, width: 120, height: 36)
        let incomingFrame = ReactionBadgeStyle.frame(
            bubbleFrame: incomingBubble,
            isOutgoing: false,
            badgeWidth: 22,
            containerWidth: 500
        )
        XCTAssertEqual(incomingFrame.maxX, incomingBubble.maxX + ReactionBadgeStyle.trailingOffset)
        XCTAssertEqual(incomingFrame.minY, incomingBubble.maxY - ReactionBadgeStyle.bubbleOverlap)
        XCTAssertEqual(incomingFrame.height, ReactionBadgeStyle.height)

        let outgoingBubble = CGRect(x: 364, y: 10, width: 120, height: 36)
        let outgoingFrame = ReactionBadgeStyle.frame(
            bubbleFrame: outgoingBubble,
            isOutgoing: true,
            badgeWidth: 22,
            containerWidth: 500
        )
        XCTAssertEqual(outgoingFrame.maxX, 500 - 16)
        XCTAssertEqual(outgoingFrame.minY, outgoingBubble.maxY - ReactionBadgeStyle.bubbleOverlap)

        let shortIncoming = CGRect(x: 50, y: 10, width: 36, height: 36)
        let wideBadgeFrame = ReactionBadgeStyle.frame(
            bubbleFrame: shortIncoming,
            isOutgoing: false,
            badgeWidth: 64,
            containerWidth: 500
        )
        XCTAssertEqual(wideBadgeFrame.minX, shortIncoming.minX)
        XCTAssertEqual(wideBadgeFrame.minY, shortIncoming.maxY - ReactionBadgeStyle.bubbleOverlap)
    }

    @MainActor
    func testInlineEmojiDoesNotInflateSingleLineBubbleHeight() {
        GoogleSansFont.registerBundledFaces()
        let cache = ChatRowHeightCache()
        let config = ChatTableRenderConfig(
            threadID: "t1",
            isGroup: false,
            headerTitle: "Alice",
            headerAvatarURL: nil,
            maxBubbleWidth: 360,
            accentColor: .blue,
            themeGradient: [],
            themeIncoming: nil,
            themeOutgoingText: nil,
            themeIncomingText: nil,
            fontSize: 14,
            fontID: AppFontManager.defaultFontID,
            cornerRadius: 18,
            isCompact: false,
            isVietnamese: true,
            capabilities: .messenger,
            colorScheme: .dark,
            liquidGlassEnabled: false
        )
        let grouping = MessageGroupInfo(position: .middle, samePrev: true, sameNext: true, isThreadFinal: false)
        let plain = Message(id: "p1", senderName: "Alice", isOutgoing: false, text: "Mai chưa biết có thời gian k. Sáng thì YEP r")
        let withEmoji = Message(id: "e1", senderName: "Alice", isOutgoing: false, text: "E cứ tl đi mai c đọc nhé 🤣")

        let plainH = cache.height(for: .message(id: plain.id, message: plain, grouping: grouping, isFirstMessage: false, isHighlighted: false), config: config)
        let emojiH = cache.height(for: .message(id: withEmoji.id, message: withEmoji, grouping: grouping, isFirstMessage: false, isHighlighted: false), config: config)
        XCTAssertEqual(plainH, emojiH, "Single-line emoji bubble must have exact same height as sibling plain-text bubble")

        for pt in [12.0, 13.0, 14.0, 16.0, 18.0] {
            let font = GoogleSansFont.nsFont(size: CGFloat(pt), weight: .regular)
            let side = MetaEmojiText.inlineEmojiSize(for: font)
            let offset = MetaEmojiText.inlineEmojiVerticalOffset(for: font, side: side)
            XCTAssertGreaterThanOrEqual(offset, ceil(font.descender))
            XCTAssertLessThanOrEqual(offset + side, floor(font.ascender))
        }
    }

    @MainActor
    func testReplyPreviewWithEmojiReservesFullQuoteHeightAndFastTextNeverOverflowsRow() {
        GoogleSansFont.registerBundledFaces()
        let cache = ChatRowHeightCache()
        let config = ChatTableRenderConfig(
            threadID: "t1",
            isGroup: false,
            headerTitle: "Alice",
            headerAvatarURL: nil,
            maxBubbleWidth: 360,
            accentColor: .blue,
            themeGradient: [],
            themeIncoming: nil,
            themeOutgoingText: nil,
            themeIncomingText: nil,
            fontSize: 14,
            fontID: AppFontManager.defaultFontID,
            cornerRadius: 18,
            isCompact: false,
            isVietnamese: true,
            capabilities: .messenger,
            colorScheme: .dark,
            liquidGlassEnabled: false
        )
        let grouping = MessageGroupInfo(position: .top, samePrev: false, sameNext: true, isThreadFinal: false)
        let reply = ReplyPreview(
            senderName: "Nguyễn Hoàng Long",
            snippet: "cho c xem trước giao diện liquid glass e đang làm 😹😹😹",
            targetID: "orig"
        )
        let replyMsg = Message(id: "r1", senderName: "Alice", isOutgoing: false, text: "Mai c mò xem", replyTo: reply)
        let rowHeight = cache.height(for: .message(id: replyMsg.id, message: replyMsg, grouping: grouping, isFirstMessage: true, isHighlighted: false), config: config)

        let headerH = MetaEmojiText.fixedLineHeight(for: GoogleSansFont.nsFont(size: 12, weight: .regular))
        let quoteLineH = MetaEmojiText.fixedLineHeight(for: GoogleSansFont.nsFont(size: 13, weight: .regular))
        let bodyLineH = MetaEmojiText.fixedLineHeight(for: GoogleSansFont.nsFont(size: 14, weight: .regular))
        XCTAssertGreaterThanOrEqual(rowHeight, headerH + 4 + quoteLineH + 14 + bodyLineH + 18)

        // Verify FastTextMessageCellView layout never overflows rowHeight.
        let emojiMsg = Message(id: "e2", senderName: "Alice", isOutgoing: false, text: "E cứ tl đi mai c đọc nhé 🤣")
        let midGrouping = MessageGroupInfo(position: .middle, samePrev: true, sameNext: true, isThreadFinal: false)
        let emojiRowH = cache.height(for: .message(id: emojiMsg.id, message: emojiMsg, grouping: midGrouping, isFirstMessage: false, isHighlighted: false), config: config)
        let cell = FastTextMessageCellView(identifier: NSUserInterfaceItemIdentifier("parity"))
        let actions = ChatTableActions(
            l10n: L10n(language: .vietnamese),
            onRetryLoadOlder: {},
            onNavigateToReply: { _, _ in },
            onReply: { _ in },
            onReact: { _, _ in },
            onPreviewImage: { _ in },
            onOpenAttachment: { _ in },
            onRetrySend: { _ in },
            onDeleteFailed: { _ in },
            onShowReactionDetails: { _ in },
            onEdit: { _ in },
            onUnsend: { _ in },
            onForward: { _ in },
            onVotePoll: { _, _ in },
            onUserScrolled: {},
            onVisibleTopIndexChanged: { _ in }
        )
        cell.frame = CGRect(x: 0, y: 0, width: 520, height: emojiRowH)
        cell.configure(message: emojiMsg, grouping: midGrouping, isFirstMessage: false, isHighlighted: false, config: config, actions: actions)
        cell.layout()
        XCTAssertLessThanOrEqual(cell.bubbleFrameInCell.maxY, emojiRowH)
    }
}
