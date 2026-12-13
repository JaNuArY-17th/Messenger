import SwiftUI

struct ThreadInfoView: View {
    @Bindable var store: MessengerStore

    @State private var expandedSections: Set<InfoSection> = []
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled

    private enum InfoSection: String, CaseIterable, Identifiable {
        case chatInfo
        case customize
        case mediaAndFiles
        case privacyAndSupport

        var id: String { rawValue }

        func title(_ l10n: L10n) -> String {
            switch self {
            case .chatInfo: l10n.infoChatSection
            case .customize: l10n.customizeSection
            case .mediaAndFiles: l10n.mediaSection
            case .privacyAndSupport: l10n.privacySection
            }
        }
    }

    private var accent: Color {
        store.activeChatTheme?.resolvedAccentColor ?? store.accentTheme.color
    }

    private var title: String {
        store.activeHeader?.title ?? store.activeThread?.title ?? "Messenger"
    }

    private var avatarURL: String? {
        store.activeHeader?.avatarURL ?? store.activeThread?.avatarURL
    }

    private var isE2EE: Bool {
        store.activeHeader?.isE2EE ?? store.activeThread?.isE2EE ?? false
    }

    private var subtitleText: String {
        if let sub = store.activeHeader?.subtitle, !sub.isEmpty, sub != "End-to-end encrypted" {
            return sub
        }
        return store.activeThread?.isMuted == true ? store.l10n.mutedBadge : ""
    }

    private var sharedImages: [MessageAttachment] {
        store.activeMessages.flatMap { $0.attachments.filter { $0.kind == "image" } }
    }

    private var sharedLinks: [MessageAttachment] {
        store.activeMessages.flatMap { $0.attachments.filter { $0.kind == "link" } }
    }

    var body: some View {
        CustomScrollView {
            VStack(spacing: 18) {
                // Top Profile Header
                VStack(spacing: 8) {
                    CachedAvatarView(urlString: avatarURL, title: title, size: 74)
                        .shadow(color: Color.black.opacity(0.18), radius: 10, y: 4)

                    VStack(spacing: 2) {
                        Text(title)
                            .font(.googleSans(size: 16.5, weight: .bold))
                            .multilineTextAlignment(.center)
                            .lineLimit(2)

                        if !subtitleText.isEmpty {
                            Text(subtitleText)
                                .font(.googleSans(size: 12, weight: .regular))
                                .foregroundStyle(.secondary)
                        }
                    }

                    if isE2EE {
                        Label {
                            Text(store.l10n.e2eeBadge)
                        } icon: {
                            SolarIcon(name: .lock, size: 13)
                        }
                            .font(.googleSans(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 4.5)
                            .liquidGlassPill(accent: accent)
                            .padding(.top, 4)
                    }
                }
                .padding(.top, 22)

                // 3 Circular Quick Action Buttons
                HStack(spacing: 22) {
                    quickActionButton(
                        icon: .userCircle,
                        label: store.l10n.profileButton
                    ) {
                        if let href = store.activeHeader?.href,
                           let url = URL(string: "https://www.messenger.com\(href)") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(url.absoluteString, forType: .string)
                        }
                    }

                    quickActionButton(
                        icon: store.activeThread?.isMuted == true ? .bellOff : .bell,
                        label: store.activeThread?.isMuted == true ? store.l10n.unmuteButton : store.l10n.muteButton
                    ) {
                        store.toggleMuteActiveThread()
                    }

                    quickActionButton(
                        icon: .magnifier,
                        label: store.l10n.search
                    ) {
                        store.showQuickSwitcher = true
                    }
                }
                .padding(.bottom, 4)

                // 4 Collapsible Accordion Sections
                VStack(spacing: 2) {
                    ForEach(InfoSection.allCases) { section in
                        accordionSection(section)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 16)
            }
        }
    }

    private func quickActionButton(icon: SolarIconName, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                SolarIcon(name: icon, size: 15)
                    .foregroundStyle(.primary)
                    .frame(width: 36, height: 36)
                    .background(
                        Circle().fill(liquidGlassEnabled ? AnyShapeStyle(.thinMaterial) : AnyShapeStyle(Color(nsColor: .controlBackgroundColor)))
                    )
                    .overlay {
                        if liquidGlassEnabled {
                            Circle()
                                .strokeBorder(
                                    Color.white.opacity(colorScheme == .dark ? 0.16 : 0.45),
                                    lineWidth: 0.75
                                )
                        }
                    }

                Text(label)
                    .font(.googleSans(size: 11, weight: .regular))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .frame(width: 68)
            }
        }
        .buttonStyle(.plain)
    }

    private func accordionSection(_ section: InfoSection) -> some View {
        let isExpanded = expandedSections.contains(section)
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.easeInOut(duration: 0.18)) {
                    if isExpanded {
                        expandedSections.remove(section)
                    } else {
                        expandedSections.insert(section)
                    }
                }
            } label: {
                HStack {
                    Text(section.title(store.l10n))
                        .font(.googleSans(size: 13.5, weight: .semibold))
                        .foregroundStyle(.primary)
                    Spacer()
                    SolarIcon(name: .altArrowDown, size: 12)
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(isExpanded ? 180 : 0))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 11)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                sectionContent(section)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 10)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    @ViewBuilder
    private func sectionContent(_ section: InfoSection) -> some View {
        switch section {
        case .chatInfo:
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    SolarIcon(name: isE2EE ? .shieldLock : .chatRound, size: 12)
                        .foregroundStyle(accent)
                    Text(isE2EE ? "Đoạn chat được mã hóa đầu cuối" : "Đoạn chat Messenger")
                        .font(.googleSans(size: 12, weight: .regular))
                        .foregroundStyle(.secondary)
                }
                if let tid = store.selectedThreadID ?? store.activeHeader?.threadId {
                    Text("ID: \(tid)")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.tertiary)
                }
            }

        case .customize:
            VStack(alignment: .leading, spacing: 8) {
                if let theme = store.activeChatTheme {
                    HStack(spacing: 8) {
                        Circle()
                            .fill(theme.resolvedOutgoingBubbleColors.first ?? accent)
                            .frame(width: 16, height: 16)
                            .overlay {
                                if liquidGlassEnabled {
                                    Circle().strokeBorder(Color.white.opacity(0.4), lineWidth: 0.75)
                                }
                            }
                        Text(store.l10n.themeApplied)
                            .font(.googleSans(size: 12, weight: .regular))
                            .foregroundStyle(.secondary)
                    }
                    if let emoji = theme.quickReactionEmoji, !emoji.isEmpty {
                        HStack(spacing: 8) {
                            Text(emoji)
                                .font(.googleSans(size: 14, weight: .regular))
                            Text(store.l10n.quickEmojiLabel)
                                .font(.googleSans(size: 12, weight: .regular))
                                .foregroundStyle(.secondary)
                        }
                    }
                } else {
                    Text(store.l10n.defaultThemeLabel)
                        .font(.googleSans(size: 12, weight: .regular))
                        .foregroundStyle(.secondary)
                }
            }

        case .mediaAndFiles:
            if sharedImages.isEmpty && sharedLinks.isEmpty {
                Text(store.l10n.noSharedMedia)
                    .font(.googleSans(size: 12, weight: .regular))
                    .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    if !sharedImages.isEmpty {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 64), spacing: 6)], spacing: 6) {
                            ForEach(sharedImages.prefix(9)) { img in
                                CachedPhotoView(urlString: img.url, maxWidth: 80) {
                                    store.previewImageURL = img.url
                                }
                                .frame(height: 64)
                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            }
                        }
                    }
                    ForEach(sharedLinks.prefix(4)) { link in
                        if let url = URL(string: link.url) {
                            Link(destination: url) {
                                Label {
                                    Text(link.title ?? link.url)
                                } icon: {
                                    SolarIcon(name: .link, size: 12)
                                }
                                .font(.googleSans(size: 11.5, weight: .regular))
                                .lineLimit(1)
                            }
                        }
                    }
                }
            }

        case .privacyAndSupport:
            VStack(alignment: .leading, spacing: 8) {
                Button {
                    store.openRestoreMessagesSheet()
                } label: {
                    Label {
                        Text(store.l10n.restoreEncrypted)
                    } icon: {
                        SolarIcon(name: .shieldLock, size: 14)
                    }
                        .font(.googleSans(size: 12, weight: .medium))
                        .foregroundStyle(accent)
                }
                .buttonStyle(.plain)

                Button {
                    store.forceSync()
                } label: {
                    Label {
                        Text(store.l10n.resyncChat)
                    } icon: {
                        SolarIcon(name: .refresh, size: 14)
                    }
                        .font(.googleSans(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
    }
}
