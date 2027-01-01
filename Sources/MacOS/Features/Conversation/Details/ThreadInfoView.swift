import SwiftUI

struct ThreadInfoView: View {
    @Bindable var store: WorkspaceStore
    var onCustomizeEmoji: () -> Void = {}
    var onCustomizeNicknames: (ThreadParticipant?) -> Void = { _ in }
    var onOpenZaloProfile: ((String, String, ZaloAPI) -> Void)? = nil
    @State private var library: SharedTab?
    @State private var showSearchPage = false
    @State private var zaloSubpage: ZaloToolPage?
    @State private var zaloProfileThread: String?
    @State private var showZaloBatchForward = false

    @State var expandedSections: Set<InfoSection> = []
    @State private var hoveredSection: InfoSection?

    enum InfoSection: String, CaseIterable, Identifiable {
        case chatInfo
        case members
        case manage
        case mediaAndFiles
        case privacyAndSupport

        var id: String { rawValue }

        func title(_ l10n: L10n) -> String {
            switch self {
            case .chatInfo: l10n.infoChatSection
            case .members: l10n.membersSection
            case .manage: l10n.manageSection
            case .mediaAndFiles: l10n.mediaSection
            case .privacyAndSupport: l10n.privacySection
            }
        }
    }

    private static let rowIconSize: CGFloat = 16

    @State private var renameText: String = ""
    @State private var isRenaming = false
    @State private var memberToRemove: ThreadParticipant?

    /// Admin actions are only offered when Messenger has confirmed the
    /// current user is an admin of this group (is_admin reported via sync).
    private var canManageMembers: Bool {
        store.threadParticipants.first(where: { $0.isSelf })?.isAdmin == true
    }

    private var isPendingMessageRequest: Bool {
        store.activeThread?.folder == "pending"
    }

    private var accent: Color {
        store.accentTheme.color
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

    var body: some View {
        ZStack {
            info.opacity((library == nil && !showSearchPage && zaloSubpage == nil) ? 1 : 0)
                .allowsHitTesting(library == nil && !showSearchPage && zaloSubpage == nil)
                .accessibilityHidden(library != nil || showSearchPage || zaloSubpage != nil)
            if let library {
                SharedLibrary(store: store, tab: library) { self.library = nil }
            } else if showSearchPage, let threadID = store.selectedThreadID {
                InThreadSearchView(store: store, threadID: threadID) {
                    showSearchPage = false
                    store.threadInfoSearchRequestID = nil
                }
            } else if let zaloSubpage, let threadID = store.selectedThreadID {
                ZaloInfoSubpage(store: store, threadID: threadID, page: zaloSubpage) {
                    self.zaloSubpage = nil
                }
            }
        }
        .sheet(isPresented: $showZaloBatchForward) {
            if let zalo = store.zaloSession, let threadID = store.selectedThreadID {
                ZaloBatchForwardView(store: zalo, threadID: threadID)
            }
        }
        .sheet(isPresented: Binding(get: { zaloProfileThread != nil }, set: { if !$0 { zaloProfileThread = nil } })) {
            if let threadID = zaloProfileThread, let api = store.zaloSession?.api {
                ZaloProfileView(threadID: threadID, fallbackName: title, api: api) {
                    zaloProfileThread = nil
                }
            }
        }
        .onAppear {
            if store.threadInfoSearchRequestID != nil {
                library = nil
                zaloSubpage = nil
                showSearchPage = true
            }
        }
        .onChange(of: store.threadInfoSearchRequestID) { _, newValue in
            if newValue != nil {
                library = nil
                zaloSubpage = nil
                showSearchPage = true
            }
        }
        .onChange(of: store.selectedThreadID) { _, _ in
            library = nil
            zaloSubpage = nil
            showSearchPage = false
            store.threadInfoSearchRequestID = nil
        }
    }

    private var info: some View {
        CustomScrollView {
            VStack(spacing: 22) {
                // Top Profile Header
                VStack(spacing: 8) {
                    ConversationAvatarView(urlString: avatarURL, title: title, members: store.activeThread?.avatarMembers, size: 82, memberCount: store.activeThread?.memberCount)
                        .shadow(color: Color.black.opacity(0.18), radius: 10, y: 4)

                    VStack(spacing: 2) {
                        Text(title)
                            .font(.googleSans(size: 18, weight: .bold))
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
                HStack(spacing: 4) {
                    if store.activeProviderID == .zalo, let threadID = store.selectedThreadID, threadID.hasPrefix("u-") {
                        quickActionButton(icon: .userCircle, label: store.l10n.threadInfo.zaloProfile) {
                            if let onOpenZaloProfile, let api = store.zaloSession?.api {
                                onOpenZaloProfile(threadID, title, api)
                            } else {
                                zaloProfileThread = threadID
                            }
                        }
                    }
                    if let href = store.activeHeader?.href,
                       store.conversationURL(for: href) != nil {
                        quickActionButton(
                            icon: .userCircle,
                            label: store.l10n.profileButton
                        ) {
                            if let url = store.conversationURL(for: href) {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(url.absoluteString, forType: .string)
                            }
                        }
                    }

                    quickActionButton(
                        icon: store.activeThread?.isMuted == true ? .bellOff : .bell,
                        label: store.activeThread?.isMuted == true ? store.l10n.unmuteButton : store.l10n.muteButton,
                        selected: store.activeThread?.isMuted == true
                    ) {
                        store.toggleMuteActiveThread()
                    }

                    quickActionButton(
                        icon: .magnifier,
                        label: store.l10n.search
                    ) {
                        library = nil
                        zaloSubpage = nil
                        showSearchPage = true
                        store.threadInfoSearchRequestID = UUID()
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 4)

                Divider().padding(.horizontal, 20)

                // Collapsible Accordion Sections
                VStack(spacing: 2) {
                    ForEach(InfoSection.allCases.filter {
                        ($0 != .members || store.activeThreadIsGroup) &&
                        ($0 != .manage || store.activeProviderID == .zalo || store.capabilities.contains(.conversationManagement) || isPendingMessageRequest || (store.activeThreadIsGroup && store.capabilities.contains(.groupManagement)))
                    }) { section in
                        accordionSection(section)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 16)
            }
        }
    }

    private func quickActionButton(icon: SolarIconName, label: String, selected: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 8) {
                SolarIcon(name: icon, size: 16)
                    .foregroundStyle(selected ? accent : .primary)
                    .frame(width: 38, height: 38)
                    .liquidGlassPill(selected: selected, accent: accent)
                Text(label)
                    .font(.googleSans(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, minHeight: 28, alignment: .top)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func accordionSection(_ section: InfoSection) -> some View {
        let isExpanded = expandedSections.contains(section)
        return VStack(alignment: .leading, spacing: 2) {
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
                    Image(systemName: "chevron.down")
                        .font(.system(size: 12, weight: .semibold))
                        .rotationEffect(.degrees(isExpanded ? 180 : 0))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 10)
                .frame(height: 44)
                .background {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Color.primary.opacity(hoveredSection == section ? 0.06 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovering in
                if hovering { hoveredSection = section }
                else if hoveredSection == section { hoveredSection = nil }
            }
            .zIndex(1)

            if isExpanded {
                sectionContent(section)

                    .transition(.opacity)
                    .zIndex(0)
            }
        }
    }

    @ViewBuilder
    private func sectionContent(_ section: InfoSection) -> some View {
        switch section {
        case .chatInfo:
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 10) {
                    SolarIcon(name: isE2EE ? .shieldLock : .chatRound, size: Self.rowIconSize)
                        .foregroundStyle(accent)
                    Text(isE2EE ? "Đoạn chat được mã hóa đầu cuối" : store.activeProviderTitle)
                        .font(.googleSans(size: 12, weight: .regular))
                        .foregroundStyle(.secondary)
                }
                .modifier(InfoRow())
                if let tid = store.selectedThreadID ?? store.activeHeader?.threadId {
                    Text("ID: \(tid)")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.tertiary).modifier(InfoRow())
                }
                if store.activeProviderID == .zalo, store.selectedThreadID != nil {
                    if store.zaloSession != nil {
                        zaloToolRow(icon: .pin, title: store.l10n.threadInfo.savedMessages) {
                            zaloSubpage = .savedMessages
                        }
                    }
                    if store.zaloSession?.api != nil {
                        zaloToolRow(icon: .layersMinimalistic, title: store.l10n.threadInfo.conversationCategory) {
                            zaloSubpage = .category
                        }
                    }
                }
            }

        case .mediaAndFiles:
            VStack(spacing: 2) {
                ForEach(SharedTab.allCases, id: \.self) { tab in
                    Button {
                        zaloSubpage = nil
                        library = tab
                    } label: {
                        HStack(spacing: 10) {
                            SolarIcon(name: tab.solarIcon, size: Self.rowIconSize)
                            Text(tab.rawValue)
                        }
                        .font(.googleSans(size: 13, weight: .medium))
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }.buttonStyle(InfoButtonStyle())
                }
            }

        case .members:
            membersSectionContent

        case .manage:
            VStack(alignment: .leading, spacing: 2) {
                if store.activeProviderID == .whatsapp,
                   let wa = store.session as? WhatsAppStore,
                   let threadID = store.selectedThreadID {
                    WhatsAppDisappearingTimerPicker(
                        title: store.l10n.whatsapp.disappearingMessages,
                        seconds: wa.activeEphemeralSeconds
                    ) { next in
                        Task { await wa.updateDisappearingTimer(threadId: threadID, seconds: next) }
                    }
                    .padding(.leading, 18)
                    .padding(.trailing, 10)
                    .padding(.vertical, 8)

                    if store.activeThreadIsGroup {
                        WhatsAppGroupSafetyView(store: wa, groupId: threadID)
                    }
                }
                if store.activeProviderID == .zalo, store.selectedThreadID != nil {
                    if store.zaloSession != nil {
                        zaloToolRow(icon: .paintBrush, title: store.l10n.threadInfo.chatWallpaper) {
                            zaloSubpage = .wallpaper
                        }
                        zaloToolRow(icon: .arrowToTopRight, title: store.l10n.threadInfo.batchForward) {
                            showZaloBatchForward = true
                        }
                    }
                    if store.zaloSession?.api != nil {
                        zaloToolRow(icon: .letter, title: store.l10n.threadInfo.scheduledMessages) {
                            zaloSubpage = .scheduledMessages
                        }
                        zaloToolRow(icon: .bell, title: store.l10n.threadInfo.reminders) {
                            zaloSubpage = .reminders
                        }
                        zaloToolRow(icon: .checkCircle, title: store.l10n.threadInfo.localReminders) {
                            zaloSubpage = .localReminders
                        }
                    }
                }
                if store.activeProviderID == .messenger {
                    Button(action: onCustomizeEmoji) {
                        HStack(spacing: 10) {
                            SolarIcon(name: .smileCircle, size: Self.rowIconSize)
                            Text(store.l10n.threadInfo.changeEmoji)
                                .font(.googleSans(size: 12, weight: .medium))
                        }
                        .foregroundStyle(.secondary)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(InfoButtonStyle())
                }
                if store.activeProviderID == .messenger && !store.activeThreadIsGroup {
                    Button { onCustomizeNicknames(nil) } label: {
                        HStack(spacing: 10) {
                            SolarIcon(name: .penNewSquare, size: Self.rowIconSize)
                            Text(store.l10n.threadInfo.editNicknames)
                                .font(.googleSans(size: 12, weight: .medium))
                        }
                        .foregroundStyle(accent)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(InfoButtonStyle())
                }
                if store.activeThreadIsGroup {
                    if isRenaming {
                        HStack(spacing: 6) {
                            TextField(store.l10n.renameThreadLabel, text: $renameText)
                                .textFieldStyle(.roundedBorder)
                                .font(.googleSans(size: 12))
                            Button(store.l10n.saveLabel) {
                                store.renameActiveThread(renameText)
                                isRenaming = false
                            }
                            .font(.googleSans(size: 12, weight: .semibold))
                            .buttonStyle(.plain)
                            .foregroundStyle(accent)
                            .disabled(renameText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || store.isThreadActionRunning)
                        }
                    } else {
                        Button {
                            renameText = title
                            isRenaming = true
                        } label: {
                            HStack(spacing: 10) {
                                SolarIcon(name: .penNewSquare, size: Self.rowIconSize)
                                Text(store.l10n.renameThreadLabel)
                                    .font(.googleSans(size: 12, weight: .medium))
                            }
                            .foregroundStyle(accent)
                        }
                        .buttonStyle(InfoButtonStyle())
                    }
                }
                if isPendingMessageRequest {
                    Button {
                        store.acceptActiveMessageRequest()
                    } label: {
                        HStack(spacing: 10) {
                            SolarIcon(name: .inboxIn, size: Self.rowIconSize)
                            Text(store.l10n.acceptRequestLabel)
                                .font(.googleSans(size: 12, weight: .medium))
                        }
                        .foregroundStyle(accent)
                    }
                    .buttonStyle(InfoButtonStyle())
                    .disabled(store.isThreadActionRunning)
                }
                if store.capabilities.contains(.conversationManagement) {
                Button {
                    store.archiveActiveThread()
                } label: {
                    HStack(spacing: 10) {
                        SolarIcon(name: .inboxArchive, size: Self.rowIconSize)
                        Text(store.l10n.archiveThreadLabel)
                            .font(.googleSans(size: 12, weight: .medium))
                    }
                    .foregroundStyle(.secondary)
                }
                .buttonStyle(InfoButtonStyle())
                .disabled(store.isThreadActionRunning)
                }

                if let error = store.threadActionErrorMessage {
                    Text(error)
                        .font(.googleSans(size: 11, weight: .medium))
                        .foregroundStyle(.red)
                        .lineLimit(3)
                }
            }

        case .privacyAndSupport:
            VStack(alignment: .leading, spacing: 2) {
                if store.activeProviderID == .messenger {
                    Button {
                        store.openRestoreMessagesSheet()
                    } label: {
                        HStack(spacing: 10) {
                            SolarIcon(name: .shieldLock, size: Self.rowIconSize)
                            Text(store.l10n.restoreEncrypted)
                                .font(.googleSans(size: 12, weight: .medium))
                        }
                        .foregroundStyle(accent)
                    }
                    .buttonStyle(InfoButtonStyle())
                }

                if store.activeProviderID == .zalo,
                   let zalo = store.zaloSession,
                   let threadID = store.selectedThreadID {
                    let isHidden = zalo.hiddenThreadsUnlocked && zalo.hiddenZaloThreads.contains(where: { $0.id == threadID })
                    zaloToolRow(
                        icon: isHidden ? .eye : .eyeOff,
                        title: isHidden
                            ? store.l10n.threadInfo.unhideChat
                            : store.l10n.threadInfo.hideChatLocally
                    ) {
                        let nextHidden = !zalo.hiddenZaloThreads.contains(where: { $0.id == threadID })
                        Task { await zalo.setThreadHidden(threadID, hidden: nextHidden) }
                    }
                }

                Button {
                    store.forceSync()
                } label: {
                    HStack(spacing: 10) {
                        SolarIcon(name: .refresh, size: Self.rowIconSize)
                        Text(store.l10n.resyncChat)
                            .font(.googleSans(size: 12, weight: .medium))
                    }
                    .foregroundStyle(.secondary)
                }
                .buttonStyle(InfoButtonStyle())
            }
        }
    }

    // MARK: - Members (group threads)

    private var membersSectionContent: some View {
        VStack(alignment: .leading, spacing: 2) {
            if store.isThreadParticipantsLoading && store.threadParticipants.isEmpty {
                ProgressView()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if store.threadParticipants.isEmpty && !store.isThreadParticipantsLoading && store.participantActionErrorMessage == nil {
                Text(store.l10n.noMembersLabel)
                    .font(.googleSans(size: 11.5))
                    .foregroundStyle(.secondary)
            }
            ForEach(store.threadParticipants) { participant in
                HStack(spacing: 8) {
                    if participant.isSelf {
                        CachedAvatarView(
                            urlString: participant.avatarURL.isEmpty ? nil : participant.avatarURL,
                            title: participant.primaryName,
                            size: 36
                        )
                    } else {
                        Button {
                            store.openDirectChat(
                                userID: participant.contactID,
                                name: participant.primaryName,
                                avatarURL: participant.avatarURL.isEmpty ? nil : participant.avatarURL
                            )
                        } label: {
                            CachedAvatarView(
                                urlString: participant.avatarURL.isEmpty ? nil : participant.avatarURL,
                                title: participant.primaryName,
                                size: 36
                            )
                        }
                        .buttonStyle(.plain)
                        .help(participant.primaryName)
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 3) {
                            Text(participant.primaryName).font(.googleSans(size: 12, weight: .medium)).lineLimit(1)
                            if participant.isSelf { memberBadge(store.l10n.selfBadgeLabel).fixedSize() }
                            if participant.isAdmin == true { memberBadge(store.l10n.adminBadgeLabel).fixedSize() }
                        }
                        if !participant.nickname.isEmpty && participant.nickname != participant.primaryName {
                            Text(participant.nickname).font(.googleSans(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }.help(participant.primaryName)
                    Spacer(minLength: 0)
                    if canManageMembers && !participant.isSelf {
                        Menu {
                            Button(participant.isAdmin == true ? store.l10n.demoteAdminLabel : store.l10n.promoteAdminLabel) {
                                store.updateThreadParticipantAdmin(participant.contactID, isAdmin: participant.isAdmin != true)
                            }
                            Button(store.l10n.removeMemberLabel, role: .destructive) { memberToRemove = participant }
                        } label: { SolarIcon(name: .menuDots, size: Self.rowIconSize).foregroundStyle(.secondary) }
                        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                        .disabled(store.isThreadActionRunning)
                    }
                    if canEdit(participant) {
                        Button { onCustomizeNicknames(participant) } label: {
                            SolarIcon(name: .penNewSquare, size: Self.rowIconSize).foregroundStyle(accent).frame(width: 28,height: 36).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(store.activeProviderID == .zalo ? store.l10n.threadInfo.editContactAlias : store.l10n.threadInfo.editNickname)
                    }
                }.modifier(InfoRow())
            }

            if store.threadParticipants.first?.partial == true {
                Text(store.l10n.threadInfo.partialMembers).font(.caption).foregroundStyle(.secondary)
            }
            if store.activeProviderID == .zalo,
               store.zaloSession?.api != nil, store.selectedThreadID != nil {
                zaloToolRow(icon: .link, title: store.l10n.threadInfo.zaloGroupTools) {
                    zaloSubpage = .groupTools
                }
            }
            if let error = store.participantActionErrorMessage {
                Text(error)
                    .font(.googleSans(size: 11, weight: .medium))
                    .foregroundStyle(.red)
                    .lineLimit(3)
            }
        }
        .onAppear {
            store.loadThreadParticipants()
        }
        .confirmationDialog(
            store.l10n.removeMemberConfirmTitle,
            isPresented: Binding(get: { memberToRemove != nil }, set: { if !$0 { memberToRemove = nil } }),
            titleVisibility: .visible
        ) {
            if let target = memberToRemove {
                Button(String(format: store.l10n.removeMemberConfirmMessage, target.displayName), role: .destructive) {
                    store.removeThreadParticipant(target.contactID)
                    memberToRemove = nil
                }
                Button(store.l10n.cancel, role: .cancel) {
                    memberToRemove = nil
                }
            }
        }
    }

    private func canEdit(_ member: ThreadParticipant) -> Bool {
        guard store.recoveryState == .online else { return false }
        switch store.activeProviderID {
        case .messenger:
            return !isE2EE && store.historyConnectionStatus == "connected" &&
                store.threadParticipants.count > 1 && store.threadParticipants.contains(where: { $0.isSelf })
        case .zalo: return member.canEditNickname == true && !member.isSelf
        case .instagram, .telegram, .whatsapp: return false
        }
    }

    private func zaloToolRow(icon: SolarIconName, title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                SolarIcon(name: icon, size: Self.rowIconSize)
                Text(title)
                    .font(.googleSans(size: 12.5, weight: .medium))
            }
            .foregroundStyle(.primary)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(InfoButtonStyle())
    }

    private func memberBadge(_ text: String) -> some View {
        Text(text)
            .font(.googleSans(size: 9.5, weight: .semibold))
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(Capsule().fill(accent.opacity(0.14)))
            .foregroundStyle(accent)
    }
}

private struct InfoRow: ViewModifier {
    @State private var hovered = false

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 18).padding(.trailing, 10)
            .frame(height: 44)
            .background(Color.primary.opacity(hovered ? 0.06 : 0), in: RoundedRectangle(cornerRadius: 9))
            .contentShape(Rectangle())
            .onHover { hovered = $0 }
    }
}

private struct InfoButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .modifier(InfoRow())
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}
