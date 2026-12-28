import XCTest
@testable import MessengerNative

final class MetaEmojiTests: XCTestCase {
    func testLookupKeysNormalization() {
        XCTAssertEqual(MetaEmojiStore.lookupKeys(for: "👍"), ["1f44d"])
        XCTAssertEqual(MetaEmojiStore.lookupKeys(for: "❤️"), ["2764-fe0f", "2764"])
        XCTAssertEqual(MetaEmojiStore.lookupKeys(for: "❤"), ["2764"])
        XCTAssertEqual(MetaEmojiStore.lookupKeys(for: "👍🏽"), ["1f44d-1f3fd"])
        XCTAssertEqual(MetaEmojiStore.lookupKeys(for: "👨‍👩‍👧‍👦"), ["1f468-200d-1f469-200d-1f467-200d-1f466"])
    }

    func testSpriteSheetAndMapLoadSuccessfully() {
        let store = MetaEmojiStore.shared
        XCTAssertGreaterThan(store.loadedEntryCount, 4000)

        for emoji in ["❤️", "❤", "😆", "😮", "😢", "😠", "👍", "😂", "👍🏽", "👨‍👩‍👧‍👦"] {
            XCTAssertNotNil(store.coordinate(for: emoji), "Missing map coordinate for \(emoji)")
            let img = store.image(for: emoji)
            XCTAssertNotNil(img, "Failed to crop sprite image for \(emoji)")
            XCTAssertEqual(img?.size.width, 64)
            XCTAssertEqual(img?.size.height, 64)
        }
    }

    func testUnmappedEmojiReturnsNilForFallback() {
        XCTAssertNil(MetaEmojiStore.shared.image(for: "A"))
        // Unicode 18.0 emoji not present in emoji-datasource-facebook v16.0
        XCTAssertNil(MetaEmojiStore.shared.image(for: "\u{1FAEB}"))
    }

    func testSplitTextPreservesVietnameseAndZWJSequences() {
        let input = "Xin chào Việt Nam! 😂👨‍👩‍👧‍👦 tuyệt vời ❤️"
        let segments = MetaEmojiText.split(input)
        XCTAssertEqual(segments, [
            .text("Xin chào Việt Nam! "),
            .emoji("😂"),
            .emoji("👨‍👩‍👧‍👦"),
            .text(" tuyệt vời "),
            .emoji("❤️")
        ])
    }

    func testMightBeEmojiSkipsVietnameseDiacritics() {
        for ch: Character in ["a", "Z", "0", " ", "à", "á", "đ", "ế", "ệ", "ư", "ồ"] {
            XCTAssertFalse(MetaEmojiStore.mightBeEmoji(ch), "Expected \(ch) to be fast-rejected")
        }
        for ch: Character in ["❤️", "👍", "😂", "👨‍👩‍👧‍👦", "👍🏽"] {
            XCTAssertTrue(MetaEmojiStore.mightBeEmoji(ch), "Expected \(ch) to be treated as potential emoji")
        }
    }

    func testCroppingAndRasterizingPerformance() {
        let store = MetaEmojiStore.shared
        // Warm up the flattened sheet once.
        XCTAssertNotNil(store.image(for: "👍"))

        let samples = ["😀", "😃", "😄", "😁", "😆", "😅", "🤣", "😂", "🙂", "🙃", "❤️", "😍", "😢", "😠", "😮", "👍", "🙏", "🎉", "🔥", "✨"]
        let start = CFAbsoluteTimeGetCurrent()
        for _ in 0..<10 {
            for emoji in samples {
                let img = store.image(for: emoji)
                XCTAssertNotNil(img)
                _ = img?.cgImage(forProposedRect: nil, context: nil, hints: nil)
            }
        }
        let elapsed = CFAbsoluteTimeGetCurrent() - start
        XCTAssertLessThan(elapsed, 0.5, "Cropping 200 emojis took too long: \(elapsed)s")
    }

    func testEmojiCatalogGroupsSkinToneVariants() throws {
        guard let url = Bundle.module.url(forResource: "emoji-test", withExtension: "txt") else {
            return XCTFail("Missing emoji-test.txt")
        }
        let text = try String(contentsOf: url, encoding: .utf8)
        let grouped = EmojiCatalog.parseGroupedEntries(from: text)
        let people = grouped["People & Body"] ?? []

        XCTAssertFalse(people.isEmpty)
        XCTAssertFalse(people.contains { EmojiCatalog.containsSkinTone($0.emoji) }, "Grid should only show base yellow emojis")

        let wave = people.first { $0.emoji == "👋" }
        XCTAssertEqual(wave?.skinToneVariants.count, 5)
        for variant in wave?.skinToneVariants ?? [] {
            XCTAssertNotNil(MetaEmojiStore.shared.image(for: variant), "Missing Meta sprite image for \(variant)")
        }

        let olderWoman = people.first { $0.emoji == "👵" }
        XCTAssertEqual(olderWoman?.skinToneVariants.count, 5)

        let allEmojis = Set(grouped.values.flatMap { $0.map(\.emoji) })
        for broken in ["\u{1FAEB}", "\u{1FAF9}", "\u{1FAFA}", "\u{1FACC}", "\u{1FADD}", "\u{1F6D9}", "\u{1FA8B}", "\u{1FA8C}", "\u{1FA8D}"] {
            XCTAssertFalse(allEmojis.contains(broken), "Broken unsupported emoji \(broken) should be excluded")
        }
    }

    @MainActor
    func testRowHeightAccountsForEmojiAndReply() {
        let config = ChatTableRenderConfig(
            threadID: "t1",
            isGroup: false,
            headerTitle: "Test",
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
            isVietnamese: true,
            capabilities: .messenger,
            colorScheme: .dark,
            liquidGlassEnabled: true
        )

        let plainReply = Message(
            id: "1",
            senderName: "You",
            isOutgoing: true,
            text: "ye",
            replyTo: ReplyPreview(senderName: "Meep Morp", snippet: "ride bro")
        )
        let emojiReply = Message(
            id: "2",
            senderName: "You",
            isOutgoing: true,
            text: "ýe 🐧",
            replyTo: ReplyPreview(senderName: "Meep Morp", snippet: "ride bro 🐧")
        )

        let plainH = ChatRowHeightCache.measureMessageHeight(
            plainReply, showSenderLabel: false, topSpacing: 2, hasDeliveryOrReceipts: false, config: config
        )
        let emojiH = ChatRowHeightCache.measureMessageHeight(
            emojiReply, showSenderLabel: false, topSpacing: 2, hasDeliveryOrReceipts: false, config: config
        )

        XCTAssertGreaterThanOrEqual(emojiH, plainH)
        XCTAssertGreaterThanOrEqual(emojiH, 84, "Reply bubble with inline emoji must have enough height to prevent overlap")
        XCTAssertEqual(MetaEmojiText.inlineEmojiSize(for: 14), 16)
    }

    @MainActor
    func testMentionBoldingWithoutPillBackgroundAcrossEmoji() {
        let regular = GoogleSansFont.nsFont(size: 14, weight: .regular)
        let bold = GoogleSansFont.nsFont(size: 14, weight: .bold)
        let text = "😀 Chào @Nguyễn An nhé"
        // "😀" is 2 UTF-16 units -> "@Nguyễn An" starts at UTF-16 offset 8, length 10.
        let mention = MessageMention(userID: "42", offset: 8, length: 10, type: "person")
        let attr = MetaEmojiText.makeNSAttributedString(
            text: text,
            font: regular,
            textColor: .labelColor,
            mentions: [mention],
            mentionFont: bold,
            mentionBackground: nil
        )

        // The leading emoji becomes 1 NSTextAttachment char (length 1 instead of 2 UTF-16 units),
        // so "@Nguyễn An" now starts at index 7 in `attr`.
        let renderedMentionRange = (attr.string as NSString).range(of: "@Nguyễn An")
        XCTAssertNotEqual(renderedMentionRange.location, NSNotFound)
        let mentionFontAttr = attr.attribute(.font, at: renderedMentionRange.location, effectiveRange: nil) as? NSFont
        let mentionBgAttr = attr.attribute(.backgroundColor, at: renderedMentionRange.location, effectiveRange: nil)
        XCTAssertEqual(mentionFontAttr, bold)
        XCTAssertNil(mentionBgAttr, "Mentions in message bubbles should be bold only without a pill background")

        let plainRange = (attr.string as NSString).range(of: "Chào")
        let plainFontAttr = attr.attribute(.font, at: plainRange.location, effectiveRange: nil) as? NSFont
        XCTAssertEqual(plainFontAttr, regular)
    }
}
