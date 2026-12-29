import AppKit
import SwiftUI

// MARK: - Localization & Color Helpers (without editing WhatsAppModels.swift)

extension WhatsAppInboxFilter {
    func localizedTitle(_ wa: L10n.WhatsApp) -> String {
        switch self {
        case .all: wa.filterAll
        case .unread: wa.filterUnread
        case .communities: wa.filterCommunities
        case .newsletters: wa.filterNewsletters
        case .broadcasts: wa.filterBroadcasts
        case .status: wa.filterStatus
        case .starred: wa.filterStarred
        }
    }

    var solarIcon: SolarIconName? {
        switch self {
        case .all: .inboxIn
        case .unread: .chatRoundUnread
        case .communities: .usersGroupRounded
        case .newsletters: nil
        case .broadcasts: nil
        case .status: .smileCircle
        case .starred: nil
        }
    }
}

extension WhatsAppDisappearingTimer {
    func localizedTitle(_ wa: L10n.WhatsApp) -> String {
        switch self {
        case .off: wa.timerOff
        case .oneDay: wa.timer24h
        case .sevenDays: wa.timer7d
        case .ninetyDays: wa.timer90d
        }
    }
}

private func waHexColor(_ raw: String?) -> Color? {
    guard let raw else { return nil }
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    let hex = trimmed.hasPrefix("#") ? String(trimmed.dropFirst()) : trimmed
    guard hex.count == 6, let rgb = UInt32(hex, radix: 16) else { return nil }
    return Color(
        red: Double((rgb >> 16) & 0xFF) / 255.0,
        green: Double((rgb >> 8) & 0xFF) / 255.0,
        blue: Double(rgb & 0xFF) / 255.0
    )
}

private func waContrastingForeground(onHex raw: String?, fallback: Color) -> Color {
    guard let raw else { return fallback }
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    let hex = trimmed.hasPrefix("#") ? String(trimmed.dropFirst()) : trimmed
    guard hex.count == 6, let rgb = UInt32(hex, radix: 16) else { return fallback }
    func linear(_ channel: UInt32) -> Double {
        let s = Double(channel) / 255.0
        return s <= 0.04045 ? s / 12.92 : pow((s + 0.055) / 1.055, 2.4)
    }
    let lum = 0.2126 * linear((rgb >> 16) & 0xFF)
        + 0.7152 * linear((rgb >> 8) & 0xFF)
        + 0.0722 * linear(rgb & 0xFF)
    return lum > 0.179 ? .black : .white
}

private struct WhatsAppCardModifier: ViewModifier {
    var cornerRadius: CGFloat = 12
    var isHovered: Bool = false

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .modifier(NativeGlass(shape: shape))
            .overlay {
                if isHovered {
                    shape.fill(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.04))
                        .allowsHitTesting(false)
                }
            }
            .overlay {
                if liquidGlassEnabled && !reduceTransparency {
                    shape.strokeBorder(
                        Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.09),
                        lineWidth: 0.75
                    )
                    .allowsHitTesting(false)
                } else {
                    shape.strokeBorder(
                        Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.06),
                        lineWidth: 0.5
                    )
                    .allowsHitTesting(false)
                }
            }
            .clipShape(shape)
    }
}

private extension View {
    func whatsAppCard(cornerRadius: CGFloat = 12, isHovered: Bool = false) -> some View {
        modifier(WhatsAppCardModifier(cornerRadius: cornerRadius, isHovered: isHovered))
    }
}

private struct WhatsAppEmptyState: View {
    let icon: SolarIconName?
    var fallbackSystemImage: String? = nil
    let title: String
    let description: String

    var body: some View {
        VStack(spacing: 10) {
            if let icon {
                SolarIcon(name: icon, size: 28)
                    .foregroundStyle(.secondary)
            } else if let fallbackSystemImage {
                Image(systemName: fallbackSystemImage)
                    .font(.googleSans(size: 26, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            Text(title)
                .font(.googleSans(size: 14, weight: .semibold))
                .foregroundStyle(.primary)
            Text(description)
                .font(.googleSans(size: 12))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 18)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 48)
    }
}

// MARK: - Inbox Filter Strip & Labels

private final class HorizontalWheelNSScrollView: NSScrollView {
    override func scrollWheel(with event: NSEvent) {
        let dx = event.scrollingDeltaX
        let dy = event.scrollingDeltaY
        guard abs(dy) > abs(dx), abs(dy) > 0.01, let docView = documentView else {
            super.scrollWheel(with: event)
            return
        }
        let maxX = max(0, docView.frame.width - contentView.bounds.width)
        guard maxX > 0 else {
            super.scrollWheel(with: event)
            return
        }
        let step = event.hasPreciseScrollingDeltas ? dy : dy * 10
        let targetX = min(maxX, max(0, contentView.bounds.origin.x - step))
        contentView.scroll(to: NSPoint(x: targetX, y: contentView.bounds.origin.y))
        reflectScrolledClipView(contentView)
    }
}

@MainActor
private struct HorizontalWheelScrollView<Content: View>: NSViewRepresentable {
    @ViewBuilder let content: () -> Content

    func makeCoordinator() -> Coordinator {
        Coordinator(rootView: content())
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = HorizontalWheelNSScrollView()
        scrollView.hasHorizontalScroller = false
        scrollView.hasVerticalScroller = false
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.autohidesScrollers = true
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentInsets = NSEdgeInsetsZero

        let hosting = context.coordinator.hostingView
        hosting.translatesAutoresizingMaskIntoConstraints = true
        scrollView.documentView = hosting
        syncDocumentSize(in: scrollView, hosting: hosting)
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        let hosting = context.coordinator.hostingView
        hosting.rootView = content()
        syncDocumentSize(in: scrollView, hosting: hosting)
    }

    private func syncDocumentSize(in scrollView: NSScrollView, hosting: NSHostingView<Content>) {
        let fitting = hosting.fittingSize
        let width = max(fitting.width, scrollView.contentView.bounds.width)
        let height = max(24, fitting.height)
        if hosting.frame.size != NSSize(width: width, height: height) {
            hosting.frame = NSRect(x: 0, y: 0, width: width, height: height)
        }
    }

    @MainActor
    final class Coordinator {
        let hostingView: NSHostingView<Content>
        init(rootView: Content) {
            self.hostingView = NSHostingView(rootView: rootView)
        }
    }
}

struct WhatsAppInboxFilterStrip: View {
    @Bindable var store: WhatsAppStore

    @AppStorage(SettingsService.PrefKey.appLanguage) private var appLanguageRaw = AppLanguage.system.rawValue
    @Environment(\.colorScheme) private var colorScheme
    @State private var hoveredKey: String?

    private var wa: L10n.WhatsApp { L10n(language: AppLanguage(rawValue: appLanguageRaw) ?? .system).whatsapp }
    private var accentText: Color { WhatsAppConnectView.accentText(for: colorScheme) }

    var body: some View {
        HorizontalWheelScrollView {
            HStack(spacing: 12) {
                ForEach(WhatsAppInboxFilter.allCases) { filter in
                    let key = "filter:\(filter.rawValue)"
                    let isSelected = store.selectedInboxFilter == filter && store.selectedLabelID == nil
                    filterChip(
                        key: key,
                        title: filter.localizedTitle(wa),
                        solarIcon: filter.solarIcon,
                        fallbackSystemImage: filter.systemImage,
                        isSelected: isSelected
                    ) {
                        store.selectedLabelID = nil
                        store.selectInboxFilter(filter)
                    }
                }

                if !store.labels.isEmpty {
                    Rectangle()
                        .fill(Color.primary.opacity(colorScheme == .dark ? 0.16 : 0.12))
                        .frame(width: 1, height: 14)

                    ForEach(store.labels) { label in
                        let key = "label:\(label.id)"
                        let isSelected = store.selectedLabelID == label.id
                        filterChip(
                            key: key,
                            title: label.name,
                            solarIcon: .tagHorizontal,
                            fallbackSystemImage: nil,
                            isSelected: isSelected
                        ) {
                            store.selectLabelFilter(isSelected ? nil : label.id)
                        }
                    }
                }
            }
            .padding(.horizontal, 2)
            .frame(height: 26)
        }
        .frame(height: 26)
    }

    private func filterChip(
        key: String,
        title: String,
        solarIcon: SolarIconName?,
        fallbackSystemImage: String?,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        let isHovered = hoveredKey == key
        return Button(action: action) {
            HStack(spacing: 5) {
                if let solarIcon {
                    SolarIcon(name: solarIcon, size: 12)
                } else if let fallbackSystemImage {
                    Image(systemName: fallbackSystemImage)
                        .font(.googleSans(size: 11, weight: .semibold))
                }
                Text(title)
                    .font(.googleSans(size: 12, weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(isSelected ? accentText : (isHovered ? Color.primary : Color.secondary))
            .padding(.horizontal, 2)
            .frame(height: 24)
            .fixedSize(horizontal: true, vertical: true)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            if hovering { hoveredKey = key }
            else if hoveredKey == key { hoveredKey = nil }
        }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: - Communities View

struct WhatsAppCommunitiesView: View {
    @Bindable var store: WhatsAppStore
    @State private var expandedCommunityIDs: Set<String> = []
    @State private var hoveredID: String?

    @AppStorage(SettingsService.PrefKey.appLanguage) private var appLanguageRaw = AppLanguage.system.rawValue
    @Environment(\.colorScheme) private var colorScheme

    private var wa: L10n.WhatsApp { L10n(language: AppLanguage(rawValue: appLanguageRaw) ?? .system).whatsapp }
    private var accentText: Color { WhatsAppConnectView.accentText(for: colorScheme) }

    var body: some View {
        CustomScrollView(showsIndicators: false) {
            LazyVStack(spacing: 8) {
                if store.communities.isEmpty {
                    WhatsAppEmptyState(
                        icon: .usersGroupRounded,
                        title: wa.noCommunities,
                        description: wa.noCommunitiesDesc
                    )
                } else {
                    ForEach(store.communities) { community in
                        let isExpanded = expandedCommunityIDs.contains(community.id)
                        let subgroups = store.communitySubgroupsByID[community.id] ?? []
                        VStack(alignment: .leading, spacing: 0) {
                            Button {
                                withAnimation(.easeOut(duration: 0.16)) {
                                    if isExpanded {
                                        expandedCommunityIDs.remove(community.id)
                                    } else {
                                        expandedCommunityIDs.insert(community.id)
                                        Task { await store.loadSubgroups(communityId: community.id) }
                                    }
                                }
                            } label: {
                                HStack(spacing: 10) {
                                    SolarIcon(name: .usersGroupRounded, size: 18)
                                        .foregroundStyle(accentText)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(community.name)
                                            .font(.googleSans(size: 13.5, weight: .semibold))
                                            .foregroundStyle(.primary)
                                        if let topic = community.topic, !topic.isEmpty {
                                            Text(topic)
                                                .font(.googleSans(size: 11.5))
                                                .foregroundStyle(.secondary)
                                                .lineLimit(2)
                                        }
                                        Text(wa.communityMeta(members: community.memberCount ?? 0, groups: community.subgroupCount ?? subgroups.count))
                                            .font(.googleSans(size: 11))
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    SolarIcon(name: .altArrowDown, size: 12)
                                        .foregroundStyle(.secondary)
                                        .rotationEffect(.degrees(isExpanded ? 0 : -90))
                                }
                                .padding(12)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            if isExpanded && !subgroups.isEmpty {
                                Rectangle()
                                    .fill(Color.primary.opacity(0.08))
                                    .frame(height: 0.5)
                                    .padding(.horizontal, 12)

                                VStack(spacing: 4) {
                                    ForEach(subgroups) { sub in
                                        HStack(spacing: 8) {
                                            if sub.isDefaultSubGroup == true {
                                                Image(systemName: "megaphone.fill")
                                                    .font(.googleSans(size: 11))
                                                    .foregroundStyle(accentText)
                                                    .frame(width: 18)
                                            } else {
                                                SolarIcon(name: .chatRoundDots, size: 13)
                                                    .foregroundStyle(.secondary)
                                                    .frame(width: 18)
                                            }
                                            Text(sub.name)
                                                .font(.googleSans(size: 12.5, weight: .medium))
                                                .lineLimit(1)
                                            if sub.isDefaultSubGroup == true {
                                                Text(wa.announcements)
                                                    .font(.googleSans(size: 9.5, weight: .semibold))
                                                    .padding(.horizontal, 6)
                                                    .padding(.vertical, 2)
                                                    .background(WhatsAppConnectView.tint.opacity(colorScheme == .dark ? 0.24 : 0.12), in: Capsule())
                                                    .foregroundStyle(accentText)
                                            }
                                            Spacer()
                                        }
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 6)
                                    }
                                }
                                .padding(.vertical, 4)
                            }
                        }
                        .whatsAppCard(cornerRadius: 12, isHovered: hoveredID == community.id)
                        .onHover { hovering in
                            if hovering { hoveredID = community.id }
                            else if hoveredID == community.id { hoveredID = nil }
                        }
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .task { await store.refreshCommunities() }
    }
}

// MARK: - Newsletters View

struct WhatsAppNewslettersView: View {
    @Bindable var store: WhatsAppStore
    @State private var selectedNewsletterID: String?
    @State private var hoveredID: String?

    @AppStorage(SettingsService.PrefKey.appLanguage) private var appLanguageRaw = AppLanguage.system.rawValue
    @Environment(\.colorScheme) private var colorScheme

    private var wa: L10n.WhatsApp { L10n(language: AppLanguage(rawValue: appLanguageRaw) ?? .system).whatsapp }
    private var accentText: Color { WhatsAppConnectView.accentText(for: colorScheme) }

    var body: some View {
        CustomScrollView(showsIndicators: false) {
            LazyVStack(spacing: 8) {
                if store.newsletters.isEmpty {
                    WhatsAppEmptyState(
                        icon: nil,
                        fallbackSystemImage: "megaphone",
                        title: wa.noNewsletters,
                        description: wa.noNewslettersDesc
                    )
                } else {
                    ForEach(store.newsletters) { newsletter in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 10) {
                                Image(systemName: "megaphone.fill")
                                    .font(.googleSans(size: 14))
                                    .foregroundStyle(accentText)
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 4) {
                                        Text(newsletter.name)
                                            .font(.googleSans(size: 13.5, weight: .semibold))
                                            .lineLimit(1)
                                        if newsletter.isVerified {
                                            SolarIcon(name: .checkCircle, size: 12)
                                                .foregroundStyle(accentText)
                                        }
                                    }
                                    if let count = newsletter.subscriberCount {
                                        Text(wa.followersCount(count))
                                            .font(.googleSans(size: 11))
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                Spacer(minLength: 4)
                                Button {
                                    Task { await store.toggleMuteNewsletter(newsletter) }
                                } label: {
                                    SolarIcon(name: newsletter.muted == true ? .bellOff : .bell, size: 14)
                                        .foregroundStyle(.secondary)
                                        .frame(width: 26, height: 26)
                                        .contentShape(Circle())
                                }
                                .buttonStyle(.plain)

                                Button(newsletter.isFollowing ? wa.following : wa.follow) {
                                    Task { await store.toggleFollowNewsletter(newsletter) }
                                }
                                .buttonStyle(
                                    LiquidGlassCompactButtonStyle(
                                        accent: newsletter.isFollowing ? nil : WhatsAppConnectView.tint
                                    )
                                )
                            }
                            .contentShape(Rectangle())
                            .onTapGesture {
                                withAnimation(.easeOut(duration: 0.16)) {
                                    selectedNewsletterID = (selectedNewsletterID == newsletter.id) ? nil : newsletter.id
                                }
                                if selectedNewsletterID == newsletter.id {
                                    Task { await store.loadNewsletterMessages(id: newsletter.id) }
                                }
                            }

                            if selectedNewsletterID == newsletter.id {
                                let msgs = store.newsletterMessagesByID[newsletter.id] ?? []
                                if msgs.isEmpty {
                                    Text(wa.noRecentUpdates)
                                        .font(.googleSans(size: 11.5))
                                        .foregroundStyle(.secondary)
                                } else {
                                    ForEach(msgs) { msg in
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(msg.text)
                                                .font(.googleSans(size: 12))
                                            HStack(spacing: 8) {
                                                if let views = msg.viewsCount {
                                                    Text(wa.viewsCount(views))
                                                        .font(.googleSans(size: 10.5))
                                                        .foregroundStyle(.secondary)
                                                }
                                                Spacer()
                                                ForEach(["👍", "❤️", "😂", "🔥"], id: \.self) { emoji in
                                                    Button(emoji) {
                                                        Task { await store.reactNewsletter(newsletterId: newsletter.id, message: msg, emoji: emoji) }
                                                    }
                                                    .buttonStyle(.plain)
                                                }
                                            }
                                        }
                                        .padding(8)
                                        .background(
                                            Color.primary.opacity(colorScheme == .dark ? 0.06 : 0.04),
                                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        )
                                    }
                                }
                            }
                        }
                        .padding(12)
                        .whatsAppCard(cornerRadius: 12, isHovered: hoveredID == newsletter.id)
                        .onHover { hovering in
                            if hovering { hoveredID = newsletter.id }
                            else if hoveredID == newsletter.id { hoveredID = nil }
                        }
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .task { await store.refreshNewsletters() }
    }
}

// MARK: - Status / Stories Viewer & Poster

struct WhatsAppStatusView: View {
    @Bindable var store: WhatsAppStore
    @State private var draftStatusText = ""
    @State private var backgroundHex = "#0F7A41"
    @State private var selectedUpdate: WhatsAppStatusUpdate?
    @State private var hoveredID: String?
    @FocusState private var isDraftFocused: Bool

    @AppStorage(SettingsService.PrefKey.appLanguage) private var appLanguageRaw = AppLanguage.system.rawValue
    @Environment(\.colorScheme) private var colorScheme

    private var l10n: L10n { L10n(language: AppLanguage(rawValue: appLanguageRaw) ?? .system) }
    private var wa: L10n.WhatsApp { l10n.whatsapp }
    private var accentText: Color { WhatsAppConnectView.accentText(for: colorScheme) }
    private var canPost: Bool { !draftStatusText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        VStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 8) {
                Text(wa.postStatusTitle)
                    .font(.googleSans(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    TextField(wa.statusPlaceholder, text: $draftStatusText)
                        .textFieldStyle(.plain)
                        .font(.googleSans(size: 12.5))
                        .focused($isDraftFocused)
                        .padding(.horizontal, 11)
                        .liquidGlassSingleLineInput(cornerRadius: 14, isFocused: isDraftFocused, accent: WhatsAppConnectView.tint)
                    Button(wa.post) {
                        let text = draftStatusText
                        draftStatusText = ""
                        Task { await store.postTextStatus(text: text, backgroundHex: backgroundHex) }
                    }
                    .buttonStyle(LiquidGlassCompactButtonStyle(accent: WhatsAppConnectView.tint))
                    .disabled(!canPost)
                }
            }
            .padding(12)
            .whatsAppCard(cornerRadius: 12)
            .padding(.horizontal, 12)
            .padding(.top, 8)

            CustomScrollView(showsIndicators: false) {
                LazyVStack(spacing: 6) {
                    ForEach(store.statusUpdates) { update in
                        Button {
                            selectedUpdate = update
                        } label: {
                            HStack(spacing: 10) {
                                Circle()
                                    .strokeBorder(accentText, lineWidth: 2)
                                    .frame(width: 34, height: 34)
                                    .overlay {
                                        SolarIcon(name: update.mediaType != nil ? .gallery : .chatRoundDots, size: 14)
                                            .foregroundStyle(accentText)
                                    }
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(update.resolvedSenderName)
                                        .font(.googleSans(size: 13, weight: .semibold))
                                        .foregroundStyle(.primary)
                                    Text(update.text ?? wa.mediaStatus)
                                        .font(.googleSans(size: 11.5))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                            }
                            .padding(10)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .whatsAppCard(cornerRadius: 12, isHovered: hoveredID == update.id)
                        .onHover { hovering in
                            if hovering { hoveredID = update.id }
                            else if hoveredID == update.id { hoveredID = nil }
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 10)
            }
        }
        .sheet(item: $selectedUpdate) { item in
            let bgColor = waHexColor(item.backgroundHex) ?? WhatsAppConnectView.tint
            let fgColor = waContrastingForeground(onHex: item.backgroundHex, fallback: .white)
            VStack(spacing: 16) {
                HStack {
                    Text(item.resolvedSenderName)
                        .font(.googleSans(size: 16, weight: .bold))
                    Spacer()
                    CloseCircleButton(size: 28, iconSize: 11, accessibilityLabelText: l10n.common.close) {
                        selectedUpdate = nil
                    }
                    .keyboardShortcut(.cancelAction)
                }

                Text(item.text ?? wa.mediaStatusUpdate)
                    .font(.googleSans(size: 15, weight: .medium))
                    .foregroundStyle(fgColor)
                    .multilineTextAlignment(.center)
                    .padding(28)
                    .frame(maxWidth: .infinity, minHeight: 160)
                    .background(bgColor, in: RoundedRectangle(cornerRadius: 16, style: .continuous))

                Button(l10n.common.close) { selectedUpdate = nil }
                    .buttonStyle(ConnectButtonStyle(tint: WhatsAppConnectView.tint, fillsWidth: false))
            }
            .padding(20)
            .frame(minWidth: 340, minHeight: 260)
            .liquidGlassSurface(cornerRadius: 16, shadowRadius: 0, shadowY: 0)
        }
        .task { await store.refreshStatusUpdates() }
    }
}

// MARK: - Broadcast Lists (Receive-Only)

struct WhatsAppBroadcastsView: View {
    @Bindable var store: WhatsAppStore

    @AppStorage(SettingsService.PrefKey.appLanguage) private var appLanguageRaw = AppLanguage.system.rawValue

    private var wa: L10n.WhatsApp { L10n(language: AppLanguage(rawValue: appLanguageRaw) ?? .system).whatsapp }

    var body: some View {
        CustomScrollView(showsIndicators: false) {
            LazyVStack(spacing: 8) {
                HStack(spacing: 8) {
                    SolarIcon(name: .infoCircle, size: 13)
                        .foregroundStyle(.secondary)
                    Text(wa.broadcastNotice)
                        .font(.googleSans(size: 11.5))
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(10)
                .whatsAppCard(cornerRadius: 10)

                if store.broadcasts.isEmpty {
                    WhatsAppEmptyState(
                        icon: nil,
                        fallbackSystemImage: "antenna.radiowaves.left.and.right",
                        title: wa.noBroadcasts,
                        description: wa.noBroadcastsDesc
                    )
                } else {
                    ForEach(store.broadcasts) { list in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(list.resolvedTitle)
                                .font(.googleSans(size: 13, weight: .semibold))
                            if let preview = list.lastMessagePreview, !preview.isEmpty {
                                Text(preview)
                                    .font(.googleSans(size: 11.5))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            if let count = list.memberCount {
                                Text(wa.recipientsCount(count))
                                    .font(.googleSans(size: 10.5))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                        .whatsAppCard(cornerRadius: 12)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .task { await store.refreshBroadcasts() }
    }
}

// MARK: - Starred Messages View

struct WhatsAppStarredMessagesView: View {
    @Bindable var store: WhatsAppStore
    @State private var query = ""
    @State private var hoveredID: String?
    @FocusState private var isSearchFocused: Bool
    var onJumpToMessage: ((WhatsAppMessage) -> Void)? = nil

    @AppStorage(SettingsService.PrefKey.appLanguage) private var appLanguageRaw = AppLanguage.system.rawValue
    @Environment(\.colorScheme) private var colorScheme

    private var wa: L10n.WhatsApp { L10n(language: AppLanguage(rawValue: appLanguageRaw) ?? .system).whatsapp }
    private var accentText: Color { WhatsAppConnectView.accentText(for: colorScheme) }

    private var filtered: [WhatsAppMessage] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return store.starredMessages }
        return store.starredMessages.filter {
            $0.text.localizedCaseInsensitiveContains(trimmed) ||
            $0.resolvedSenderName.localizedCaseInsensitiveContains(trimmed)
        }
    }

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 7) {
                SolarIcon(name: .magnifier, size: 13)
                    .foregroundStyle(.secondary)
                TextField(wa.searchStarredPlaceholder, text: $query)
                    .textFieldStyle(.plain)
                    .font(.googleSans(size: 12.5))
                    .focused($isSearchFocused)
            }
            .padding(.horizontal, 11)
            .liquidGlassSingleLineInput(cornerRadius: 14, isFocused: isSearchFocused, accent: WhatsAppConnectView.tint)
            .padding(.horizontal, 12)
            .padding(.top, 8)

            CustomScrollView(showsIndicators: false) {
                if filtered.isEmpty {
                    WhatsAppEmptyState(
                        icon: nil,
                        fallbackSystemImage: "star",
                        title: wa.noStarred,
                        description: wa.noStarredDesc
                    )
                } else {
                    LazyVStack(spacing: 6) {
                        ForEach(filtered) { msg in
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: "star.fill")
                                    .foregroundStyle(.orange)
                                    .font(.googleSans(size: 11.5))
                                    .padding(.top, 2)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(msg.resolvedSenderName)
                                        .font(.googleSans(size: 12, weight: .semibold))
                                    Text(msg.displayBodyText)
                                        .font(.googleSans(size: 12))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(3)
                                }
                                Spacer(minLength: 4)
                                if let onJumpToMessage {
                                    Button(wa.jump) { onJumpToMessage(msg) }
                                        .buttonStyle(.plain)
                                        .font(.googleSans(size: 11, weight: .semibold))
                                        .foregroundStyle(accentText)
                                }
                                Button {
                                    Task { await store.toggleStar(threadId: msg.threadId, messageId: msg.id) }
                                } label: {
                                    Image(systemName: "star.slash")
                                        .font(.googleSans(size: 11.5))
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                                .help(wa.unstar)
                            }
                            .padding(11)
                            .whatsAppCard(cornerRadius: 12, isHovered: hoveredID == msg.id)
                            .onHover { hovering in
                                if hovering { hoveredID = msg.id }
                                else if hoveredID == msg.id { hoveredID = nil }
                            }
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 10)
                }
            }
        }
        .task { await store.refreshStarred() }
    }
}

// MARK: - Message-Level Badges & Cards

/// View-Once locked pill with explicit reveal action and companion-device unavailability notice.
struct WhatsAppViewOncePill: View {
    let message: WhatsAppMessage
    let revealedURL: String?
    let isUnavailable: Bool
    let onReveal: () -> Void

    @AppStorage(SettingsService.PrefKey.appLanguage) private var appLanguageRaw = AppLanguage.system.rawValue
    @Environment(\.colorScheme) private var colorScheme

    private var wa: L10n.WhatsApp { L10n(language: AppLanguage(rawValue: appLanguageRaw) ?? .system).whatsapp }
    private var accentText: Color { WhatsAppConnectView.accentText(for: colorScheme) }

    var body: some View {
        let unavailable = isUnavailable || message.viewOnceUnavailable == true
        let tintColor = unavailable ? Color.orange : accentText
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)

        HStack(spacing: 8) {
            if unavailable {
                SolarIcon(name: .dangerTriangle, size: 15)
                    .foregroundStyle(.orange)
            } else if revealedURL != nil {
                SolarIcon(name: .eye, size: 15)
                    .foregroundStyle(accentText)
            } else {
                Image(systemName: "1.circle.fill")
                    .font(.googleSans(size: 15, weight: .semibold))
                    .foregroundStyle(accentText)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(message.mediaType == "video" ? wa.viewOnceVideo : (message.isVoiceMessage ? wa.viewOnceVoice : wa.viewOncePhoto))
                    .font(.googleSans(size: 12, weight: .semibold))
                if unavailable {
                    Text(wa.viewOnceUnavailable)
                        .font(.googleSans(size: 10.5))
                        .foregroundStyle(.secondary)
                } else if revealedURL != nil {
                    Text(wa.opened)
                        .font(.googleSans(size: 10.5))
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 6)
            if !unavailable && revealedURL == nil {
                Button(wa.reveal, action: onReveal)
                    .buttonStyle(LiquidGlassCompactButtonStyle(accent: WhatsAppConnectView.tint))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(tintColor.opacity(colorScheme == .dark ? 0.16 : 0.09), in: shape)
        .overlay {
            shape.strokeBorder(tintColor.opacity(0.28), lineWidth: 0.75)
                .allowsHitTesting(false)
        }
    }
}

/// Bookmark badge shown on disappearing messages preserved via keep-in-chat.
struct WhatsAppKeptInChatBadge: View {
    @AppStorage(SettingsService.PrefKey.appLanguage) private var appLanguageRaw = AppLanguage.system.rawValue
    @Environment(\.colorScheme) private var colorScheme

    private var wa: L10n.WhatsApp { L10n(language: AppLanguage(rawValue: appLanguageRaw) ?? .system).whatsapp }
    private var accentText: Color { WhatsAppConnectView.accentText(for: colorScheme) }

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "bookmark.fill")
                .font(.googleSans(size: 8.5, weight: .semibold))
            Text(wa.keptBadge)
                .font(.googleSans(size: 9.5, weight: .semibold))
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(WhatsAppConnectView.tint.opacity(colorScheme == .dark ? 0.24 : 0.12), in: Capsule())
        .foregroundStyle(accentText)
    }
}

/// Delivery, read (blue double-tick), and played (voice-note blue tick) indicator.
struct WhatsAppDeliveryTickView: View {
    let status: String?
    var isVoiceNote: Bool = false

    @Environment(\.colorScheme) private var colorScheme

    private var readBlue: Color { WhatsAppConnectView.readBlue(for: colorScheme) }

    var body: some View {
        let style = DeliveryStatusPresentation.tickStyle(for: status, isVoiceNote: isVoiceNote)
        HStack(spacing: 2) {
            switch style {
            case .none:
                EmptyView()
            case .sending:
                Image(systemName: "clock")
                    .font(.googleSans(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
            case .sent:
                Image(systemName: "checkmark")
                    .font(.googleSans(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
            case .delivered:
                doubleCheck(color: .secondary)
            case .read:
                doubleCheck(color: readBlue)
            case .played:
                HStack(spacing: 1.5) {
                    if isVoiceNote {
                        Image(systemName: "waveform")
                            .font(.googleSans(size: 9, weight: .semibold))
                            .foregroundStyle(readBlue)
                    }
                    doubleCheck(color: readBlue)
                }
            }
        }
        .accessibilityLabel(style.accessibilityLabel)
    }

    private func doubleCheck(color: Color) -> some View {
        HStack(spacing: -5) {
            Image(systemName: "checkmark")
            Image(systemName: "checkmark")
        }
        .font(.googleSans(size: 9.5, weight: .semibold))
        .foregroundStyle(color)
    }
}

/// Contact (vCard) bubble card with copy phone & optional start-chat trigger.
struct WhatsAppContactCardView: View {
    let contact: WhatsAppContactCard
    var onStartChat: ((String) -> Void)? = nil

    @AppStorage(SettingsService.PrefKey.appLanguage) private var appLanguageRaw = AppLanguage.system.rawValue
    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false

    private var wa: L10n.WhatsApp { L10n(language: AppLanguage(rawValue: appLanguageRaw) ?? .system).whatsapp }
    private var accentText: Color { WhatsAppConnectView.accentText(for: colorScheme) }

    var body: some View {
        HStack(spacing: 10) {
            SolarIcon(name: .userCircle, size: 26)
                .foregroundStyle(accentText)
            VStack(alignment: .leading, spacing: 2) {
                Text(contact.displayName)
                    .font(.googleSans(size: 12.5, weight: .semibold))
                if let phone = contact.resolvedPhone {
                    Text(phone)
                        .font(.googleSans(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 6)
            if let phone = contact.resolvedPhone {
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(phone, forType: .string)
                } label: {
                    SolarIcon(name: .clipboardCopy, size: 13)
                        .foregroundStyle(.secondary)
                        .frame(width: 26, height: 26)
                }
                .buttonStyle(.plain)
                .help(wa.copyPhone)

                if let onStartChat {
                    Button(wa.chat) { onStartChat(phone) }
                        .buttonStyle(LiquidGlassCompactButtonStyle(accent: WhatsAppConnectView.tint))
                }
            }
        }
        .padding(10)
        .whatsAppCard(cornerRadius: 12, isHovered: isHovered)
        .onHover { isHovered = $0 }
    }
}

/// Location / Live Location card with coordinates and "Open in Maps" link.
struct WhatsAppLocationCardView: View {
    let location: WhatsAppLocation

    @AppStorage(SettingsService.PrefKey.appLanguage) private var appLanguageRaw = AppLanguage.system.rawValue
    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false

    private var wa: L10n.WhatsApp { L10n(language: AppLanguage(rawValue: appLanguageRaw) ?? .system).whatsapp }
    private var accentText: Color { WhatsAppConnectView.accentText(for: colorScheme) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: location.isLive == true ? "location.circle.fill" : "mappin.and.ellipse")
                    .font(.googleSans(size: 13, weight: .semibold))
                    .foregroundStyle(location.isLive == true ? accentText : .red)
                Text(location.isLive == true ? wa.liveLocation : (location.name ?? wa.location))
                    .font(.googleSans(size: 12.5, weight: .semibold))
            }
            if let address = location.address, !address.isEmpty {
                Text(address)
                    .font(.googleSans(size: 11.5))
                    .foregroundStyle(.secondary)
            }
            Text(location.coordinateSummary)
                .font(.googleSans(size: 10.5).monospaced())
                .foregroundStyle(.secondary)
            if let mapsURL = location.mapsURL {
                Link(destination: mapsURL) {
                    HStack(spacing: 4) {
                        Image(systemName: "map")
                        Text(wa.openInMaps)
                    }
                    .font(.googleSans(size: 11.5, weight: .semibold))
                }
                .foregroundStyle(accentText)
            }
        }
        .padding(10)
        .whatsAppCard(cornerRadius: 12, isHovered: isHovered)
        .onHover { isHovered = $0 }
    }
}

// MARK: - Polls Creator (matches PollCreationView.swift gold standard)

struct WhatsAppPollCreatorView: View {
    @Bindable var store: WhatsAppStore
    var onClose: (() -> Void)? = nil

    @AppStorage(SettingsService.PrefKey.appLanguage) private var appLanguageRaw = AppLanguage.system.rawValue
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss

    @State private var question = ""
    @State private var options: [String] = ["", ""]
    @State private var allowMultiple = false
    @FocusState private var focusedField: Field?

    private enum Field: Hashable {
        case question
        case option(Int)
    }

    private var l10n: L10n { L10n(language: AppLanguage(rawValue: appLanguageRaw) ?? .system) }
    private var wa: L10n.WhatsApp { l10n.whatsapp }
    private var accentText: Color { WhatsAppConnectView.accentText(for: colorScheme) }

    private func close() {
        if let onClose { onClose() } else { dismiss() }
    }

    private var validOptions: [String] {
        options.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    private var canSend: Bool {
        !question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && validOptions.count >= 2
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                SolarIcon(name: .layersMinimalistic, size: 20)
                    .foregroundStyle(accentText)
                Text(wa.createPoll)
                    .font(.googleSans(size: 16, weight: .bold))
                Spacer()
                CloseCircleButton(size: 28, iconSize: 11, accessibilityLabelText: l10n.common.close, action: close)
                    .keyboardShortcut(.cancelAction)
            }

            pollField(wa.pollQuestion, text: $question, field: .question)

            ScrollViewReader { proxy in
                CustomScrollView {
                    VStack(spacing: 8) {
                        ForEach(options.indices, id: \.self) { index in
                            HStack(spacing: 6) {
                                pollField(wa.pollOption(index + 1), text: $options[index], field: .option(index))
                                if options.count > 2 {
                                    CloseCircleButton(size: 24, iconSize: 10, accessibilityLabelText: l10n.common.close) {
                                        focusedField = nil
                                        options.remove(at: index)
                                    }
                                }
                            }
                            .id(index)
                        }
                    }
                }
                .onChange(of: options.count) { oldCount, newCount in
                    if newCount > oldCount {
                        proxy.scrollTo(newCount - 1, anchor: .bottom)
                    }
                }
            }
            .frame(height: min(CGFloat(options.count) * 36 + CGFloat(max(0, options.count - 1)) * 8, 212))

            if options.count < 12 {
                Button {
                    options.append("")
                    focusedField = .option(options.count - 1)
                } label: {
                    HStack(spacing: 6) {
                        SolarIcon(name: .addCircle, size: 15)
                        Text(wa.addOption)
                    }
                    .font(.googleSans(size: 12, weight: .semibold))
                    .foregroundStyle(accentText)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .liquidGlassPill(accent: WhatsAppConnectView.tint)
                }
                .buttonStyle(.plain)
            }

            Toggle(wa.allowMultiple, isOn: $allowMultiple)
                .font(.googleSans(size: 12.5))
                .tint(WhatsAppConnectView.tint)

            Button {
                let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
                store.submitPoll(question: q, options: validOptions, selectableCount: allowMultiple ? 0 : 1)
                close()
            } label: {
                HStack {
                    Spacer()
                    Text(wa.sendPoll)
                    Spacer()
                }
            }
            .buttonStyle(LiquidGlassPrimaryButtonStyle(accent: WhatsAppConnectView.tint, cornerRadius: 12))
            .opacity(canSend ? 1 : 0.5)
            .disabled(!canSend)
        }
        .padding(16)
        .frame(width: 320)
        .liquidGlassSurface(cornerRadius: 14, shadowRadius: 0, shadowY: 0)
        .onAppear { focusedField = .question }
    }

    private func pollField(_ placeholder: String, text: Binding<String>, field: Field) -> some View {
        TextField(placeholder, text: text)
            .textFieldStyle(.plain)
            .font(.googleSans(size: 13))
            .focused($focusedField, equals: field)
            .padding(.horizontal, 12)
            .liquidGlassSingleLineInput(cornerRadius: 18, isFocused: focusedField == field, accent: WhatsAppConnectView.tint)
    }
}

// MARK: - Disappearing Timer Picker

struct WhatsAppDisappearingTimerPicker: View {
    let title: String
    let seconds: Int
    let onChange: (Int) -> Void

    @AppStorage(SettingsService.PrefKey.appLanguage) private var appLanguageRaw = AppLanguage.system.rawValue
    @Environment(\.colorScheme) private var colorScheme

    private var wa: L10n.WhatsApp { L10n(language: AppLanguage(rawValue: appLanguageRaw) ?? .system).whatsapp }

    var body: some View {
        HStack(spacing: 10) {
            Text(title)
                .font(.googleSans(size: 12.5, weight: .medium))
                .foregroundStyle(.primary)
            Spacer(minLength: 8)
            SettingsMenuPill(
                options: WhatsAppDisappearingTimer.allCases.map { ($0, $0.localizedTitle(wa)) },
                selection: WhatsAppDisappearingTimer.closest(to: seconds),
                accent: WhatsAppConnectView.accentText(for: colorScheme)
            ) { timer in
                onChange(timer.rawValue)
            }
        }
    }
}

// MARK: - Group Safety & Admin Controls

struct WhatsAppGroupSafetyView: View {
    @Bindable var store: WhatsAppStore
    let groupId: String

    @AppStorage(SettingsService.PrefKey.appLanguage) private var appLanguageRaw = AppLanguage.system.rawValue
    @Environment(\.colorScheme) private var colorScheme

    @State private var topicDraft = ""
    @State private var joinCodeInput = ""
    @State private var announceOnly = false
    @State private var lockedInfo = false
    @State private var joinApproval = false
    @State private var memberAddMode = "all_member_add"
    @FocusState private var focusedField: Field?

    private enum Field: Hashable { case topic, joinCode }

    private var wa: L10n.WhatsApp { L10n(language: AppLanguage(rawValue: appLanguageRaw) ?? .system).whatsapp }
    private var accentText: Color { WhatsAppConnectView.accentText(for: colorScheme) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Topic
            VStack(alignment: .leading, spacing: 8) {
                Text(wa.groupTopic)
                    .font(.googleSans(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    TextField(wa.updateTopicPlaceholder, text: $topicDraft)
                        .textFieldStyle(.plain)
                        .font(.googleSans(size: 12))
                        .focused($focusedField, equals: .topic)
                        .padding(.horizontal, 10)
                        .liquidGlassSingleLineInput(cornerRadius: 12, isFocused: focusedField == .topic, accent: WhatsAppConnectView.tint)
                    Button(L10n(language: AppLanguage(rawValue: appLanguageRaw) ?? .system).common.save) {
                        Task { await store.updateGroupTopic(groupId: groupId, topic: topicDraft) }
                    }
                    .buttonStyle(LiquidGlassCompactButtonStyle(accent: WhatsAppConnectView.tint))
                }
            }
            .padding(11)
            .whatsAppCard(cornerRadius: 12)

            // Safety Toggles
            VStack(alignment: .leading, spacing: 8) {
                Toggle(wa.announceOnly, isOn: $announceOnly)
                Toggle(wa.lockedInfo, isOn: $lockedInfo)
                Toggle(wa.joinApproval, isOn: $joinApproval)
                SettingsRowDivider()
                HStack(spacing: 8) {
                    Text(wa.whoCanAddMembers)
                        .font(.googleSans(size: 12, weight: .medium))
                    Spacer(minLength: 4)
                    SettingsMenuPill(
                        options: [("all_member_add", wa.allMembers), ("admin_add", wa.adminsOnly)],
                        selection: memberAddMode,
                        accent: accentText
                    ) { next in
                        memberAddMode = next
                    }
                }
                Button(wa.applySafety) {
                    Task {
                        await store.updateGroupSettings(
                            groupId: groupId,
                            settings: WhatsAppGroupSettings(
                                announce: announceOnly,
                                locked: lockedInfo,
                                joinApproval: joinApproval,
                                memberAddMode: memberAddMode
                            )
                        )
                    }
                }
                .buttonStyle(LiquidGlassCompactButtonStyle(accent: WhatsAppConnectView.tint))
            }
            .font(.googleSans(size: 12))
            .tint(WhatsAppConnectView.tint)
            .padding(11)
            .whatsAppCard(cornerRadius: 12)

            // Invite Link
            VStack(alignment: .leading, spacing: 8) {
                Text(wa.inviteLink)
                    .font(.googleSans(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                if let link = store.activeInviteLink {
                    HStack(spacing: 6) {
                        Text(link)
                            .font(.googleSans(size: 11).monospaced())
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 4)
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(link, forType: .string)
                        } label: {
                            SolarIcon(name: .clipboardCopy, size: 13)
                        }
                        .buttonStyle(LiquidGlassCompactButtonStyle())
                        .help(L10n(language: AppLanguage(rawValue: appLanguageRaw) ?? .system).common.copy)
                    }
                }
                HStack(spacing: 6) {
                    Button(wa.loadLink) { Task { await store.loadInviteLink(groupId: groupId) } }
                        .buttonStyle(LiquidGlassCompactButtonStyle())
                    Button(wa.revokeReset) { Task { await store.revokeInviteLink(groupId: groupId) } }
                        .buttonStyle(LiquidGlassCompactButtonStyle())
                }
                HStack(spacing: 6) {
                    TextField(wa.joinViaCodePlaceholder, text: $joinCodeInput)
                        .textFieldStyle(.plain)
                        .font(.googleSans(size: 12))
                        .focused($focusedField, equals: .joinCode)
                        .padding(.horizontal, 10)
                        .liquidGlassSingleLineInput(cornerRadius: 12, isFocused: focusedField == .joinCode, accent: WhatsAppConnectView.tint)
                    Button(wa.join) {
                        let code = joinCodeInput
                        joinCodeInput = ""
                        Task { await store.joinGroup(inviteLinkOrCode: code) }
                    }
                    .buttonStyle(LiquidGlassCompactButtonStyle(accent: WhatsAppConnectView.tint))
                }
            }
            .padding(11)
            .whatsAppCard(cornerRadius: 12)

            if !store.activeJoinRequests.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text(wa.pendingJoinRequests(store.activeJoinRequests.count))
                        .font(.googleSans(size: 11.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    ForEach(store.activeJoinRequests) { req in
                        HStack(spacing: 6) {
                            Text(req.resolvedName)
                                .font(.googleSans(size: 12))
                                .lineLimit(1)
                            Spacer()
                            Button(wa.approve) {
                                Task { await store.decideJoinRequest(groupId: groupId, jid: req.jid, approve: true) }
                            }
                            .buttonStyle(LiquidGlassCompactButtonStyle(accent: WhatsAppConnectView.tint))
                            Button(wa.reject) {
                                Task { await store.decideJoinRequest(groupId: groupId, jid: req.jid, approve: false) }
                            }
                            .buttonStyle(LiquidGlassCompactButtonStyle())
                        }
                    }
                }
                .padding(11)
                .whatsAppCard(cornerRadius: 12)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .task(id: groupId) {
            if let s = store.activeGroupSettings {
                announceOnly = s.announce ?? false
                lockedInfo = s.locked ?? false
                joinApproval = s.joinApproval ?? false
                memberAddMode = s.memberAddMode ?? "all_member_add"
            } else {
                announceOnly = false
                lockedInfo = false
                joinApproval = false
                memberAddMode = "all_member_add"
            }
            topicDraft = store.activeWhatsAppThread?.topic ?? ""
            await store.loadJoinRequests(groupId: groupId)
        }
    }
}

// MARK: - Privacy, Blocklist, IsOnWhatsApp Number Lookup

struct WhatsAppPrivacyDirectoryView: View {
    @Bindable var store: WhatsAppStore
    @State private var phoneQuery = ""
    @State private var blockJIDInput = ""
    @FocusState private var focusedField: Field?

    @AppStorage(SettingsService.PrefKey.appLanguage) private var appLanguageRaw = AppLanguage.system.rawValue
    @Environment(\.colorScheme) private var colorScheme

    private enum Field: Hashable { case phone, block }

    private var wa: L10n.WhatsApp { L10n(language: AppLanguage(rawValue: appLanguageRaw) ?? .system).whatsapp }
    private var accentText: Color { WhatsAppConnectView.accentText(for: colorScheme) }

    private var audienceOptions: [(String, String)] {
        [
            ("all", wa.privacyEveryone),
            ("contacts", wa.privacyContacts),
            ("contact_blacklist", wa.privacyContactsExcept),
            ("none", wa.privacyNobody)
        ]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            SettingsCard(title: wa.checkNumberTitle) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        TextField("+14155551234", text: $phoneQuery)
                            .textFieldStyle(.plain)
                            .font(.googleSans(size: 13))
                            .focused($focusedField, equals: .phone)
                            .padding(.horizontal, 12)
                            .liquidGlassSingleLineInput(cornerRadius: 14, isFocused: focusedField == .phone, accent: WhatsAppConnectView.tint)
                        Button(wa.check) {
                            Task { await store.checkNumbers([phoneQuery]) }
                        }
                        .buttonStyle(LiquidGlassCompactButtonStyle(accent: WhatsAppConnectView.tint))
                        .disabled(phoneQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }

                    ForEach(store.numberLookupResults) { result in
                        HStack(spacing: 8) {
                            SolarIcon(name: result.isIn ? .checkCircle : .closeCircle, size: 14)
                                .foregroundStyle(result.isIn ? accentText : .red)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(result.query)
                                    .font(.googleSans(size: 12.5, weight: .medium))
                                Text(result.isIn
                                    ? WhatsAppFormatting.displayIdentity(name: nil, pushName: nil, phone: result.phoneNumber ?? result.query, jid: result.jid ?? "")
                                    : wa.notOnWhatsApp)
                                    .font(.googleSans(size: 11))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
            }

            SettingsCard(title: wa.privacyTitle) {
                privacyPickerRow(title: wa.privacyLastSeen, key: "lastSeen", value: store.privacySettings.lastSeen ?? "contacts", options: audienceOptions)
                SettingsRowDivider()
                privacyPickerRow(title: wa.privacyOnline, key: "online", value: store.privacySettings.online ?? "all", options: [("all", wa.privacyEveryone), ("match_last_seen", wa.privacyMatchLastSeen)])
                SettingsRowDivider()
                privacyPickerRow(title: wa.privacyProfile, key: "profile", value: store.privacySettings.profile ?? "all", options: audienceOptions)
                SettingsRowDivider()
                privacyPickerRow(title: wa.privacyStatus, key: "status", value: store.privacySettings.status ?? "contacts", options: audienceOptions)
                SettingsRowDivider()
                privacyPickerRow(title: wa.privacyReadReceipts, key: "readReceipts", value: store.privacySettings.readReceipts ?? "all", options: [("all", wa.privacyOn), ("none", wa.privacyOff)])
                SettingsRowDivider()
                privacyPickerRow(title: wa.privacyGroupAdd, key: "groupAdd", value: store.privacySettings.groupAdd ?? "all", options: audienceOptions)
                SettingsRowDivider()
                privacyPickerRow(title: wa.privacyCallAdd, key: "callAdd", value: store.privacySettings.callAdd ?? "all", options: [("all", wa.privacyEveryone), ("known", wa.privacyKnownContacts)])
                SettingsRowDivider()
                privacyPickerRow(title: wa.privacyMessages, key: "messages", value: store.privacySettings.messages ?? "all", options: [("all", wa.privacyEveryone), ("contacts", wa.privacyContacts)])
                SettingsRowDivider()
                privacyPickerRow(title: wa.privacyDefense, key: "defense", value: store.privacySettings.defense ?? "off", options: [("off", wa.privacyOff), ("on_standard", wa.privacyStandard)])
                SettingsRowDivider()
                privacyPickerRow(title: wa.privacyStickers, key: "stickers", value: store.privacySettings.stickers ?? "contacts", options: audienceOptions)
            }

            SettingsCard(title: wa.blocklistTitle(store.blocklist.count)) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        TextField(wa.blocklistPlaceholder, text: $blockJIDInput)
                            .textFieldStyle(.plain)
                            .font(.googleSans(size: 13))
                            .focused($focusedField, equals: .block)
                            .padding(.horizontal, 12)
                            .liquidGlassSingleLineInput(cornerRadius: 14, isFocused: focusedField == .block, accent: WhatsAppConnectView.tint)
                        Button(wa.block) {
                            let target = WhatsAppFormatting.normalizedBlocklistJID(blockJIDInput)
                            blockJIDInput = ""
                            Task { await store.updateBlocklist(jid: target, block: true) }
                        }
                        .buttonStyle(LiquidGlassCompactButtonStyle())
                        .disabled(blockJIDInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }

                    ForEach(store.blocklist, id: \.self) { jid in
                        HStack {
                            WhatsAppIdentityFallbackLabel(store: store, jid: jid)
                            Spacer()
                            Button(wa.unblock) {
                                Task { await store.updateBlocklist(jid: jid, block: false) }
                            }
                            .buttonStyle(.plain)
                            .font(.googleSans(size: 12, weight: .semibold))
                            .foregroundStyle(.red)
                        }
                        .padding(.vertical, 2)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
            }
        }
    }

    private func privacyPickerRow(
        title: String,
        key: String,
        value: String,
        options: [(String, String)]
    ) -> some View {
        SettingsRow(title: title) {
            SettingsMenuPill(
                options: options,
                selection: value,
                accent: accentText
            ) { next in
                Task { await store.savePrivacy(key: key, value: next) }
            }
        }
    }
}

/// Resolves raw `@lid` or JIDs into a friendly name/phone fallback asynchronously.
struct WhatsAppIdentityFallbackLabel: View {
    @Bindable var store: WhatsAppStore
    let jid: String
    @State private var resolved: WhatsAppResolvedIdentity?

    var body: some View {
        Text(
            WhatsAppFormatting.displayIdentity(
                name: nil,
                pushName: nil,
                phone: resolved?.phone,
                jid: resolved?.jid ?? jid,
                lid: resolved?.lid ?? (jid.hasSuffix("@lid") ? jid : nil)
            )
        )
        .font(.googleSans(size: 12))
        .task(id: jid) {
            if WhatsAppFormatting.isRawJID(jid) {
                resolved = await store.resolveIdentity(jid: jid)
            }
        }
    }
}
