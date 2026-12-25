import AppKit
import SwiftUI

enum MessageSearchHighlight {
    static func ranges(in text: String, query: String?) -> [NSRange] {
        guard let query, !query.isEmpty else { return [] }
        let source = text as NSString
        var result: [NSRange] = []
        var start = 0
        while start < source.length {
            let match = source.range(of: query, options: [.caseInsensitive, .diacriticInsensitive],
                                     range: NSRange(location: start, length: source.length - start))
            guard match.location != NSNotFound, match.length > 0 else { break }
            result.append(match)
            start = NSMaxRange(match)
        }
        return result
    }
}

enum MetaEmojiText {
    enum Segment: Equatable, Sendable {
        case text(String)
        case emoji(String)
    }

    /// Splits a string by Swift grapheme cluster without breaking ZWJ sequences,
    /// skin-tone modifiers, or Vietnamese combining diacritics.
    static func split(_ text: String, store: MetaEmojiStore = .shared) -> [Segment] {
        guard !text.isEmpty else { return [] }
        var segments: [Segment] = []
        var buffer = ""

        for ch in text {
            let s = String(ch)
            if MetaEmojiStore.mightBeEmoji(ch) && store.hasImage(for: s) {
                if !buffer.isEmpty {
                    segments.append(.text(buffer))
                    buffer.removeAll(keepingCapacity: true)
                }
                segments.append(.emoji(s))
            } else {
                buffer.append(ch)
            }
        }

        if !buffer.isEmpty {
            segments.append(.text(buffer))
        }
        return segments
    }

    /// Returns whether `text` contains at least one emoji backed by the Meta sprite sheet.
    static func containsMetaEmoji(_ text: String, store: MetaEmojiStore = .shared) -> Bool {
        for ch in text {
            if MetaEmojiStore.mightBeEmoji(ch) && store.hasImage(for: String(ch)) {
                return true
            }
        }
        return false
    }

    /// Optical square size for an inline emoji drawn alongside text of `pointSize`.
    static func inlineEmojiSize(for pointSize: CGFloat) -> CGFloat {
        round(pointSize * 1.08)
    }

    /// Optical square size clamped strictly inside `font`'s vertical line box (`ascender - descender`)
    /// so inline emoji attachments never inflate line height above sibling plain-text lines.
    static func inlineEmojiSize(for font: NSFont) -> CGFloat {
        let lineBox = max(1, floor(font.ascender - font.descender))
        return min(inlineEmojiSize(for: font.pointSize), lineBox)
    }

    /// Vertical baseline adjustment centering an inline emoji against `fontCapHeight`
    /// without pushing the line box excessively below the font descender.
    static func inlineEmojiVerticalOffset(fontCapHeight: CGFloat, side: CGFloat) -> CGFloat {
        max(-2, round((fontCapHeight - side) * 0.5))
    }

    /// Vertical baseline offset guaranteed to keep `[offset, offset + side]` strictly inside
    /// `[font.descender, font.ascender]`.
    static func inlineEmojiVerticalOffset(for font: NSFont, side: CGFloat) -> CGFloat {
        let centered = round((font.capHeight - side) * 0.5)
        let minOffset = ceil(font.descender)
        let maxOffset = floor(font.ascender - side)
        if minOffset <= maxOffset {
            return max(minOffset, min(maxOffset, centered))
        }
        return minOffset
    }

    /// Exact integer line height for `font`, locking mixed text/emoji lines to a uniform height.
    static func fixedLineHeight(for font: NSFont) -> CGFloat {
        ceil(font.ascender - font.descender + font.leading)
    }

    /// Paragraph style locking `minimumLineHeight` and `maximumLineHeight` to `fixedLineHeight(for: font)`
    /// so neither `NSTextAttachment` nor rare fallback emoji fonts can expand a single line box.
    static func fixedLineParagraphStyle(for font: NSFont) -> NSParagraphStyle {
        let lh = fixedLineHeight(for: font)
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = lh
        style.maximumLineHeight = lh
        style.lineBreakMode = .byWordWrapping
        return style
    }

    /// Creates an `NSAttributedString` replacing mapped emojis with inline `NSTextAttachment`s
    /// sized to match the given font's optical line height. Mention ranges (UTF-16 offsets into `text`)
    /// are preserved accurately.
    @MainActor
    static func makeNSAttributedString(
        text: String,
        font: NSFont,
        textColor: NSColor,
        mentions: [MessageMention]? = nil,
        mentionFont: NSFont? = nil,
        mentionBackground: NSColor? = nil,
        searchQuery: String? = nil,
        store: MetaEmojiStore = .shared
    ) -> NSAttributedString {
        let paragraphStyle = fixedLineParagraphStyle(for: font)
        // First apply mention styling on the raw UTF-16 string so offsets match exactly.
        let base = NSMutableAttributedString(
            string: text,
            attributes: [
                .font: font,
                .foregroundColor: textColor,
                .paragraphStyle: paragraphStyle
            ]
        )
        if let mentions, !mentions.isEmpty {
            let bold = mentionFont ?? font
            for mention in mentions {
                let r = NSRange(location: mention.offset, length: mention.length)
                if r.location >= 0, r.location + r.length <= base.length, r.length > 0 {
                    var attrs: [NSAttributedString.Key: Any] = [.font: bold]
                    if let mentionBackground {
                        attrs[.backgroundColor] = mentionBackground
                    }
                    base.addAttributes(attrs, range: r)
                }
            }
        }
        for range in MessageSearchHighlight.ranges(in: text, query: searchQuery) {
            base.addAttributes([.backgroundColor: NSColor.systemYellow, .foregroundColor: NSColor.black], range: range)
        }

        guard containsMetaEmoji(text, store: store) else {
            return base
        }

        let side = Self.inlineEmojiSize(for: font)
        let yOffset = Self.inlineEmojiVerticalOffset(for: font, side: side)
        let result = NSMutableAttributedString()
        var utf16Cursor = 0

        for ch in text {
            let s = String(ch)
            let len = (s as NSString).length
            let charRange = NSRange(location: utf16Cursor, length: len)
            if MetaEmojiStore.mightBeEmoji(ch),
               let image = store.image(for: s) {
                let attachment = NSTextAttachment()
                attachment.image = image
                attachment.bounds = CGRect(x: 0, y: yOffset, width: side, height: side)
                let attachAttr = NSMutableAttributedString(attachment: attachment)
                attachAttr.addAttribute(.paragraphStyle, value: paragraphStyle, range: NSRange(location: 0, length: attachAttr.length))
                if let bg = base.attribute(.backgroundColor, at: utf16Cursor, effectiveRange: nil) {
                    attachAttr.addAttribute(.backgroundColor, value: bg, range: NSRange(location: 0, length: attachAttr.length))
                }
                result.append(attachAttr)
            } else {
                result.append(base.attributedSubstring(from: charRange))
            }
            utf16Cursor += len
        }

        return result
    }

    /// Creates a SwiftUI `Text` with inline Meta emoji images while keeping text selectable.
    @MainActor
    static func makeSwiftUIText(
        text: String,
        font: Font,
        pointSize: CGFloat,
        mentions: [MessageMention]? = nil,
        isOutgoing: Bool = false,
        includeLinks: Bool = false,
        mentionLinkScheme: String? = nil,
        searchQuery: String? = nil,
        linkColor: Color? = nil,
        store: MetaEmojiStore = .shared
    ) -> Text {
        var styled = AttributedString(text)
        if let mentions, !mentions.isEmpty {
            let pillColor = isOutgoing ? Color.white.opacity(0.18) : Color.blue.opacity(0.22)
            for mention in mentions {
                let nsRange = NSRange(location: mention.offset, length: mention.length)
                guard let range = Range(nsRange, in: text),
                      let lower = AttributedString.Index(range.lowerBound, within: styled),
                      let upper = AttributedString.Index(range.upperBound, within: styled) else { continue }
                styled[lower..<upper].font = .googleSans(size: pointSize, weight: .semibold)
                styled[lower..<upper].backgroundColor = pillColor
                if let scheme = mentionLinkScheme,
                   mention.type != "everyone",
                   !mention.userID.isEmpty,
                   let url = URL(string: "\(scheme)://\(mention.userID)") {
                    styled[lower..<upper].link = url
                    if isOutgoing {
                        styled[lower..<upper].foregroundColor = linkColor ?? .white
                    }
                }
            }
        }
        if includeLinks,
           let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) {
            for match in detector.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                guard let url = match.url, ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
                      let range = Range(match.range, in: text),
                      let lower = AttributedString.Index(range.lowerBound, within: styled),
                      let upper = AttributedString.Index(range.upperBound, within: styled) else { continue }
                styled[lower..<upper].link = url
                if let resolvedLinkColor = linkColor ?? (isOutgoing ? .white : nil) {
                    styled[lower..<upper].foregroundColor = resolvedLinkColor
                }
                styled[lower..<upper].underlineStyle = .single
            }
        }
        for range in MessageSearchHighlight.ranges(in: text, query: searchQuery) {
            guard let stringRange = Range(range, in: text),
                  let lower = AttributedString.Index(stringRange.lowerBound, within: styled),
                  let upper = AttributedString.Index(stringRange.upperBound, within: styled) else { continue }
            styled[lower..<upper].backgroundColor = .yellow
            styled[lower..<upper].foregroundColor = .black
        }

        guard containsMetaEmoji(text, store: store) else {
            return Text(styled).font(font)
        }

        let nsFont = GoogleSansFont.nsFont(size: pointSize, weight: .regular)
        let side = Self.inlineEmojiSize(for: nsFont)
        let baselineOffset = Self.inlineEmojiVerticalOffset(for: nsFont, side: side)
        var combined = Text("")
        var currentRun = ""

        func flushRun(endingAt endIndex: String.Index) {
            guard !currentRun.isEmpty else { return }
            let startIndex = text.index(endIndex, offsetBy: -currentRun.count)
            if let lower = AttributedString.Index(startIndex, within: styled),
               let upper = AttributedString.Index(endIndex, within: styled) {
                combined = combined + Text(AttributedString(styled[lower..<upper])).font(font)
            } else {
                combined = combined + Text(currentRun).font(font)
            }
            currentRun.removeAll(keepingCapacity: true)
        }

        var idx = text.startIndex
        while idx < text.endIndex {
            let nextIdx = text.index(after: idx)
            let ch = text[idx]
            let s = String(ch)
            if MetaEmojiStore.mightBeEmoji(ch),
               let image = store.image(for: s) {
                flushRun(endingAt: idx)
                let resized = Self.resizedImage(image, side: side)
                combined = combined + Text(
                    Image(nsImage: resized)
                        .interpolation(.high)
                )
                .baselineOffset(baselineOffset)
            } else {
                currentRun.append(ch)
            }
            idx = nextIdx
        }
        flushRun(endingAt: text.endIndex)
        return combined
    }

    @MainActor
    private static let resizedCache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 1024
        return c
    }()

    @MainActor
    static func resizedImage(_ source: NSImage, side: CGFloat) -> NSImage {
        let key = "\(ObjectIdentifier(source).hashValue)_\(Int(side))" as NSString
        if let cached = resizedCache.object(forKey: key) {
            return cached
        }
        let targetSize = NSSize(width: side, height: side)
        let copy = NSImage(size: targetSize)
        copy.lockFocus()
        NSGraphicsContext.current?.imageInterpolation = .high
        source.draw(
            in: NSRect(origin: .zero, size: targetSize),
            from: NSRect(origin: .zero, size: source.size),
            operation: .copy,
            fraction: 1.0
        )
        copy.unlockFocus()
        resizedCache.setObject(copy, forKey: key)
        return copy
    }
}
