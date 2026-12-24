import SwiftUI

private struct HeaderAvatarCutout: Shape {
    var overlap: CGFloat
    var clearance: CGFloat

    func path(in rect: CGRect) -> Path {
        let diameter = min(rect.width, rect.height)
        let frontCenterX = rect.minX + diameter * 1.5 - overlap
        let radius = diameter / 2 + clearance
        var path = Path(rect)
        path.addEllipse(in: CGRect(x: frontCenterX - radius, y: rect.midY - radius,
                                   width: radius * 2, height: radius * 2))
        return path
    }
}
import UniformTypeIdentifiers

struct ChatView: View {
    @Bindable var store: WorkspaceStore
    @Environment(CallCoordinator.self) private var calls
    var isChatListCollapsed: Bool = false
    var stabilizedMaxBubbleWidth: CGFloat? = nil
    var isPanelAnimating: Bool = false
    var onExpandChatList: (() -> Void)? = nil
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled
    @State private var isDropTargeted = false
    @State private var mentionedProfile: ThreadParticipant?
    private var theme: ConversationTheme? {
        let nativeTheme = store.activeHeader?.threadId == store.selectedThreadID ? store.activeHeader?.theme : nil
        if store.activeProviderID == .zalo, let palette = store.zaloSession?.zaloThemePalette {
            return palette.conversationTheme(darkMode: colorScheme == .dark) ?? nativeTheme
        }
        return nativeTheme
    }
    private var accent: Color {
        theme?.color(theme?.controls) ?? theme?.color(theme?.outgoing) ?? store.accentTheme.color
    }

    var body: some View {
        mainColumn
            .background { backgroundLayer }
            .overlay { dropOverlay }
            .animation(.easeInOut(duration: 0.16), value: isDropTargeted)
            .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
                if store.activeProviderID == .zalo {
                    let thread = store.selectedThreadID
                    Task { @MainActor in
                        var urls: [URL] = []
                        for provider in providers {
                            let url: URL? = await withCheckedContinuation { continuation in
                                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                                    continuation.resume(returning: url)
                                }
                            }
                            if let url { urls.append(url) }
                        }
                        guard store.activeProviderID == .zalo, store.selectedThreadID == thread else { return }
                        store.zaloSession?.stageFiles(urls)
                    }
                    return true
                }
                for provider in providers {
                    _ = provider.loadObject(ofClass: URL.self) { url, _ in
                        guard let url else { return }
                        let image = ComposerImageClipboard.image(from: url)
                        Task { @MainActor in
                            if let image {
                                store.addPastedImages([image])
                                store.composerFocusTrigger += 1
                            } else {
                                store.sendFile(at: url)
                            }
                        }
                    }
                }
                return true
            }
    }

    private var mainColumn: some View {
        VStack(spacing: 0) {
            chatHeader
            VStack(spacing: 0) {
                MessageListView(
                    store: store,
                    stabilizedMaxBubbleWidth: stabilizedMaxBubbleWidth,
                    isPanelAnimating: isPanelAnimating
                )
                ComposerView(store: store)
                    .zIndex(20)
            }
            .background {
                GeometryReader { proxy in
                    Color.clear.preference(
                        key: ZaloChatContentBoundsKey.self,
                        value: proxy.frame(in: .named(ZaloFloatingCallLayer.coordinateSpaceName))
                    )
                }
            }
        }
        .background {
            Button("") {
                store.openInThreadSearch()
            }
            .keyboardShortcut("f", modifiers: .command)
            .hidden()
        }
        .onChange(of: store.selectedThreadID) { _, _ in
            mentionedProfile = nil
        }
        .environment(\.openURL, OpenURLAction { url in
            if store.activeProviderID == .zalo, url.scheme == "zalo-mention", let uid = url.host, !uid.isEmpty {
                let participant = store.threadParticipants.first { $0.contactID == uid }
                mentionedProfile = participant ?? ThreadParticipant(contactID: uid, name: uid, nickname: "", avatarURL: "", isAdmin: nil, isSelf: false)
                return .handled
            }
            return .systemAction
        })
        .popover(item: $mentionedProfile) { person in
            ZaloMentionProfilePopover(
                userID: person.contactID,
                name: person.nickname.isEmpty ? person.name : person.nickname,
                avatarURL: person.avatarURL.isEmpty ? nil : person.avatarURL,
                onMessage: {
                    store.zaloSession?.openZaloDirectChat(userID: person.contactID, name: person.name, avatarURL: person.avatarURL.isEmpty ? nil : person.avatarURL)
                },
                onAddFriend: {
                    store.zaloSession?.sendZaloFriendRequest(userID: person.contactID)
                },
                onClose: { mentionedProfile = nil }
            )
        }
    }

    @ViewBuilder
    private var backgroundLayer: some View {
        ZStack {
            chatBackdrop
            if store.activeProviderID == .zalo, let zalo = store.zaloSession, let url = zalo.zaloWallpaperFileURL {
                ZaloWallpaperImage(url: url, dim: zalo.zaloWallpaperDim)
            } else if store.activeProviderID == .zalo, let zalo = store.zaloSession,
                      zalo.zaloWallpaper == "avatar", let url = store.activeThread?.avatarURL {
                ZaloAvatarWallpaperImage(url: url, dim: zalo.zaloWallpaperDim)
            } else if store.activeProviderID == .zalo, let value = store.zaloSession?.zaloWallpaper,
                      value.hasPrefix("color:"), let color = ZaloWallpaperColor(rawValue: String(value.dropFirst(6))) {
                color.color.overlay(Color.black.opacity(store.zaloSession?.zaloWallpaperDim ?? 0.15))
            } else if let url = theme?.wallpaperURL { ConversationWallpaper(url: url) }
            else if let color = theme?.color(theme?.background) { color }
        }
    }

    @ViewBuilder
    private var dropOverlay: some View {
        if isDropTargeted {
            ZStack {
                Rectangle()
                    .fill(.ultraThinMaterial)
                    .opacity(0.65)
                Rectangle()
                    .fill((colorScheme == .dark ? Color.black : Color.white).opacity(0.22))
                Rectangle()
                    .fill(accent.opacity(0.08))
                if liquidGlassEnabled {
                    Rectangle()
                        .strokeBorder(accent.opacity(0.75), style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
                }

                VStack(spacing: 10) {
                    SolarIcon(name: .fileSend, size: 30)
                        .foregroundStyle(accent)
                    Text(store.l10n.dropFileToSend)
                        .font(.googleSans(size: 15, weight: .semibold))
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 18)
                .liquidGlassSurface(cornerRadius: 14, tint: accent, shadowRadius: 16, shadowY: 8)
            }
            .transition(.opacity)
        }
    }

    // Chat backgrounds follow the app's system appearance for every conversation.
    // Note: MainSplitView already applies .frostedSquircleSurface() on the outer container,
    // so avoid stacking a second .ultraThinMaterial layer here during panel animations.
    @ViewBuilder
    private var chatBackdrop: some View {
        if liquidGlassEnabled {
            ZStack {
                Rectangle().fill(Color.primary.opacity(colorScheme == .dark ? 0.04 : 0.02))
                LinearGradient(
                    colors: [
                        Color.white.opacity(colorScheme == .dark ? 0.06 : 0.22),
                        Color.clear
                    ],
                    startPoint: .top,
                    endPoint: .center
                )
            }
        } else {
            Color(nsColor: .controlBackgroundColor)
        }
    }

    // MARK: - Web-Matched Liquid Glass Chat Header

    private var chatHeader: some View {
        HStack(spacing: 11) {
            if isChatListCollapsed, let onExpandChatList {
                Button(action: onExpandChatList) {
                    Image(systemName: "sidebar.left")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(theme?.color(theme?.title) ?? .primary)
                        .frame(width: 34, height: 34)
                        .background(
                            Color.primary.opacity(colorScheme == .dark ? 0.13 : 0.08),
                            in: Circle()
                        )
                        .overlay {
                            if liquidGlassEnabled {
                                Circle()
                                    .fill(.ultraThinMaterial)
                                    .opacity(0.28)
                            }
                        }
                }
                .buttonStyle(.plain)
                .help("Show chat list")
                .accessibilityLabel("Show chat list")
                .transition(.move(edge: .leading).combined(with: .opacity))
            }

            let matchedHeader = store.activeHeader?.threadId == store.selectedThreadID ? store.activeHeader : nil
            if matchedHeader == nil && store.activeThread == nil {
                SkeletonCircle(size: 34)
                SkeletonBone(width: 132, height: 14, cornerRadius: 6)
            } else {
            let title = matchedHeader?.title ?? store.activeThread?.title ?? store.activeHeader?.title ?? store.activeProviderTitle
            let avatar = matchedHeader?.avatarURL ?? store.activeThread?.avatarURL ?? store.activeHeader?.avatarURL

            if let account = store.selectedConversationID.flatMap({ store.zaloAccountAvatar(for: $0.account) }) {
                HStack(spacing: -3.4) {
                    CachedAvatarView(urlString: account.url, title: account.name, size: 34)
                        .mask {
                            HeaderAvatarCutout(overlap: 3.4, clearance: 1)
                                .fill(style: FillStyle(eoFill: true))
                        }
                        .accessibilityLabel(store.l10n.text("Tài khoản gửi", "Sending account") + ": \(account.name)")
                    ConversationAvatarView(urlString: avatar, title: title, members: store.activeThread?.avatarMembers, size: 34, memberCount: store.activeThread?.memberCount)
                        .zIndex(1)
                }
            } else {
                ConversationAvatarView(urlString: avatar, title: title, members: store.activeThread?.avatarMembers, size: 34, memberCount: store.activeThread?.memberCount)
            }

            VStack(alignment: .leading, spacing: 1.5) {
                Text(title)
                    .font(.googleSans(size: 14.5, weight: .semibold))
                    .foregroundStyle(theme?.color(theme?.title) ?? .primary)
                    .lineLimit(1)

                if store.isOtherTyping {
                    Text(store.l10n.typingIndicator)
                        .font(.googleSans(size: 11, weight: .semibold))
                        .foregroundStyle(accent)
                } else if let subtitle = matchedHeader?.subtitle,
                          !subtitle.isEmpty,
                          subtitle != "End-to-end encrypted" {
                    Text(subtitle)
                        .font(.googleSans(size: 11))
                        .foregroundStyle(theme?.color(theme?.subtitle) ?? .secondary)
                }
            }
            }

            Spacer()

            HStack(spacing: 6) {
                if store.activeProviderID == .messenger || store.activeProviderID == .instagram {
                    callButton(.audio)
                    callButton(.video)
                } else if store.activeProviderID == .zalo, let id = store.selectedThreadID, id.hasPrefix("u-") || id.hasPrefix("g-") {
                    ChatHeaderIconButton(icon: .phone, tint: accent, label: "Gọi thoại Zalo") {
                        store.zaloSession?.zaloCalls.dial(threadID: id, title: store.activeThread?.title ?? "Zalo", avatar: store.activeThread?.avatarURL ?? "")
                    }
                    ChatHeaderIconButton(icon: .videoCamera, tint: accent, label: "Gọi video Zalo") {
                        store.zaloSession?.zaloCalls.dial(threadID: id, title: store.activeThread?.title ?? "Zalo", avatar: store.activeThread?.avatarURL ?? "", video: true)
                    }
                }
                ChatHeaderIconButton(icon: .infoCircle, tint: store.showThreadInfo ? .primary : accent,
                                     label: store.l10n.threadInfoHelp) {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        store.showThreadInfo.toggle()
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background {
            if let color = theme?.color(theme?.header) { color }
            else if liquidGlassEnabled { Rectangle().fill(.ultraThinMaterial) }
        }
        .overlay(alignment: .bottom) {
            if liquidGlassEnabled {
                Rectangle()
                    .fill(Color.white.opacity(0.08))
                    .frame(height: 0.5)
            }
        }
    }

    private func callButton(_ kind: CallKind) -> some View {
        ChatHeaderIconButton(icon: kind == .audio ? .phone : .videoCamera, tint: accent,
                             label: kind == .audio ? "Audio call" : "Video call") {
            if let destination = store.callDestination {
                calls.start(destination, kind: kind)
            }
        }
        .disabled(store.callDestination == nil)
    }

}

private struct ChatHeaderIconButton: View {
    let icon: SolarIconName
    let tint: Color
    let label: String
    let action: () -> Void
    @State private var isHovered = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            SolarIcon(name: icon, size: 19.2)
                .foregroundStyle(tint)
                .frame(width: 34, height: 34)
                .background {
                    Circle().fill(Color.primary.opacity(isHovered && isEnabled ? (colorScheme == .dark ? 0.14 : 0.08) : 0))
                }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(label)
        .accessibilityLabel(label)
    }
}
