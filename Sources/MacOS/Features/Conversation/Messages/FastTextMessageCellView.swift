import AppKit
import SwiftUI

private final class FlippedBubbleView: NSView {
    nonisolated override var isFlipped: Bool { true }
}

/// Pure AppKit/CALayer cell for standard text messages (~85% of chat rows).
/// Reuses lightweight AppKit subviews with direct frame layout (~0.08ms/reuse)
/// instead of SwiftUI `NSHostingView` (~3-5ms/reuse) to sustain locked 120fps scrolling.
@MainActor
final class FastTextMessageCellView: NSTableCellView {
    nonisolated override var isFlipped: Bool { true }

    struct BubbleCornerRadii: Equatable {
        let topLeft: CGFloat
        let topRight: CGFloat
        let bottomLeft: CGFloat
        let bottomRight: CGFloat
    }

    static func bubbleCornerRadii(
        isOutgoing: Bool,
        position: BubbleGroupPosition,
        fullRadius: CGFloat,
        bounds: CGRect
    ) -> BubbleCornerRadii {
        let full = min(fullRadius, bounds.height * 0.5, bounds.width * 0.5)
        let tight = min(CGFloat(4), full)
        if isOutgoing {
            switch position {
            case .single: return BubbleCornerRadii(topLeft: full, topRight: full, bottomLeft: full, bottomRight: full)
            case .top: return BubbleCornerRadii(topLeft: full, topRight: full, bottomLeft: full, bottomRight: tight)
            case .middle: return BubbleCornerRadii(topLeft: full, topRight: tight, bottomLeft: full, bottomRight: tight)
            case .bottom: return BubbleCornerRadii(topLeft: full, topRight: tight, bottomLeft: full, bottomRight: full)
            }
        } else {
            switch position {
            case .single: return BubbleCornerRadii(topLeft: full, topRight: full, bottomLeft: full, bottomRight: full)
            case .top: return BubbleCornerRadii(topLeft: full, topRight: full, bottomLeft: tight, bottomRight: full)
            case .middle: return BubbleCornerRadii(topLeft: tight, topRight: full, bottomLeft: tight, bottomRight: full)
            case .bottom: return BubbleCornerRadii(topLeft: tight, topRight: full, bottomLeft: full, bottomRight: full)
            }
        }
    }

    static func canRender(_ message: Message) -> Bool {
        !message.isEffectivelyUnsent
            && !message.text.isEmpty
            && message.attachments.isEmpty
            && message.poll == nil
            && message.replyTo == nil
            && !message.isStandaloneBigEmoji
            && !message.isSystemMessage
            && !message.id.hasPrefix("failed_")
            && !message.id.hasPrefix("uncertain_")
            && message.readReceipts.isEmpty
    }

    private let sectionLabel = NSTextField(labelWithString: "")
    private let senderLabel = NSTextField(labelWithString: "")
    private let avatarView = NSImageView()
    private let bubbleContainer = FlippedBubbleView()
    private let bubbleMaskLayer = CAShapeLayer()
    private let bubbleGradientLayer = CAGradientLayer()
    private let messageLabel = NSTextField(wrappingLabelWithString: "")
    private let timeLabel = NSTextField(labelWithString: "")
    private let reactionButton = NSButton(title: "", target: nil, action: nil)
    private let statusLabel = NSTextField(labelWithString: "")

    private var currentMessage: Message?
    private var currentGrouping: MessageGroupInfo?
    private var currentIsFirst = false
    private var currentIsHighlighted = false
    private var currentConfig: ChatTableRenderConfig?
    private var currentActions: ChatTableActions?
    private var avatarTask: Task<Void, Never>?
    private var lastAvatarURL: String?
    private var lastAvatarOwner: String?

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor

        sectionLabel.alignment = .center
        sectionLabel.textColor = .secondaryLabelColor
        sectionLabel.lineBreakMode = .byTruncatingTail
        sectionLabel.maximumNumberOfLines = 1
        addSubview(sectionLabel)

        senderLabel.alignment = .left
        senderLabel.textColor = .secondaryLabelColor
        senderLabel.lineBreakMode = .byTruncatingTail
        senderLabel.maximumNumberOfLines = 1
        addSubview(senderLabel)

        avatarView.wantsLayer = true
        avatarView.imageScaling = .scaleProportionallyUpOrDown
        avatarView.layer?.cornerRadius = 13
        avatarView.layer?.masksToBounds = true
        avatarView.layer?.backgroundColor = NSColor.quaternaryLabelColor.cgColor
        let avatarTap = NSClickGestureRecognizer(target: self, action: #selector(handleAvatarTap))
        avatarView.addGestureRecognizer(avatarTap)
        addSubview(avatarView)

        bubbleContainer.wantsLayer = true
        bubbleContainer.layer?.masksToBounds = true
        bubbleGradientLayer.startPoint = CGPoint(x: 0.5, y: 0)
        bubbleGradientLayer.endPoint = CGPoint(x: 0.5, y: 1)
        bubbleContainer.layer?.addSublayer(bubbleGradientLayer)
        bubbleContainer.layer?.mask = bubbleMaskLayer
        addSubview(bubbleContainer)

        messageLabel.isEditable = false
        messageLabel.isSelectable = true
        messageLabel.isBordered = false
        messageLabel.drawsBackground = false
        messageLabel.lineBreakMode = .byWordWrapping
        messageLabel.usesSingleLineMode = false
        messageLabel.maximumNumberOfLines = 0
        messageLabel.allowsEditingTextAttributes = false
        bubbleContainer.addSubview(messageLabel)

        timeLabel.isEditable = false
        timeLabel.isSelectable = false
        timeLabel.lineBreakMode = .byTruncatingTail
        timeLabel.maximumNumberOfLines = 1
        timeLabel.font = GoogleSansFont.nsFont(size: 11, weight: .regular)
        bubbleContainer.addSubview(timeLabel)

        reactionButton.isBordered = false
        reactionButton.wantsLayer = true
        reactionButton.alignment = .center
        reactionButton.layer?.cornerRadius = ReactionBadgeStyle.cornerRadius
        reactionButton.layer?.masksToBounds = false
        reactionButton.layer?.shadowColor = NSColor.black.cgColor
        reactionButton.layer?.shadowOffset = CGSize(width: 0, height: -1.5)
        reactionButton.target = self
        reactionButton.action = #selector(handleReactionTap)
        addSubview(reactionButton)

        statusLabel.alignment = .right
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.maximumNumberOfLines = 1
        addSubview(statusLabel)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private var isZaloHovered = false

    func setZaloHovered(_ hovered: Bool) {
        guard isZaloHovered != hovered else { return }
        isZaloHovered = hovered
        guard let msg = currentMessage,
              let config = currentConfig,
              config.isZaloReactionStyle,
              msg.reactions.isEmpty,
              !msg.isOptimistic,
              config.capabilities.contains(.reactions) else { return }
        reactionButton.isHidden = !hovered
        needsLayout = true
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        isZaloHovered = false
        avatarTask?.cancel()
        avatarTask = nil
        bubbleContainer.layer?.removeAnimation(forKey: "replyHighlightPulse")
        bubbleContainer.layer?.removeAnimation(forKey: "replyHighlightBorder")
        bubbleContainer.layer?.transform = CATransform3DIdentity
    }

    func configure(
        message: Message,
        grouping: MessageGroupInfo,
        isFirstMessage: Bool,
        isHighlighted: Bool,
        config: ChatTableRenderConfig,
        actions: ChatTableActions
    ) {
        currentMessage = message
        currentGrouping = grouping
        currentIsFirst = isFirstMessage
        currentIsHighlighted = isHighlighted
        currentConfig = config
        currentActions = actions

        if let section = message.sectionTimestamp, !section.isEmpty {
            sectionLabel.isHidden = false
            sectionLabel.stringValue = section
            sectionLabel.font = GoogleSansFont.nsFont(size: 11.5, weight: .medium)
        } else {
            sectionLabel.isHidden = true
        }

        let showSender = config.isGroup && !message.isOutgoing && !grouping.samePrev && !message.senderName.isEmpty
        if showSender {
            senderLabel.isHidden = false
            senderLabel.stringValue = message.senderName
            senderLabel.font = GoogleSansFont.nsFont(size: 11, weight: .medium)
        } else {
            senderLabel.isHidden = true
        }

        let showAvatar = !message.isOutgoing && (grouping.position == .single || grouping.position == .bottom)
        avatarView.isHidden = !showAvatar
        if showAvatar {
            let url = message.senderAvatarURL ?? (config.isGroup ? nil : config.headerAvatarURL)
            let fallbackTitle = message.senderName.isEmpty ? config.headerTitle : message.senderName
            loadAvatarIfNeeded(urlString: url, fallbackTitle: fallbackTitle, fallbackColor: NSColor(config.accentColor))
            avatarView.toolTip = isAvatarClickable ? (message.senderName.isEmpty ? nil : message.senderName) : nil
        } else {
            lastAvatarURL = nil
            lastAvatarOwner = nil
            avatarView.image = nil
            avatarView.toolTip = nil
            avatarTask?.cancel()
            avatarTask = nil
        }
        window?.invalidateCursorRects(for: self)

        let font = GoogleSansFont.nsFont(size: config.fontSize, weight: .regular)
        messageLabel.font = font

        let isDark = config.colorScheme == .dark
        let textColor: NSColor
        if message.isOutgoing {
            textColor = config.themeOutgoingText.map { NSColor($0) } ?? NSColor.white
            messageLabel.textColor = textColor
            if config.themeGradient.count >= 2 {
                bubbleGradientLayer.isHidden = false
                bubbleGradientLayer.colors = config.themeGradient.map { NSColor($0).cgColor }
                bubbleContainer.layer?.backgroundColor = NSColor.clear.cgColor
            } else {
                bubbleGradientLayer.isHidden = true
                bubbleContainer.layer?.backgroundColor = NSColor(config.accentColor).cgColor
            }
        } else {
            textColor = config.themeIncomingText.map { NSColor($0) } ?? NSColor.labelColor
            messageLabel.textColor = textColor
            bubbleGradientLayer.isHidden = true
            if let incoming = config.themeIncoming {
                bubbleContainer.layer?.backgroundColor = NSColor(incoming).cgColor
            } else {
                let white: CGFloat = isDark ? 0.30 : 0.91
                bubbleContainer.layer?.backgroundColor = NSColor(srgbRed: white, green: white, blue: white, alpha: 1).cgColor
            }
        }

        let showBubbleTime = config.isZaloReactionStyle && (grouping.position == .single || grouping.position == .bottom)
        if showBubbleTime {
            let shortTime = Self.shortTimeText(for: message)
            timeLabel.stringValue = shortTime
            timeLabel.isHidden = shortTime.isEmpty
            timeLabel.textColor = message.isOutgoing
                ? NSColor.white.withAlphaComponent(0.72)
                : NSColor.secondaryLabelColor
        } else {
            timeLabel.isHidden = true
            timeLabel.stringValue = ""
        }

        let boldFont = GoogleSansFont.nsFont(size: config.fontSize, weight: .bold)
        messageLabel.attributedStringValue = MetaEmojiText.makeNSAttributedString(
            text: message.text,
            font: font,
            textColor: textColor,
            mentions: message.mentions,
            mentionFont: boldFont,
            mentionBackground: nil,
            searchQuery: config.zaloSearchQuery
        )
        bubbleContainer.alphaValue = message.isOptimistic ? 0.7 : 1.0
        if isHighlighted {
            bubbleContainer.layer?.borderWidth = 2
            bubbleContainer.layer?.borderColor = NSColor(config.accentColor).cgColor
        } else {
            bubbleContainer.layer?.borderWidth = 0
            bubbleContainer.layer?.borderColor = nil
        }

        if !message.reactions.isEmpty {
            reactionButton.isHidden = false
            let summary = ReactionSummary.summarize(message.reactions)
            let colors = ReactionBadgeStyle.nsColors(isDark: isDark)
            let attr = NSMutableAttributedString()
            let emojiFont = NSFont.systemFont(ofSize: ReactionBadgeStyle.emojiFontSize)
            let emojiSide = ReactionBadgeStyle.emojiFontSize + 2
            let emojiYOffset = round((ReactionBadgeStyle.countFontSize * 0.7 - emojiSide) * 0.5)
            for (index, emoji) in summary.displayedEmojis.enumerated() {
                if index > 0 {
                    attr.append(NSAttributedString(string: " ", attributes: [.font: NSFont.systemFont(ofSize: 2)]))
                }
                if let img = MetaEmojiStore.shared.image(for: emoji) {
                    let attachment = NSTextAttachment()
                    attachment.image = img
                    attachment.bounds = CGRect(x: 0, y: emojiYOffset, width: emojiSide, height: emojiSide)
                    attr.append(NSAttributedString(attachment: attachment))
                } else {
                    attr.append(NSAttributedString(string: emoji, attributes: [.font: emojiFont]))
                }
            }
            if summary.totalCount > 1 {
                let countFont = GoogleSansFont.nsFont(size: ReactionBadgeStyle.countFontSize, weight: .semibold)
                attr.append(NSAttributedString(
                    string: " \(summary.totalCount)",
                    attributes: [.font: countFont, .foregroundColor: colors.countText]
                ))
            }
            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = .center
            attr.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: attr.length))
            reactionButton.image = nil
            reactionButton.attributedTitle = attr
            reactionButton.layer?.cornerRadius = ReactionBadgeStyle.cornerRadius
            reactionButton.layer?.backgroundColor = colors.background.cgColor
            reactionButton.layer?.borderWidth = 0
            reactionButton.layer?.borderColor = nil
            reactionButton.layer?.shadowOpacity = colors.shadowOpacity
            reactionButton.layer?.shadowRadius = isDark ? 4 : 3
            reactionButton.layer?.shadowOffset = CGSize(width: 0, height: isDark ? -1.5 : -1)
        } else if config.isZaloReactionStyle && !message.isOptimistic && config.capabilities.contains(.reactions) {
            reactionButton.isHidden = !isZaloHovered
            reactionButton.attributedTitle = NSAttributedString(string: "")
            let img = NSImage(systemSymbolName: "heart", accessibilityDescription: "React")?
                .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 11, weight: .medium))
            reactionButton.image = img
            reactionButton.contentTintColor = .secondaryLabelColor
            reactionButton.layer?.cornerRadius = 11
            reactionButton.layer?.backgroundColor = (isDark ? NSColor(white: 0.22, alpha: 1) : NSColor(white: 0.94, alpha: 1)).cgColor
            reactionButton.layer?.borderWidth = 0.5
            reactionButton.layer?.borderColor = NSColor.labelColor.withAlphaComponent(0.12).cgColor
            reactionButton.layer?.shadowOpacity = 0
        } else {
            reactionButton.image = nil
            reactionButton.isHidden = true
        }

        if let statusText = DeliveryStatusPresentation.text(
            raw: message.deliveryStatus,
            isOptimistic: message.isOptimistic,
            isOutgoing: message.isOutgoing,
            isThreadFinal: grouping.isThreadFinal,
            hasReadReceipts: !message.readReceipts.isEmpty,
            l10n: actions.l10n
        ) {
            statusLabel.isHidden = false
            statusLabel.stringValue = statusText
            statusLabel.font = GoogleSansFont.nsFont(size: 10.5, weight: .regular)
        } else {
            statusLabel.isHidden = true
        }

        needsLayout = true
    }

    private func loadAvatarIfNeeded(urlString: String?, fallbackTitle: String, fallbackColor: NSColor) {
        guard let urlString, !urlString.isEmpty else {
            lastAvatarURL = nil
            lastAvatarOwner = fallbackTitle
            avatarView.image = Self.initialsAvatarImage(for: fallbackTitle, size: 26, backgroundColor: fallbackColor)
            return
        }
        if let cached = NativeMediaCache.shared.cachedImage(for: urlString, maxPixelSize: 52) {
            lastAvatarURL = urlString
            lastAvatarOwner = fallbackTitle
            avatarView.image = cached
            avatarTask?.cancel()
            avatarTask = nil
            return
        }
        if lastAvatarURL == urlString && avatarTask != nil {
            return
        }
        let sameOwnerWithImage = (lastAvatarOwner == fallbackTitle && avatarView.image != nil)
        lastAvatarURL = urlString
        lastAvatarOwner = fallbackTitle
        if !sameOwnerWithImage {
            avatarView.image = Self.initialsAvatarImage(for: fallbackTitle, size: 26, backgroundColor: fallbackColor)
        }
        avatarTask?.cancel()
        avatarTask = Task { @MainActor [weak self] in
            let loaded = await NativeMediaCache.shared.loadImage(from: urlString, maxPixelSize: 52)
            guard !Task.isCancelled, let self, self.lastAvatarURL == urlString else { return }
            if let loaded {
                self.avatarView.image = loaded
            }
        }
    }

    private static func initialsAvatarImage(for title: String, size: CGFloat, backgroundColor: NSColor) -> NSImage {
        let words = title.split(whereSeparator: { $0.isWhitespace })
        let initials: String = if words.count >= 2 {
            String(words[0].prefix(1) + words[1].prefix(1)).uppercased()
        } else {
            String(title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(2)).uppercased()
        }
        return NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            backgroundColor.setFill()
            NSBezierPath(ovalIn: rect).fill()
            let text = initials.isEmpty ? "?" : initials
            let attrs: [NSAttributedString.Key: Any] = [
                .font: GoogleSansFont.nsFont(size: size * 0.40, weight: .semibold),
                .foregroundColor: NSColor.white
            ]
            let sz = (text as NSString).size(withAttributes: attrs)
            let pt = NSPoint(x: (rect.width - sz.width) * 0.5, y: (rect.height - sz.height) * 0.5)
            (text as NSString).draw(at: pt, withAttributes: attrs)
            return true
        }
    }

    override func layout() {
        super.layout()
        guard let message = currentMessage,
              let grouping = currentGrouping,
              let config = currentConfig else { return }

        let width = bounds.width
        guard width > 40 else { return }
        let sideInset: CGFloat = 16
        let topSpacing: CGFloat = currentIsFirst ? 0 : (grouping.samePrev ? 2 : 10)
        var y = topSpacing

        if !sectionLabel.isHidden {
            sectionLabel.frame = CGRect(x: sideInset, y: y + 9, width: width - sideInset * 2, height: 16)
            y += 34
        }

        let avatarSlotWidth: CGFloat = message.isOutgoing ? 0 : 34 // 26 avatar + 8 spacing

        if !senderLabel.isHidden {
            senderLabel.frame = CGRect(
                x: sideInset + avatarSlotWidth + 4,
                y: y,
                width: max(40, width - sideInset * 2 - avatarSlotWidth - 4),
                height: 15
            )
            y += 18
        }

        let hPad: CGFloat = config.isCompact ? 12 : 14
        let vPad: CGFloat = config.isCompact ? 7 : 9
        let maxTextW = max(44, config.maxBubbleWidth - hPad * 2)
        messageLabel.preferredMaxLayoutWidth = maxTextW
        let fitted = messageLabel.sizeThatFits(NSSize(width: maxTextW, height: .greatestFiniteMagnitude))
        let textW = min(maxTextW, ceil(fitted.width))
        let font = messageLabel.font ?? GoogleSansFont.nsFont(size: config.fontSize, weight: .regular)
        let textH = ChatRowHeightCache.measureTextBubbleHeight(
            message: message,
            config: config,
            font: font,
            maxTextWidth: maxTextW
        )
        let timeExtraH: CGFloat = !timeLabel.isHidden ? 17 : 0
        let timeW: CGFloat = !timeLabel.isHidden ? ceil(timeLabel.sizeThatFits(NSSize(width: maxTextW, height: 16)).width) : 0
        let contentW = max(textW, timeW)
        let bubbleW = max(36, contentW + hPad * 2)
        let bubbleH = max(config.isCompact ? 30 : 34, textH + timeExtraH + vPad * 2)

        let bubbleX: CGFloat = message.isOutgoing
            ? max(sideInset, width - sideInset - bubbleW)
            : (sideInset + avatarSlotWidth)

        bubbleContainer.frame = CGRect(x: bubbleX, y: y, width: bubbleW, height: bubbleH)
        if !timeLabel.isHidden {
            messageLabel.frame = CGRect(x: hPad, y: vPad, width: textW, height: textH)
            timeLabel.frame = CGRect(x: hPad, y: vPad + textH + 3, width: contentW, height: 14)
        } else {
            messageLabel.frame = CGRect(x: hPad, y: (bubbleH - textH) * 0.5, width: textW, height: textH)
        }

        if !avatarView.isHidden {
            avatarView.frame = CGRect(x: sideInset, y: y + bubbleH - 26, width: 26, height: 26)
        }

        y += bubbleH

        var cutoutRect: CGRect?
        if !reactionButton.isHidden {
            let isPlaceholderHeart = message.reactions.isEmpty
            let badgeFrame: CGRect
            if isPlaceholderHeart {
                badgeFrame = ReactionBadgeStyle.frame(
                    bubbleFrame: bubbleContainer.frame,
                    isOutgoing: message.isOutgoing,
                    badgeWidth: 22,
                    containerWidth: width,
                    sideInset: sideInset
                )
            } else {
                let summary = ReactionSummary.summarize(message.reactions)
                let isSingle = summary.displayedEmojis.count == 1 && summary.totalCount == 1
                let hPad = isSingle ? ReactionBadgeStyle.singleHorizontalPadding : ReactionBadgeStyle.multiHorizontalPadding
                let contentWidth = ceil(reactionButton.attributedTitle.size().width)
                let rW = max(isSingle ? ReactionBadgeStyle.minSingleWidth : 28, contentWidth + hPad * 2)
                badgeFrame = ReactionBadgeStyle.frame(
                    bubbleFrame: bubbleContainer.frame,
                    isOutgoing: message.isOutgoing,
                    badgeWidth: rW,
                    containerWidth: width,
                    sideInset: sideInset
                )
            }
            reactionButton.frame = badgeFrame
            cutoutRect = badgeFrame
                .offsetBy(dx: -bubbleContainer.frame.minX, dy: -bubbleContainer.frame.minY)
                .insetBy(dx: -ReactionBadgeStyle.borderWidth, dy: -ReactionBadgeStyle.borderWidth)
            y = badgeFrame.maxY
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        bubbleGradientLayer.frame = bubbleContainer.bounds
        bubbleMaskLayer.frame = bubbleContainer.bounds
        bubbleMaskLayer.fillRule = cutoutRect != nil ? .evenOdd : .nonZero
        bubbleMaskLayer.path = makeBubblePath(
            bounds: bubbleContainer.bounds,
            isOutgoing: message.isOutgoing,
            position: grouping.position,
            fullRadius: max(config.cornerRadius, 18),
            cutoutRect: cutoutRect
        )
        CATransaction.commit()

        if !statusLabel.isHidden {
            statusLabel.frame = CGRect(x: sideInset, y: y + 2, width: width - sideInset * 2, height: 14)
        }
    }

    private func makeBubblePath(
        bounds: CGRect,
        isOutgoing: Bool,
        position: BubbleGroupPosition,
        fullRadius: CGFloat,
        cutoutRect: CGRect? = nil
    ) -> CGPath {
        let radii = Self.bubbleCornerRadii(
            isOutgoing: isOutgoing,
            position: position,
            fullRadius: fullRadius,
            bounds: bounds
        )
        let tl = radii.topLeft
        let tr = radii.topRight
        let bl = radii.bottomLeft
        let br = radii.bottomRight

        let path = CGMutablePath()
        let minX = bounds.minX, maxX = bounds.maxX, minY = bounds.minY, maxY = bounds.maxY
        path.move(to: CGPoint(x: minX + tl, y: minY))
        path.addLine(to: CGPoint(x: maxX - tr, y: minY))
        path.addArc(tangent1End: CGPoint(x: maxX, y: minY), tangent2End: CGPoint(x: maxX, y: minY + tr), radius: tr)
        path.addLine(to: CGPoint(x: maxX, y: maxY - br))
        path.addArc(tangent1End: CGPoint(x: maxX, y: maxY), tangent2End: CGPoint(x: maxX - br, y: maxY), radius: br)
        path.addLine(to: CGPoint(x: minX + bl, y: maxY))
        path.addArc(tangent1End: CGPoint(x: minX, y: maxY), tangent2End: CGPoint(x: minX, y: maxY - bl), radius: bl)
        path.addLine(to: CGPoint(x: minX, y: minY + tl))
        path.addArc(tangent1End: CGPoint(x: minX, y: minY), tangent2End: CGPoint(x: minX + tl, y: minY), radius: tl)
        path.closeSubpath()
        if let cutoutRect {
            let radius = cutoutRect.height * 0.5
            path.addPath(CGPath(roundedRect: cutoutRect, cornerWidth: radius, cornerHeight: radius, transform: nil))
        }
        return path
    }

    func playReplyHighlightPulse(isOutgoing: Bool, accentColor: NSColor) {
        guard let layer = bubbleContainer.layer else { return }
        layer.removeAnimation(forKey: "replyHighlightPulse")
        layer.removeAnimation(forKey: "replyHighlightBorder")
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            layer.borderColor = accentColor.cgColor
            let anim = CAKeyframeAnimation(keyPath: "borderWidth")
            anim.values = [0.0, 2.0, 2.0, 0.0]
            anim.keyTimes = [0.0, 0.25, 0.65, 1.0]
            anim.duration = 0.95
            anim.timingFunctions = [
                CAMediaTimingFunction(name: .easeOut),
                CAMediaTimingFunction(name: .linear),
                CAMediaTimingFunction(name: .easeInEaseOut)
            ]
            layer.add(anim, forKey: "replyHighlightBorder")
            return
        }
        let anchorX: CGFloat = isOutgoing ? bubbleContainer.bounds.width * 0.5 : -bubbleContainer.bounds.width * 0.5
        func scaled(_ s: CGFloat) -> NSValue {
            var t = CATransform3DIdentity
            t = CATransform3DTranslate(t, anchorX, 0, 0)
            t = CATransform3DScale(t, s, s, 1)
            t = CATransform3DTranslate(t, -anchorX, 0, 0)
            return NSValue(caTransform3D: t)
        }
        let pulse = CAKeyframeAnimation(keyPath: "transform")
        pulse.values = [scaled(1.0), scaled(1.07), scaled(1.0)]
        pulse.keyTimes = [0.0, 0.35, 1.0]
        pulse.duration = 0.95
        pulse.timingFunctions = [
            CAMediaTimingFunction(name: .easeInEaseOut),
            CAMediaTimingFunction(name: .easeInEaseOut)
        ]
        layer.add(pulse, forKey: "replyHighlightPulse")
    }

    var bubbleFrameInCell: CGRect {
        bubbleContainer.frame
    }

    // MARK: - Native Context Menu & Actions

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let msg = currentMessage, let actions = currentActions, let config = currentConfig else { return nil }
        let menu = NSMenu()
        let copyItem = NSMenuItem(title: actions.l10n.common.copy, action: #selector(handleCopy), keyEquivalent: "")
        copyItem.target = self
        menu.addItem(copyItem)
        if actions.onZaloPin != nil && !msg.isOptimistic {
            let item = NSMenuItem(title: "Ghim trên máy", action: #selector(handleZaloPin), keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }
        if actions.onZaloSave != nil && !msg.isOptimistic {
            let item = NSMenuItem(title: "Lưu trên máy", action: #selector(handleZaloSave), keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }

        if config.capabilities.contains(.replies) {
            let replyItem = NSMenuItem(title: actions.l10n.chat.reply, action: #selector(handleReply), keyEquivalent: "")
            replyItem.target = self
            menu.addItem(replyItem)
        }
        if config.capabilities.contains(.reactions) {
            let reactMenu = NSMenu()
            for emoji in ["❤️", "😆", "😮", "😢", "😠", "👍"] {
                let item = NSMenuItem(title: emoji, action: #selector(handleQuickReact(_:)), keyEquivalent: "")
                item.representedObject = emoji
                item.target = self
                reactMenu.addItem(item)
            }
            let reactRoot = NSMenuItem(title: actions.l10n.chat.react, action: nil, keyEquivalent: "")
            reactRoot.submenu = reactMenu
            menu.addItem(reactRoot)
        }
        if config.capabilities.contains(.forwarding) && msg.canForward {
            let forwardItem = NSMenuItem(title: actions.l10n.chat.forwardMessage, action: #selector(handleForward), keyEquivalent: "")
            forwardItem.target = self
            menu.addItem(forwardItem)
        }
        if config.capabilities.contains(.editing) && msg.isOutgoing {
            let editItem = NSMenuItem(title: actions.l10n.chat.editMessage, action: #selector(handleEdit), keyEquivalent: "")
            editItem.target = self
            menu.addItem(editItem)
        }
        if config.capabilities.contains(.unsending) && msg.isOutgoing {
            menu.addItem(.separator())
            let unsendItem = NSMenuItem(title: actions.l10n.unsend, action: #selector(handleUnsend), keyEquivalent: "")
            unsendItem.target = self
            menu.addItem(unsendItem)
        }
        if config.zaloCanModerate && !msg.isOutgoing && !msg.isOptimistic {
            menu.addItem(.separator())
            let item = NSMenuItem(title: "Xóa cho cả nhóm", action: #selector(handleZaloModerateDelete), keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }
        return menu
    }

    @objc private func handleCopy() {
        guard let text = currentMessage?.text else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
    @objc private func handleZaloPin() {
        if let msg = currentMessage { currentActions?.onZaloPin?(msg) }
    }

    @objc private func handleZaloSave() {
        if let msg = currentMessage { currentActions?.onZaloSave?(msg) }
    }
    @objc private func handleZaloModerateDelete() {
        if let msg = currentMessage { currentActions?.onZaloModerateDelete?(msg) }
    }

    @objc private func handleReply() {
        guard let msg = currentMessage else { return }
        currentActions?.onReply(msg)
    }

    @objc private func handleQuickReact(_ sender: NSMenuItem) {
        guard let msg = currentMessage, let emoji = sender.representedObject as? String else { return }
        currentActions?.onReact(msg, emoji)
    }

    @objc private func handleForward() {
        guard let msg = currentMessage else { return }
        currentActions?.onForward(msg)
    }

    @objc private func handleEdit() {
        guard let msg = currentMessage else { return }
        currentActions?.onEdit(msg)
    }

    @objc private func handleUnsend() {
        guard let msg = currentMessage else { return }
        currentActions?.onUnsend(msg)
    }

    private static let zaloShortTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    static func shortTimeText(for message: Message) -> String {
        if let ms = message.timestampMs, ms > 0 {
            return zaloShortTimeFormatter.string(from: Date(timeIntervalSince1970: TimeInterval(ms) / 1000))
        }
        return message.timestampText
    }

    private var isAvatarClickable: Bool {
        guard let msg = currentMessage,
              let config = currentConfig,
              !avatarView.isHidden,
              config.isGroup,
              !msg.isOutgoing,
              let senderID = msg.senderID,
              !senderID.isEmpty,
              currentActions?.onOpenDirectChat != nil else { return false }
        if let selfID = config.selfAccountID, senderID == selfID { return false }
        return true
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if isAvatarClickable {
            addCursorRect(avatarView.frame, cursor: .pointingHand)
        }
    }

    @objc private func handleAvatarTap() {
        guard isAvatarClickable, let msg = currentMessage else { return }
        currentActions?.onOpenDirectChat?(msg)
    }

    @objc private func handleReactionTap() {
        guard let msg = currentMessage else { return }
        if currentConfig?.isZaloReactionStyle == true && msg.reactions.isEmpty {
            currentActions?.onReact(msg, "❤️")
            return
        }
        currentActions?.onShowReactionDetails(msg)
    }
}
