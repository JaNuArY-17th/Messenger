import AppKit
import SwiftUI

/// Read-only AppKit/CoreText text view shared by SwiftUI `MessageBubbleView` (`textBubble`
/// and `replyPreview`) so line heights match `FastTextMessageCellView` and `ChatRowHeightCache`
/// to the exact pixel — even when inline Meta emojis or fallback system emojis are present.
struct MessageAttributedTextView: NSViewRepresentable {
    let text: String
    let fontSize: CGFloat
    let weight: Font.Weight
    let textColor: NSColor
    var mentions: [MessageMention]? = nil
    var isOutgoing: Bool = false
    var includeLinks: Bool = false
    var mentionLinkScheme: String? = nil
    var searchQuery: String? = nil
    var linkColor: NSColor? = nil
    var mentionColor: NSColor? = nil
    var isSelectable: Bool = true
    var maxLines: Int = 0

    @Environment(\.openURL) private var openURL

    func makeCoordinator() -> Coordinator {
        Coordinator(openURL: openURL)
    }

    func makeNSView(context: Context) -> BubbleMessageTextView {
        let textView = BubbleMessageTextView()
        // Force TextKit 1 (`NSLayoutManager`) so rendering matches `ChatRowHeightCache`
        // and `FastTextMessageCellView` pixel-for-pixel with zero wrapping drift.
        _ = textView.layoutManager
        textView.delegate = context.coordinator
        textView.isEditable = false
        textView.isRichText = false
        textView.drawsBackground = false
        textView.backgroundColor = .clear
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.textContainerInset = .zero
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.heightTracksTextView = false
        textView.linkTextAttributes = [:]
        textView.allowsUndo = false
        textView.setContentHuggingPriority(.required, for: .vertical)
        textView.setContentCompressionResistancePriority(.required, for: .vertical)
        textView.setContentHuggingPriority(.required, for: .horizontal)
        textView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        configure(textView, coordinator: context.coordinator)
        return textView
    }

    func updateNSView(_ nsView: BubbleMessageTextView, context: Context) {
        context.coordinator.openURL = openURL
        configure(nsView, coordinator: context.coordinator)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: BubbleMessageTextView, context: Context) -> CGSize? {
        let maxWidth = proposal.width.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? 10_000
        let attr = makeAttributedString()
        let font = GoogleSansFont.nsFont(size: fontSize, weight: weight)
        let size = Self.measureSize(
            attributedString: attr,
            font: font,
            maxWidth: maxWidth,
            maxLines: maxLines
        )
        return size
    }

    private func configure(_ textView: BubbleMessageTextView, coordinator: Coordinator) {
        textView.isSelectable = isSelectable
        textView.passesClicksThrough = !isSelectable
        textView.textContainer?.maximumNumberOfLines = maxLines
        textView.textContainer?.lineBreakMode = maxLines > 0 ? .byTruncatingTail : .byWordWrapping

        let attr = makeAttributedString()
        let signature = CacheSignature(
            text: text,
            fontSize: fontSize,
            weight: weight,
            textColor: textColor,
            mentions: mentions,
            isOutgoing: isOutgoing,
            includeLinks: includeLinks,
            mentionLinkScheme: mentionLinkScheme,
            searchQuery: searchQuery,
            linkColor: linkColor,
            mentionColor: mentionColor,
            maxLines: maxLines,
            activeFontID: AppFontManager.shared.activeFontID
        )
        if coordinator.lastSignature != signature {
            coordinator.lastSignature = signature
            textView.textStorage?.setAttributedString(attr)
            textView.invalidateIntrinsicContentSize()
        }
    }

    @MainActor
    func makeAttributedString() -> NSAttributedString {
        let font = GoogleSansFont.nsFont(size: fontSize, weight: weight)
        let boldFont = GoogleSansFont.nsFont(size: fontSize, weight: .bold)
        let mutable = NSMutableAttributedString(
            attributedString: MetaEmojiText.makeNSAttributedString(
                text: text,
                font: font,
                textColor: textColor,
                mentions: mentions,
                mentionFont: boldFont,
                searchQuery: searchQuery
            )
        )

        // Apply truncation lineBreakMode when line-limited (e.g. reply preview max 2 lines)
        // while keeping minimumLineHeight == maximumLineHeight locked.
        if maxLines > 0 {
            let lh = MetaEmojiText.fixedLineHeight(for: font)
            let style = NSMutableParagraphStyle()
            style.minimumLineHeight = lh
            style.maximumLineHeight = lh
            style.lineBreakMode = .byTruncatingTail
            mutable.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: mutable.length))
        }

        // Apply mention links & link styling matching `MetaEmojiText.makeSwiftUIText`.
        let normalizedMentions = MentionMatcher.normalizedRanges(in: text, mentions: mentions)
        if let scheme = mentionLinkScheme {
            let resolvedMentionColor = mentionColor ?? (isOutgoing ? (linkColor ?? .white) : .labelColor)
            for item in normalizedMentions {
                guard item.mention.type != "everyone",
                      !item.mention.userID.isEmpty,
                      let url = URL(string: "\(scheme)://\(item.mention.userID)") else { continue }
                let mappedRange = mappedRangeInAttributedString(original: text, utf16Range: item.nsRange, targetLength: mutable.length)
                if mappedRange.length > 0 {
                    mutable.addAttributes([
                        .link: url,
                        .foregroundColor: resolvedMentionColor
                    ], range: mappedRange)
                }
            }
        }

        if includeLinks, !MetaEmojiText.containsMetaEmoji(text),
           let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) {
            let resolvedLinkColor = linkColor ?? (isOutgoing ? .white : nil)
            for match in detector.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                let overlapsMention = normalizedMentions.contains { item in
                    NSIntersectionRange(item.nsRange, match.range).length > 0
                }
                guard !overlapsMention,
                      let url = match.url,
                      ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
                      match.range.location + match.range.length <= mutable.length else { continue }
                var attrs: [NSAttributedString.Key: Any] = [
                    .link: url,
                    .underlineStyle: NSUnderlineStyle.single.rawValue
                ]
                if let resolvedLinkColor {
                    attrs[.foregroundColor] = resolvedLinkColor
                }
                mutable.addAttributes(attrs, range: match.range)
            }
        } else if includeLinks, MetaEmojiText.containsMetaEmoji(text),
                  let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) {
            let resolvedLinkColor = linkColor ?? (isOutgoing ? .white : nil)
            for match in detector.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                let overlapsMention = normalizedMentions.contains { item in
                    NSIntersectionRange(item.nsRange, match.range).length > 0
                }
                guard !overlapsMention,
                      let url = match.url,
                      ["https", "http"].contains(url.scheme?.lowercased() ?? "") else { continue }
                let mappedRange = mappedRangeInAttributedString(original: text, utf16Range: match.range, targetLength: mutable.length)
                guard mappedRange.length > 0 else { continue }
                var attrs: [NSAttributedString.Key: Any] = [
                    .link: url,
                    .underlineStyle: NSUnderlineStyle.single.rawValue
                ]
                if let resolvedLinkColor {
                    attrs[.foregroundColor] = resolvedLinkColor
                }
                mutable.addAttributes(attrs, range: mappedRange)
            }
        }

        return mutable
    }

    /// Maps a UTF-16 range in `original` to the corresponding range after Meta emojis are
    /// replaced with 1-character `NSTextAttachment` placeholders.
    private func mappedRangeInAttributedString(original: String, utf16Range: NSRange, targetLength: Int) -> NSRange {
        let endUTF16 = utf16Range.location + utf16Range.length
        var origCursor = 0
        var attrCursor = 0
        var mappedStart: Int?
        var mappedEnd: Int?

        for ch in original {
            if mappedStart == nil && origCursor >= utf16Range.location {
                mappedStart = attrCursor
            }
            let s = String(ch)
            let origLen = (s as NSString).length
            let isEmoji = MetaEmojiStore.mightBeEmoji(ch) && MetaEmojiStore.shared.hasImage(for: s)
            let attrLen = isEmoji ? 1 : origLen
            origCursor += origLen
            attrCursor += attrLen
            if mappedEnd == nil && origCursor >= endUTF16 {
                mappedEnd = attrCursor
                break
            }
        }

        let start = min(mappedStart ?? 0, targetLength)
        let end = min(max(start, mappedEnd ?? start), targetLength)
        return NSRange(location: start, length: end - start)
    }

    static func measureSize(
        attributedString: NSAttributedString,
        font: NSFont,
        maxWidth: CGFloat,
        maxLines: Int = 0
    ) -> CGSize {
        let lineHeight = MetaEmojiText.fixedLineHeight(for: font)
        guard attributedString.length > 0 else {
            return CGSize(width: 0, height: lineHeight)
        }
        let safeWidth = max(1, floor(maxWidth))
        let storage = NSTextStorage(attributedString: attributedString)
        let layoutManager = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: safeWidth, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layoutManager.addTextContainer(container)
        storage.addLayoutManager(layoutManager)
        layoutManager.ensureLayout(for: container)
        let used = layoutManager.usedRect(for: container)
        let width = min(safeWidth, ceil(used.width))
        var height = max(lineHeight, ceil(used.height))
        if maxLines > 0 {
            height = min(height, ceil(lineHeight * CGFloat(maxLines)))
        }
        return CGSize(width: width, height: height)
    }

    fileprivate struct CacheSignature: Equatable {
        let text: String
        let fontSize: CGFloat
        let weight: Font.Weight
        let textColor: NSColor
        let mentions: [MessageMention]?
        let isOutgoing: Bool
        let includeLinks: Bool
        let mentionLinkScheme: String?
        let searchQuery: String?
        let linkColor: NSColor?
        let mentionColor: NSColor?
        let maxLines: Int
        let activeFontID: String
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var openURL: OpenURLAction
        fileprivate var lastSignature: CacheSignature?

        init(openURL: OpenURLAction) {
            self.openURL = openURL
        }

        func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
            if let url = link as? URL {
                guard url.scheme?.lowercased() == "zalo-mention" || SafeURLOpener.isAllowedExternalURL(url) else {
                    return false
                }
                openURL(url)
                return true
            }
            if let str = link as? String, let url = URL(string: str) {
                guard url.scheme?.lowercased() == "zalo-mention" || SafeURLOpener.isAllowedExternalURL(url) else {
                    return false
                }
                openURL(url)
                return true
            }
            return false
        }
    }
}

final class BubbleMessageTextView: NSTextView {
    var passesClicksThrough = false

    override func hitTest(_ point: NSPoint) -> NSView? {
        if passesClicksThrough {
            return nil
        }
        return super.hitTest(point)
    }

    override func scrollRangeToVisible(_ range: NSRange) {}

    override func autoscroll(with event: NSEvent) -> Bool {
        false
    }
}
