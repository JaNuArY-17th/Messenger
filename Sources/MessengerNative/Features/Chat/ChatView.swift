import SwiftUI
import UniformTypeIdentifiers

struct ChatView: View {
    @Bindable var store: MessengerStore
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled
    @State private var isDropTargeted = false
    @State private var visibleMessageID: String?
    @State private var isNearLatest = true

    private var accent: Color {
        store.activeChatTheme?.resolvedAccentColor ?? store.accentTheme.color
    }

    var body: some View {
        VStack(spacing: 0) {
            chatHeader

            if store.e2eeRestoreAvailable {
                e2eeRestoreBanner
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }

            messageList

            ComposerView(store: store)
        }
        .background {
            chatThemeBackdrop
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

    // MARK: - Chat Theme Backdrop

    @ViewBuilder
    private var chatThemeBackdrop: some View {
        if let theme = store.activeChatTheme {
            ZStack {
                if let bgColor = theme.resolvedBackgroundColor {
                    bgColor.opacity(liquidGlassEnabled ? 0.86 : 1)
                }
                let gradColors = theme.resolvedBackgroundGradientColors
                if gradColors.count >= 2 {
                    LinearGradient(
                        colors: gradColors.map { $0.opacity(liquidGlassEnabled ? 0.86 : 1) },
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }
                if let urlString = theme.backgroundImageURL {
                    CachedBackdropImageView(
                        urlString: urlString,
                        opacity: liquidGlassEnabled ? 0.90 : 1
                    )
                }
                if theme.resolvedBackgroundColor == nil,
                   theme.resolvedBackgroundGradientColors.isEmpty,
                   theme.backgroundImageURL == nil {
                    if liquidGlassEnabled {
                        Rectangle().fill(.ultraThinMaterial)
                    } else {
                        Color(nsColor: .controlBackgroundColor)
                    }
                }
            }
            .clipped()
        } else {
            ZStack {
                if liquidGlassEnabled {
                    Rectangle()
                        .fill(.ultraThinMaterial)
                    Rectangle()
                        .fill(Color.primary.opacity(colorScheme == .dark ? 0.06 : 0.03))
                    LinearGradient(
                        colors: [
                            Color.white.opacity(colorScheme == .dark ? 0.08 : 0.30),
                            Color.clear
                        ],
                        startPoint: .top,
                        endPoint: .center
                    )
                } else {
                    Color(nsColor: .controlBackgroundColor)
                }
            }
        }
    }

    // MARK: - Web-Matched Liquid Glass Chat Header

    private var chatHeader: some View {
        HStack(spacing: 11) {
            let title = store.activeHeader?.title ?? store.activeThread?.title ?? "Messenger"
            let avatar = store.activeHeader?.avatarURL ?? store.activeThread?.avatarURL

            CachedAvatarView(urlString: avatar, title: title, size: 34)

            VStack(alignment: .leading, spacing: 1.5) {
                Text(title)
                    .font(.googleSans(size: 14.5, weight: .semibold))
                    .lineLimit(1)

                if store.isOtherTyping {
                    Text(store.l10n.typingIndicator)
                        .font(.googleSans(size: 11, weight: .semibold))
                        .foregroundStyle(accent)
                } else if let subtitle = store.activeHeader?.subtitle,
                          !subtitle.isEmpty,
                          subtitle != "End-to-end encrypted" {
                    Text(subtitle)
                        .font(.googleSans(size: 11))
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            HStack(spacing: 6) {
                Button {
                    store.startCall(video: false)
                } label: {
                    SolarIcon(name: .phone, size: 14)
                        .foregroundStyle(accent)
                        .frame(width: 30, height: 30)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(store.l10n.audioCall)
                .accessibilityLabel(store.l10n.audioCall)

                Button {
                    store.startCall(video: true)
                } label: {
                    SolarIcon(name: .videoCamera, size: 14)
                        .foregroundStyle(accent)
                        .frame(width: 30, height: 30)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(store.l10n.videoCall)
                .accessibilityLabel(store.l10n.videoCall)

                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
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
        .background(liquidGlassEnabled ? AnyShapeStyle(.ultraThinMaterial) : AnyShapeStyle(Color.clear))
        .overlay(alignment: .bottom) {
            if liquidGlassEnabled {
                Rectangle()
                    .fill(Color.white.opacity(0.08))
                    .frame(height: 0.5)
            }
        }
    }

    private var e2eeRestoreBanner: some View {
        HStack(spacing: 10) {
            SolarIcon(name: .shieldLock, size: 14)
                .foregroundStyle(accent)

            Text(
                store.e2eeRestoreMessage.isEmpty
                    ? "Restore encrypted messages using your PIN or recovery code."
                    : store.e2eeRestoreMessage
            )
            .font(.googleSans(size: 12, weight: .medium))
            .foregroundStyle(.primary)
            .lineLimit(2)

            Spacer(minLength: 8)

            Button {
                store.openRestoreMessagesSheet()
            } label: {
                Text("Enter Restore Code")
                    .font(.googleSans(size: 11.5, weight: .semibold))
                    .foregroundStyle(accent)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 5)
                    .liquidGlassPill(selected: true, accent: accent)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 9)
        .liquidGlassSurface(cornerRadius: 14, tint: accent, shadowRadius: 8, shadowY: 3)
    }

    // MARK: - Message Scroll List

    private var messageList: some View {
        let messages = store.activeMessages
        let headerTitle = store.activeHeader?.title ?? store.activeThread?.title ?? ""
        let headerAvatar = store.activeHeader?.avatarURL ?? store.activeThread?.avatarURL

        return GeometryReader { viewportGeo in
            let maxBubbleWidth = max(220, min((viewportGeo.size.width - 32) * 0.52, 560))

            ScrollViewReader { proxy in
                CustomScrollView(onUserScrollOffsetChange: { offset, maxOffset in
                    guard !messages.isEmpty else { return }
                    isNearLatest = maxOffset - offset <= 96
                    if offset <= 72 && maxOffset > 72 {
                        store.loadOlderMessages()
                    }
                }, onScrollTowardHistory: {
                    store.loadOlderMessages()
                }) {
                    LazyVStack(spacing: 0) {
                        if !messages.isEmpty {
                            Group {
                                if store.isLoadingOlderMessages {
                                    ProgressView().controlSize(.small)
                                } else if store.historyLoadNeedsRetry {
                                    Button(store.l10n.retryLoadOlder) { store.loadOlderMessages() }
                                        .buttonStyle(.plain)
                                        .font(.googleSans(size: 12))
                                        .foregroundStyle(.secondary)
                                } else {
                                    Color.clear.accessibilityHidden(true)
                                }
                            }
                            .frame(height: 24)
                        }

                        let grouping = store.activeMessageGrouping
                        ForEach(Array(messages.enumerated()), id: \.element.id) { idx, msg in
                            let item = idx < grouping.count ? grouping[idx] : MessageGroupInfo(position: .single, samePrev: false, sameNext: false)

                            MessageBubbleView(
                                message: msg,
                                groupPosition: item.position,
                                showSenderLabel: !item.samePrev,
                                topSpacing: idx == 0 ? 0 : (item.samePrev ? 2 : 10),
                                maxBubbleWidth: maxBubbleWidth,
                                incomingAvatarURL: headerAvatar,
                                incomingTitle: headerTitle,
                                accentColor: accent,
                                chatTheme: store.activeChatTheme,
                                fontSize: store.messageFontSize,
                                cornerRadius: max(store.bubbleCornerRadius, 14),
                                isCompact: store.bubbleDensity == .compact,
                                l10n: store.l10n,
                                onReply: { store.startReply(to: msg) },
                                onReact: { emoji in store.react(to: msg, emoji: emoji) },
                                onPreviewImage: { url in store.previewImageURL = url },
                                onRetry: msg.id.hasPrefix("failed_") ? { store.retryFailedMessage(msg) } : nil,
                                onDelete: msg.id.hasPrefix("failed_") ? { store.deleteFailedMessage(msg) } : nil
                            )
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
                    .scrollTargetLayout()
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                }
                .scrollPosition(id: $visibleMessageID, anchor: .top)
                .onAppear {
                    scrollToLatest(using: proxy)
                }
                .onChange(of: store.selectedThreadID) { _, _ in
                    isNearLatest = true
                    scrollToLatest(using: proxy)
                }
                .onChange(of: messages.last?.id) { _, _ in
                    if isNearLatest {
                        scrollToLatest(using: proxy)
                    }
                }
                .onChange(of: store.activeHeader?.threadId) { _, _ in
                    isNearLatest = true
                    scrollToLatest(using: proxy)
                }
                .onChange(of: store.isOtherTyping) { _, typing in
                    if typing && isNearLatest {
                        scrollToLatest(using: proxy)
                    }
                }
                .overlay(alignment: .bottom) {
                    if !isNearLatest && !messages.isEmpty {
                        Button {
                            isNearLatest = true
                            scrollToLatest(using: proxy)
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
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                        .help(store.l10n.scrollToLatest)
                        .accessibilityLabel(store.l10n.scrollToLatest)
                    }
                }
            }
        }
    }

    private func scrollToLatest(using proxy: ScrollViewProxy) {
        DispatchQueue.main.async {
            withAnimation(.easeOut(duration: 0.16)) {
                proxy.scrollTo("chat_bottom", anchor: .bottom)
                }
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
