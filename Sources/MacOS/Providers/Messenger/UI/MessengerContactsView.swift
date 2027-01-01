import AppKit
import SwiftUI

// MARK: - Sidebar Navigation (Left Column)

struct MessengerContactsSidebarList: View {
    @Bindable var store: MessengerStore
    let accent: Color
    let l10n: L10n

    var body: some View {
        CustomScrollView {
            VStack(spacing: 4) {
                ForEach(MessengerContactsSection.allCases) { section in
                    let isSelected = store.selectedContactsSection == section
                    let count = section == .people ? store.messengerContacts.count : store.messengerContactGroups.count
                    ContactsSidebarNavRow(
                        title: section.title(isVietnamese: l10n.isVietnamese),
                        icon: section.icon,
                        isSelected: isSelected,
                        accent: accent,
                        count: count
                    ) {
                        store.selectedContactsSection = section
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
        }
    }
}

private extension MessengerContactsSection {
    func title(isVietnamese: Bool) -> String {
        switch self {
        case .people: isVietnamese ? "Danh bạ liên hệ" : "All Contacts"
        case .groups: isVietnamese ? "Nhóm chat" : "Groups"
        }
    }

    var icon: SolarIconName {
        switch self {
        case .people: .userID
        case .groups: .usersGroupRounded
        }
    }
}

// MARK: - Detail Workspace (Right Container)

struct MessengerContactsDetailView: View {
    @Bindable var store: MessengerStore
    let accent: Color
    let l10n: L10n
    var isChatListCollapsed: Bool = false
    var onExpandChatList: (() -> Void)? = nil

    @Environment(AppActionMenuController.self) private var actionMenu

    @State private var peopleQuery = ""
    @State private var peopleSort: PeopleSortOrder = .nameAZ
    @State private var groupQuery = ""
    @State private var groupSort: GroupSortOrder = .activityNewest
    @State private var remoteResults: [BackendUserSearchResult] = []
    @State private var isSearchingRemote = false
    @State private var remoteSearchTask: Task<Void, Never>?

    enum PeopleSortOrder: String, CaseIterable {
        case nameAZ, nameZA, recentActivity

        func label(isVietnamese: Bool) -> String {
            switch self {
            case .nameAZ: isVietnamese ? "Tên (A - Z)" : "Name (A - Z)"
            case .nameZA: isVietnamese ? "Tên (Z - A)" : "Name (Z - A)"
            case .recentActivity: isVietnamese ? "Trò chuyện gần đây" : "Recent Chats"
            }
        }
    }

    enum GroupSortOrder: String, CaseIterable {
        case activityNewest, nameAZ, nameZA

        func label(isVietnamese: Bool) -> String {
            switch self {
            case .activityNewest: isVietnamese ? "Hoạt động gần nhất" : "Most Recent"
            case .nameAZ: isVietnamese ? "Tên (A - Z)" : "Name (A - Z)"
            case .nameZA: isVietnamese ? "Tên (Z - A)" : "Name (Z - A)"
            }
        }
    }

    private var isVi: Bool { l10n.isVietnamese }

    private var currentSectionCount: Int {
        switch store.selectedContactsSection {
        case .people: filteredPeople.count
        case .groups: filteredGroups.count
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            ContactsHeaderBar(
                title: store.selectedContactsSection.title(isVietnamese: isVi),
                icon: store.selectedContactsSection.icon,
                accent: accent,
                count: currentSectionCount,
                isChatListCollapsed: isChatListCollapsed,
                showSidebarTooltip: isVi ? "Hiện danh sách" : "Show sidebar",
                onExpandChatList: onExpandChatList
            ) {
                if store.isLoadingContacts {
                    ProgressView()
                        .controlSize(.small)
                }

                ContactsActionButton(
                    title: isVi ? "Đồng bộ" : "Sync",
                    icon: .refresh,
                    style: .secondary,
                    accent: accent,
                    isDisabled: store.isLoadingContacts
                ) {
                    store.loadMessengerContacts(refresh: true)
                }
            }

            CustomScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let error = store.contactsErrorMessage, !error.isEmpty {
                        ContactsErrorBanner(
                            message: error,
                            retryTitle: l10n.retry,
                            accent: accent
                        ) {
                            store.loadMessengerContacts(refresh: true)
                        }
                    }

                    switch store.selectedContactsSection {
                    case .people:
                        peopleSectionView
                    case .groups:
                        groupsSectionView
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 16)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            if store.messengerContacts.isEmpty && store.messengerContactGroups.isEmpty && !store.isLoadingContacts {
                store.loadMessengerContacts(refresh: false)
            }
        }
        .onDisappear {
            remoteSearchTask?.cancel()
            remoteSearchTask = nil
        }
    }

    // MARK: - People Section

    private var filteredPeople: [MessengerContactItem] {
        let query = peopleQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let list = store.messengerContacts.filter { contact in
            query.isEmpty || contact.name.localizedCaseInsensitiveContains(query)
        }
        return list.sorted {
            switch peopleSort {
            case .nameAZ:
                return $0.name.localizedStandardCompare($1.name) == .orderedAscending
            case .nameZA:
                return $0.name.localizedStandardCompare($1.name) == .orderedDescending
            case .recentActivity:
                if $0.lastActivityMs != $1.lastActivityMs { return $0.lastActivityMs > $1.lastActivityMs }
                return $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
        }
    }

    private var sectionedPeople: [(letter: String, items: [MessengerContactItem])] {
        let items = filteredPeople
        guard peopleSort != .recentActivity else {
            return items.isEmpty ? [] : [("", items)]
        }
        var grouped: [String: [MessengerContactItem]] = [:]
        for item in items {
            let first = item.name.trimmingCharacters(in: .whitespacesAndNewlines).first.map { String($0).uppercased() } ?? "#"
            let letter = (first.rangeOfCharacter(from: .letters) != nil) ? first : "#"
            grouped[letter, default: []].append(item)
        }
        let keys = grouped.keys.sorted {
            if $0 == "#" { return false }
            if $1 == "#" { return true }
            return peopleSort == .nameAZ
                ? ($0.localizedStandardCompare($1) == .orderedAscending)
                : ($0.localizedStandardCompare($1) == .orderedDescending)
        }
        return keys.map { (letter: $0, items: grouped[$0] ?? []) }
    }

    private var peopleSectionView: some View {
        let items = filteredPeople
        let trimmedQuery = peopleQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let localIDs = Set(items.map(\.id))
        let extraRemote = remoteResults.filter { !localIDs.contains($0.userID) }

        return VStack(alignment: .leading, spacing: 14) {
            ContactsSectionHeader(
                title: isVi ? "Liên hệ (\(items.count))" : "Contacts (\(items.count))"
            )

            ContactsCard {
                VStack(spacing: 0) {
                    HStack(spacing: 10) {
                        ContactsSearchField(
                            text: $peopleQuery,
                            placeholder: isVi ? "Tìm liên hệ hoặc người dùng Messenger..." : "Search contacts or people on Messenger...",
                            accent: accent
                        )
                        Menu {
                            ForEach(PeopleSortOrder.allCases, id: \.self) { order in
                                Button { peopleSort = order } label: {
                                    Label(order.label(isVietnamese: isVi), systemImage: peopleSort == order ? "checkmark" : "")
                                }
                            }
                        } label: {
                            ContactsMenuPill(icon: "arrow.up.arrow.down", text: peopleSort.label(isVietnamese: isVi))
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                    }
                    .padding(14)
                    .onChange(of: peopleQuery) { _, newValue in
                        scheduleRemoteUserSearch(query: newValue)
                    }

                    if items.isEmpty && !store.isLoadingContacts {
                        ContactsEmptyState(
                            icon: .userID,
                            message: trimmedQuery.isEmpty
                                ? (isVi ? "Chưa có liên hệ nào được đồng bộ. Nhấn Đồng bộ để tải danh bạ." : "No contacts synced yet. Click Sync to fetch your contacts.")
                                : (isVi ? "Không tìm thấy liên hệ phù hợp trong danh bạ." : "No matching contacts found.")
                        )
                    } else {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(sectionedPeople, id: \.letter) { section in
                                if !section.letter.isEmpty {
                                    ContactsAlphabetHeader(letter: section.letter)
                                }
                                ForEach(section.items) { contact in
                                    contactRow(contact)
                                    Divider().opacity(0.22).padding(.leading, 70)
                                }
                            }
                        }
                        .padding(.bottom, 8)
                    }
                }
            }

            if trimmedQuery.count >= 2 && (isSearchingRemote || !extraRemote.isEmpty) {
                VStack(alignment: .leading, spacing: 10) {
                    ContactsSectionHeader(
                        title: isVi ? "Tìm thấy trên Messenger" : "More People on Messenger",
                        isLoading: isSearchingRemote
                    )
                    if !extraRemote.isEmpty {
                        ContactsCard {
                            VStack(spacing: 0) {
                                ForEach(extraRemote, id: \.userID) { person in
                                    remoteUserRow(person)
                                    if person.userID != extraRemote.last?.userID {
                                        Divider().opacity(0.22).padding(.leading, 70)
                                    }
                                }
                            }
                            .padding(.vertical, 6)
                        }
                    }
                }
            }
        }
    }

    private func contactRow(_ contact: MessengerContactItem) -> some View {
        ContactsListRow(onTap: {
            store.openDirectChat(
                userID: contact.id,
                name: contact.name,
                avatarURL: contact.avatarURL.isEmpty ? nil : contact.avatarURL
            )
        }) {
            HStack(spacing: 12) {
                CachedAvatarView(
                    urlString: contact.avatarURL.isEmpty ? nil : contact.avatarURL,
                    title: contact.name,
                    size: 40
                )
                VStack(alignment: .leading, spacing: 2) {
                    Text(contact.name)
                        .font(.googleSans(size: 14, weight: .medium))
                        .lineLimit(1)
                    if contact.hasThread {
                        Text(isVi ? "Đã có cuộc trò chuyện" : "Existing chat")
                            .font(.googleSans(size: 11.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer()
                ContactsActionButton(
                    title: isVi ? "Nhắn tin" : "Message",
                    icon: .chatRound,
                    style: .tinted,
                    accent: accent
                ) {
                    store.openDirectChat(
                        userID: contact.id,
                        name: contact.name,
                        avatarURL: contact.avatarURL.isEmpty ? nil : contact.avatarURL
                    )
                }

                ContactsOverflowMenuButton { point in
                    actionMenu.show(at: point, actions: [
                        AppMenuAction(title: isVi ? "Nhắn tin" : "Message", icon: .chatRound) {
                            store.openDirectChat(
                                userID: contact.id,
                                name: contact.name,
                                avatarURL: contact.avatarURL.isEmpty ? nil : contact.avatarURL
                            )
                        },
                        AppMenuAction(title: isVi ? "Sao chép ID" : "Copy User ID", icon: .link) {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(contact.id, forType: .string)
                        },
                    ], width: 180)
                }
            }
        }
    }

    private func remoteUserRow(_ person: BackendUserSearchResult) -> some View {
        ContactsListRow(onTap: {
            store.openDirectChat(userID: person.userID, name: person.title, avatarURL: person.avatarURL)
        }) {
            HStack(spacing: 12) {
                CachedAvatarView(
                    urlString: (person.avatarURL?.isEmpty == false) ? person.avatarURL : nil,
                    title: person.title,
                    size: 40
                )
                Text(person.title)
                    .font(.googleSans(size: 14, weight: .medium))
                    .lineLimit(1)
                Spacer()
                ContactsActionButton(
                    title: isVi ? "Nhắn tin" : "Message",
                    icon: .chatRound,
                    style: .tinted,
                    accent: accent
                ) {
                    store.openDirectChat(userID: person.userID, name: person.title, avatarURL: person.avatarURL)
                }
            }
        }
    }

    // MARK: - Groups Section

    private var filteredGroups: [MessengerGroupItem] {
        let query = groupQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let list = store.messengerContactGroups.filter { group in
            query.isEmpty || group.title.localizedCaseInsensitiveContains(query)
        }
        return list.sorted {
            switch groupSort {
            case .activityNewest:
                if $0.updatedAt != $1.updatedAt { return $0.updatedAt > $1.updatedAt }
                return $0.title.localizedStandardCompare($1.title) == .orderedAscending
            case .nameAZ:
                return $0.title.localizedStandardCompare($1.title) == .orderedAscending
            case .nameZA:
                return $0.title.localizedStandardCompare($1.title) == .orderedDescending
            }
        }
    }

    private var groupsSectionView: some View {
        let items = filteredGroups
        return VStack(alignment: .leading, spacing: 14) {
            ContactsSectionHeader(
                title: isVi ? "Nhóm chat (\(items.count))" : "Groups (\(items.count))"
            )

            ContactsCard {
                VStack(spacing: 0) {
                    HStack(spacing: 10) {
                        ContactsSearchField(
                            text: $groupQuery,
                            placeholder: isVi ? "Tìm nhóm chat..." : "Search groups...",
                            accent: accent
                        )
                        Menu {
                            ForEach(GroupSortOrder.allCases, id: \.self) { order in
                                Button { groupSort = order } label: {
                                    Label(order.label(isVietnamese: isVi), systemImage: groupSort == order ? "checkmark" : "")
                                }
                            }
                        } label: {
                            ContactsMenuPill(icon: "arrow.up.arrow.down", text: groupSort.label(isVietnamese: isVi))
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                    }
                    .padding(14)

                    if items.isEmpty && !store.isLoadingContacts {
                        ContactsEmptyState(
                            icon: .usersGroupRounded,
                            message: groupQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                ? (isVi ? "Chưa có nhóm chat nào." : "No groups found.")
                                : (isVi ? "Không tìm thấy nhóm chat phù hợp." : "No matching groups found.")
                        )
                    } else {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(items) { group in
                                groupRow(group)
                                if group.id != items.last?.id {
                                    Divider().opacity(0.22).padding(.leading, 70)
                                }
                            }
                        }
                        .padding(.bottom, 8)
                    }
                }
            }
        }
    }

    private func groupRow(_ group: MessengerGroupItem) -> some View {
        ContactsListRow(onTap: {
            store.openGroupFromContacts(group)
        }) {
            HStack(spacing: 12) {
                CachedAvatarView(
                    urlString: group.avatarURL.isEmpty ? nil : group.avatarURL,
                    title: group.title,
                    size: 40
                )
                VStack(alignment: .leading, spacing: 2) {
                    Text(group.title)
                        .font(.googleSans(size: 14, weight: .medium))
                        .lineLimit(1)
                    if group.memberCount > 0 {
                        Text(isVi ? "\(group.memberCount) thành viên" : "\(group.memberCount) members")
                            .font(.googleSans(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Helpers

    private func scheduleRemoteUserSearch(query: String) {
        remoteSearchTask?.cancel()
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2, let socketPath = store.nativeBackendSocketPath else {
            remoteResults = []
            isSearchingRemote = false
            return
        }
        isSearchingRemote = true
        remoteSearchTask = Task {
            try? await Task.sleep(for: .milliseconds(280))
            guard !Task.isCancelled else { return }
            do {
                let rows = try await BackendAPIClient(socketPath: socketPath).searchUsers(trimmed)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    self.remoteResults = rows
                    self.isSearchingRemote = false
                }
            } catch {
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    self.remoteResults = []
                    self.isSearchingRemote = false
                }
            }
        }
    }
}
