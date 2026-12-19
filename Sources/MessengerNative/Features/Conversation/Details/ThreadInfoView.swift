import SwiftUI

struct ThreadInfoView: View {
    @Bindable var store: WorkspaceStore
    var onCustomizeEmoji: () -> Void = {}
    var onCustomizeNicknames: () -> Void = {}

    @State private var expandedSections: Set<InfoSection> = []
    @State private var hoveredSection: InfoSection?

    private enum InfoSection: String, CaseIterable, Identifiable {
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

    private var sharedImages: [MessageAttachment] {
        store.activeMessages.flatMap { $0.attachments.filter { $0.kind == "image" } }
    }

    private var sharedLinks: [MessageAttachment] {
        store.activeMessages.flatMap { $0.attachments.filter { $0.kind == "link" } }
    }

    var body: some View {
        CustomScrollView {
            VStack(spacing: 22) {
                // Top Profile Header
                VStack(spacing: 8) {
                    ConversationAvatarView(urlString: avatarURL, title: title, members: store.activeThread?.avatarMembers, size: 82)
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
                    quickActionButton(
                        icon: .userCircle,
                        label: store.l10n.profileButton
                    ) {
                        if let href = store.activeHeader?.href,
                           let url = store.conversationURL(for: href) {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(url.absoluteString, forType: .string)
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
                        store.showQuickSwitcher = true
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 4)

                Divider().padding(.horizontal, 20)

                // 4 Collapsible Accordion Sections
                VStack(spacing: 2) {
                    ForEach(InfoSection.allCases.filter { ($0 != .members || store.activeThreadIsGroup) && ($0 != .manage || store.capabilities.contains(.conversationManagement) || isPendingMessageRequest || (store.activeThreadIsGroup && store.capabilities.contains(.groupManagement))) }) { section in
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
                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 12)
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
                    .padding(.horizontal, 10)
                    .padding(.bottom, 10)
                    .transition(.opacity)
                    .zIndex(0)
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
                    Text(isE2EE ? "Đoạn chat được mã hóa đầu cuối" : store.activeProviderTitle)
                        .font(.googleSans(size: 12, weight: .regular))
                        .foregroundStyle(.secondary)
                }
                if let tid = store.selectedThreadID ?? store.activeHeader?.threadId {
                    Text("ID: \(tid)")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.tertiary)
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

        case .members:
            membersSectionContent

        case .manage:
            VStack(alignment: .leading, spacing: 10) {
                if store.activeProviderID == .messenger {
                    Button(action: onCustomizeEmoji) {
                        HStack(spacing: 8) {
                            Text(QuickChatEmoji.resolve(store.activeHeader?.customEmoji))
                                .font(.system(size: 15))
                            Text(store.l10n.text("Thay đổi biểu tượng cảm xúc", "Change emoji"))
                                .font(.googleSans(size: 12, weight: .medium))
                                .foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                if store.activeProviderID == .messenger {
                    Button(action: onCustomizeNicknames) {
                        Label {
                            Text(store.l10n.text("Chỉnh sửa biệt danh", "Edit nicknames"))
                        } icon: {
                            SolarIcon(name: .penNewSquare, size: 14)
                        }
                        .font(.googleSans(size: 12, weight: .medium))
                        .foregroundStyle(accent)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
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
                            Label {
                                Text(store.l10n.renameThreadLabel)
                            } icon: {
                                SolarIcon(name: .penNewSquare, size: 14)
                            }
                                .font(.googleSans(size: 12, weight: .medium))
                                .foregroundStyle(accent)
                        }
                        .buttonStyle(.plain)
                    }
                }
                if isPendingMessageRequest {
                    Button {
                        store.acceptActiveMessageRequest()
                    } label: {
                        Label {
                            Text(store.l10n.acceptRequestLabel)
                        } icon: {
                            SolarIcon(name: .inboxIn, size: 14)
                        }
                            .font(.googleSans(size: 12, weight: .medium))
                            .foregroundStyle(accent)
                    }
                    .buttonStyle(.plain)
                    .disabled(store.isThreadActionRunning)
                }
                if store.capabilities.contains(.conversationManagement) {
                Button {
                    store.archiveActiveThread()
                } label: {
                    Label {
                        Text(store.l10n.archiveThreadLabel)
                    } icon: {
                        SolarIcon(name: .inboxArchive, size: 14)
                    }
                        .font(.googleSans(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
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
            VStack(alignment: .leading, spacing: 8) {
                if store.activeProviderID == .messenger {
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
                }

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

    // MARK: - Members (group threads)

    private var membersSectionContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            if store.isThreadParticipantsLoading && store.threadParticipants.isEmpty {
                ProgressView()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if store.threadParticipants.isEmpty && !store.isThreadParticipantsLoading {
                Text(store.l10n.noMembersLabel)
                    .font(.googleSans(size: 11.5))
                    .foregroundStyle(.secondary)
            }
            ForEach(store.threadParticipants) { participant in
                HStack(spacing: 8) {
                    CachedAvatarView(
                        urlString: participant.avatarURL.isEmpty ? nil : participant.avatarURL,
                        title: participant.displayName,
                        size: 36
                    )
                    HStack(spacing: 5) {
                        Text(participant.displayName)
                            .font(.googleSans(size: 12, weight: .medium))
                            .lineLimit(1)
                        if participant.isSelf {
                            memberBadge(store.l10n.selfBadgeLabel)
                        }
                        if participant.isAdmin == true {
                            memberBadge(store.l10n.adminBadgeLabel)
                        }
                    }
                    Spacer(minLength: 4)
                    if canManageMembers && !participant.isSelf {
                        Button {
                            store.updateThreadParticipantAdmin(participant.contactID, isAdmin: participant.isAdmin != true)
                        } label: {
                            Text(participant.isAdmin == true ? store.l10n.demoteAdminLabel : store.l10n.promoteAdminLabel)
                                .font(.googleSans(size: 11, weight: .medium))
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(accent)
                        .disabled(store.isThreadActionRunning)

                        Button {
                            memberToRemove = participant
                        } label: {
                            SolarIcon(name: .closeCircle, size: 13)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help(store.l10n.removeMemberLabel)
                        .disabled(store.isThreadActionRunning)
                    }
                }
            }

            TextField(store.l10n.addMemberPlaceholder, text: $store.participantSearchQuery)
                .textFieldStyle(.roundedBorder)
                .font(.googleSans(size: 12))
                .onChange(of: store.participantSearchQuery) { _, newValue in
                    store.searchThreadParticipantsToAdd(newValue)
                }
            ForEach(store.participantSearchResults.filter { result in
                !store.threadParticipants.contains { $0.contactID == (result.nativeUserID ?? "") }
            }) { result in
                Button {
                    if let userID = result.nativeUserID {
                        store.addThreadParticipant(userID)
                    }
                } label: {
                    HStack(spacing: 8) {
                        CachedAvatarView(urlString: result.avatarURL, title: result.title, size: 26)
                        Text(result.title)
                            .font(.googleSans(size: 12))
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        SolarIcon(name: .addCircle, size: 12)
                            .foregroundStyle(accent)
                    }
                }
                .buttonStyle(.plain)
                .disabled(store.isThreadActionRunning || result.nativeUserID == nil)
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

    private func memberBadge(_ text: String) -> some View {
        Text(text)
            .font(.googleSans(size: 9.5, weight: .semibold))
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(Capsule().fill(accent.opacity(0.14)))
            .foregroundStyle(accent)
    }
}
