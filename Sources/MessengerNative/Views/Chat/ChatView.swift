import SwiftUI
import UniformTypeIdentifiers

struct ChatView: View {
    @Bindable var store: MessengerStore
    @State private var isDropTargeted = false

    private var accent: Color {
        store.accentTheme.color
    }

    var body: some View {
        VStack(spacing: 0) {
            chatHeader
                .padding(.horizontal, 12)
                .padding(.top, 12)
                .padding(.bottom, 4)

            if store.e2eeRestoreAvailable {
                e2eeRestoreBanner
                    .padding(.horizontal, 12)
                    .padding(.bottom, 4)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }

            messageList

            ComposerView(store: store)
                .padding(.horizontal, 12)
                .padding(.bottom, 12)
                .padding(.top, 4)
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
                        Image(systemName: "arrow.up.doc.fill")
                            .font(.system(size: 30, weight: .semibold))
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

    // MARK: - Floating Liquid Glass Chat Header (18pt squircle)

    private var chatHeader: some View {
        HStack(spacing: 11) {
            let title = store.activeHeader?.title ?? store.activeThread?.title ?? "Messenger"
            let avatar = store.activeHeader?.avatarURL ?? store.activeThread?.avatarURL
            let isE2EE = store.activeHeader?.isE2EE ?? store.activeThread?.isE2EE ?? false

            CachedAvatarView(urlString: avatar, title: title, size: 36)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(title)
                        .font(.system(size: 14.5, weight: .semibold, design: .rounded))
                        .lineLimit(1)

                    if isE2EE {
                        Label("E2EE", systemImage: "lock.fill")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .liquidGlassPill(accent: accent)
                    }
                }

                if store.isOtherTyping {
                    Text("Typing…")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(accent)
                } else if let subtitle = store.activeHeader?.subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            Button {
                store.openRestoreMessagesSheet()
            } label: {
                Image(systemName: "lock.shield")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(store.e2eeRestoreAvailable ? accent : .secondary)
                    .frame(width: 28, height: 28)
                    .liquidGlassPill(selected: store.e2eeRestoreAvailable, accent: accent)
            }
            .buttonStyle(.plain)
            .help("Restore Encrypted Messages")

            Button {
                store.showQuickSwitcher = true
            } label: {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
                    .liquidGlassPill(accent: accent)
            }
            .buttonStyle(.plain)
            .help("Quick Switcher (⌘K)")

            Button {
                store.engine.forceSync()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
                    .liquidGlassPill(accent: accent)
            }
            .buttonStyle(.plain)
            .help("Sync Messages (⌘R)")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .liquidGlassSurface(cornerRadius: 18, shadowRadius: 10, shadowY: 4)
    }

    private var e2eeRestoreBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "lock.shield.fill")
                .font(.system(size: 14, weight: .semibold))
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
            ScrollView {
                LazyVStack(spacing: 1) {
                    if !messages.isEmpty {
                        Button {
                            store.loadOlderMessages()
                        } label: {
                            Label("Load older messages", systemImage: "arrow.up.circle")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 5)
                                .liquidGlassPill(accent: accent)
                        }
                        .buttonStyle(.plain)
                        .padding(.bottom, 8)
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
                scrollToLatest(using: proxy)
            }
            .onChange(of: messages.last?.id) { _, _ in
                scrollToLatest(using: proxy)
            }
            .onChange(of: messages.count) { _, _ in
                scrollToLatest(using: proxy)
            }
            .onChange(of: store.activeHeader?.threadId) { _, _ in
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
