import SwiftUI
import UniformTypeIdentifiers

struct ChatView: View {
    @Bindable var store: MessengerStore
    var isChatListCollapsed: Bool = false
    var stabilizedMaxBubbleWidth: CGFloat? = nil
    var isPanelAnimating: Bool = false
    var onExpandChatList: (() -> Void)? = nil
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled
    @State private var isDropTargeted = false
    private var theme: ConversationTheme? {
        store.activeHeader?.threadId == store.selectedThreadID ? store.activeHeader?.theme : nil
    }
    private var accent: Color {
        theme?.color(theme?.controls) ?? theme?.color(theme?.outgoing) ?? store.accentTheme.color
    }

    var body: some View {
        VStack(spacing: 0) {
            chatHeader

            MessageListView(
                store: store,
                stabilizedMaxBubbleWidth: stabilizedMaxBubbleWidth,
                isPanelAnimating: isPanelAnimating
            )

            ComposerView(store: store)
        }
        .background {
            ZStack {
                chatBackdrop
                if let url = theme?.wallpaperURL { ConversationWallpaper(url: url) }
                else if let color = theme?.color(theme?.background) { color }
            }
        }
        .overlay {
            if isDropTargeted {
                ZStack {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(liquidGlassEnabled ? AnyShapeStyle(.ultraThinMaterial) : AnyShapeStyle(Color(nsColor: .controlBackgroundColor)))
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(accent.opacity(0.10))
                    if liquidGlassEnabled {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(accent.opacity(0.85), style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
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
                .padding(14)
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.16), value: isDropTargeted)
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            for provider in providers {
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    Task { @MainActor in
                        store.sendFile(at: url)
                    }
                }
            }
            return true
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
            let title = matchedHeader?.title ?? store.activeThread?.title ?? store.activeHeader?.title ?? "Messenger"
            let avatar = matchedHeader?.avatarURL ?? store.activeThread?.avatarURL ?? store.activeHeader?.avatarURL

            CachedAvatarView(urlString: avatar, title: title, size: 34)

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
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        store.showThreadInfo.toggle()
                    }
                } label: {
                    SolarIcon(name: .infoCircle, size: 16)
                        .foregroundStyle(store.showThreadInfo ? .primary : accent)
                        .frame(width: 30, height: 30)
                        .background {
                            if store.showThreadInfo {
                                Circle().fill(Color.primary.opacity(0.14))
                            }
                        }
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(store.l10n.threadInfoHelp)
                .accessibilityLabel(store.l10n.threadInfoHelp)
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

}

private struct ConversationWallpaper: View {
    let url: String
    @State private var image: NSImage?

    var body: some View {
        GeometryReader { geometry in
            if let image {
                Image(nsImage: image).resizable().scaledToFill()
                    .frame(width: geometry.size.width, height: geometry.size.height)
                    .clipped()
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: url) {
            image = nil
            let loaded = await NativeMediaCache.shared.loadImage(from: url, maxPixelSize: 2048)
            guard !Task.isCancelled else { return }
            image = loaded
        }
    }
}

private struct IndexedMessages: RandomAccessCollection {
    let rows: [ChatMessage]
    var startIndex: Int { rows.startIndex }
    var endIndex: Int { rows.endIndex }
    subscript(index: Int) -> (offset: Int, element: ChatMessage) { (index, rows[index]) }
}

private struct MessageListView: View {
    let store: MessengerStore
    var stabilizedMaxBubbleWidth: CGFloat? = nil
    var isPanelAnimating: Bool = false
    @Environment(\.colorScheme) private var colorScheme
    private var theme: ConversationTheme? {
        store.activeHeader?.threadId == store.selectedThreadID ? store.activeHeader?.theme : nil
    }
    private var accent: Color { store.accentTheme.color }
    @State private var visibleMessageID: String?
    @State private var scroll = ChatScrollCoordinator()
    private var isNearLatest: Bool { scroll.following }
    @State private var latestScrollTask: Task<Void, Never>?

    var body: some View {
        let messages = store.renderedMessages
        let matchedHeader = store.activeHeader?.threadId == store.selectedThreadID ? store.activeHeader : nil
        let headerTitle = matchedHeader?.title ?? store.activeThread?.title ?? store.activeHeader?.title ?? ""
        let tid = store.selectedThreadID ?? matchedHeader?.threadId ?? ""
        let group = matchedHeader?.isGroup == true || (store.incomingSendersByThread[tid]?.contains { $0 != headerTitle } ?? false)
        let headerAvatar = group ? nil : (matchedHeader?.avatarURL ?? store.activeThread?.avatarURL ?? matchedHeader?.avatarURL)

        return GeometryReader { viewportGeo in
            let quantizedWidth = max(220, min((((viewportGeo.size.width - 32) * 0.52) / 4).rounded() * 4, 560))
            let maxBubbleWidth = stabilizedMaxBubbleWidth ?? quantizedWidth

            ScrollViewReader { proxy in
                CustomScrollView(metrics: scroll.metrics, onUserScrollOffsetChange: { offset, maximum in
                    guard !messages.isEmpty else { return }
                    latestScrollTask?.cancel()
                    scroll.userScroll(offset, maximum, store: store)
                }, onScrollTowardHistory: {
                    scroll.load(store)
                }) {
                    LazyVStack(spacing: 0) {
                        if !messages.isEmpty {
                            Group {
                                if store.isLoadingOlderMessages {
                                    OlderMessagesSkeletonView(accent: accent)
                                        .transition(.opacity)
                                } else if store.historyLoadNeedsRetry {
                                    Button(store.l10n.retryLoadOlder) { scroll.load(store, retry: true) }
                                        .buttonStyle(.plain)
                                        .font(.googleSans(size: 12))
                                        .foregroundStyle(.secondary)
                                        .frame(height: 24)
                                } else if !store.hasMoreCachedHistory && store.historyConnectionStatus != "connected" {
                                    Text(store.l10n.cachedHistoryOffline)
                                        .font(.googleSans(size: 11))
                                        .foregroundStyle(.tertiary)
                                        .frame(height: 24)
                                } else if store.historyReachedBeginning && !store.hasHiddenCachedOlderMessages {
                                    Text(store.l10n.noOlderMessages)
                                        .font(.googleSans(size: 12))
                                        .foregroundStyle(.tertiary)
                                        .frame(height: 24)
                                } else if !store.hasMoreCachedHistory && store.historyHasMoreBefore == false {
                                    Text(store.l10n.beginningOfHistory)
                                        .font(.googleSans(size: 11))
                                        .foregroundStyle(.tertiary)
                                        .frame(height: 24)
                                } else {
                                    Color.clear
                                        .frame(height: 24)
                                        .accessibilityHidden(true)
                                }
                            }
                            .animation(.easeOut(duration: 0.16), value: store.isLoadingOlderMessages)
                        }

                        ForEach(IndexedMessages(rows: messages), id: \.element.id) { idx, msg in
                            let item = store.messageGroupingInfo(for: msg.id)

                            MessageBubbleView(
                                message: msg,
                                groupPosition: item.position,
                                isThreadFinal: item.isThreadFinal,
                                showSenderLabel: !item.samePrev,
                                topSpacing: idx == 0 ? 0 : (item.samePrev ? 2 : 10),
                                maxBubbleWidth: maxBubbleWidth,
                                incomingAvatarURL: headerAvatar,
                                incomingTitle: headerTitle,
                                accentColor: theme?.color(theme?.outgoing) ?? accent,
                                themeGradient: theme?.gradientColors ?? [],
                                themeIncoming: theme?.color(theme?.incoming),
                                themeOutgoingText: theme?.color(theme?.outgoingText) ?? theme?.contrastingText(on: theme?.gradientColors.count ?? 0 >= 2 ? (theme?.gradient ?? []) : [theme?.outgoing].compactMap { $0 }),
                                themeIncomingText: theme?.color(theme?.incomingText),
                                fontSize: store.messageFontSize,
                                fontID: AppFontManager.shared.activeFontID,
                                cornerRadius: max(store.bubbleCornerRadius, 14),
                                isCompact: store.bubbleDensity == .compact,
                                l10n: store.l10n,
                                onReply: { store.startReply(to: msg) },
                                onReact: { emoji in store.react(to: msg, emoji: emoji) },
                                onPreviewImage: { url in store.previewImageURL = url },
                                onOpenAttachment: { attachment in store.openAttachment(attachment) },
                                onRetry: msg.id.hasPrefix("failed_") ? { store.retryFailedMessage(msg) } : nil,
                                onDelete: (msg.id.hasPrefix("failed_") || msg.id.hasPrefix("uncertain_")) ? { store.deleteFailedMessage(msg) } : nil,
                                onShowReactionDetails: { store.openReactionDetails(for: msg) },
                                onEdit: (msg.isOutgoing && msg.text.isEmpty == false) ? { store.startEditingMessage(msg) } : nil,
                                onUnsend: msg.isOutgoing ? { store.unsendMessage(msg) } : nil,
                                onVotePoll: msg.poll != nil ? { option in store.voteOnPoll(msg, option: option) } : nil
                            )
                            .equatable()
                            .id(msg.id)
                        }

                        if store.isOtherTyping {
                            TypingIndicatorBubble(avatarURL: headerAvatar, title: headerTitle, accent: accent)
                                .id("typing_indicator")
                        }
                        Color.clear
                            .frame(height: 1)
                            .id("chat_bottom")
                    }
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { _ in
                        if isNearLatest && !store.isLoadingOlderMessages && !isPanelAnimating {
                            scrollToLatest(using: proxy)
                        }
                    }
                    .environment(\.chatMoving, scroll.moving || isPanelAnimating)
                    .scrollTargetLayout()
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                }
                .scrollPosition(id: $visibleMessageID, anchor: .top)
                .onChange(of: store.selectedThreadID, initial: true) { _, _ in
                    visibleMessageID = nil
                    scroll.reset()
                    scrollToLatest(using: proxy)
                    if store.activeHeader?.threadId == store.selectedThreadID { store.jumpToLatest() }
                    if let threadID = store.selectedThreadID {
                        Task { @MainActor in
                            await Task.yield()
                            NativeResponsivenessMetrics.shared.finishConversationViewUpdate(threadID: threadID)
                        }
                    }
                }
                .onChange(of: store.activeHeader?.threadId) { _, id in
                    if id == store.selectedThreadID && isNearLatest { store.jumpToLatest() }
                }
                .onChange(of: store.latestRevision) { _, _ in
                    if isNearLatest { scrollToLatest(using: proxy) }
                    if let messageID = messages.last?.id {
                        Task { @MainActor in
                            await Task.yield()
                            NativeResponsivenessMetrics.shared.finishOptimisticSendViewUpdate(messageID: messageID)
                        }
                    }
                }
                .onChange(of: messages.last?.id) { old, new in
                    if !isNearLatest, let old, new != nil, let index = messages.lastIndex(where: { $0.id == old }) {
                        scroll.unread += messages[(index + 1)...].filter { !$0.isOutgoing }.count
                    }
                    if isNearLatest { scrollToLatest(using: proxy) }
                    if let messageID = messages.last?.id {
                        Task { @MainActor in
                            await Task.yield()
                            NativeResponsivenessMetrics.shared.finishOptimisticSendViewUpdate(messageID: messageID)
                        }
                    }
                }
                .task(id: visibleMessageID) {
                    let allMessages = store.activeMessages
                    guard let id = visibleMessageID, !scroll.following,
                          let i = store.indexForVisibleMessage(id), allMessages.indices.contains(i),
                          allMessages[i].id == id else { return }
                    try? await Task.sleep(for: .milliseconds(55))
                    guard !Task.isCancelled else { return }
                    let photos = allMessages[..<i].suffix(10).reversed().flatMap(\.attachments)
                    for photo in photos.filter({ $0.kind == "image" || $0.kind == "sticker" }).prefix(3) {
                        guard !Task.isCancelled else { return }
                        _ = await NativeMediaCache.shared.loadImage(from: photo.url,
                            maxPixelSize: photo.kind == "sticker" ? 192 : min(280, maxBubbleWidth) * 2)
                    }
                }
                .onChange(of: store.isLoadingOlderMessages) { _, loading in
                    if !loading && scroll.phase == .loadingOlder { scroll.phase = .readingHistory }
                }
                .onChange(of: scroll.phase) { _, phase in
                    if phase == .settling { scrollToLatest(using: proxy) }
                }
                .onChange(of: isPanelAnimating) { wasAnimating, animating in
                    if wasAnimating && !animating && isNearLatest && !store.isLoadingOlderMessages {
                        scrollToLatest(using: proxy)
                    }
                }
                .onDisappear { latestScrollTask?.cancel(); scroll.stop() }
                .onChange(of: store.isOtherTyping) { _, typing in
                    if typing && isNearLatest {
                        scrollToLatest(using: proxy)
                    }
                }
                .overlay(alignment: .bottom) {
                    Group {
                    if !isNearLatest && !messages.isEmpty {
                        Button {
                            scroll.jump(store)
                        } label: {
                            Image(systemName: "chevron.down")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(.primary)
                                .frame(width: 34, height: 34)
                                .background(
                                    colorScheme == .dark ? Color(white: 0.26) : Color(white: 0.92),
                                    in: Circle()
                                )
                                .shadow(color: Color.black.opacity(0.22), radius: 8, y: 3)
                                .overlay(alignment: .topTrailing) {
                                    if scroll.unread > 0 {
                                        Text(String(scroll.unread)).font(.caption2.bold()).foregroundStyle(.white)
                                            .padding(4).background(accent, in: Capsule()).offset(x: 6, y: -6)
                                    }
                                }
                        }
                        .buttonStyle(.plain)
                        .padding(.bottom, 12)
                        .transition(.scale(scale: 0.85).combined(with: .opacity))
                        .help(store.l10n.scrollToLatest)
                        .accessibilityLabel(store.l10n.scrollToLatest)
                    }
                    }.animation(.easeOut(duration: 0.14), value: isNearLatest)
                }
                .overlay {
                    if messages.isEmpty {
                        emptyThreadStateOverlay
                    }
                }

            }
        }
    }

    @ViewBuilder
    private var emptyThreadStateOverlay: some View {
        let tid = store.selectedThreadID ?? store.activeHeader?.threadId
        let isE2EE = store.activeThread?.isE2EE ?? (store.activeHeader?.threadId == tid ? store.activeHeader?.isE2EE : nil) ?? false
        switch store.threadLoadState {
        case .loading(let loadingID) where loadingID == tid:
            ZStack(alignment: .top) {
                ChatMessagesSkeletonView(accent: accent)
                loadingStatusPill(
                    icon: isE2EE ? .lock : .chatRoundDots,
                    text: store.l10n.loadingMessages
                )
                .padding(.top, 18)
            }
        case .recovering(let recoveringID) where recoveringID == tid:
            ZStack(alignment: .top) {
                ChatMessagesSkeletonView(accent: accent)
                loadingStatusPill(
                    icon: isE2EE ? .shieldLock : .refresh,
                    text: isE2EE ? store.l10n.syncingEncryptedMessages : store.l10n.reloadingConversation
                )
                .padding(.top, 18)
            }
        case .emptyTimeout(let timeoutID) where timeoutID == tid:
            VStack(spacing: 14) {
                SolarIcon(name: isE2EE ? .shieldLock : .chatRoundDots, size: 32)
                    .foregroundStyle(accent.opacity(0.85))
                Text(store.l10n.messagesNotLoadedYet)
                    .font(.googleSans(size: 14, weight: .semibold))
                    .foregroundStyle(.primary)
                HStack(spacing: 10) {
                    Button {
                        store.retryActiveThreadLoad()
                    } label: {
                        Text(store.l10n.reloadChat)
                            .font(.googleSans(size: 12.5, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(accent, in: Capsule())
                    }
                    .buttonStyle(.plain)

                    if isE2EE {
                        Button {
                            store.openRestoreMessagesSheet()
                        } label: {
                            Text(store.l10n.restoreEncryptedMessages)
                                .font(.googleSans(size: 12.5, weight: .medium))
                                .foregroundStyle(accent)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 7)
                                .liquidGlassPill(selected: true, accent: accent)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(24)
        default:
            if store.historyAvailability == "restore_required" {
                VStack(spacing: 14) {
                    SolarIcon(name: .shieldLock, size: 32)
                        .foregroundStyle(accent.opacity(0.85))
                    Text(store.l10n.encryptedRestorePromptTitle)
                        .font(.googleSans(size: 14, weight: .semibold))
                        .foregroundStyle(.primary)
                    Text(store.l10n.encryptedRestorePromptBody)
                        .font(.googleSans(size: 12.5))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 320)
                    Button {
                        store.openRestoreMessagesSheet()
                    } label: {
                        Text(store.l10n.restoreEncryptedMessages)
                            .font(.googleSans(size: 12.5, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)
                            .background(accent, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
                .padding(24)
            } else {
                EmptyView()
            }
        }
    }

    private func loadingStatusPill(icon: SolarIconName, text: String) -> some View {
        HStack(spacing: 8) {
            SolarIcon(name: icon, size: 12.5)
                .foregroundStyle(accent)
            Text(text)
                .font(.googleSans(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .liquidGlassSurface(cornerRadius: 18, tint: accent, shadowRadius: 10, shadowY: 4)
    }

    private func scrollToLatest(using proxy: ScrollViewProxy) {
        guard scroll.phase != .jumpingToLatest else { return }
        latestScrollTask?.cancel()
        let threadID = store.selectedThreadID ?? store.activeHeader?.threadId
        latestScrollTask = Task { @MainActor in
            await Task.yield()
            guard !Task.isCancelled,
                  isNearLatest,
                  threadID == (store.selectedThreadID ?? store.activeHeader?.threadId) else { return }
            scroll.phase = .followingLatest
            visibleMessageID = nil
            proxy.scrollTo("chat_bottom", anchor: .bottom)
        }
    }
}

private struct TypingIndicatorBubble: View {
    let avatarURL: String?
    let title: String
    let accent: Color
    @State private var phase = 0

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            CachedAvatarView(urlString: avatarURL, title: title, size: 26)
            HStack(spacing: 5) {
                ForEach(0..<3, id: \.self) { idx in
                    Circle()
                        .fill(phase == idx ? accent.opacity(0.95) : Color.secondary.opacity(0.38))
                        .frame(width: 6.5, height: 6.5)
                        .scaleEffect(phase == idx ? 1.2 : 0.88)
                        .offset(y: phase == idx ? -1.5 : 0)
                }
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 10)
            .liquidGlassPill(accent: accent)
            Spacer()
        }
        .padding(.top, 6)
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(300))
                withAnimation(.easeInOut(duration: 0.24)) {
                    phase = (phase + 1) % 3
                }
            }
        }
    }
}
