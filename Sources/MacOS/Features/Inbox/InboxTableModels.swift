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
    var photoLabel: String = "Photo"
    var fileLabel: String = "File"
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

private extension NSColor {
    convenience init?(hexColor: String) {
        let digits = hexColor.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard digits.count == 6, let value = UInt64(digits, radix: 16) else { return nil }
        self.init(srgbRed: CGFloat((value >> 16) & 0xff) / 255, green: CGFloat((value >> 8) & 0xff) / 255, blue: CGFloat(value & 0xff) / 255, alpha: 1)
    }
}

// MARK: - Cached Row Images (SVG Tag Badges, Member Counts, Fallback Initials)

@MainActor
enum InboxRowImageCache {
    private static let tagSourceImage: NSImage? = {
        guard let url = Bundle.module.url(forResource: "tag-horizontal", withExtension: "svg", subdirectory: "Icons") else {
            return nil
        }
        return NSImage(contentsOf: url)
    }()

    private static let tagImageCache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 64
        return cache
    }()

    private static let snippetIconCache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 16
        return cache
    }()

    static func snippetIconAttachment(_ icon: Conversation.SnippetIcon, color: NSColor) -> NSAttributedString {
        let size: CGFloat = 12
        let keyName = icon == .gallery ? "gallery" : "paperclip"
        let srgb = color.usingColorSpace(.sRGB) ?? color
        let key = "\(keyName):\(Int(srgb.redComponent * 255))-\(Int(srgb.greenComponent * 255))-\(Int(srgb.blueComponent * 255))-\(Int(srgb.alphaComponent * 255))" as NSString
        let image: NSImage
        if let cached = snippetIconCache.object(forKey: key) {
            image = cached
        } else {
            let source: NSImage? = switch icon {
            case .gallery:
                SolarIconName.gallery.image
            case .paperclip:
                SolarIconName.paperclip.image
            }
            let rendered = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
                guard let source else { return false }
                NSGraphicsContext.saveGraphicsState()
                source.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1)
                NSGraphicsContext.current?.compositingOperation = .sourceAtop
                color.set()
                NSBezierPath(rect: rect).fill()
                NSGraphicsContext.restoreGraphicsState()
                return true
            }
            snippetIconCache.setObject(rendered, forKey: key)
            image = rendered
        }
        let attachment = NSTextAttachment()
        attachment.image = image
        attachment.bounds = CGRect(x: 0, y: -2, width: size, height: size)
        return NSAttributedString(attachment: attachment)
    }

    private static let countBadgeCache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 64
        return cache
    }()

    private static let initialsCache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 256
        return cache
    }()

    static func categoryTagAttachment(colorHex: String) -> NSAttributedString {
        let key = colorHex.lowercased() as NSString
        let image: NSImage
        if let cached = tagImageCache.object(forKey: key) {
            image = cached
        } else {
            let rendered = NSImage(size: NSSize(width: 13, height: 13), flipped: false) { rect in
                guard let source = tagSourceImage else { return false }
                NSGraphicsContext.saveGraphicsState()
                source.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1)
                NSGraphicsContext.current?.compositingOperation = .sourceAtop
                (NSColor(hexColor: colorHex) ?? .secondaryLabelColor).set()
                NSBezierPath(rect: rect).fill()
                NSGraphicsContext.restoreGraphicsState()
                return true
            }
            tagImageCache.setObject(rendered, forKey: key)
            image = rendered
        }
        let attachment = NSTextAttachment()
        attachment.image = image
        attachment.bounds = CGRect(x: 0, y: -2, width: 13, height: 13)
        return NSAttributedString(attachment: attachment)
    }

    static func memberCountBadgeImage(count: Int, size: CGFloat, isDark: Bool) -> NSImage {
        let label = count > 999 ? "999+" : "\(count)"
        let key = "\(label)@\(Int(size.rounded())):\(isDark)" as NSString
        if let cached = countBadgeCache.object(forKey: key) {
            return cached
        }
        let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            let bg = isDark ? NSColor(white: 0.28, alpha: 1) : NSColor(white: 0.88, alpha: 1)
            bg.setFill()
            NSBezierPath(ovalIn: rect).fill()
            let fontRatio: CGFloat = label.count >= 4 ? 0.32 : (label.count == 3 ? 0.36 : 0.42)
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: size * fontRatio, weight: .semibold),
                .foregroundColor: isDark ? NSColor.white : NSColor(white: 0.20, alpha: 1)
            ]
            let textSize = label.size(withAttributes: attrs)
            label.draw(
                at: NSPoint(x: (size - textSize.width) * 0.5, y: (size - textSize.height) * 0.5),
                withAttributes: attrs
            )
            return true
        }
        countBadgeCache.setObject(image, forKey: key)
        return image
    }

    static func colorHexKey(_ color: NSColor) -> String {
        guard let rgb = color.usingColorSpace(.sRGB) else { return "default" }
        let r = Int((rgb.redComponent * 255).rounded())
        let g = Int((rgb.greenComponent * 255).rounded())
        let b = Int((rgb.blueComponent * 255).rounded())
        return String(format: "%02x%02x%02x", r, g, b)
    }

    static func fallbackInitialsImage(
        title: String,
        size: CGFloat,
        isDark: Bool,
        backgroundColor: NSColor = .controlAccentColor
    ) -> NSImage {
        let parts = title.split(separator: " ").prefix(2)
        let chars = parts.compactMap(\.first).map(String.init).joined().uppercased()
        let text = chars.isEmpty ? "M" : chars
        let colorKey = colorHexKey(backgroundColor)
        let key = "\(text)@\(Int(size.rounded())):\(isDark):\(colorKey)" as NSString
        if let cached = initialsCache.object(forKey: key) {
            return cached
        }
        let img = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            backgroundColor.setFill()
            NSBezierPath(ovalIn: rect).fill()
            let attrs: [NSAttributedString.Key: Any] = [
                .font: GoogleSansFont.nsFont(size: size * 0.38, weight: .semibold),
                .foregroundColor: NSColor.white
            ]
            let strSize = (text as NSString).size(withAttributes: attrs)
            (text as NSString).draw(
                at: NSPoint(x: (size - strSize.width) * 0.5, y: (size - strSize.height) * 0.5),
                withAttributes: attrs
            )
            return true
        }
        initialsCache.setObject(img, forKey: key)
        return img
    }
}

// MARK: - Cached Provider Badge Renderer (Avoids 17x SwiftUI compositingGroup per row)

@MainActor
enum ProviderBadgeImageCache {
    private static let badgeCache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 32
        return cache
    }()

    private static let maskCache: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.countLimit = 32
        return cache
    }()

    static func accountMask(avatarSize: CGFloat, showsProvider: Bool) -> CGImage? {
        let key = "account:\(Int(avatarSize.rounded())):\(showsProvider)" as NSString
        if let cached = maskCache.object(forKey: key) { return cached }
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
        maskCache.setObject(image, forKey: key)
        return image
    }

    static func badgeImage(for provider: MessagingProviderID, size: CGFloat) -> NSImage? {
        let scale = NSScreen.main?.backingScaleFactor ?? 2.0
        let key = "\(provider.rawValue)@\(Int((size * scale).rounded()))" as NSString
        if let existing = badgeCache.object(forKey: key) {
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
            badgeCache.setObject(image, forKey: key)
            return image
        }
        return nil
    }

    /// Pre-renders the circular destinationOut mask once per (avatarSize, gap)
    /// so avatar cutout stays truly transparent at locked 120fps without 17x SwiftUI redraws per row.
    static func cutoutMaskImage(for provider: MessagingProviderID, avatarSize: CGFloat, gap: CGFloat = 1) -> CGImage? {
        let key = "circle:\(Int(avatarSize.rounded())):\(Int(gap.rounded()))" as NSString
        if let existing = maskCache.object(forKey: key) {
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
            maskCache.setObject(cgImage, forKey: key)
            return cgImage
        }
        return nil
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
