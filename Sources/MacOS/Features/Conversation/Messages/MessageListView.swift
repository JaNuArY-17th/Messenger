import AppKit
import SwiftUI

struct ConversationWallpaper: View {
    let url: String
    @State private var image: NSImage?
    @State private var loadedURL: String?

    var body: some View {
        let cachedImmediate = url.isEmpty ? nil : NativeMediaCache.shared.cachedImage(for: url, maxPixelSize: 2048)
        let resolvedImage = cachedImmediate ?? image
        GeometryReader { geometry in
            if let resolvedImage {
                Image(nsImage: resolvedImage).resizable().scaledToFill()
                    .frame(width: geometry.size.width, height: geometry.size.height)
                    .clipped()
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: url) {
            guard !url.isEmpty else {
                image = nil
                loadedURL = nil
                return
            }
            if let cached = NativeMediaCache.shared.cachedImage(for: url, maxPixelSize: 2048) {
                image = cached
                loadedURL = url
                return
            }
            let loaded = await NativeMediaCache.shared.loadImage(from: url, maxPixelSize: 2048)
            guard !Task.isCancelled else { return }
            if let loaded {
                image = loaded
                loadedURL = url
            } else if loadedURL != url {
                image = nil
            }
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
    @Environment(ReactionPickerController.self) private var reactionPicker
    var stabilizedMaxBubbleWidth: CGFloat? = nil
    var isPanelAnimating: Bool = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled
    @Environment(\.conversationInteractionEnabled) private var conversationInteractionEnabled
    private var theme: ConversationTheme? {
        let nativeTheme = store.activeHeader?.threadId == store.selectedThreadID ? store.activeHeader?.theme : nil
        if store.activeProviderID == .zalo, let palette = store.zaloSession?.zaloThemePalette {
            return palette.conversationTheme(darkMode: colorScheme == .dark) ?? nativeTheme
        }
        return nativeTheme
    }
    private var accent: Color { store.accentTheme.color }
    @State private var windowIsActive = false
    @State private var scroll = ChatScrollCoordinator()
    private var isNearLatest: Bool { scroll.following }
    @State private var replyNavigationTask: Task<Void, Never>?
    @State private var imagePreloadTask: Task<Void, Never>?
    @State private var highlightedMessageID: String?
    @State private var replyNotice: String?
    @State private var replyNavigationID = UUID()

    private var readVisibility: MessageReadVisibility? {
        let message = store.renderedMessages.last
        return MessageReadVisibility.resolve(
            windowActive: windowIsActive && conversationInteractionEnabled,
            followingLatest: scroll.phase == .followingLatest,
            visibleHeight: scroll.isNearBottomForRead ? 1 : 0,
            distanceFromBottom: scroll.isNearBottomForRead ? 0 : 100,
            threadID: store.selectedThreadID,
            unread: store.activeThread?.isUnread == true,
            messageID: message?.id,
            timestamp: message?.timestampMs
        )
    }

    private var historyHeaderState: ChatHistoryHeaderState {
        if store.isLoadingOlderMessages || scroll.isSettlingPrepend {
            return .loading
        } else if store.historyLoadNeedsRetry {
            return .retry
        } else if !store.hasMoreCachedHistory && store.historyConnectionStatus != "connected" {
            return .offline
        } else if store.historyReachedBeginning && !store.hasHiddenCachedOlderMessages {
            return .noOlder
        } else if !store.hasMoreCachedHistory && store.historyHasMoreBefore == false {
            return .beginning
        } else {
            return .spacer
        }
    }

    private func buildTableRows(
        messages: [Message],
        isGroup: Bool,
        headerTitle: String,
        headerAvatar: String?
    ) -> [ChatTableRow] {
        guard !messages.isEmpty else { return [] }
        var result: [ChatTableRow] = []
        result.reserveCapacity(messages.count + (store.isOtherTyping ? 2 : 1))
        result.append(.historyHeader(historyHeaderState))
        let originals = Dictionary(messages.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for (idx, originalMessage) in messages.enumerated() {
            var msg = originalMessage
            if let reply = msg.replyTo, reply.attachment == nil,
               reply.snippet != "[Message unsent]", let target = reply.targetID,
               let original = originals[target], original.id != msg.id {
                let resolved = ReplyPreview(message: original)
                if resolved.attachment != nil || original.attachments.contains(where: { $0.kind == "link" }) {
                    msg.replyTo = ReplyPreview(senderName: reply.senderName.isEmpty ? resolved.senderName : reply.senderName,
                                               snippet: resolved.snippet, targetID: target, attachment: resolved.attachment)
                }
            }
            let originalGrouping = store.messageGroupingInfo(for: msg.id)
            let chunks = LongMessageSplitter.split(msg)
            let isHighlighted = highlightedMessageID == msg.id
            for chunk in chunks {
                result.append(.message(
                    id: chunk.rowID,
                    message: chunk.message,
                    grouping: LongMessageSplitter.groupingInfo(
                        original: originalGrouping,
                        chunkIndex: chunk.chunkIndex,
                        chunkCount: chunk.chunkCount
                    ),
                    isFirstMessage: idx == 0 && chunk.chunkIndex == 0,
                    isHighlighted: isHighlighted
                ))
            }
        }
        if store.isOtherTyping {
            let resolved = TypingIndicatorDisplay.resolvedSenders(
                store.typingSenders,
                messages: messages,
                isGroup: isGroup,
                fallbackAvatarURL: headerAvatar,
                fallbackTitle: headerTitle
            )
            result.append(.typingIndicator(senders: resolved))
        }
        result.append(.bottomSpacer)
        return result
    }

    var body: some View {
        let messages = store.renderedMessages
        let matchedHeader = store.activeHeader?.threadId == store.selectedThreadID ? store.activeHeader : nil
        let headerTitle = matchedHeader?.title ?? store.activeThread?.title ?? store.activeHeader?.title ?? ""
        let tid = store.selectedThreadID ?? matchedHeader?.threadId ?? ""
        let group = matchedHeader?.isGroup ?? (store.activeThreadIsGroup || (store.incomingSendersByThread[tid]?.contains { $0 != headerTitle } ?? false))
        let headerAvatar = group ? nil : (matchedHeader?.avatarURL ?? store.activeThread?.avatarURL ?? matchedHeader?.avatarURL)

        if let stabilizedMaxBubbleWidth {
            return AnyView(messageListContent(
                maxBubbleWidth: stabilizedMaxBubbleWidth,
                messages: messages,
                tid: tid,
                group: group,
                headerTitle: headerTitle,
                headerAvatar: headerAvatar
            ))
        }
        return AnyView(GeometryReader { viewportGeo in
            let quantizedWidth = max(220, min((((viewportGeo.size.width - 32) * 0.52) / 4).rounded() * 4, 560))
            messageListContent(
                maxBubbleWidth: quantizedWidth,
                messages: messages,
                tid: tid,
                group: group,
                headerTitle: headerTitle,
                headerAvatar: headerAvatar
            )
        })
    }

    @ViewBuilder
    private func messageListContent(
        maxBubbleWidth: CGFloat,
        messages: [Message],
        tid: String,
        group: Bool,
        headerTitle: String,
        headerAvatar: String?
    ) -> some View {
            let tableRows = buildTableRows(
                messages: messages,
                isGroup: group,
                headerTitle: headerTitle,
                headerAvatar: headerAvatar
            )
            let renderConfig = ChatTableRenderConfig(
                threadID: tid,
                isGroup: group,
                headerTitle: headerTitle,
                headerAvatarURL: headerAvatar,
                maxBubbleWidth: maxBubbleWidth,
                accentColor: theme?.color(theme?.outgoing) ?? accent,
                themeGradient: theme?.gradientColors ?? [],
                themeIncoming: theme?.color(theme?.incoming),
                themeOutgoingText: theme?.color(theme?.outgoingText) ?? theme?.contrastingText(on: (theme?.gradientColors.count ?? 0) >= 2 ? (theme?.gradient ?? []) : [theme?.outgoing].compactMap { $0 }),
                themeIncomingText: theme?.color(theme?.incomingText),
                fontSize: store.messageFontSize,
                fontID: AppFontManager.shared.activeFontID,
                cornerRadius: max(store.bubbleCornerRadius, 14),
                isCompact: store.bubbleDensity == .compact,
                isVietnamese: store.l10n.isVietnamese,
                capabilities: store.capabilities,
                colorScheme: colorScheme,
                liquidGlassEnabled: liquidGlassEnabled,
                isZaloReactionStyle: store.activeProviderID == .zalo,
                hideMatchingLinkText: store.activeProviderID == .messenger,
                zaloSearchQuery: store.activeProviderID == .zalo && store.zaloSearchHighlightThreadID == tid
                    ? store.zaloSearchHighlightQuery : nil,
                zaloCanModerate: store.activeProviderID == .zalo && store.zaloSession?.moderationThreadID == tid,
                themeChatBackground: theme?.color(theme?.background),
                themeSubtitle: theme?.color(theme?.subtitle),
                selfAccountID: store.accountID(for: store.activeProviderID)?.value
            )
            let tableActions = ChatTableActions(
                l10n: store.l10n,
                onRetryLoadOlder: { scroll.load(store, retry: true) },
                onNavigateToReply: { id, unavailable in navigateToReply(id, unavailable: unavailable) },
                onReply: { store.startReply(to: $0) },
                onReact: { msg, emoji in store.react(to: msg, emoji: emoji) },
                onPreviewImage: { store.previewImageURL = $0 },
                onOpenAttachment: { store.openAttachment($0) },
                onRetrySend: { store.retryFailedMessage($0) },
                onDeleteFailed: { store.deleteFailedMessage($0) },
                onShowReactionDetails: { store.openReactionDetails(for: $0) },
                onEdit: { store.startEditingMessage($0) },
                onUnsend: { store.pendingUnsendMessage = $0 },
                onForward: { store.forwardingMessage = $0 },
                onVotePoll: { msg, option in store.voteOnPoll(msg, option: option) },
                onUserScrolled: { cancelReplyNavigation() },
                onVisibleTopIndexChanged: { topIdx in
                    scheduleUpcomingImagePreload(topMessageIndex: topIdx, maxBubbleWidth: maxBubbleWidth)
                },
                onZaloSave: store.activeProviderID == .zalo ? { store.zaloSession?.saveMessageLocally($0) } : nil,
                onZaloPin: store.activeProviderID == .zalo ? { store.zaloSession?.pinMessageLocally($0) } : nil,
                onZaloModerateDelete: store.activeProviderID == .zalo ? { store.zaloSession?.deleteMessageForGroup($0) } : nil,
                onOpenDirectChat: store.activeThreadIsGroup ? { msg in
                    guard !msg.isOutgoing, let senderID = msg.senderID, !senderID.isEmpty else { return }
                    let selfID = store.accountID(for: store.activeProviderID)?.value
                    guard selfID == nil || senderID != selfID else { return }
                    store.openDirectChat(userID: senderID, name: msg.senderName, avatarURL: msg.senderAvatarURL)
                } : nil
            )

            NativeMessageTableView(
                store: store,
                scroll: scroll,
                rows: tableRows,
                config: renderConfig,
                isPanelAnimating: isPanelAnimating,
                actions: tableActions
            )
            .overlay(alignment: .trailing) {
                CustomScrollbarOverlay(model: scroll.metrics)
            }
            .onChange(of: store.selectedThreadID, initial: true) { _, _ in
                cancelReplyNavigation()
                imagePreloadTask?.cancel()
                scroll.reset()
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
                scroll.unread = 0
                scroll.phase = .followingLatest
                scroll.onScrollToBottom?(false)
            }
            .onChange(of: store.latestRevision) { _, _ in
                if isNearLatest { scroll.onScrollToBottom?(false) }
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
                if isNearLatest { scroll.onScrollToBottom?(false) }
                if let messageID = messages.last?.id {
                    Task { @MainActor in
                        await Task.yield()
                        NativeResponsivenessMetrics.shared.finishOptimisticSendViewUpdate(messageID: messageID)
                    }
                }
            }
            .onChange(of: store.isLoadingOlderMessages) { _, loading in
                if !loading && scroll.phase == .loadingOlder { scroll.phase = .readingHistory }
            }
            .onChange(of: isPanelAnimating) { wasAnimating, animating in
                if wasAnimating && !animating && isNearLatest && !store.isLoadingOlderMessages {
                    scroll.onScrollToBottom?(false)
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
                imagePreloadTask?.cancel(); cancelReplyNavigation(); scroll.reset()
            }
            .onChange(of: store.isOtherTyping) { _, typing in
                if typing && isNearLatest {
                    scroll.onScrollToBottom?(false)
                }
            }
            .overlay(alignment: .bottom) {
                Group {
                    if (!isNearLatest && !messages.isEmpty) || store.isViewingSearchSlice {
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
                        .liquidGlassSurface(cornerRadius: 16, shadowRadius: 8, shadowY: 3)
                        .padding(.top, 8)
                        .allowsHitTesting(false)
                }
            }
            .overlay {
                if messages.isEmpty || store.isJumpingToMessage {
                    emptyThreadStateOverlay
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .jumpToThreadMessage)) { note in
                guard let match = note.object as? InThreadMessageMatch else { return }
                navigateToSearchMatch(match)
            }
    }

    @ViewBuilder
    private var emptyThreadStateOverlay: some View {
        let tid = store.selectedThreadID ?? store.activeHeader?.threadId
        let isE2EE = store.activeThread?.isE2EE ?? (store.activeHeader?.threadId == tid ? store.activeHeader?.isE2EE : nil) ?? false
        if store.isJumpingToMessage {
            ZStack(alignment: .top) {
                ChatMessagesSkeletonView(accent: accent)
                loadingStatusPill(
                    icon: isE2EE ? .lock : .chatRoundDots,
                    text: store.l10n.loadingMessages
                )
                .padding(.top, 18)
            }
            .background(Color(nsColor: .controlBackgroundColor).opacity(0.65))
        } else {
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
        .liquidGlassSurface(cornerRadius: 18, shadowRadius: 10, shadowY: 4)
    }

    private func cancelReplyNavigation() {
        replyNavigationTask?.cancel()
        replyNavigationTask = nil
        replyNavigationID = UUID()
        highlightedMessageID = nil
        replyNotice = nil
    }

    private func scheduleUpcomingImagePreload(topMessageIndex: Int, maxBubbleWidth: CGFloat) {
        imagePreloadTask?.cancel()
        let allMessages = store.activeMessages
        guard !scroll.following, topMessageIndex > 0, topMessageIndex <= allMessages.count else { return }
        let photos = allMessages[..<topMessageIndex].suffix(10).reversed().flatMap(\.attachments)
            .filter { $0.kind == "image" || $0.kind == "sticker" }
            .prefix(3)
        guard !photos.isEmpty else { return }
        let items = Array(photos)
        imagePreloadTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(55))
            guard !Task.isCancelled else { return }
            for photo in items {
                guard !Task.isCancelled else { return }
                _ = await NativeMediaCache.shared.loadImage(
                    from: photo.url,
                    maxPixelSize: photo.kind == "sticker" ? 192 : min(280, maxBubbleWidth) * 2
                )
            }
        }
    }

    private func navigateToReply(_ targetID: String, unavailable: Bool) {
        guard let threadID = store.selectedThreadID else { return }
        cancelReplyNavigation()
        scroll.stop()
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
            guard !unavailable, store.activeMessages.contains(where: { $0.id == targetID }) else {
                replyNotice = store.l10n.chat.originalMessageUnavailable
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                if isCurrent() { replyNotice = nil }
                return
            }
            await Task.yield()
            guard isCurrent() else { return }
            scroll.onScrollToMessage?(targetID, true)
            do { try await Task.sleep(for: .milliseconds(320)) } catch { return }
            guard isCurrent() else { return }
            highlightedMessageID = targetID
            do { try await Task.sleep(for: .milliseconds(1000)) } catch { return }
            guard isCurrent() else { return }
            highlightedMessageID = nil
        }
    }

    private func navigateToSearchMatch(_ match: InThreadMessageMatch) {
        guard let threadID = store.selectedThreadID else { return }
        cancelReplyNavigation()
        scroll.stop()
        scroll.phase = .readingHistory
        let navigationID = replyNavigationID
        replyNavigationTask = Task { @MainActor in
            @MainActor func isCurrent() -> Bool {
                guard !Task.isCancelled, replyNavigationID == navigationID else { return false }
                return store.selectedThreadID == threadID
            }

            let wasAlreadyLoaded = store.activeMessages.contains(where: { $0.id == match.id })
            if !wasAlreadyLoaded {
                let loadedAround = await store.loadMessagesAround(
                    threadID: threadID,
                    messageID: match.id,
                    timestampMs: match.timestamp
                )
                if !loadedAround && isCurrent() {
                    store.isJumpingToMessage = true
                    defer { store.isJumpingToMessage = false }
                    var attempts = 0
                    while isCurrent() && attempts < 20 && !store.activeMessages.contains(where: { $0.id == match.id }) {
                        attempts += 1
                        if store.isLoadingOlderMessages {
                            do { try await Task.sleep(for: .milliseconds(80)) } catch { return }
                            continue
                        }
                        guard await store.loadOlderPage(for: threadID) else { break }
                    }
                }
            }
            guard isCurrent() else { return }
            guard store.activeMessages.contains(where: { $0.id == match.id }) else {
                replyNotice = store.l10n.chat.messageUnavailable
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                if isCurrent() { replyNotice = nil }
                return
            }
            await Task.yield()
            guard isCurrent() else { return }
            scroll.onScrollToMessage?(match.id, wasAlreadyLoaded)
            if wasAlreadyLoaded {
                do { try await Task.sleep(for: .milliseconds(320)) } catch { return }
                guard isCurrent() else { return }
            }
            highlightedMessageID = match.id
            do { try await Task.sleep(for: .milliseconds(1200)) } catch { return }
            guard isCurrent() else { return }
            highlightedMessageID = nil
        }
    }
}

struct TypingIndicatorBubble: View {
    let senders: [TypingSender]
    let isGroup: Bool
    let isVietnamese: Bool
    let defaultLabel: String
    let accent: Color
    var ringColor: Color? = nil
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var phase = 0

    private var incomingBubbleColor: Color {
        Color(.sRGB, white: colorScheme == .dark ? 0.30 : 0.91, opacity: 1)
    }

    private var avatarRingColor: Color {
        ringColor ?? Color(nsColor: .windowBackgroundColor)
    }

    var body: some View {
        let avatarDiameter: CGFloat = 26
        let visibleSenders = Array(senders.prefix(3))
        let accessibilityText = TypingIndicatorDisplay.accessibilityLabel(
            senders: senders,
            isGroup: isGroup,
            isVietnamese: isVietnamese,
            defaultLabel: defaultLabel
        )
        HStack(alignment: .bottom, spacing: 8) {
            if visibleSenders.isEmpty {
                ZStack {
                    Circle().fill(Color.secondary.opacity(colorScheme == .dark ? 0.32 : 0.20))
                    Image(systemName: "person.fill")
                        .font(.system(size: avatarDiameter * 0.48, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .frame(width: avatarDiameter, height: avatarDiameter)
            } else if visibleSenders.count == 1 {
                let sender = visibleSenders[0]
                CachedAvatarView(urlString: sender.avatarURL, title: sender.name, size: avatarDiameter)
            } else {
                HStack(spacing: -8) {
                    ForEach(Array(visibleSenders.enumerated()), id: \.offset) { idx, sender in
                        CachedAvatarView(urlString: sender.avatarURL, title: sender.name, size: avatarDiameter)
                            .overlay(Circle().stroke(avatarRingColor, lineWidth: 1.5))
                            .zIndex(Double(visibleSenders.count - idx))
                    }
                }
            }
            HStack(spacing: 5) {
                ForEach(0..<3, id: \.self) { idx in
                    Circle()
                        .fill(phase == idx ? accent.opacity(0.95) : Color.secondary.opacity(0.45))
                        .frame(width: 6, height: 6)
                        .scaleEffect(phase == idx ? 1.15 : 0.9)
                        .offset(y: phase == idx ? -1 : 0)
                }
            }
            .padding(.horizontal, 12)
            .frame(height: avatarDiameter)
            .background(Capsule().fill(incomingBubbleColor))
            Spacer()
        }
        .padding(.top, 6)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
        .task(id: reduceMotion) {
            guard !reduceMotion else {
                phase = 1
                return
            }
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
