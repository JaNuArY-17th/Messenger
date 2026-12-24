import AppKit
import SwiftUI

/// Shared surface for the call entry in chat history.
struct ZaloCallCardStyle: View {
    var background: Color?
    var accent: Color
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        let base = background ?? Color(nsColor: .windowBackgroundColor)
        shape.fill(base)
            .overlay { shape.fill(accent.opacity(0.13)) }
            .overlay { shape.strokeBorder(accent.opacity(scheme == .dark ? 0.38 : 0.27), lineWidth: 1) }
    }

    static func textColor(background: Color?, scheme: ColorScheme) -> Color {
        guard let background,
              let rgb = NSColor(background).usingColorSpace(.deviceRGB) else { return .primary }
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

struct ZaloFloatingCallLayer: View {
    static let coordinateSpaceName = "ZaloFloatingCallSpace"

    let calls: ZaloCallController
    @Bindable var store: WorkspaceStore
    var chatContentBounds: CGRect = .zero

    @Environment(\.colorScheme) private var scheme
    @State private var mode: ZaloCallCardMode = .full
    @State private var cardSize: CGSize = .zero
    @State private var customCenter: CGPoint?
    @State private var dragStartCenter: CGPoint?
    @State private var isDragging = false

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

    private func defaultCenter(in bounds: CGSize, card: CGSize) -> CGPoint {
        let edgeGap: CGFloat = 16
        let topGap: CGFloat = 12
        if chatContentBounds.width > 0 && chatContentBounds.height > 0 {
            let target = CGPoint(
                x: chatContentBounds.maxX - edgeGap - card.width / 2,
                y: chatContentBounds.minY + topGap + card.height / 2
            )
            return clamped(target, in: bounds, card: card)
        }
        // Fallback when no chat container is currently visible (e.g. incoming call on empty view).
        let fallbackTop: CGFloat = 28 + 54 + topGap
        return clamped(
            CGPoint(x: bounds.width - edgeGap - card.width / 2, y: fallbackTop + card.height / 2),
            in: bounds,
            card: card
        )
    }

    private func clamped(_ center: CGPoint, in bounds: CGSize, card: CGSize) -> CGPoint {
        let margin: CGFloat = 16
        let minX = min(bounds.width / 2, margin + card.width / 2)
        let maxX = max(bounds.width / 2, bounds.width - margin - card.width / 2)
        let minY = min(bounds.height / 2, margin + card.height / 2)
        let maxY = max(bounds.height / 2, bounds.height - margin - card.height / 2)
        return CGPoint(
            x: min(maxX, max(minX, center.x)),
            y: min(maxY, max(minY, center.y))
        )
    }

    var body: some View {
        GeometryReader { geometry in
            if calls.phase != .idle {
                let activeCenter = customCenter.map { clamped($0, in: geometry.size, card: cardSize) }
                    ?? defaultCenter(in: geometry.size, card: cardSize)

                ZaloFloatingCallView(
                    calls: calls,
                    avatarURL: resolvedAvatarURL,
                    members: activeThreadMatch?.avatarMembers,
                    memberCount: activeThreadMatch?.memberCount,
                    accent: accent,
                    mode: $mode,
                    isDragging: isDragging
                )
                .background {
                    GeometryReader { card in
                        Color.clear.preference(key: CallCardSizeKey.self, value: card.size)
                    }
                }
                .position(activeCenter)
                .simultaneousGesture(
                    LongPressGesture(minimumDuration: 0.15)
                        .sequenced(before: DragGesture(coordinateSpace: .named(Self.coordinateSpaceName)))
                        .onChanged { value in
                            switch value {
                            case .second(true, let drag):
                                if !isDragging { isDragging = true }
                                guard let drag else { return }
                                if dragStartCenter == nil { dragStartCenter = activeCenter }
                                let origin = dragStartCenter ?? activeCenter
                                let next = CGPoint(
                                    x: origin.x + drag.translation.width,
                                    y: origin.y + drag.translation.height
                                )
                                customCenter = clamped(next, in: geometry.size, card: cardSize)
                            default:
                                break
                            }
                        }
                        .onEnded { _ in
                            isDragging = false
                            dragStartCenter = nil
                        }
                )
                .onPreferenceChange(CallCardSizeKey.self) { newSize in
                    guard newSize != .zero else { return }
                    cardSize = newSize
                    if let current = customCenter {
                        customCenter = clamped(current, in: geometry.size, card: newSize)
                    }
                }
                .onChange(of: geometry.size) { _, newSize in
                    if let current = customCenter {
                        customCenter = clamped(current, in: newSize, card: cardSize)
                    }
                }
            }
        }
        .onChange(of: calls.phase == .idle) { _, idle in
            if idle {
                mode = .full
                customCenter = nil
                dragStartCenter = nil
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
            .coordinateSpace(name: ZaloFloatingCallLayer.coordinateSpaceName)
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
    }
}

extension View {
    func zaloFloatingCallHost(store: WorkspaceStore) -> some View {
        modifier(ZaloFloatingCallHostModifier(store: store))
    }
}
