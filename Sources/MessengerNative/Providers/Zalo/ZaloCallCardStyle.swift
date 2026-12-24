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
    @State private var committedOffset: CGSize = .zero
    @State private var dragTranslation: CGSize = .zero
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

    private func defaultTopInset() -> CGFloat {
        let topGap: CGFloat = 12
        if chatContentBounds.height > 0 {
            return chatContentBounds.minY + topGap
        }
        return 28 + 54 + topGap
    }

    private func defaultTrailingInset(in bounds: CGSize) -> CGFloat {
        let edgeGap: CGFloat = 16
        if chatContentBounds.width > 0 {
            return max(edgeGap, bounds.width - chatContentBounds.maxX + edgeGap)
        }
        return edgeGap
    }

    private func clampedOffset(_ offset: CGSize, in bounds: CGSize, card: CGSize) -> CGSize {
        guard card.width > 0, card.height > 0 else { return offset }
        let margin: CGFloat = 16
        let topInset = defaultTopInset()
        let trailingInset = defaultTrailingInset(in: bounds)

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

    var body: some View {
        GeometryReader { geometry in
            if calls.phase != .idle {
                let rawOffset = CGSize(
                    width: committedOffset.width + dragTranslation.width,
                    height: committedOffset.height + dragTranslation.height
                )
                let activeOffset = clampedOffset(rawOffset, in: geometry.size, card: cardSize)

                ZaloFloatingCallView(
                    calls: calls,
                    avatarURL: resolvedAvatarURL,
                    members: activeThreadMatch?.avatarMembers,
                    memberCount: activeThreadMatch?.memberCount,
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
                        committedOffset = clampedOffset(finalOffset, in: geometry.size, card: cardSize)
                        dragTranslation = .zero
                        isDragging = false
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
                .padding(.top, defaultTopInset())
                .padding(.trailing, defaultTrailingInset(in: geometry.size))
                .onPreferenceChange(CallCardSizeKey.self) { newSize in
                    guard newSize != .zero else { return }
                    cardSize = newSize
                    committedOffset = clampedOffset(committedOffset, in: geometry.size, card: newSize)
                }
                .onChange(of: geometry.size) { _, newSize in
                    committedOffset = clampedOffset(committedOffset, in: newSize, card: cardSize)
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
