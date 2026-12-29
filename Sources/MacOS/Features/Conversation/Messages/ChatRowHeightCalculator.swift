import AppKit
import Foundation

/// Deterministic, O(1)-cached row height engine for `NativeMessageTableView`.
/// Eliminates AppKit `usesAutomaticRowHeights` mid-scroll height re-estimation
/// so 120Hz trackpad momentum is never interrupted by document height drift.
@MainActor
final class ChatRowHeightCache {
    struct Key: Hashable {
        let messageID: String
        let textHash: Int
        let widthBucket: Int
        let fontSize: Int
        let fontID: String
        let isCompact: Bool
        let isZalo: Bool
        let hideMatchingLinkText: Bool
        let showZaloTime: Bool
        let hasSectionTimestamp: Bool
        let showSenderLabel: Bool
        let topSpacing: Int
        let isThreadFinal: Bool
        let reactionCount: Int
        let attachments: [MessageAttachment]
        let reply: ReplyPreview?
        let hasPoll: Bool
        let isSystemMessage: Bool
        let isUnsent: Bool
        let hasDeliveryOrReceipts: Bool
        let mentions: [MessageMention]?
    }

    private var cache: [Key: CGFloat] = [:]
    private let maxEntries = 6000

    func invalidateAll() {
        cache.removeAll(keepingCapacity: true)
    }

    func height(for row: ChatTableRow, config: ChatTableRenderConfig) -> CGFloat {
        switch row {
        case .historyHeader(let state):
            return state == .loading ? OlderMessagesSkeletonView.height : 36
        case .typingIndicator:
            return 46
        case .bottomSpacer:
            return 14
        case .message(_, let msg, let grouping, let isFirstMessage, _):
            let showSender = config.isGroup && !msg.isOutgoing && !grouping.samePrev && !msg.senderName.isEmpty
            let topSpacing: CGFloat = isFirstMessage ? 0 : (grouping.samePrev ? 2 : 10)
            let hasDeliveryOrReceipts = (msg.isOutgoing && grouping.isThreadFinal && (!(msg.deliveryStatus ?? "").isEmpty || msg.isOptimistic))
                || !msg.readReceipts.isEmpty
            let showZaloTime = config.isZaloReactionStyle && (grouping.position == .single || grouping.position == .bottom)
            let key = Key(
                messageID: msg.id,
                textHash: msg.text.hashValue,
                widthBucket: Int(config.maxBubbleWidth.rounded()),
                fontSize: Int((config.fontSize * 10).rounded()),
                fontID: config.fontID,
                isCompact: config.isCompact,
                isZalo: config.isZaloReactionStyle,
                hideMatchingLinkText: config.hideMatchingLinkText,
                showZaloTime: showZaloTime,
                hasSectionTimestamp: !(msg.sectionTimestamp ?? "").isEmpty,
                showSenderLabel: showSender,
                topSpacing: Int(topSpacing),
                isThreadFinal: grouping.isThreadFinal,
                reactionCount: msg.reactions.count,
                attachments: msg.attachments,
                reply: msg.replyTo,
                hasPoll: msg.poll != nil,
                isSystemMessage: msg.isSystemMessage,
                isUnsent: msg.isEffectivelyUnsent,
                hasDeliveryOrReceipts: hasDeliveryOrReceipts,
                mentions: msg.mentions
            )
            if let cached = cache[key] {
                return cached
            }
            let measured = Self.measureMessageHeight(
                msg,
                showSenderLabel: showSender,
                topSpacing: topSpacing,
                hasDeliveryOrReceipts: hasDeliveryOrReceipts,
                showZaloTime: showZaloTime,
                config: config
            )
            if cache.count >= maxEntries {
                cache.removeAll(keepingCapacity: true)
            }
            cache[key] = measured
            return measured
        }
    }

    static func measureMessageHeight(
        _ msg: Message,
        showSenderLabel: Bool,
        topSpacing: CGFloat,
        hasDeliveryOrReceipts: Bool,
        showZaloTime: Bool = false,
        config: ChatTableRenderConfig
    ) -> CGFloat {
        var total: CGFloat = topSpacing

        if let section = msg.sectionTimestamp, !section.isEmpty {
            total += 34
        }
        if msg.isSystemMessage {
            let font = GoogleSansFont.nsFont(size: 12, weight: .regular)
            let maxWidth = max(160, config.maxBubbleWidth * 1.45)
            let attr = MetaEmojiText.makeNSAttributedString(text: msg.text, font: font, textColor: .secondaryLabelColor)
            let rect = attr.boundingRect(
                with: CGSize(width: maxWidth, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading]
            )
            let textHeight = max(MetaEmojiText.fixedLineHeight(for: font), ceil(rect.height))
            total += textHeight + 12
            if !msg.readReceipts.isEmpty || !msg.seenByAvatars.isEmpty {
                total += 18
            }
            return max(28, ceil(total))
        }
        if showSenderLabel {
            total += 18
        }
        if let reply = msg.replyTo, let size = reply.mediaSize(maxWidth: min(112, config.maxBubbleWidth)) {
            total += 20 + size.height
        } else if let reply = msg.replyTo {
            let replyHeaderFont = GoogleSansFont.nsFont(size: 12, weight: .regular)
            let replyHeaderHeight = MetaEmojiText.fixedLineHeight(for: replyHeaderFont)
            let replyFont = GoogleSansFont.nsFont(size: 13, weight: .regular)
            let replyLineHeight = MetaEmojiText.fixedLineHeight(for: replyFont)
            let maxQuoteTextHeight = ceil(replyLineHeight * 2)
            let replyText = reply.snippet.isEmpty ? "Quote unavailable" : reply.snippet
            let maxReplyW = max(80, config.maxBubbleWidth - 24)
            let replyAttr = MetaEmojiText.makeNSAttributedString(
                text: replyText,
                font: replyFont,
                textColor: .secondaryLabelColor
            )
            let rect = replyAttr.boundingRect(
                with: CGSize(width: maxReplyW, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading]
            )
            // header line + spacing (4) + quote padding (14)
            // (VStack spacing 3 cancels replyPreview's padding(.bottom, -3))
            total += replyHeaderHeight + 4 + min(maxQuoteTextHeight, ceil(rect.height)) + 14
        }

        if msg.isEffectivelyUnsent {
            let vPad: CGFloat = config.isCompact ? 14 : 18
            let font = GoogleSansFont.nsFont(size: config.fontSize, weight: .regular)
            let lineH = MetaEmojiText.fixedLineHeight(for: font)
            total += max(config.isCompact ? 30 : 34, lineH + vPad)
            return max(config.isCompact ? 30 : 34, ceil(total))
        }

        // Attachments
        for att in msg.attachments {
            switch att.kind {
            case "image":
                let maxW = min(280, config.maxBubbleWidth)
                let ratio = att.aspectRatio.map { max(0.25, CGFloat($0)) }
                let h = min(280, (ratio == nil ? min(180, maxW) : maxW) / max(0.01, ratio ?? 1.5))
                total += ceil(h) + 4
            case "sticker":
                let ratio = att.aspectRatio.map { max(0.25, CGFloat($0)) } ?? 1.0
                let h = min(112, max(56, 96 / ratio))
                total += ceil(h) + 4
            case "video":
                total += ceil(VideoPreviewBubble.size(for: att, maxWidth: min(280, config.maxBubbleWidth)).height) + 4
            case "audio":
                total += 56
            case "file":
                if config.isZaloReactionStyle {
                    let hasPreview = !(att.previewURL ?? "").isEmpty
                    total += (hasPreview ? 210 : 88)
                } else {
                    total += 54
                }
            case "zalo_contact":
                let hasUserID = !att.id.isEmpty || !(att.previewDescription ?? "").isEmpty
                total += hasUserID ? 112 : 78
            case "zalo_call":
                let hasDuration = (att.fileSize ?? 0) > 0
                total += hasDuration ? 74 : 58
            case "location":
                let hasCoords = (att.previewDescription?.split(separator: ",").count ?? 0) == 2
                total += hasCoords ? 182 : 46
            case "board":
                if let raw = att.previewDescription?.data(using: .utf8),
                   let parts = try? JSONSerialization.jsonObject(with: raw) as? [[String: Any]],
                   !parts.isEmpty {
                    let hasHeaderThumb = !((parts[0]["thumb"] as? String) ?? "").isEmpty
                    var boardH: CGFloat = (hasHeaderThumb ? 158 : 0) + 64
                    if parts.count > 1 {
                        boardH += CGFloat(parts.count - 1) * 54
                    }
                    total += boardH + 4
                } else {
                    total += 180
                }
            case "link":
                if att.playableURL?.contains("zinst-stc.zadn.vn") == true {
                    total += 260
                } else if att.compact == true { total += ZaloCompactLinkCard.height + 3 }
                else if let layout = LinkPreviewLayout(attachment: att, width: min(280, config.maxBubbleWidth)) {
                    // messageBodyContent separates attachments with a 3 pt spacing.
                    total += layout.height + 3
                }
            default:
                total += 54
            }
        }

        if let poll = msg.poll {
            total += 52 + CGFloat(poll.options.count) * 44
        }

        if LinkPreviewTextPresentation.visibleText(msg.text, attachments: msg.attachments, hideMatchingURL: config.hideMatchingLinkText) != nil, msg.poll == nil {
            if msg.isStandaloneBigEmoji {
                total += 48
            } else {
                let hPad: CGFloat = config.isCompact ? 24 : 28
                let vPad: CGFloat = config.isCompact ? 14 : 18
                let font = GoogleSansFont.nsFont(size: config.fontSize, weight: .regular)
                let textWidth = max(44, config.maxBubbleWidth - hPad)
                let textHeight = measureTextBubbleHeight(
                    message: msg,
                    config: config,
                    font: font,
                    maxTextWidth: textWidth
                )
                total += max(config.isCompact ? 30 : 34, textHeight + (showZaloTime ? 17 : 0) + vPad)
            }
        }

        if !msg.reactions.isEmpty {
            total += 16
        }
        if hasDeliveryOrReceipts {
            total += 18
        }

        return max(config.isCompact ? 30 : 34, ceil(total))
    }

    /// Single source of truth for text-bubble vertical measurement shared by
    /// `ChatRowHeightCache` and `FastTextMessageCellView.layout()`.
    static func measureTextBubbleHeight(
        message: Message,
        config: ChatTableRenderConfig,
        font: NSFont,
        maxTextWidth: CGFloat
    ) -> CGFloat {
        let boldFont = GoogleSansFont.nsFont(size: config.fontSize, weight: .bold)
        let attr = MetaEmojiText.makeNSAttributedString(
            text: message.text,
            font: font,
            textColor: .labelColor,
            mentions: message.mentions,
            mentionFont: boldFont
        )
        return MessageAttributedTextView.measureSize(
            attributedString: attr,
            font: font,
            maxWidth: maxTextWidth
        ).height
    }
}
