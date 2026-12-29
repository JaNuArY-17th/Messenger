import AppKit
import SwiftUI

// MARK: - Pure AppKit Fast Inbox Cell

@MainActor
final class FastInboxRowCellView: NSTableCellView {
    nonisolated override var isFlipped: Bool { true }

    private let rowBackgroundLayer = CALayer()
    private let rowBorderLayer = CAShapeLayer()
    private let providerGradientLayer = CAGradientLayer()

    private let avatarContainer = NSView()
    private let avatarMaskLayer = CALayer()
    private let primaryAvatarView = NSImageView()
    private let groupAvatarViews: [NSImageView] = (0..<4).map { _ in NSImageView() }
    private let unreadRingLayer = CAShapeLayer()
    private let accountBadgeView = NSImageView()
    private let providerBadgeView = NSImageView()

    private let titleLabel = NSTextField(labelWithString: "")
    private let pinImageView = NSImageView()
    private let warningImageView = NSImageView()
    private let timestampLabel = NSTextField(labelWithString: "")

    private let snippetLabel = NSTextField(labelWithString: "")
    private let mutedImageView = NSImageView()
    private let unreadDotLayer = CALayer()

    private let selectionCheckView = NSImageView()
    private let selectionGlassView: NSView = {
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.style = .regular
            glass.cornerRadius = 14
            glass.isHidden = true
            return glass
        } else {
            let effect = NSVisualEffectView()
            effect.blendingMode = .withinWindow
            effect.material = .popover
            effect.state = .active
            effect.wantsLayer = true
            effect.layer?.cornerRadius = 14
            effect.layer?.masksToBounds = true
            effect.isHidden = true
            return effect
        }
    }()
    private let hoverOverlayLayer = CAGradientLayer()
    private let hoverMenuButton = NSButton()

    private var currentModel: InboxRowModel?
    private var currentConfig: InboxTableRenderConfig?
    private var currentActions: InboxTableActions?
    private var isHovered = false
    private var avatarTasks: [Task<Void, Never>] = []
    private var loadedAvatarURLs: [String] = []
    private var loadedFallbackColorKey: String = ""
    private var accountAvatarTask: Task<Void, Never>?
    private var loadedAccountAvatar: ZaloAccountAvatar?
    private var loadedAccountAvatarSize: CGFloat = 0

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor

        rowBackgroundLayer.cornerRadius = 14
        rowBackgroundLayer.masksToBounds = true
        layer?.addSublayer(rowBackgroundLayer)

        addSubview(selectionGlassView)

        providerGradientLayer.startPoint = CGPoint(x: 0, y: 0.5)
        providerGradientLayer.endPoint = CGPoint(x: 1, y: 0.5)
        rowBackgroundLayer.addSublayer(providerGradientLayer)

        rowBorderLayer.fillColor = NSColor.clear.cgColor
        rowBorderLayer.lineWidth = 0.85
        layer?.addSublayer(rowBorderLayer)

        avatarContainer.wantsLayer = true
        addSubview(avatarContainer)

        primaryAvatarView.wantsLayer = true
        primaryAvatarView.imageScaling = .scaleProportionallyUpOrDown
        primaryAvatarView.layer?.masksToBounds = true
        primaryAvatarView.layer?.backgroundColor = NSColor.quaternaryLabelColor.cgColor
        avatarContainer.addSubview(primaryAvatarView)

        for iv in groupAvatarViews {
            iv.wantsLayer = true
            iv.imageScaling = .scaleProportionallyUpOrDown
            iv.layer?.masksToBounds = true
            iv.layer?.borderWidth = 1
            iv.layer?.backgroundColor = NSColor.quaternaryLabelColor.cgColor
            iv.isHidden = true
            avatarContainer.addSubview(iv)
        }

        unreadRingLayer.fillColor = NSColor.clear.cgColor
        unreadRingLayer.lineWidth = 1.5
        avatarContainer.layer?.addSublayer(unreadRingLayer)

        accountBadgeView.wantsLayer = true
        accountBadgeView.imageScaling = .scaleProportionallyUpOrDown
        accountBadgeView.layer?.masksToBounds = true
        accountBadgeView.layer?.borderWidth = 1
        accountBadgeView.layer?.borderColor = NSColor.windowBackgroundColor.cgColor
        accountBadgeView.isHidden = true
        addSubview(accountBadgeView)

        providerBadgeView.wantsLayer = true
        providerBadgeView.imageScaling = .scaleProportionallyUpOrDown
        providerBadgeView.isHidden = true
        addSubview(providerBadgeView)

        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.cell?.truncatesLastVisibleLine = true
        addSubview(titleLabel)

        pinImageView.image = NSImage(systemSymbolName: "pin.fill", accessibilityDescription: "Pinned")
        pinImageView.contentTintColor = .secondaryLabelColor
        addSubview(pinImageView)

        warningImageView.image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil)
        warningImageView.contentTintColor = .systemOrange
        addSubview(warningImageView)

        timestampLabel.alignment = .right
        timestampLabel.maximumNumberOfLines = 1
        timestampLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        addSubview(timestampLabel)

        snippetLabel.lineBreakMode = .byTruncatingTail
        snippetLabel.maximumNumberOfLines = 1
        snippetLabel.cell?.truncatesLastVisibleLine = true
        addSubview(snippetLabel)

        mutedImageView.image = NSImage(systemSymbolName: "bell.slash", accessibilityDescription: "Muted")
        mutedImageView.contentTintColor = .tertiaryLabelColor
        addSubview(mutedImageView)

        rowBackgroundLayer.addSublayer(unreadDotLayer)

        selectionCheckView.isHidden = true
        addSubview(selectionCheckView)

        hoverOverlayLayer.startPoint = CGPoint(x: 0, y: 0.5)
        hoverOverlayLayer.endPoint = CGPoint(x: 1, y: 0.5)
        hoverOverlayLayer.isHidden = true
        rowBackgroundLayer.addSublayer(hoverOverlayLayer)

        hoverMenuButton.isBordered = false
        hoverMenuButton.wantsLayer = true
        hoverMenuButton.image = NSImage(systemSymbolName: "ellipsis", accessibilityDescription: "Chat actions")
        hoverMenuButton.imagePosition = .imageOnly
        hoverMenuButton.target = self
        hoverMenuButton.action = #selector(handleMenuButtonTap)
        hoverMenuButton.isHidden = true
        addSubview(hoverMenuButton)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        cancelAvatarTasks()
        accountAvatarTask?.cancel()
        accountAvatarTask = nil
        loadedAccountAvatar = nil
        loadedAccountAvatarSize = 0
        isHovered = false
        selectionGlassView.isHidden = true
        hoverMenuButton.isHidden = true
        hoverOverlayLayer.isHidden = true
    }

    private func cancelAvatarTasks() {
        for task in avatarTasks { task.cancel() }
        avatarTasks.removeAll(keepingCapacity: true)
    }

    func configure(
        model: InboxRowModel,
        config: InboxTableRenderConfig,
        isHovered: Bool,
        actions: InboxTableActions
    ) {
        self.currentModel = model
        self.currentConfig = config
        self.currentActions = actions
        self.isHovered = isHovered || model.isMenuOpen

        let thread = model.thread
        let isDark = config.colorScheme == .dark
        let selectedTextWhite = model.isSelected && !config.liquidGlassEnabled && isDark
        let selectedTextBlack = model.isSelected && !isDark

        titleLabel.stringValue = thread.title
        titleLabel.font = GoogleSansFont.nsFont(
            size: model.isCompact ? 13 : 13.5,
            weight: thread.isUnread ? .bold : .semibold
        )
        titleLabel.textColor = selectedTextWhite ? .white : (selectedTextBlack ? .black : .labelColor)

        pinImageView.isHidden = !model.isPinned
        warningImageView.isHidden = !model.hasUncertainSend
        warningImageView.toolTip = model.hasUncertainSend ? model.uncertainSendHelp : nil

        let hasDraft = (model.draftPreview?.isEmpty == false)
        if hasDraft {
            timestampLabel.isHidden = false
            timestampLabel.stringValue = model.draftStatusText
            timestampLabel.font = GoogleSansFont.nsFont(size: 11, weight: .medium)
            timestampLabel.textColor = selectedTextWhite ? .white : .systemRed
        } else if !thread.timestampText.isEmpty {
            timestampLabel.isHidden = false
            timestampLabel.stringValue = thread.timestampText
            timestampLabel.font = GoogleSansFont.nsFont(size: 11, weight: thread.isUnread ? .semibold : .regular)
            timestampLabel.textColor = selectedTextWhite
                ? .white
                : (selectedTextBlack ? NSColor.black.withAlphaComponent(0.75) : (thread.isUnread ? NSColor(model.accentColor) : .secondaryLabelColor))
        } else {
            timestampLabel.isHidden = true
        }

        snippetLabel.font = GoogleSansFont.nsFont(size: 12, weight: thread.isUnread ? .medium : .regular)
        let snippetColor = selectedTextWhite
            ? NSColor.white.withAlphaComponent(0.84)
            : (selectedTextBlack ? NSColor.black.withAlphaComponent(0.84) : (thread.isUnread ? .labelColor : .secondaryLabelColor))
        snippetLabel.textColor = snippetColor
        let hasDraftSnippet = model.draftPreview.flatMap { $0.isEmpty ? nil : $0 } != nil
        let display: Conversation.SnippetDisplay
        if let draft = model.draftPreview, !draft.isEmpty {
            display = Conversation.SnippetDisplay(prefix: "", icon: nil, text: draft)
        } else {
            display = thread.snippetDisplay(
                youLabel: model.youLabel,
                fallback: model.tapToOpenText,
                photoLabel: model.photoLabel,
                fileLabel: model.fileLabel
            )
        }
        let textColorForAttr = (!model.categoryBadges.isEmpty && !hasDraftSnippet)
            ? (selectedTextWhite ? NSColor.white.withAlphaComponent(0.78) : .secondaryLabelColor)
            : snippetColor
        if model.categoryBadges.isEmpty && display.icon == nil {
            snippetLabel.stringValue = display.prefix + display.text
        } else {
            let value = NSMutableAttributedString(string: "")
            for badge in model.categoryBadges.prefix(2) {
                value.append(InboxRowImageCache.categoryTagAttachment(colorHex: badge.color))
                value.append(NSAttributedString(string: " "))
            }
            if model.categoryBadges.count > 2 {
                value.append(NSAttributedString(string: "+\(model.categoryBadges.count - 2)  ", attributes: [
                    .font: GoogleSansFont.nsFont(size: 11, weight: .medium),
                    .foregroundColor: NSColor.secondaryLabelColor
                ]))
            }
            let textAttrs: [NSAttributedString.Key: Any] = [
                .font: snippetLabel.font ?? GoogleSansFont.nsFont(size: 12),
                .foregroundColor: textColorForAttr
            ]
            if !display.prefix.isEmpty {
                value.append(NSAttributedString(string: display.prefix, attributes: textAttrs))
            }
            if let icon = display.icon {
                value.append(InboxRowImageCache.snippetIconAttachment(icon, color: textColorForAttr))
                value.append(NSAttributedString(string: " ", attributes: textAttrs))
            }
            value.append(NSAttributedString(string: display.text, attributes: textAttrs))
            snippetLabel.attributedStringValue = value
        }

        mutedImageView.isHidden = !thread.isMuted
        unreadDotLayer.isHidden = !thread.isUnread
        unreadDotLayer.backgroundColor = NSColor(model.accentColor).cgColor

        unreadRingLayer.isHidden = !(config.liquidGlassEnabled && thread.isUnread)
        unreadRingLayer.strokeColor = NSColor(model.accentColor).withAlphaComponent(0.65).cgColor

        if model.isSelecting {
            selectionCheckView.isHidden = false
            let sym = model.isChecked ? "checkmark.circle.fill" : "circle"
            selectionCheckView.image = NSImage(systemSymbolName: sym, accessibilityDescription: nil)
            selectionCheckView.contentTintColor = model.isChecked ? NSColor(model.accentColor) : .secondaryLabelColor
        } else {
            selectionCheckView.isHidden = true
        }

        let avatarSize: CGFloat = model.isCompact ? 36 : 44
        configureAccountBadge(model.accountAvatar, avatarSize: avatarSize, isDark: isDark)
        if model.accountAvatar != nil {
            avatarMaskLayer.contents = ProviderBadgeImageCache.accountMask(avatarSize: avatarSize, showsProvider: model.provider != nil)
            avatarMaskLayer.contentsGravity = .resize
            avatarContainer.layer?.mask = avatarMaskLayer
        }
        if let provider = model.provider {
            providerBadgeView.isHidden = false
            let size: CGFloat = model.isCompact ? 36 : 44
            providerBadgeView.image = ProviderBadgeImageCache.badgeImage(for: provider, size: size * InboxAvatarBadgeLayout.platformScale)
            if model.accountAvatar != nil {
                // The account mask already includes the platform badge cutout.
            } else if let maskCG = ProviderBadgeImageCache.cutoutMaskImage(for: provider, avatarSize: size, gap: 1) {
                avatarMaskLayer.contents = maskCG
                avatarMaskLayer.contentsGravity = .resize
                avatarContainer.layer?.mask = avatarMaskLayer
            } else {
                avatarContainer.layer?.mask = nil
            }

            let pColor = NSColor(provider.inboxThemeColor)
            providerGradientLayer.isHidden = false
            providerGradientLayer.colors = [
                pColor.withAlphaComponent(0.72).cgColor,
                pColor.withAlphaComponent(0.56).cgColor,
                pColor.withAlphaComponent(0.30).cgColor,
                pColor.withAlphaComponent(0.09).cgColor,
                pColor.withAlphaComponent(0).cgColor
            ]
            providerGradientLayer.locations = [0, 0.25, 0.52, 0.78, 1]
        } else {
            providerBadgeView.isHidden = true
            if model.accountAvatar == nil { avatarContainer.layer?.mask = nil }
            providerGradientLayer.isHidden = true
        }

        updateBackgroundAndHoverLayers(model: model, config: config)
        let fallbackColor = NSColor(model.provider?.inboxThemeColor ?? model.selectionColor)
        configureAvatars(thread: thread, isCompact: model.isCompact, isDark: isDark, fallbackColor: fallbackColor)
        needsLayout = true
    }

    private func configureAccountBadge(_ account: ZaloAccountAvatar?, avatarSize: CGFloat, isDark: Bool) {
        accountBadgeView.isHidden = account == nil
        guard let account else {
            accountAvatarTask?.cancel()
            accountAvatarTask = nil
            loadedAccountAvatar = nil
            accountBadgeView.image = nil
            return
        }
        guard loadedAccountAvatar != account || loadedAccountAvatarSize != avatarSize else { return }
        accountAvatarTask?.cancel()
        loadedAccountAvatar = account
        loadedAccountAvatarSize = avatarSize
        accountBadgeView.setAccessibilityLabel(account.name)
        accountBadgeView.toolTip = account.name
        let size = avatarSize * InboxAvatarBadgeLayout.accountScale
        let pixels = size * 2
        accountBadgeView.layer?.cornerRadius = size / 2
        if let url = account.url, !url.isEmpty,
           let image = NativeMediaCache.shared.cachedImage(for: url, maxPixelSize: pixels) {
            accountBadgeView.image = squareAvatar(image, size: size)
            return
        }
        accountBadgeView.image = InboxRowImageCache.fallbackInitialsImage(title: account.name, size: size, isDark: isDark)
        guard let url = account.url, !url.isEmpty else { return }
        accountAvatarTask = Task { @MainActor [weak self] in
            let image = await NativeMediaCache.shared.loadImage(from: url, maxPixelSize: pixels)
            guard !Task.isCancelled, let self, self.loadedAccountAvatar == account, let image else { return }
            self.accountBadgeView.image = self.squareAvatar(image, size: size)
        }
    }

    private func squareAvatar(_ image: NSImage, size: CGFloat) -> NSImage {
        let side = min(image.size.width, image.size.height)
        guard side > 0 else { return image }
        let crop = CGRect(x: (image.size.width - side) / 2, y: (image.size.height - side) / 2,
                          width: side, height: side)
        return NSImage(size: CGSize(width: size, height: size), flipped: false) { rect in
            image.draw(in: rect, from: crop, operation: .sourceOver, fraction: 1)
            return true
        }
    }

    func setHovered(_ hovered: Bool) {
        let effective = hovered || (currentModel?.isMenuOpen == true)
        guard effective != isHovered else { return }
        isHovered = effective
        guard let model = currentModel, let config = currentConfig else { return }
        updateBackgroundAndHoverLayers(model: model, config: config)
        needsLayout = true
    }

    private func updateBackgroundAndHoverLayers(model: InboxRowModel, config: InboxTableRenderConfig) {
        let isDark = config.colorScheme == .dark
        let selColor = NSColor(model.selectionColor)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if model.isSelected && config.liquidGlassEnabled {
            selectionGlassView.isHidden = false
            selectionGlassView.appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
            if #available(macOS 26.0, *) {
                if let glass = selectionGlassView as? NSGlassEffectView {
                    glass.tintColor = selColor.withAlphaComponent(isDark ? 0.30 : 0.20)
                }
                rowBackgroundLayer.backgroundColor = NSColor.clear.cgColor
            } else {
                rowBackgroundLayer.backgroundColor = selColor.withAlphaComponent(isDark ? 0.22 : 0.14).cgColor
            }
            rowBorderLayer.isHidden = true
        } else if model.isSelected {
            selectionGlassView.isHidden = true
            let alpha: CGFloat = isDark ? 0.18 : 0.12
            rowBackgroundLayer.backgroundColor = selColor.withAlphaComponent(alpha).cgColor
            rowBorderLayer.isHidden = true
        } else if isHovered {
            selectionGlassView.isHidden = true
            rowBackgroundLayer.backgroundColor = NSColor.labelColor.withAlphaComponent(isDark ? 0.07 : 0.045).cgColor
            rowBorderLayer.isHidden = true
        } else {
            selectionGlassView.isHidden = true
            rowBackgroundLayer.backgroundColor = NSColor.clear.cgColor
            rowBorderLayer.isHidden = true
        }

        let showHoverButton = isHovered && !model.isSelecting
        hoverMenuButton.isHidden = !showHoverButton
        hoverOverlayLayer.isHidden = !showHoverButton
        if showHoverButton {
            let appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
            var base = NSColor(white: isDark ? 0.155 : 1.0, alpha: 1.0)
            var tint = model.isSelected ? selColor : NSColor(white: isDark ? 1.0 : 0.0, alpha: 1.0)
            appearance?.performAsCurrentDrawingAppearance {
                if let resolvedBase = base.usingColorSpace(.sRGB) { base = resolvedBase }
                if let resolvedTint = tint.usingColorSpace(.sRGB) { tint = resolvedTint }
            }
            let amount: CGFloat = model.isSelected
                ? (config.liquidGlassEnabled ? (isDark ? 0.22 : 0.26) : (isDark ? 0.18 : 0.22))
                : (isDark ? 0.07 : 0.16)
            let blended = base.blended(withFraction: amount, of: tint) ?? base
            hoverOverlayLayer.locations = [0.0, 0.52, 1.0]
            hoverOverlayLayer.colors = [
                blended.withAlphaComponent(0).cgColor,
                blended.withAlphaComponent(isDark ? 0.7 : 0.85).cgColor,
                blended.cgColor
            ]
            hoverMenuButton.contentTintColor = isDark ? NSColor(white: 0.15, alpha: 1) : .white
            hoverMenuButton.layer?.backgroundColor = (isDark ? NSColor(white: 0.72, alpha: 0.92) : NSColor(white: 0.45, alpha: 0.90)).cgColor
            hoverMenuButton.layer?.cornerRadius = 15
        }
        CATransaction.commit()
    }

    private func configureAvatars(thread: Conversation, isCompact: Bool, isDark: Bool, fallbackColor: NSColor) {
        let size: CGFloat = isCompact ? 36 : 44
        let fallbackColorKey = InboxRowImageCache.colorHexKey(fallbackColor)
        let members = Array((thread.avatarMembers ?? []).prefix(4))
        let totalCount = max(thread.memberCount ?? 0, members.count)
        let showCountBadge = totalCount > 4
        let tileCount = showCountBadge ? 4 : members.count
        let useGroup = (thread.avatarURL == nil || thread.avatarURL == "") && members.count >= 2
        let requestedURLs: [String] = useGroup
            ? members.prefix(showCountBadge ? 3 : 4).map(\.avatarURL) + (showCountBadge ? ["#count:\(totalCount)"] : [])
            : [(thread.avatarURL?.isEmpty == false ? thread.avatarURL : members.first?.avatarURL) ?? ""]

        if requestedURLs == loadedAvatarURLs && loadedFallbackColorKey == fallbackColorKey && avatarTasks.isEmpty {
            return
        }
        loadedAvatarURLs = requestedURLs
        loadedFallbackColorKey = fallbackColorKey
        cancelAvatarTasks()

        if useGroup {
            primaryAvatarView.isHidden = true
            let diameter = tileCount >= 4 ? size * 0.54 : size * 0.62
            let pixelTarget = diameter * 2
            for (idx, iv) in groupAvatarViews.enumerated() {
                guard idx < tileCount else {
                    iv.isHidden = true
                    continue
                }
                iv.isHidden = false
                iv.layer?.cornerRadius = diameter * 0.5
                iv.layer?.borderColor = NSColor.windowBackgroundColor.cgColor
                if showCountBadge && idx == 3 {
                    iv.image = InboxRowImageCache.memberCountBadgeImage(count: totalCount, size: diameter, isDark: isDark)
                    continue
                }
                guard idx < members.count else {
                    iv.isHidden = true
                    continue
                }
                let url = members[idx].avatarURL
                if let cached = NativeMediaCache.shared.cachedImage(for: url, maxPixelSize: pixelTarget) {
                    iv.image = cached
                } else {
                    iv.image = InboxRowImageCache.fallbackInitialsImage(title: members[idx].name, size: diameter, isDark: isDark, backgroundColor: fallbackColor)
                    if !url.isEmpty {
                        let task = Task { @MainActor [weak self, weak iv] in
                            let loaded = await NativeMediaCache.shared.loadImage(from: url, maxPixelSize: pixelTarget)
                            guard !Task.isCancelled, let self, let iv, self.loadedAvatarURLs == requestedURLs, let loaded else { return }
                            iv.image = loaded
                        }
                        avatarTasks.append(task)
                    }
                }
            }
        } else {
            for iv in groupAvatarViews { iv.isHidden = true }
            primaryAvatarView.isHidden = false
            primaryAvatarView.layer?.cornerRadius = size * 0.5
            let url = requestedURLs.first ?? ""
            let pixelTarget = size * 2
            if !url.isEmpty, let cached = NativeMediaCache.shared.cachedImage(for: url, maxPixelSize: pixelTarget) {
                primaryAvatarView.image = cached
            } else {
                primaryAvatarView.image = InboxRowImageCache.fallbackInitialsImage(title: thread.title, size: size, isDark: isDark, backgroundColor: fallbackColor)
                if !url.isEmpty {
                    let task = Task { @MainActor [weak self] in
                        let loaded = await NativeMediaCache.shared.loadImage(from: url, maxPixelSize: pixelTarget)
                        guard !Task.isCancelled, let self, self.loadedAvatarURLs == requestedURLs, let loaded else { return }
                        self.primaryAvatarView.image = loaded
                    }
                    avatarTasks.append(task)
                }
            }
        }
    }

    override func layout() {
        super.layout()
        guard let model = currentModel else { return }
        let width = bounds.width
        let height = bounds.height
        guard width > 20, height > 10 else { return }

        let rowRect = CGRect(x: 10, y: 2, width: max(20, width - 27), height: max(20, height - 4))
        let avatarSize: CGFloat = model.isCompact ? 36 : 44

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        rowBackgroundLayer.frame = rowRect
        selectionGlassView.frame = rowRect
        rowBorderLayer.frame = rowRect
        rowBorderLayer.path = CGPath(roundedRect: rowBorderLayer.bounds.insetBy(dx: 0.425, dy: 0.425), cornerWidth: 14, cornerHeight: 14, transform: nil)
        providerGradientLayer.frame = CGRect(x: 0, y: 0, width: avatarSize * 3, height: rowRect.height)
        hoverOverlayLayer.frame = CGRect(x: max(0, rowRect.width - 90), y: 0, width: 90, height: rowRect.height)
        CATransaction.commit()

        let avatarX = rowRect.minX + 10
        let avatarY = rowRect.minY + (rowRect.height - avatarSize) * 0.5
        avatarContainer.frame = CGRect(x: avatarX, y: avatarY, width: avatarSize, height: avatarSize)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        avatarMaskLayer.frame = avatarContainer.bounds
        CATransaction.commit()
        primaryAvatarView.frame = avatarContainer.bounds
        unreadRingLayer.frame = avatarContainer.bounds
        unreadRingLayer.path = CGPath(ellipseIn: avatarContainer.bounds.insetBy(dx: 0.75, dy: 0.75), transform: nil)

        if !groupAvatarViews[0].isHidden {
            let membersCount = groupAvatarViews.filter { !$0.isHidden }.count
            let diameter = membersCount >= 4 ? avatarSize * 0.54 : avatarSize * 0.62
            for (idx, iv) in groupAvatarViews.enumerated() where !iv.isHidden {
                let pt: CGPoint
                if membersCount == 2 {
                    // Top-right (#0) is behind bottom-left (#1).
                    pt = idx == 0 ? CGPoint(x: 0.66, y: 0.34) : CGPoint(x: 0.34, y: 0.66)
                } else if membersCount == 3 {
                    pt = [CGPoint(x: 0.5, y: 0.31), CGPoint(x: 0.30, y: 0.69), CGPoint(x: 0.70, y: 0.69)][idx]
                } else {
                    // Z-order lowest -> highest: bottom-left -> top-left -> top-right -> bottom-right.
                    pt = [CGPoint(x: 0.30, y: 0.70), CGPoint(x: 0.30, y: 0.30), CGPoint(x: 0.70, y: 0.30), CGPoint(x: 0.70, y: 0.70)][min(idx, 3)]
                }
                // avatarContainer is a non-flipped NSView (origin bottom-left), so invert Y.
                let flippedY = 1.0 - pt.y
                iv.frame = CGRect(
                    x: avatarSize * pt.x - diameter * 0.5,
                    y: avatarSize * flippedY - diameter * 0.5,
                    width: diameter,
                    height: diameter
                )
            }
        }

        if !accountBadgeView.isHidden {
            accountBadgeView.frame = InboxAvatarBadgeLayout.accountFrame(
                in: CGRect(x: avatarX, y: avatarY, width: avatarSize, height: avatarSize),
                showsProvider: !providerBadgeView.isHidden)
        }
        if !providerBadgeView.isHidden {
            let markSize = avatarSize * InboxAvatarBadgeLayout.platformScale
            let centerX = avatarX + avatarSize * 0.5 - avatarSize * 0.30
            let centerY = avatarY + avatarSize * 0.5 - avatarSize * 0.30
            providerBadgeView.frame = CGRect(
                x: centerX - markSize * 0.5,
                y: centerY - markSize * 0.5,
                width: markSize,
                height: markSize
            )
        }

        let textLeading = avatarX + avatarSize + 11
        let trailingLimit = rowRect.maxX - 10 - (model.isSelecting ? 38 : 0)

        // Top row: title + pin + warning + timestamp
        var rightCursor = trailingLimit
        if !timestampLabel.isHidden {
            timestampLabel.sizeToFit()
            let tsW = min(72, ceil(timestampLabel.frame.width))
            timestampLabel.frame = CGRect(x: rightCursor - tsW, y: rowRect.minY + (model.isCompact ? 7 : 10), width: tsW, height: 15)
            rightCursor -= tsW + 4
        }

        let titleTop = rowRect.minY + (model.isCompact ? 6 : 9)
        let titleMaxW = max(24, rightCursor - textLeading)
        var badgesW: CGFloat = 0
        if !pinImageView.isHidden { badgesW += 15 }
        if !warningImageView.isHidden { badgesW += 16 }
        titleLabel.sizeToFit()
        let naturalTitleW = ceil(titleLabel.frame.width)
        let titleW = min(naturalTitleW, max(20, titleMaxW - badgesW))
        titleLabel.frame = CGRect(x: textLeading, y: titleTop, width: titleW, height: 18)

        var badgeX = textLeading + titleW + 4
        if !pinImageView.isHidden {
            pinImageView.frame = CGRect(x: badgeX, y: titleTop + 4, width: 11, height: 11)
            badgeX += 15
        }
        if !warningImageView.isHidden {
            warningImageView.frame = CGRect(x: badgeX, y: titleTop + 3, width: 12, height: 12)
        }

        // Bottom row: snippet + muted + unread dot
        let bottomTop = titleTop + 21
        var bottomRight = trailingLimit
        if !unreadDotLayer.isHidden {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            unreadDotLayer.frame = CGRect(x: (bottomRight - rowRect.minX) - 9, y: (bottomTop - rowRect.minY) + 3.5, width: 9, height: 9)
            unreadDotLayer.cornerRadius = 4.5
            CATransaction.commit()
            bottomRight -= 14
        }
        if !mutedImageView.isHidden {
            mutedImageView.frame = CGRect(x: bottomRight - 12, y: bottomTop + 2, width: 11, height: 11)
            bottomRight -= 16
        }
        snippetLabel.frame = CGRect(x: textLeading, y: bottomTop, width: max(20, bottomRight - textLeading), height: 16)

        if !selectionCheckView.isHidden {
            selectionCheckView.frame = CGRect(x: rowRect.maxX - 31, y: rowRect.minY + (rowRect.height - 20) * 0.5, width: 20, height: 20)
        }

        if !hoverMenuButton.isHidden {
            hoverMenuButton.frame = CGRect(x: rowRect.maxX - 37, y: rowRect.minY + (rowRect.height - 30) * 0.5, width: 30, height: 30)
        }
    }

    @objc private func handleMenuButtonTap() {
        guard let model = currentModel, let actions = currentActions, let window else { return }
        let buttonFrameInWindow = hoverMenuButton.convert(hoverMenuButton.bounds, to: nil)
        let contentHeight = window.contentView?.bounds.height ?? window.frame.height
        let swiftUIGlobalPoint = CGPoint(
            x: buttonFrameInWindow.maxX - 244,
            y: contentHeight - buttonFrameInWindow.minY + 4
        )
        actions.onOpenMenu(model, swiftUIGlobalPoint)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let model = currentModel else { return nil }
        return currentActions?.onContextMenu(model)
    }
}
