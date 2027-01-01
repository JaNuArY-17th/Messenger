import AppKit
import SwiftUI

enum ZaloCallState {
    case missed
    case declined
    case incoming
    case outgoing

    static func resolve(title: String, isOutgoing: Bool) -> ZaloCallState {
        let lower = title.lowercased()
        if lower.contains("nhỡ") || lower.contains("missed") {
            return .missed
        }
        if lower.contains("từ chối") || lower.contains("declined") {
            return .declined
        }
        return isOutgoing ? .outgoing : .incoming
    }
}

/// Vector V-bounce arrow above the red hangup handset for missed calls.
private struct MissedCallBounceArrow: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let w = rect.width
        let h = rect.height

        // Entering from top-right, bouncing at bottom-center, going up-left
        let start = CGPoint(x: w * 0.90, y: h * 0.14)
        let vertex = CGPoint(x: w * 0.46, y: h * 0.88)
        let end = CGPoint(x: w * 0.12, y: h * 0.18)

        path.move(to: start)
        path.addLine(to: vertex)
        path.addLine(to: end)

        // Small arrowhead at the up-left tip
        let headRight = CGPoint(x: w * 0.40, y: h * 0.18)
        let headDown = CGPoint(x: w * 0.10, y: h * 0.50)
        path.move(to: headRight)
        path.addLine(to: end)
        path.addLine(to: headDown)

        return path
    }
}

/// Vector call status icons matching the Zalo reference set (missed, incoming/outgoing, declined).
struct ZaloCallStatusIcon: View {
    let state: ZaloCallState
    let isVideo: Bool
    @Environment(\.colorScheme) private var scheme

    private var missedRed: Color { Color(red: 0.937, green: 0.267, blue: 0.267) }
    private var incomingGreen: Color { Color(red: 0.133, green: 0.773, blue: 0.369) }
    private var handsetSlate: Color {
        scheme == .dark
            ? Color(red: 0.490, green: 0.541, blue: 0.600)
            : Color(red: 0.431, green: 0.482, blue: 0.541)
    }

    var body: some View {
        ZStack {
            switch state {
            case .missed:
                if isVideo {
                    Image(systemName: "video.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(missedRed)
                        .offset(x: -3, y: 3)
                    MissedCallBounceArrow()
                        .stroke(missedRed, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                        .frame(width: 8.5, height: 6)
                        .offset(x: 6, y: -6.5)
                } else {
                    Image(systemName: "phone.down.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(missedRed)
                        .offset(y: 4.5)
                    MissedCallBounceArrow()
                        .stroke(missedRed, style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
                        .frame(width: 9.5, height: 6.5)
                        .offset(y: -4.5)
                }

            case .incoming, .outgoing:
                let arrowName = state == .incoming ? "arrow.down.left" : "arrow.up.right"
                Image(systemName: isVideo ? "video.fill" : "phone.fill")
                    .font(.system(size: isVideo ? 13 : 15, weight: .semibold))
                    .foregroundStyle(handsetSlate)
                    .offset(x: isVideo ? -3 : -1.5, y: isVideo ? 3 : 1.5)
                Image(systemName: arrowName)
                    .font(.system(size: isVideo ? 8 : 8.5, weight: .bold))
                    .foregroundStyle(incomingGreen)
                    .offset(x: isVideo ? 7 : 4.5, y: isVideo ? -6 : -4.5)

            case .declined:
                Image(systemName: isVideo ? "video.fill" : "phone.fill")
                    .font(.system(size: isVideo ? 13 : 15, weight: .semibold))
                    .foregroundStyle(handsetSlate)
                    .offset(x: isVideo ? -3 : -1.5, y: isVideo ? 3 : 1.5)
                Image(systemName: "nosign")
                    .font(.system(size: isVideo ? 8 : 8.5, weight: .bold))
                    .foregroundStyle(missedRed)
                    .offset(x: isVideo ? 7 : 4.5, y: isVideo ? -6 : -4.5)
            }
        }
        .frame(width: 26, height: 26)
        .accessibilityHidden(true)
    }
}

/// Shared surface for the call entry in chat history.
struct ZaloCallCardStyle: View {
    var background: Color?
    var accent: Color
    @Environment(\.colorScheme) private var scheme
    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var usesGlass: Bool {
        liquidGlassEnabled && !reduceTransparency
    }

    private var solidFillColor: Color {
        if let background {
            let appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            var base = NSColor(background)
            appearance?.performAsCurrentDrawingAppearance {
                if let resolved = base.usingColorSpace(.sRGB) { base = resolved }
            }
            let luminance = 0.2126 * base.redComponent + 0.7152 * base.greenComponent + 0.0722 * base.blueComponent
            let target: NSColor = luminance < 0.52 ? .white : .black
            let fraction: CGFloat = luminance < 0.52 ? 0.12 : 0.06
            return Color(nsColor: base.blended(withFraction: fraction, of: target) ?? base)
        }
        return scheme == .dark
            ? Color(white: 0.215)
            : Color(red: 0.925, green: 0.933, blue: 0.945)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        if usesGlass {
            Color.clear
                .nativeGlass(in: shape)
                .overlay {
                    shape.fill(
                        scheme == .dark
                            ? Color.white.opacity(0.06)
                            : Color.white.opacity(0.55)
                    )
                }
                .overlay {
                    shape.strokeBorder(
                        scheme == .dark
                            ? Color.white.opacity(0.16)
                            : Color.primary.opacity(0.10),
                        lineWidth: 0.75
                    )
                }
        } else {
            shape.fill(solidFillColor)
        }
    }

    static func textColor(background: Color?, scheme: ColorScheme) -> Color {
        guard let background else { return .primary }
        let appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        var resolved = NSColor(background)
        appearance?.performAsCurrentDrawingAppearance {
            if let srgb = resolved.usingColorSpace(.sRGB) { resolved = srgb }
        }
        guard let rgb = resolved.usingColorSpace(.sRGB) else { return .primary }
        let luminance = 0.2126 * rgb.redComponent + 0.7152 * rgb.greenComponent + 0.0722 * rgb.blueComponent
        return luminance < 0.52 ? .white : Color(red: 0.10, green: 0.14, blue: 0.19)
    }
}

/// Reports the chat content area frame (below chat header) in `ZaloFloatingCallLayer.coordinateSpaceName`.
struct ZaloChatContentBoundsKey: PreferenceKey {
    static let defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        if next != .zero { value = next }
    }
}

private struct CallCardSizeKey: PreferenceKey {
    static let defaultValue: CGSize = .zero
    static func reduce(value: inout CGSize, nextValue: () -> CGSize) { value = nextValue() }
}

enum ZaloCallCardDragGeometry {
    static let margin: CGFloat = 16
    static let topGap: CGFloat = 12
    static let fallbackTopOffset: CGFloat = 28 + 54

    static func defaultTopInset(chatContentBounds: CGRect) -> CGFloat {
        if chatContentBounds.height > 0 {
            return chatContentBounds.minY + topGap
        }
        return fallbackTopOffset + topGap
    }

    static func defaultTrailingInset(in bounds: CGSize, chatContentBounds: CGRect) -> CGFloat {
        if chatContentBounds.width > 0 {
            return max(margin, bounds.width - chatContentBounds.maxX + margin)
        }
        return margin
    }

    static func clampedOffset(
        _ offset: CGSize,
        in bounds: CGSize,
        card: CGSize,
        chatContentBounds: CGRect
    ) -> CGSize {
        guard card.width > 0, card.height > 0 else { return offset }
        let topInset = defaultTopInset(chatContentBounds: chatContentBounds)
        let trailingInset = defaultTrailingInset(in: bounds, chatContentBounds: chatContentBounds)

        let baseLeft = bounds.width - trailingInset - card.width
        let minX = min(0, margin - baseLeft)
        let maxX = max(0, trailingInset - margin)

        let minY = min(0, margin - topInset)
        let maxY = max(0, bounds.height - margin - topInset - card.height)

        return CGSize(
            width: min(maxX, max(minX, offset.width)),
            height: min(maxY, max(minY, offset.height))
        )
    }

    static func pixelAligned(_ offset: CGSize, scale: CGFloat) -> CGSize {
        let factor = scale > 0 ? scale : 1
        return CGSize(
            width: (offset.width * factor).rounded() / factor,
            height: (offset.height * factor).rounded() / factor
        )
    }
}

struct ZaloFloatingCallLayer: View {
    static let coordinateSpaceName = "ZaloFloatingCallSpace"

    let calls: ZaloCallController
    @Bindable var store: WorkspaceStore
    var chatContentBounds: CGRect = .zero

    @Environment(\.colorScheme) private var scheme

    private var theme: ConversationTheme? {
        let native = store.activeHeader?.threadId == store.selectedThreadID ? store.activeHeader?.theme : nil
        return store.zaloSession?.zaloThemePalette?.conversationTheme(darkMode: scheme == .dark) ?? native
    }

    private var accent: Color {
        theme?.color(theme?.controls) ?? theme?.color(theme?.outgoing) ?? store.accentTheme.color
    }

    private var activeThreadMatch: Conversation? {
        let threadID = calls.activeThreadID
        guard !threadID.isEmpty else { return nil }
        if store.activeThread?.id == threadID { return store.activeThread }
        return store.threads.first { $0.id == threadID }
    }

    private var resolvedAvatarURL: String? {
        if !calls.avatarURL.isEmpty { return calls.avatarURL }
        if let url = activeThreadMatch?.avatarURL, !url.isEmpty { return url }
        return nil
    }

    var body: some View {
        ZaloFloatingCallPositioner(
            calls: calls,
            avatarURL: resolvedAvatarURL,
            members: activeThreadMatch?.avatarMembers,
            memberCount: activeThreadMatch?.memberCount,
            accent: accent,
            chatContentBounds: chatContentBounds
        )
    }
}

/// Isolates high-frequency drag translation state so 60-120 Hz mouse moves do not
/// re-evaluate `WorkspaceStore` lookups or theme resolution on every frame.
private struct ZaloFloatingCallPositioner: View {
    let calls: ZaloCallController
    let avatarURL: String?
    let members: [ConversationAvatarMember]?
    let memberCount: Int?
    let accent: Color
    let chatContentBounds: CGRect

    @Environment(\.displayScale) private var displayScale
    @State private var mode: ZaloCallCardMode = .full
    @State private var cardSize: CGSize = .zero
    @State private var committedOffset: CGSize = .zero
    @State private var dragTranslation: CGSize = .zero
    @State private var isDragging = false

    var body: some View {
        GeometryReader { geometry in
            if calls.phase != .idle {
                let rawOffset = CGSize(
                    width: committedOffset.width + dragTranslation.width,
                    height: committedOffset.height + dragTranslation.height
                )
                let clamped = ZaloCallCardDragGeometry.clampedOffset(
                    rawOffset,
                    in: geometry.size,
                    card: cardSize,
                    chatContentBounds: chatContentBounds
                )
                let activeOffset = ZaloCallCardDragGeometry.pixelAligned(clamped, scale: displayScale)

                ZaloFloatingCallView(
                    calls: calls,
                    avatarURL: avatarURL,
                    members: members,
                    memberCount: memberCount,
                    accent: accent,
                    mode: $mode,
                    isDragging: isDragging,
                    onDragChanged: { translation in
                        if !isDragging { isDragging = true }
                        dragTranslation = translation
                    },
                    onDragEnded: { translation in
                        let finalOffset = CGSize(
                            width: committedOffset.width + translation.width,
                            height: committedOffset.height + translation.height
                        )
                        let settled = ZaloCallCardDragGeometry.pixelAligned(
                            ZaloCallCardDragGeometry.clampedOffset(
                                finalOffset,
                                in: geometry.size,
                                card: cardSize,
                                chatContentBounds: chatContentBounds
                            ),
                            scale: displayScale
                        )
                        var transaction = Transaction()
                        transaction.disablesAnimations = true
                        withTransaction(transaction) {
                            committedOffset = settled
                            dragTranslation = .zero
                            isDragging = false
                        }
                    }
                )
                .background {
                    GeometryReader { card in
                        Color.clear.preference(key: CallCardSizeKey.self, value: card.size)
                    }
                }
                .offset(activeOffset)
                .transaction { txn in
                    if isDragging {
                        txn.animation = nil
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                .padding(.top, ZaloCallCardDragGeometry.defaultTopInset(chatContentBounds: chatContentBounds))
                .padding(.trailing, ZaloCallCardDragGeometry.defaultTrailingInset(in: geometry.size, chatContentBounds: chatContentBounds))
                .onPreferenceChange(CallCardSizeKey.self) { newSize in
                    guard newSize != .zero, newSize != cardSize else { return }
                    cardSize = newSize
                    committedOffset = ZaloCallCardDragGeometry.pixelAligned(
                        ZaloCallCardDragGeometry.clampedOffset(
                            committedOffset,
                            in: geometry.size,
                            card: newSize,
                            chatContentBounds: chatContentBounds
                        ),
                        scale: displayScale
                    )
                }
                .onChange(of: geometry.size) { _, newSize in
                    committedOffset = ZaloCallCardDragGeometry.pixelAligned(
                        ZaloCallCardDragGeometry.clampedOffset(
                            committedOffset,
                            in: newSize,
                            card: cardSize,
                            chatContentBounds: chatContentBounds
                        ),
                        scale: displayScale
                    )
                }
            }
        }
        .onChange(of: calls.phase == .idle) { _, idle in
            if idle {
                mode = .full
                committedOffset = .zero
                dragTranslation = .zero
                isDragging = false
                cardSize = .zero
            }
        }
    }
}

private struct ZaloFloatingCallHostModifier: ViewModifier {
    @Bindable var store: WorkspaceStore
    @State private var chatContentBounds: CGRect = .zero

    func body(content: Content) -> some View {
        content
            .onPreferenceChange(ZaloChatContentBoundsKey.self) { chatContentBounds = $0 }
            .overlay(alignment: .topTrailing) {
                if let calls = store.zaloSession?.zaloCalls {
                    ZaloFloatingCallLayer(
                        calls: calls,
                        store: store,
                        chatContentBounds: chatContentBounds
                    )
                }
            }
            .coordinateSpace(name: ZaloFloatingCallLayer.coordinateSpaceName)
    }
}

extension View {
    func zaloFloatingCallHost(store: WorkspaceStore) -> some View {
        modifier(ZaloFloatingCallHostModifier(store: store))
    }
}
