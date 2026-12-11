import SwiftUI
import UniformTypeIdentifiers

struct ChatView: View {
    @Bindable var store: MessengerStore
    @State private var isDropTargeted = false
    @State private var isOlderLoadArmed = true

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
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .fill(.ultraThinMaterial)
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .fill(accent.opacity(0.10))
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .strokeBorder(accent.opacity(0.85), style: StrokeStyle(lineWidth: 2, dash: [8, 6]))

                    VStack(spacing: 10) {
                        SolarIcon(name: .fileSend, size: 30)
                            .foregroundStyle(accent)
                        Text("Drop file to send")
                            .font(.system(size: 15, weight: .semibold, design: .rounded))
                    }
                    .padding(.horizontal, 24)
                    .padding(.vertical, 18)
                    .liquidGlassSurface(cornerRadius: 20, tint: accent, shadowRadius: 16, shadowY: 8)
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
                    bgColor.opacity(0.86)
                }
                let gradColors = theme.resolvedBackgroundGradientColors
                if gradColors.count >= 2 {
                    LinearGradient(
                        colors: gradColors.map { $0.opacity(0.86) },
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }
                if let urlString = theme.backgroundImageURL,
                   let url = URL(string: urlString) {
                    AsyncImage(url: url) { phase in
                        if case .success(let image) = phase {
                            image
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                                .opacity(0.90)
                        }
                    }
                    .allowsHitTesting(false)
                }
            }
            .clipped()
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
                    .font(.system(size: 14.5, weight: .semibold, design: .rounded))
                    .lineLimit(1)

                if store.isOtherTyping {
                    Text("Đang nhập…")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(accent)
                } else if let subtitle = store.activeHeader?.subtitle,
                          !subtitle.isEmpty,
                          subtitle != "End-to-end encrypted" {
                    Text(subtitle)
                        .font(.caption2)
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
                .help("Gọi thoại")

                Button {
                    store.startCall(video: true)
                } label: {
                    SolarIcon(name: .videoCamera, size: 14)
                        .foregroundStyle(accent)
                        .frame(width: 30, height: 30)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help("Gọi video")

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
                .help("Thông tin về cuộc trò chuyện")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(Color.white.opacity(0.08))
                .frame(height: 0.5)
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
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.primary)
            .lineLimit(2)

            Spacer(minLength: 8)

            Button {
                store.openRestoreMessagesSheet()
            } label: {
                Text("Enter Restore Code")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(accent)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 5)
                    .liquidGlassPill(selected: true, accent: accent)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 9)
        .liquidGlassSurface(cornerRadius: 16, tint: accent, shadowRadius: 8, shadowY: 3)
    }

    // MARK: - Message Scroll List

    private var messageList: some View {
        let messages = store.activeMessages
        let headerTitle = store.activeHeader?.title ?? store.activeThread?.title ?? ""
        let headerAvatar = store.activeHeader?.avatarURL ?? store.activeThread?.avatarURL

        return ScrollViewReader { proxy in
            CustomScrollView(onUserScrollOffsetChange: { offset in
                guard !messages.isEmpty else { return }
                if offset > 72 {
                    isOlderLoadArmed = true
                } else if isOlderLoadArmed {
                    isOlderLoadArmed = false
                    store.loadOlderMessages()
                }
            }) {
                LazyVStack(spacing: 1) {
                    if store.isLoadingOlderMessages {
                        ProgressView()
                            .controlSize(.small)
                            .padding(.vertical, 8)
                    }

                    ForEach(Array(messages.enumerated()), id: \.element.id) { idx, msg in
                        let prev = idx > 0 ? messages[idx - 1] : nil
                        let next = idx + 1 < messages.count ? messages[idx + 1] : nil
                        let samePrev = prev != nil
                            && prev?.isOutgoing == msg.isOutgoing
                            && prev?.senderName == msg.senderName
                            && msg.sectionTimestamp == nil
                        let sameNext = next != nil
                            && next?.isOutgoing == msg.isOutgoing
                            && next?.senderName == msg.senderName
                            && next?.sectionTimestamp == nil

                        let pos: BubbleGroupPosition = {
                            switch (samePrev, sameNext) {
                            case (false, false): return .single
                            case (false, true): return .top
                            case (true, true): return .middle
                            case (true, false): return .bottom
                            }
                        }()

                        MessageBubbleView(
                            message: msg,
                            groupPosition: pos,
                            showSenderLabel: !samePrev,
                            incomingAvatarURL: headerAvatar,
                            incomingTitle: headerTitle,
                            accentColor: accent,
                            chatTheme: store.activeChatTheme,
                            fontSize: store.messageFontSize,
                            cornerRadius: max(store.bubbleCornerRadius, 14),
                            isCompact: store.bubbleDensity == .compact,
                            onReply: { store.startReply(to: msg) },
                            onReact: { emoji in store.react(to: msg, emoji: emoji) },
                            onPreviewImage: { url in store.previewImageURL = url }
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
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .onAppear {
                scrollToLatest(using: proxy)
            }
            .onChange(of: store.selectedThreadID) { _, _ in
                isOlderLoadArmed = true
                scrollToLatest(using: proxy)
            }
            .onChange(of: messages.last?.id) { _, _ in
                scrollToLatest(using: proxy)
            }
            .onChange(of: messages.first?.id) { _, _ in
                isOlderLoadArmed = true
            }
            .onChange(of: store.activeHeader?.threadId) { _, _ in
                isOlderLoadArmed = true
                scrollToLatest(using: proxy)
            }
            .onChange(of: store.isOtherTyping) { _, typing in
                if typing {
                    scrollToLatest(using: proxy)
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
