import AppKit
import SwiftUI

struct InboxRowModel: Equatable {
    let stableID: String
    let thread: Conversation
    var accountAvatar: ZaloAccountAvatar? = nil
    let isSelected: Bool
    let accentColor: Color
    let selectionColor: Color
    let isCompact: Bool
    let tapToOpenText: String
    var youLabel: String = "You"
    var draftPreview: String? = nil
    var draftStatusText: String = "Draft"
    let hasUncertainSend: Bool
    let uncertainSendHelp: String
    let isPinned: Bool
    let isSelecting: Bool
    let isChecked: Bool
    let isMenuOpen: Bool
    let provider: MessagingProviderID?
    var categoryBadges: [InboxCategoryBadge] = []
}

struct InboxCategoryBadge: Equatable {
    let name: String
    let color: String
}

enum InboxAvatarBadgeLayout {
    static let platformScale: CGFloat = 0.576
    static let accountScale = platformScale * 1.2

    static func accountCenterY(showsProvider: Bool) -> CGFloat { showsProvider ? 0.80 : 0.74 }

    static func accountFrame(in avatar: CGRect, showsProvider: Bool = true) -> CGRect {
        let size = avatar.width * accountScale
        return CGRect(x: avatar.minX + avatar.width * 0.20 - size / 2,
                      y: avatar.minY + avatar.height * accountCenterY(showsProvider: showsProvider) - size / 2,
                      width: size, height: size)
    }
}

private extension NSColor {
    convenience init?(hexColor: String) {
        let digits = hexColor.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard digits.count == 6, let value = UInt64(digits, radix: 16) else { return nil }
        self.init(srgbRed: CGFloat((value >> 16) & 0xff) / 255, green: CGFloat((value >> 8) & 0xff) / 255, blue: CGFloat(value & 0xff) / 255, alpha: 1)
    }
}

private func categoryTagAttachment(colorHex: String) -> NSAttributedString {
    let image = NSImage(size: NSSize(width: 13, height: 13), flipped: false) { rect in
        guard let url = Bundle.module.url(forResource: "tag-horizontal", withExtension: "svg", subdirectory: "Icons"),
              let source = NSImage(contentsOf: url) else { return false }
        NSGraphicsContext.saveGraphicsState()
        source.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1)
        NSGraphicsContext.current?.compositingOperation = .sourceAtop
        (NSColor(hexColor: colorHex) ?? .secondaryLabelColor).set()
        NSBezierPath(rect: rect).fill()
        NSGraphicsContext.restoreGraphicsState()
        return true
    }
    let attachment = NSTextAttachment()
    attachment.image = image
    attachment.bounds = CGRect(x: 0, y: -2, width: 13, height: 13)
    return NSAttributedString(attachment: attachment)
}

enum InboxTableRow: Equatable {
    case thread(InboxRowModel)
    case remoteSearchHeader(String)
    case remoteSearchSkeleton(id: String, titleWidth: CGFloat)
    case remoteSearchResult(RemoteSearchResult)
    case loadingMoreSkeleton(count: Int, isCompact: Bool)
    case loadMoreUnifiedButton(String)

    var stableID: String {
        switch self {
        case .thread(let model): return "thread:\(model.stableID)"
        case .remoteSearchHeader: return "__remote_header__"
        case .remoteSearchSkeleton(let id, _): return "__remote_skel_\(id)__"
        case .remoteSearchResult(let res): return "remote:\(res.id)"
        case .loadingMoreSkeleton: return "__loading_more__"
        case .loadMoreUnifiedButton: return "__load_more_unified__"
        }
    }
}

struct InboxTableRenderConfig: Equatable {
    let routeKey: String
    let isCompact: Bool
    let colorScheme: ColorScheme
    let liquidGlassEnabled: Bool
    let accentColor: Color
}

struct InboxTableActions {
    let onSelectRow: (InboxRowModel) -> Void
    let onSelectRemoteResult: (RemoteSearchResult) -> Void
    let onOpenMenu: (InboxRowModel, CGPoint) -> Void
    let onContextMenu: (InboxRowModel) -> NSMenu?
    let onLoadMore: () -> Void
    let onScrollOffsetChanged: (CGFloat) -> Void
}

// MARK: - Cached Provider Badge Renderer (Avoids 17x SwiftUI compositingGroup per row)

@MainActor
private enum ProviderBadgeImageCache {
    private static var badgeCache: [String: NSImage] = [:]
    private static var maskCache: [String: CGImage] = [:]

    static func accountMask(avatarSize: CGFloat, showsProvider: Bool) -> CGImage? {
        let key = "account:\(Int(avatarSize.rounded())):\(showsProvider)"
        if let cached = maskCache[key] { return cached }
        let accountSize = avatarSize * InboxAvatarBadgeLayout.accountScale + 2
        let providerSize = avatarSize * InboxAvatarBadgeLayout.platformScale + 2
        let view = Rectangle().fill(Color.black)
            .frame(width: avatarSize, height: avatarSize)
            .overlay {
                ZStack {
                    Circle().frame(width: accountSize, height: accountSize)
                        .offset(x: -avatarSize * 0.30,
                                y: avatarSize * (InboxAvatarBadgeLayout.accountCenterY(showsProvider: showsProvider) - 0.5))
                    if showsProvider {
                        Circle().frame(width: providerSize, height: providerSize)
                            .offset(x: -avatarSize * 0.30, y: -avatarSize * 0.30)
                    }
                }.blendMode(.destinationOut)
            }
            .compositingGroup()
        let renderer = ImageRenderer(content: view)
        renderer.scale = NSScreen.main?.backingScaleFactor ?? 2
        guard let image = renderer.cgImage else { return nil }
        maskCache[key] = image
        return image
    }

    static func badgeImage(for provider: MessagingProviderID, size: CGFloat) -> NSImage? {
        let scale = NSScreen.main?.backingScaleFactor ?? 2.0
        let key = "\(provider.rawValue)@\(Int((size * scale).rounded()))"
        if let existing = badgeCache[key] {
            return existing
        }
        let renderSize = provider == .messenger ? size * 1.10 : size
        let view = ProviderMark(provider: provider, size: renderSize)
            .frame(width: size, height: size)
            .clipShape(Circle())
            .environment(\.displayScale, scale)
        let renderer = ImageRenderer(content: view)
        renderer.scale = scale
        if let image = renderer.nsImage {
            badgeCache[key] = image
            return image
        }
        return nil
    }

    /// Pre-renders the circular destinationOut mask once per (avatarSize, gap)
    /// so avatar cutout stays truly transparent at locked 120fps without 17x SwiftUI redraws per row.
    static func cutoutMaskImage(for provider: MessagingProviderID, avatarSize: CGFloat, gap: CGFloat = 1) -> CGImage? {
        let key = "circle:\(Int(avatarSize.rounded())):\(Int(gap.rounded()))"
        if let existing = maskCache[key] {
            return existing
        }
        let markSize = avatarSize * 0.576
        let cutoutSize = markSize + gap * 2
        let offset = CGSize(width: -avatarSize * 0.30, height: -avatarSize * 0.30)
        let maskView = Rectangle()
            .fill(Color.black)
            .frame(width: avatarSize, height: avatarSize)
            .overlay {
                Circle()
                    .frame(width: cutoutSize, height: cutoutSize)
                    .offset(offset)
                    .blendMode(.destinationOut)
            }
            .compositingGroup()
        let renderer = ImageRenderer(content: maskView)
        renderer.scale = NSScreen.main?.backingScaleFactor ?? 2.0
        if let cgImage = renderer.cgImage {
            maskCache[key] = cgImage
            return cgImage
        }
        return nil
    }
}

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
        snippetLabel.textColor = selectedTextWhite
            ? NSColor.white.withAlphaComponent(0.84)
            : (selectedTextBlack ? NSColor.black.withAlphaComponent(0.84) : (thread.isUnread ? .labelColor : .secondaryLabelColor))
        let snippet: String
        if let draft = model.draftPreview, !draft.isEmpty {
            snippet = draft
        } else {
            snippet = thread.formattedSnippet(youLabel: model.youLabel, fallback: model.tapToOpenText)
        }
        if model.categoryBadges.isEmpty {
            snippetLabel.stringValue = snippet
        } else {
            let value = NSMutableAttributedString(string: "")
            for badge in model.categoryBadges.prefix(2) {
                value.append(categoryTagAttachment(colorHex: badge.color))
                value.append(NSAttributedString(string: " "))
            }
            if model.categoryBadges.count > 2 {
                value.append(NSAttributedString(string: "+\(model.categoryBadges.count - 2)  ", attributes: [
                    .font: GoogleSansFont.nsFont(size: 11, weight: .medium),
                    .foregroundColor: NSColor.secondaryLabelColor
                ]))
            }
            value.append(NSAttributedString(string: snippet, attributes: [
                .font: snippetLabel.font ?? GoogleSansFont.nsFont(size: 12),
                .foregroundColor: selectedTextWhite ? NSColor.white.withAlphaComponent(0.78) : .secondaryLabelColor
            ]))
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
        configureAvatars(thread: thread, isCompact: model.isCompact, isDark: isDark)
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
        accountBadgeView.image = fallbackInitialsImage(title: account.name, size: size, isDark: isDark)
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

    private func configureAvatars(thread: Conversation, isCompact: Bool, isDark: Bool) {
        let size: CGFloat = isCompact ? 36 : 44
        let members = Array((thread.avatarMembers ?? []).prefix(4))
        let totalCount = max(thread.memberCount ?? 0, members.count)
        let showCountBadge = totalCount > 4
        let tileCount = showCountBadge ? 4 : members.count
        let useGroup = (thread.avatarURL == nil || thread.avatarURL == "") && members.count >= 2
        let requestedURLs: [String] = useGroup
            ? members.prefix(showCountBadge ? 3 : 4).map(\.avatarURL) + (showCountBadge ? ["#count:\(totalCount)"] : [])
            : [(thread.avatarURL?.isEmpty == false ? thread.avatarURL : members.first?.avatarURL) ?? ""]

        if requestedURLs == loadedAvatarURLs && avatarTasks.isEmpty {
            return
        }
        loadedAvatarURLs = requestedURLs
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
                    iv.image = memberCountBadgeImage(count: totalCount, size: diameter, isDark: isDark)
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
                    iv.image = fallbackInitialsImage(title: members[idx].name, size: diameter, isDark: isDark)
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
                primaryAvatarView.image = fallbackInitialsImage(title: thread.title, size: size, isDark: isDark)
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

    private func memberCountBadgeImage(count: Int, size: CGFloat, isDark: Bool) -> NSImage {
        let label = count > 999 ? "999+" : "\(count)"
        let image = NSImage(size: NSSize(width: size, height: size))
        image.lockFocus()
        let bg = isDark ? NSColor(white: 0.28, alpha: 1) : NSColor(white: 0.88, alpha: 1)
        bg.setFill()
        NSBezierPath(ovalIn: NSRect(x: 0, y: 0, width: size, height: size)).fill()
        let fontRatio: CGFloat = label.count >= 4 ? 0.32 : (label.count == 3 ? 0.36 : 0.42)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: size * fontRatio, weight: .semibold),
            .foregroundColor: isDark ? NSColor.white : NSColor(white: 0.20, alpha: 1)
        ]
        let textSize = label.size(withAttributes: attrs)
        label.draw(at: NSPoint(x: (size - textSize.width) * 0.5, y: (size - textSize.height) * 0.5), withAttributes: attrs)
        image.unlockFocus()
        return image
    }

    private func fallbackInitialsImage(title: String, size: CGFloat, isDark: Bool) -> NSImage {
        let parts = title.split(separator: " ").prefix(2)
        let chars = parts.compactMap(\.first).map(String.init).joined().uppercased()
        let text = chars.isEmpty ? "M" : chars
        let img = NSImage(size: NSSize(width: size, height: size))
        img.lockFocus()
        let rect = NSRect(x: 0, y: 0, width: size, height: size)
        NSBezierPath(ovalIn: rect).addClip()
        let grad = NSGradient(
            starting: NSColor.controlAccentColor.withAlphaComponent(0.75),
            ending: NSColor.systemPurple.withAlphaComponent(0.65)
        )
        grad?.draw(in: rect, angle: -45)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: GoogleSansFont.nsFont(size: size * 0.38, weight: .semibold),
            .foregroundColor: NSColor.white
        ]
        let strSize = (text as NSString).size(withAttributes: attrs)
        (text as NSString).draw(
            at: NSPoint(x: (size - strSize.width) * 0.5, y: (size - strSize.height) * 0.5),
            withAttributes: attrs
        )
        img.unlockFocus()
        return img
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

// MARK: - AppKit TableView with Single Hover Tracker

final class InboxTableView: NSTableView {
    var onHoveredRowChanged: ((Int?) -> Void)?
    private var hoverTrackingArea: NSTrackingArea?

    override var acceptsFirstResponder: Bool { false }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = hoverTrackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        if let window, OverlayOcclusionRegistry.shared.isOccluded(locationInWindow: event.locationInWindow, window: window) {
            onHoveredRowChanged?(nil)
            return
        }
        super.mouseMoved(with: event)
        let point = convert(event.locationInWindow, from: nil)
        let row = self.row(at: point)
        onHoveredRowChanged?(row >= 0 ? row : nil)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        onHoveredRowChanged?(nil)
    }
}

// MARK: - NSMenu Action Trampoline

@MainActor
final class InboxMenuActionBox: NSObject {
    let handler: () -> Void
    init(_ handler: @escaping () -> Void) { self.handler = handler }
}

@MainActor
final class InboxMenuTarget: NSObject {
    static let shared = InboxMenuTarget()
    @objc func invoke(_ sender: NSMenuItem) {
        if let box = sender.representedObject as? InboxMenuActionBox {
            box.handler()
        }
    }
}

// MARK: - NSViewRepresentable Bridge

struct NativeInboxTableView: NSViewRepresentable {
    let rows: [InboxTableRow]
    let config: InboxTableRenderConfig
    let scrollMetrics: ScrollMetricsModel
    let restoredOffset: CGFloat?
    let actions: InboxTableActions

    func makeCoordinator() -> Coordinator {
        Coordinator(scrollMetrics: scrollMetrics)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        let clipView = ChatClipView()
        clipView.drawsBackground = false
        scrollView.contentView = clipView
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = false
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentInsets = NSEdgeInsets(top: 6, left: 0, bottom: 8, right: 0)

        let tableView = InboxTableView()
        tableView.backgroundColor = .clear
        tableView.headerView = nil
        tableView.intercellSpacing = .zero
        tableView.selectionHighlightStyle = .none
        tableView.focusRingType = .none
        tableView.usesAutomaticRowHeights = false
        tableView.rowHeight = config.isCompact ? 54 : 64
        tableView.style = .plain
        tableView.gridStyleMask = []
        tableView.allowsColumnSelection = false
        tableView.allowsMultipleSelection = false
        tableView.allowsEmptySelection = true
        tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("InboxColumn"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)
        scrollView.documentView = tableView

        context.coordinator.attach(scrollView: scrollView, clipView: clipView, tableView: tableView)
        context.coordinator.update(rows: rows, config: config, restoredOffset: restoredOffset, actions: actions)
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        let isModalBlocked = OverlayOcclusionRegistry.shared.hasBlockingModal
        context.coordinator.update(rows: rows, config: config, restoredOffset: restoredOffset, actions: actions)
        if isModalBlocked, let tableView = scrollView.documentView as? InboxTableView {
            tableView.onHoveredRowChanged?(nil)
        }
    }

    static func dismantleNSView(_ scrollView: NSScrollView, coordinator: Coordinator) {
        coordinator.detach()
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        private static let threadCellID = NSUserInterfaceItemIdentifier("FastInboxRowCell")
        private static let hostCellID = NSUserInterfaceItemIdentifier("InboxHostingCell")

        private let scrollMetrics: ScrollMetricsModel
        private weak var scrollView: NSScrollView?
        private weak var clipView: ChatClipView?
        private weak var tableView: InboxTableView?

        private var rows: [InboxTableRow] = []
        private var config: InboxTableRenderConfig?
        private var actions: InboxTableActions?
        private var currentRouteKey: String?
        private var hoveredRowIndex: Int?
        private var isLiveScrolling = false
        private var lastLoadMoreRowCount: Int = -1
        private var observers: [NSObjectProtocol] = []

        init(scrollMetrics: ScrollMetricsModel) {
            self.scrollMetrics = scrollMetrics
            super.init()
        }

        func attach(scrollView: NSScrollView, clipView: ChatClipView, tableView: InboxTableView) {
            self.scrollView = scrollView
            self.clipView = clipView
            self.tableView = tableView
            scrollMetrics.scrollView = scrollView

            tableView.dataSource = self
            tableView.delegate = self
            tableView.target = self
            tableView.action = #selector(handleRowClick)
            tableView.onHoveredRowChanged = { [weak self] rowIdx in
                self?.handleHoverChanged(rowIdx)
            }

            clipView.postsBoundsChangedNotifications = true
            clipView.postsFrameChangedNotifications = true
            tableView.postsFrameChangedNotifications = true

            let nc = NotificationCenter.default
            observers.append(
                nc.addObserver(forName: NSScrollView.willStartLiveScrollNotification, object: scrollView, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.isLiveScrolling = true
                        self?.handleHoverChanged(nil)
                    }
                }
            )
            observers.append(
                nc.addObserver(forName: NSScrollView.didEndLiveScrollNotification, object: scrollView, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.isLiveScrolling = false
                    }
                }
            )
            observers.append(
                nc.addObserver(forName: NSView.boundsDidChangeNotification, object: clipView, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.handleBoundsChanged()
                    }
                }
            )
            observers.append(
                nc.addObserver(forName: NSView.frameDidChangeNotification, object: clipView, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.syncMetrics(userInitiated: false)
                    }
                }
            )
            observers.append(
                nc.addObserver(forName: NSView.frameDidChangeNotification, object: tableView, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.syncMetrics(userInitiated: false)
                    }
                }
            )
        }

        func detach() {
            for observer in observers {
                NotificationCenter.default.removeObserver(observer)
            }
            observers.removeAll()
            tableView?.onHoveredRowChanged = nil
            if scrollMetrics.scrollView === scrollView {
                scrollMetrics.scrollView = nil
            }
        }

        func update(
            rows newRows: [InboxTableRow],
            config newConfig: InboxTableRenderConfig,
            restoredOffset: CGFloat?,
            actions: InboxTableActions
        ) {
            self.actions = actions
            let oldRows = self.rows
            let oldConfig = self.config
            self.config = newConfig
            let routeChanged = currentRouteKey != newConfig.routeKey

            if oldRows.count != newRows.count {
                lastLoadMoreRowCount = -1
            }

            guard let tableView, let clipView, let scrollView else {
                self.rows = newRows
                self.currentRouteKey = newConfig.routeKey
                return
            }

            let styleChanged = oldConfig != nil && (
                oldConfig?.isCompact != newConfig.isCompact ||
                oldConfig?.colorScheme != newConfig.colorScheme ||
                oldConfig?.liquidGlassEnabled != newConfig.liquidGlassEnabled ||
                oldConfig?.accentColor != newConfig.accentColor
            )

            if routeChanged || styleChanged || oldRows.isEmpty || newRows.isEmpty {
                self.currentRouteKey = newConfig.routeKey
                self.rows = newRows
                self.hoveredRowIndex = nil
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                clipView.suppressBoundsNotifications = true
                tableView.reloadData()
                tableView.layoutSubtreeIfNeeded()
                if routeChanged {
                    let target = restoredOffset ?? 0
                    let maxY = max(0, tableView.bounds.height - clipView.bounds.height)
                    clipView.scroll(to: NSPoint(x: 0, y: min(max(0, target), maxY)))
                    scrollView.reflectScrolledClipView(clipView)
                }
                clipView.suppressBoundsNotifications = false
                CATransaction.commit()
                syncMetrics(userInitiated: false)
                return
            }

            if oldRows == newRows {
                return
            }

            // Incremental reload for changed rows / appended pages so scroll position stays rock-solid.
            self.rows = newRows
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            clipView.suppressBoundsNotifications = true
            let oldIDs = oldRows.map(\.stableID)
            let newIDs = newRows.map(\.stableID)
            if oldIDs == newIDs {
                var reload = IndexSet()
                for i in 0..<newRows.count where oldRows[i] != newRows[i] {
                    reload.insert(i)
                }
                if !reload.isEmpty {
                    tableView.reloadData(forRowIndexes: reload, columnIndexes: IndexSet(integer: 0))
                }
            } else if newRows.count > oldRows.count && Array(newIDs.prefix(oldIDs.count)) == oldIDs {
                tableView.beginUpdates()
                tableView.insertRows(at: IndexSet(oldRows.count..<newRows.count), withAnimation: [])
                tableView.endUpdates()
                var reload = IndexSet()
                for i in 0..<oldRows.count where oldRows[i] != newRows[i] {
                    reload.insert(i)
                }
                if !reload.isEmpty {
                    tableView.reloadData(forRowIndexes: reload, columnIndexes: IndexSet(integer: 0))
                }
            } else {
                let prevOffset = clipView.bounds.minY
                tableView.reloadData()
                tableView.layoutSubtreeIfNeeded()
                let maxY = max(0, tableView.bounds.height - clipView.bounds.height)
                clipView.scroll(to: NSPoint(x: 0, y: min(max(0, prevOffset), maxY)))
                scrollView.reflectScrolledClipView(clipView)
            }
            clipView.suppressBoundsNotifications = false
            CATransaction.commit()
            syncMetrics(userInitiated: false)
        }

        private func handleHoverChanged(_ newIndex: Int?) {
            guard !isLiveScrolling, let tableView else { return }
            let resolved: Int?
            if let newIndex, newIndex >= 0, newIndex < rows.count, case .thread = rows[newIndex] {
                resolved = newIndex
            } else {
                resolved = nil
            }
            guard resolved != hoveredRowIndex else { return }
            let oldIndex = hoveredRowIndex
            hoveredRowIndex = resolved
            if let oldIndex, oldIndex < tableView.numberOfRows,
               let cell = tableView.view(atColumn: 0, row: oldIndex, makeIfNecessary: false) as? FastInboxRowCellView {
                cell.setHovered(false)
            }
            if let resolved, resolved < tableView.numberOfRows,
               let cell = tableView.view(atColumn: 0, row: resolved, makeIfNecessary: false) as? FastInboxRowCellView {
                cell.setHovered(true)
            }
        }

        @objc private func handleRowClick() {
            guard let tableView else { return }
            let row = tableView.clickedRow
            guard row >= 0, row < rows.count else { return }
            switch rows[row] {
            case .thread(let model):
                actions?.onSelectRow(model)
            case .remoteSearchResult(let result):
                actions?.onSelectRemoteResult(result)
            default:
                break
            }
        }

        private func handleBoundsChanged() {
            guard let clipView, !clipView.suppressBoundsNotifications else { return }
            let userInitiated = isLiveScrolling || scrollMetrics.isDragging
            syncMetrics(userInitiated: userInitiated)
            if userInitiated {
                actions?.onScrollOffsetChanged(currentOffset())
            }
            checkEarlyLoadMore()
        }

        private func checkEarlyLoadMore() {
            guard let tableView, let clipView, !rows.isEmpty, lastLoadMoreRowCount != rows.count else { return }
            let contentHeight = tableView.bounds.height
            let visibleHeight = clipView.bounds.height
            guard contentHeight > visibleHeight else { return }
            let offset = currentOffset()
            let distanceToBottom = (contentHeight - visibleHeight) - offset
            if distanceToBottom <= 360 {
                lastLoadMoreRowCount = rows.count
                actions?.onLoadMore()
            }
        }

        private func currentOffset() -> CGFloat {
            guard let clipView, let tableView else { return 0 }
            let maxY = max(0, tableView.bounds.height - clipView.bounds.height)
            return min(max(0, clipView.bounds.minY), maxY)
        }

        private func syncMetrics(userInitiated: Bool) {
            guard let clipView, let tableView else { return }
            scrollMetrics.update(
                contentHeight: tableView.bounds.height,
                visibleHeight: clipView.bounds.height,
                scrollOffset: currentOffset(),
                userScrolled: userInitiated
            )
        }

        // MARK: - NSTableViewDataSource & NSTableViewDelegate

        func numberOfRows(in tableView: NSTableView) -> Int {
            rows.count
        }

        func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
            guard row >= 0, row < rows.count else { return 64 }
            switch rows[row] {
            case .thread(let model):
                return model.isCompact ? 54 : 64
            case .remoteSearchHeader:
                return 24
            case .remoteSearchSkeleton:
                return 48
            case .remoteSearchResult:
                return 48
            case .loadingMoreSkeleton(let count, let isCompact):
                return CGFloat(count) * (isCompact ? 54 : 64)
            case .loadMoreUnifiedButton:
                return 44
            }
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard row >= 0, row < rows.count, let config, let actions else { return nil }
            switch rows[row] {
            case .thread(let model):
                let cell = (tableView.makeView(withIdentifier: Self.threadCellID, owner: self) as? FastInboxRowCellView)
                    ?? FastInboxRowCellView(identifier: Self.threadCellID)
                cell.configure(model: model, config: config, isHovered: hoveredRowIndex == row, actions: actions)
                return cell

            case .remoteSearchHeader(let text):
                return makeHostedCell(tableView: tableView) {
                    HStack {
                        Text(text)
                            .font(.googleSans(size: 10.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 6)
                }

            case .remoteSearchSkeleton(_, let titleWidth):
                return makeHostedCell(tableView: tableView) {
                    RemoteSearchRowSkeleton(titleWidth: titleWidth)
                        .padding(.horizontal, 10)
                }

            case .remoteSearchResult(let result):
                return makeHostedCell(tableView: tableView) {
                    HStack(spacing: 10) {
                        CachedAvatarView(urlString: result.avatarURL, title: result.title, size: 34)
                        Text(result.title)
                            .font(.googleSans(size: 13, weight: .medium))
                            .lineLimit(1)
                        Spacer()
                        SolarIcon(name: .arrowToTopRight, size: 11)
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 7)
                }

            case .loadingMoreSkeleton(let count, let isCompact):
                return makeHostedCell(tableView: tableView) {
                    ThreadListSkeletonView(count: count, isCompact: isCompact)
                        .padding(.horizontal, 10)
                }

            case .loadMoreUnifiedButton(let title):
                return makeHostedCell(tableView: tableView) {
                    Button(title) { actions.onLoadMore() }
                        .buttonStyle(.plain)
                        .font(.googleSans(size: 12, weight: .semibold))
                        .foregroundStyle(config.accentColor)
                        .frame(maxWidth: .infinity)
                        .padding(8)
                }
            }
        }

        func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
            false
        }

        private func makeHostedCell<Content: View>(tableView: NSTableView, @ViewBuilder content: () -> Content) -> ChatHostingCellView {
            let cell = (tableView.makeView(withIdentifier: Self.hostCellID, owner: self) as? ChatHostingCellView)
                ?? ChatHostingCellView(identifier: Self.hostCellID)
            cell.configure(with: content().environment(\.colorScheme, config?.colorScheme ?? .dark))
            return cell
        }
    }
}
