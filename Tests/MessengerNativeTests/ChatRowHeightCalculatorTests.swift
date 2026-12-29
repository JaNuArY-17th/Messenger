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

    @MainActor
    func testMessageAttributedTextViewMatchesFixedLineHeightWithEmojiAndReply() {
        GoogleSansFont.registerBundledFaces()
        let plainView = MessageAttributedTextView(
            text: "Kệ ẻm đi",
            fontSize: 14,
            weight: .regular,
            textColor: .labelColor
        )
        let emojiView = MessageAttributedTextView(
            text: "Kệ ẻm đi 😾",
            fontSize: 14,
            weight: .regular,
            textColor: .labelColor
        )
        let f14 = GoogleSansFont.nsFont(size: 14, weight: .regular)
        let plainSize = MessageAttributedTextView.measureSize(
            attributedString: plainView.makeAttributedString(),
            font: f14,
            maxWidth: 360
        )
        let emojiSize = MessageAttributedTextView.measureSize(
            attributedString: emojiView.makeAttributedString(),
            font: f14,
            maxWidth: 360
        )
        XCTAssertEqual(plainSize.height, emojiSize.height, "MessageAttributedTextView must not inflate line height for inline emoji")
        XCTAssertEqual(emojiSize.height, MetaEmojiText.fixedLineHeight(for: f14))

        let replyView = MessageAttributedTextView(
            text: "Đẹp và what ???? 😾",
            fontSize: 13,
            weight: .regular,
            textColor: .secondaryLabelColor,
            isSelectable: false,
            maxLines: 2
        )
        let f13 = GoogleSansFont.nsFont(size: 13, weight: .regular)
        let replySize = MessageAttributedTextView.measureSize(
            attributedString: replyView.makeAttributedString(),
            font: f13,
            maxWidth: 336,
            maxLines: 2
        )
        XCTAssertEqual(replySize.height, MetaEmojiText.fixedLineHeight(for: f13))
    }

    @MainActor
    func testLongVietnameseMessageNeverClipsOrAutoscrolls() {
        GoogleSansFont.registerBundledFaces()
        let tv = BubbleMessageTextView()
        let event = NSEvent.mouseEvent(
            with: .leftMouseDragged,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            eventNumber: 0,
            clickCount: 1,
            pressure: 1
        )!
        XCTAssertFalse(tv.autoscroll(with: event))

        let text = """
        Người có Thiên Cơ đắc địa tại cung Mệnh thường được luận giải là:
        - Thông minh, nhanh nhạy, có khả năng quan sát và phân tích vấn đề.
        - Suy nghĩ nhiều, thích tìm hiểu bản chất sự việc, không dễ chấp nhận những điều thiếu logic.
        - Có khả năng ứng biến tốt, gặp tình huống khó thường tìm được hướng giải quyết.
        - Không thích cuộc sống quá nhàm chán, thường muốn học hỏi và phát triển thêm.
        - Có xu hướng làm việc bằng đầu óc nhiều hơn là sức lực.
        Tuy nhiên, mặt hạn chế của Thiên Cơ là dễ suy nghĩ quá nhiều, đôi khi thiếu quyết đoán hoặc thay đổi kế hoạch vì nhìn thấy quá nhiều khả năng khác nhau.
        """
        let msg = Message(id: "long_vn", senderName: "Alice", isOutgoing: false, text: text)
        let font = GoogleSansFont.nsFont(size: 14, weight: .regular)
        let attr = MetaEmojiText.makeNSAttributedString(text: text, font: font, textColor: .labelColor)
        let grouping = MessageGroupInfo(position: .single, samePrev: false, sameNext: false, isThreadFinal: false)
        let cache = ChatRowHeightCache()

        for maxBubbleW: CGFloat in [300, 360, 420, 480, 520] {
            let config = ChatTableRenderConfig(
                threadID: "t1",
                isGroup: false,
                headerTitle: "Alice",
                headerAvatarURL: nil,
                maxBubbleWidth: maxBubbleW,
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
            let rowH = cache.height(
                for: .message(id: msg.id, message: msg, grouping: grouping, isFirstMessage: true, isHighlighted: false),
                config: config
            )
            let measured = MessageAttributedTextView.measureSize(
                attributedString: attr,
                font: font,
                maxWidth: maxBubbleW - 28
            )
            XCTAssertGreaterThanOrEqual(rowH, measured.height + 18)
        }
    }

    func testLongMessageSplitterPreservesMetadataAndBoundaries() {
        let short = Message(id: "s1", senderName: "Alice", isOutgoing: false, text: "Ngắn thôi")
        let shortChunks = LongMessageSplitter.split(short, maxLength: 2000)
        XCTAssertEqual(shortChunks.count, 1)
        XCTAssertEqual(shortChunks[0].rowID, "s1")

        let paragraph = String(repeating: "Đây là một đoạn văn tiếng Việt có dấu để kiểm tra tách dòng. ", count: 15)
        let longText = [paragraph, paragraph, paragraph].joined(separator: "\n\n")
        let reply = ReplyPreview(senderName: "Bob", snippet: "Quote", targetID: "q1")
        let reaction = MessageReaction(emoji: "❤️", count: 1)
        let longMsg = Message(
            id: "l1",
            senderName: "Alice",
            isOutgoing: false,
            text: longText,
            sectionTimestamp: "Today",
            reactions: [reaction],
            replyTo: reply,
            deliveryStatus: "Delivered"
        )
        let chunks = LongMessageSplitter.split(longMsg, maxLength: 1000)
        XCTAssertGreaterThanOrEqual(chunks.count, 3)
        XCTAssertEqual(chunks.first?.rowID, "l1")
        XCTAssertEqual(chunks.first?.message.replyTo, reply)
        XCTAssertEqual(chunks.first?.message.sectionTimestamp, "Today")
        XCTAssertTrue(chunks.first?.message.reactions.isEmpty ?? false)
        XCTAssertNil(chunks.first?.message.deliveryStatus)

        XCTAssertNil(chunks.last?.message.replyTo)
        XCTAssertNil(chunks.last?.message.sectionTimestamp)
        XCTAssertEqual(chunks.last?.message.reactions, [reaction])
        XCTAssertEqual(chunks.last?.message.deliveryStatus, "Delivered")

        for chunk in chunks {
            XCTAssertLessThanOrEqual(chunk.message.text.count, 1000)
        }

        let originalGroup = MessageGroupInfo(position: .single, samePrev: false, sameNext: false, isThreadFinal: true)
        XCTAssertEqual(LongMessageSplitter.groupingInfo(original: originalGroup, chunkIndex: 0, chunkCount: chunks.count).position, .top)
        XCTAssertEqual(LongMessageSplitter.groupingInfo(original: originalGroup, chunkIndex: 1, chunkCount: chunks.count).position, .middle)
        let lastGroup = LongMessageSplitter.groupingInfo(original: originalGroup, chunkIndex: chunks.count - 1, chunkCount: chunks.count)
        XCTAssertEqual(lastGroup.position, BubbleGroupPosition.bottom)
        XCTAssertTrue(lastGroup.isThreadFinal)
    }

    @MainActor
    func testUnsentMessagePlaceholderStateAndHeight() {
        let unsentExplicit = Message(id: "u1", senderName: "gêi", isOutgoing: false, text: "hidden", isUnsent: true)
        let unsentEmpty = Message(id: "u2", senderName: "gêi", isOutgoing: false, text: "")
        let normal = Message(id: "n1", senderName: "gêi", isOutgoing: false, text: "vcl")
        let system = Message(id: "s1", senderName: "System", isOutgoing: false, text: "", isAdmin: true)
        let optimistic = Message(id: "o1", senderName: "Me", isOutgoing: true, text: "", isOptimistic: true)

        XCTAssertTrue(unsentExplicit.isEffectivelyUnsent)
        XCTAssertTrue(unsentEmpty.isEffectivelyUnsent)
        XCTAssertFalse(normal.isEffectivelyUnsent)
        XCTAssertFalse(system.isEffectivelyUnsent)
        XCTAssertFalse(optimistic.isEffectivelyUnsent)
        XCTAssertFalse(FastTextMessageCellView.canRender(unsentEmpty))

        let vi = L10n(language: .vietnamese)
        let en = L10n(language: .english)
        XCTAssertEqual(vi.chat.messageUnsentBySender("gêi"), "gêi đã xóa một tin nhắn")
        XCTAssertEqual(vi.chat.messageUnsentByYou, "Bạn đã xóa một tin nhắn")
        XCTAssertEqual(en.chat.messageUnsentBySender("gêi"), "gêi unsent a message")
        XCTAssertEqual(en.chat.messageUnsentByYou, "You unsent a message")

        let cache = ChatRowHeightCache()
        let config = ChatTableRenderConfig(
            threadID: "t1",
            isGroup: true,
            headerTitle: "Group",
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
        let grouping = MessageGroupInfo(position: .single, samePrev: false, sameNext: false, isThreadFinal: true)
        let unsentH = cache.height(for: .message(id: "u2", message: unsentEmpty, grouping: grouping, isFirstMessage: false, isHighlighted: false), config: config)
        let normalH = cache.height(for: .message(id: "n1", message: normal, grouping: grouping, isFirstMessage: false, isHighlighted: false), config: config)
        XCTAssertEqual(unsentH, normalH)
    }

    @MainActor
    func testComposerLineHeightRemainsConstantWithEmoji() {
        GoogleSansFont.registerBundledFaces()
        let font = GoogleSansFont.nsFont(size: 13.5, weight: .regular)
        let paragraphStyle = MetaEmojiText.fixedLineParagraphStyle(for: font)

        func measureComposerUsedHeight(_ text: String) -> CGFloat {
            let tv = ComposerNSTextView(frame: NSRect(x: 0, y: 0, width: 320, height: 100))
            tv.isRichText = false
            tv.font = font
            tv.defaultParagraphStyle = paragraphStyle
            tv.typingAttributes = [
                .font: font,
                .foregroundColor: NSColor.labelColor,
                .paragraphStyle: paragraphStyle
            ]
            tv.textContainerInset = NSSize(width: 0, height: 6)
            tv.textContainer?.widthTracksTextView = true
            tv.textStorage?.setAttributedString(NSAttributedString(
                string: text,
                attributes: [
                    .font: font,
                    .foregroundColor: NSColor.labelColor,
                    .paragraphStyle: paragraphStyle
                ]
            ))
            tv.layoutManager?.ensureLayout(for: tv.textContainer!)
            return tv.layoutManager?.usedRect(for: tv.textContainer!).height ?? 0
        }

        let plainUsed = measureComposerUsedHeight("Hello")
        let emojiUsed = measureComposerUsedHeight("Hello 🤣😾❤️")
        XCTAssertEqual(plainUsed, emojiUsed, "Composer line height must not grow when emojis are entered")
        XCTAssertLessThanOrEqual(ceil(emojiUsed + 12), 30)
    }
}
