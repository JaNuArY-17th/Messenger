import AppKit
import SwiftUI

struct ConversationWallpaper: View {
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

struct IndexedMessages: RandomAccessCollection {
    let rows: [Message]
    var startIndex: Int { rows.startIndex }
    var endIndex: Int { rows.endIndex }
    subscript(index: Int) -> (offset: Int, element: Message) { (index, rows[index]) }
}

struct MessageListView: View {
    let store: WorkspaceStore
    var stabilizedMaxBubbleWidth: CGFloat? = nil
    var isPanelAnimating: Bool = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.conversationInteractionEnabled) private var conversationInteractionEnabled
    private var theme: ConversationTheme? {
        store.activeHeader?.threadId == store.selectedThreadID ? store.activeHeader?.theme : nil
    }
    private var accent: Color { store.accentTheme.color }
    @State private var windowIsActive = false
    @State private var visibleMessageID: String?
    @State private var scroll = ChatScrollCoordinator()
    private var isNearLatest: Bool { scroll.following }
    @State private var latestScrollTask: Task<Void, Never>?
    @State private var replyNavigationTask: Task<Void, Never>?
    @State private var highlightedMessageID: String?
    @State private var replyNotice: String?
    @State private var replyNavigationID = UUID()
    @Namespace private var chatViewport

    private var readVisibility: MessageReadVisibility? {
        let message = store.renderedMessages.last
        return MessageReadVisibility.resolve(windowActive: windowIsActive && conversationInteractionEnabled, followingLatest: scroll.phase == .followingLatest,
            visibleHeight: scroll.metrics.visibleHeight, distanceFromBottom: scroll.metrics.maxOffset - scroll.metrics.scrollOffset,
            threadID: store.selectedThreadID, unread: store.activeThread?.isUnread == true,
            messageID: message?.id, timestamp: message?.timestampMs)
    }

    var body: some View {
        let messages = store.renderedMessages
        let viewportSpace = chatViewport
        let matchedHeader = store.activeHeader?.threadId == store.selectedThreadID ? store.activeHeader : nil
        let headerTitle = matchedHeader?.title ?? store.activeThread?.title ?? store.activeHeader?.title ?? ""
        let tid = store.selectedThreadID ?? matchedHeader?.threadId ?? ""
        let group = matchedHeader?.isGroup ?? (store.incomingSendersByThread[tid]?.contains { $0 != headerTitle } ?? false)
        let headerAvatar = group ? nil : (matchedHeader?.avatarURL ?? store.activeThread?.avatarURL ?? matchedHeader?.avatarURL)

        return GeometryReader { viewportGeo in
            let quantizedWidth = max(220, min((((viewportGeo.size.width - 32) * 0.52) / 4).rounded() * 4, 560))
            let maxBubbleWidth = stabilizedMaxBubbleWidth ?? quantizedWidth

            ScrollViewReader { proxy in
                CustomScrollView(metrics: scroll.metrics, onUserScrollOffsetChange: { offset, maximum in
                    guard !messages.isEmpty else { return }
                    latestScrollTask?.cancel()
                    cancelReplyNavigation()
                    scroll.userScroll(offset, maximum, store: store)
                }, onScrollTowardHistory: { offset, gesture, upward in
                    scroll.historyScrollIntent(offset: offset, gesture: gesture, upward: upward, store: store)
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
                                showSenderLabel: group && !item.samePrev,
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
                                capabilities: store.capabilities,
                                isReplyHighlighted: highlightedMessageID == msg.id,
                                onNavigateToReply: { id, unavailable in navigateToReply(id, unavailable: unavailable, using: proxy) },
                                onReply: { store.startReply(to: msg) },
                                onReact: { emoji in store.react(to: msg, emoji: emoji) },
                                onPreviewImage: { url in store.previewImageURL = url },
                                onOpenAttachment: { attachment in store.openAttachment(attachment) },
                                onRetry: msg.id.hasPrefix("failed_") ? { store.retryFailedMessage(msg) } : nil,
                                onDelete: (msg.id.hasPrefix("failed_") || msg.id.hasPrefix("uncertain_")) ? { store.deleteFailedMessage(msg) } : nil,
                                onShowReactionDetails: { store.openReactionDetails(for: msg) },
                                onEdit: (store.capabilities.contains(.editing) && msg.isOutgoing && !msg.text.isEmpty) ? { store.startEditingMessage(msg) } : nil,
                                onUnsend: (store.capabilities.contains(.unsending) && msg.isOutgoing) ? { store.pendingUnsendMessage = msg } : nil,
                                onForward: (store.capabilities.contains(.forwarding) && msg.canForward) ? { store.forwardingMessage = msg } : nil,
                                onVotePoll: (store.capabilities.contains(.polls) && msg.poll != nil) ? { option in store.voteOnPoll(msg, option: option) } : nil
                            )
                            .equatable()
                            .id(msg.id)
                            .onGeometryChange(for: CGRect.self) { geometry in
                                geometry.frame(in: .named(viewportSpace))
                            } action: { frame in
                                scroll.rowFrameChanged(msg.id, frame: frame)
                            }
                            .onDisappear { scroll.rowDisappeared(msg.id) }
                            .zIndex(highlightedMessageID == msg.id ? 1 : 0)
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
                .coordinateSpace(name: viewportSpace)
                .scrollPosition(id: $visibleMessageID, anchor: .top)
                .onChange(of: store.selectedThreadID, initial: true) { _, _ in
                    cancelReplyNavigation()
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
                .onChange(of: store.outgoingSendRevision) { _, _ in
                    guard store.outgoingSendThreadID == store.selectedThreadID else { return }
                    cancelReplyNavigation()
                    scroll.stop()
                    scroll.clearAnchor()
                    scroll.unread = 0
                    scroll.phase = .followingLatest
                    scrollToLatest(using: proxy)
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
                .background {
                    ReadWindowActivity { windowIsActive = $0 }
                        .frame(width: 0, height: 0)
                }
                .task(id: readVisibility) {
                    guard let target = readVisibility else {
                        store.setReadVisibility(threadID: nil, messageID: nil, timestamp: 0)
                        return
                    }
                    store.setReadVisibility(threadID: nil, messageID: nil, timestamp: 0)
                    // Let scrolling and layout settle before acknowledging the latest message.
                    do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
                    guard !Task.isCancelled, readVisibility == target else { return }
                    store.setReadVisibility(threadID: target.threadID, messageID: target.messageID, timestamp: target.timestamp)
                }
                .onDisappear {
                    store.setReadVisibility(threadID: nil, messageID: nil, timestamp: 0)
                    latestScrollTask?.cancel(); cancelReplyNavigation(); scroll.reset()
                }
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
                .overlay(alignment: .top) {
                    if let replyNotice {
                        Text(replyNotice)
                            .font(.googleSans(size: 12))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .liquidGlassSurface(cornerRadius: 16, tint: accent, shadowRadius: 8, shadowY: 3)
                            .padding(.top, 8)
                            .allowsHitTesting(false)
                    }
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

    private func cancelReplyNavigation() {
        replyNavigationTask?.cancel()
        replyNavigationTask = nil
        replyNavigationID = UUID()
        highlightedMessageID = nil
        replyNotice = nil
    }

    private func navigateToReply(_ targetID: String, unavailable: Bool, using proxy: ScrollViewProxy) {
        guard let threadID = store.selectedThreadID else { return }
        cancelReplyNavigation()
        latestScrollTask?.cancel()
        scroll.stop()
        scroll.clearAnchor()
        scroll.phase = .readingHistory
        let navigationID = replyNavigationID
        replyNavigationTask = Task { @MainActor in
            @MainActor func isCurrent() -> Bool {
                guard !Task.isCancelled, replyNavigationID == navigationID else { return false }
                return store.selectedThreadID == threadID
            }
            while !unavailable && isCurrent() && !store.activeMessages.contains(where: { $0.id == targetID }) {
                if store.isLoadingOlderMessages {
                    do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                    continue
                }
                guard await store.loadOlderPage(for: threadID) else { break }
            }
            guard isCurrent() else { return }
            scroll.clearAnchor()
            guard !unavailable, store.activeMessages.contains(where: { $0.id == targetID }) else {
                replyNotice = store.l10n.text("Không thể tìm thấy tin nhắn gốc", "Original message unavailable")
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                if isCurrent() { replyNotice = nil }
                return
            }
            await Task.yield()
            guard isCurrent() else { return }
            visibleMessageID = nil
            withAnimation(.easeInOut(duration: 0.25)) {
                proxy.scrollTo(targetID, anchor: .center)
            }
            do { try await Task.sleep(for: .milliseconds(260)) } catch { return }
            guard isCurrent() else { return }
            withAnimation(.easeOut(duration: 0.18)) { highlightedMessageID = targetID }
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            guard isCurrent() else { return }
            withAnimation(.easeInOut(duration: 0.2)) { highlightedMessageID = nil }
        }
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


struct MessageReadVisibility: Equatable {
    let threadID: String
    let messageID: String
    let timestamp: Int64

    static func resolve(windowActive: Bool, followingLatest: Bool, visibleHeight: CGFloat,
                        distanceFromBottom: CGFloat, threadID: String?, unread: Bool,
                        messageID: String?, timestamp: Int64?) -> Self? {
        guard windowActive, followingLatest, visibleHeight > 0, distanceFromBottom <= 48,
              unread, let threadID, let messageID, let timestamp, timestamp > 0 else { return nil }
        return Self(threadID: threadID, messageID: messageID, timestamp: timestamp)
    }
}

private struct ReadWindowActivity: NSViewRepresentable {
    var onChange: @MainActor (Bool) -> Void

    func makeNSView(context: Context) -> ReadWindowActivityView {
        let view = ReadWindowActivityView()
        view.onChange = onChange
        return view
    }

    func updateNSView(_ view: ReadWindowActivityView, context: Context) {
        view.onChange = onChange
    }

    static func dismantleNSView(_ view: ReadWindowActivityView, coordinator: ()) {
        view.onChange = nil
        NotificationCenter.default.removeObserver(view)
    }
}

@MainActor
private final class ReadWindowActivityView: NSView {
    var onChange: (@MainActor (Bool) -> Void)?
    private var lastValue: Bool?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self)
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(activityChanged), name: NSApplication.didBecomeActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(activityChanged), name: NSApplication.didResignActiveNotification, object: nil)
        if let window {
            center.addObserver(self, selector: #selector(activityChanged), name: NSWindow.didBecomeKeyNotification, object: window)
            center.addObserver(self, selector: #selector(activityChanged), name: NSWindow.didResignKeyNotification, object: window)
        }
        activityChanged()
    }

    @objc private func activityChanged() {
        let value = NSApp.isActive && window?.isKeyWindow == true
        guard value != lastValue else { return }
        lastValue = value
        DispatchQueue.main.async { [weak self] in
            guard let self, self.lastValue == value else { return }
            self.onChange?(value)
        }
    }
}


private struct ConversationInteractionEnabledKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    var conversationInteractionEnabled: Bool {
        get { self[ConversationInteractionEnabledKey.self] }
        set { self[ConversationInteractionEnabledKey.self] = newValue }
    }
}
