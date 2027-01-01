import AppKit
import SwiftUI

// MARK: - Sidebar Navigation (Left Column)

struct ZaloContactsSidebarList: View {
    @Bindable var store: ZaloStore
    let accent: Color
    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ScrollView {
            VStack(spacing: 4) {
                ForEach(ZaloContactsSection.allCases) { section in
                    let isSelected = store.selectedContactsSection == section
                    Button {
                        store.selectedContactsSection = section
                    } label: {
                        HStack(spacing: 11) {
                            SolarIcon(name: section.icon, size: 17)
                                .foregroundStyle(isSelected ? accent : .secondary)
                                .frame(width: 22)
                            Text(section.title)
                                .font(.googleSans(size: 13.5, weight: isSelected ? .semibold : .medium))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Spacer()
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .background {
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .fill(rowFill(isSelected: isSelected))
                        }
                        .overlay {
                            if isSelected && liquidGlassEnabled {
                                RoundedRectangle(cornerRadius: 11, style: .continuous)
                                    .strokeBorder(accent.opacity(colorScheme == .dark ? 0.35 : 0.25), lineWidth: 0.75)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
        }
    }

    private func rowFill(isSelected: Bool) -> Color {
        guard isSelected else { return .clear }
        if liquidGlassEnabled {
            return accent.opacity(colorScheme == .dark ? 0.22 : 0.14)
        }
        return accent.opacity(colorScheme == .dark ? 0.26 : 0.16)
    }
}

private extension ZaloContactsSection {
    var title: String {
        switch self {
        case .friends: "Danh sách bạn bè"
        case .groups: "Danh sách nhóm và cộng đồng"
        case .friendRequests: "Lời mời kết bạn"
        case .groupInvitations: "Lời mời vào nhóm và cộng đồng"
        }
    }

    var icon: SolarIconName {
        switch self {
        case .friends: .userID
        case .groups: .usersGroupRounded
        case .friendRequests: .userCircle
        case .groupInvitations: .inboxIn
        }
    }
}

// MARK: - Detail Workspace (Right Container)

struct ZaloContactsDetailView: View {
    @Bindable var store: ZaloStore
    let accent: Color
    var isChatListCollapsed: Bool = false
    var onExpandChatList: (() -> Void)? = nil

    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled
    @Environment(\.colorScheme) private var colorScheme
    @Environment(AppActionMenuController.self) private var actionMenu

    @State private var friends: [ZaloContactChoice] = []
    @State private var groups: [ZaloGroupDirectoryItem] = []
    @State private var requests: ZaloFriendRequestsResult?
    @State private var groupInvitations: [ZaloDirectoryItem] = []
    @State private var dismissedSuggestions: Set<String> = []

    @State private var isLoading = false
    @State private var errorMessage: String?

    @State private var friendQuery = ""
    @State private var friendSortAscending = true
    @State private var friendCategoryID: String? = nil

    @State private var groupQuery = ""
    @State private var groupSort: GroupSortOrder = .activityNewest
    @State private var groupFilter: GroupFilterMode = .all

    @State private var showSuggestions = true
    @State private var pendingConfirm: ContactConfirmAction?

    private enum GroupSortOrder: String, CaseIterable, Identifiable {
        case activityNewest = "Hoạt động (mới → cũ)"
        case activityOldest = "Hoạt động (cũ → mới)"
        case nameAZ = "Tên (A-Z)"
        case nameZA = "Tên (Z-A)"
        var id: String { rawValue }
    }

    private enum GroupFilterMode: Hashable {
        case all
        case managedByMe
        case category(String)
    }

    private enum ContactConfirmAction: Identifiable {
        case removeFriend(ZaloContactChoice)
        case blockFriend(ZaloContactChoice)
        case leaveGroup(ZaloGroupDirectoryItem)

        var id: String {
            switch self {
            case .removeFriend(let f): "remove-\(f.id)"
            case .blockFriend(let f): "block-\(f.id)"
            case .leaveGroup(let g): "leave-\(g.id)"
            }
        }

        var title: String {
            switch self {
            case .removeFriend(let f): "Xóa kết bạn với \(f.title)?"
            case .blockFriend(let f): "Chặn \(f.title)?"
            case .leaveGroup(let g): "Rời nhóm \(g.title)?"
            }
        }

        var confirmLabel: String {
            switch self {
            case .removeFriend: "Xóa bạn"
            case .blockFriend: "Chặn"
            case .leaveGroup: "Rời nhóm"
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider().opacity(0.45)

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let errorMessage {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                            Text(errorMessage)
                                .font(.googleSans(size: 12.5))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("Thử lại") { Task { await loadCurrentSection(refresh: true) } }
                                .buttonStyle(LiquidGlassCompactButtonStyle(accent: accent))
                        }
                        .padding(12)
                        .background(cardSurface(cornerRadius: 12))
                    }

                    switch store.selectedContactsSection {
                    case .friends:
                        friendsSectionView
                    case .groups:
                        groupsSectionView
                    case .friendRequests:
                        friendRequestsSectionView
                    case .groupInvitations:
                        groupInvitationsSectionView
                    }
                }
                .padding(20)
            }
        }
        .task(id: store.selectedContactsSection) {
            await loadCurrentSection(refresh: false)
        }
        .onChange(of: store.contactsSearchQuery) { _, newValue in
            switch store.selectedContactsSection {
            case .friends: friendQuery = newValue
            case .groups: groupQuery = newValue
            default: break
            }
        }
        .sheet(isPresented: $store.showContactsAddFriendSheet) {
            if let api = store.api {
                ZaloAddFriendSheet(api: api, accent: accent) {
                    await loadCurrentSection(refresh: true)
                }
            }
        }
        .alert(pendingConfirm?.title ?? "", isPresented: Binding(
            get: { pendingConfirm != nil },
            set: { if !$0 { pendingConfirm = nil } }
        )) {
            Button(pendingConfirm?.confirmLabel ?? "Xác nhận", role: .destructive) {
                if let action = pendingConfirm {
                    Task { await executeConfirmAction(action) }
                }
                pendingConfirm = nil
            }
            Button("Hủy", role: .cancel) { pendingConfirm = nil }
        }
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack(spacing: 10) {
            if isChatListCollapsed, let onExpandChatList {
                Button(action: onExpandChatList) {
                    Image(systemName: "sidebar.left")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.primary.opacity(0.85))
                        .frame(width: 32, height: 32)
                        .background(Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.07), in: Circle())
                }
                .buttonStyle(.plain)
                .help("Hiện danh sách")
            }

            SolarIcon(name: store.selectedContactsSection.icon, size: 18)
                .foregroundStyle(accent)

            Text(store.selectedContactsSection.title)
                .font(.googleSans(size: 16, weight: .semibold))
                .lineLimit(1)

            Spacer()

            if isLoading {
                ProgressView()
                    .controlSize(.small)
            }

            Button {
                store.showContactsAddFriendSheet = true
            } label: {
                Label("Thêm bạn", systemImage: "person.badge.plus")
                    .font(.googleSans(size: 12.5, weight: .medium))
            }
            .buttonStyle(LiquidGlassCompactButtonStyle(accent: accent))

            Button {
                store.openNewChat()
            } label: {
                Label("Tạo nhóm", systemImage: "person.2.badge.plus")
                    .font(.googleSans(size: 12.5, weight: .medium))
            }
            .buttonStyle(LiquidGlassCompactButtonStyle(accent: accent))

            Button {
                Task { await loadCurrentSection(refresh: true) }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 13, weight: .medium))
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(LiquidGlassCompactButtonStyle())
            .help("Làm mới")
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }

    // MARK: - Tab 1: Friends List

    private var filteredFriends: [ZaloContactChoice] {
        let query = friendQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let list = friends.filter { friend in
            let matchesQuery = query.isEmpty
                || friend.title.localizedCaseInsensitiveContains(query)
                || (friend.phoneNumber?.localizedCaseInsensitiveContains(query) == true)
            let matchesCat: Bool
            if let catID = friendCategoryID {
                matchesCat = friend.categories?.contains(where: { $0.id == catID }) == true
            } else {
                matchesCat = true
            }
            return matchesQuery && matchesCat
        }
        return list.sorted {
            let cmp = $0.title.localizedStandardCompare($1.title)
            return friendSortAscending ? (cmp == .orderedAscending) : (cmp == .orderedDescending)
        }
    }

    private var sectionedFriends: [(letter: String, items: [ZaloContactChoice])] {
        var buckets: [String: [ZaloContactChoice]] = [:]
        var order: [String] = []
        for friend in filteredFriends {
            let first = friend.title.trimmingCharacters(in: .whitespacesAndNewlines).first
            let folded = first.map { String($0).folding(options: .diacriticInsensitive, locale: .current).uppercased() } ?? "#"
            let key = folded.first?.isLetter == true ? folded : "#"
            if buckets[key] == nil {
                order.append(key)
                buckets[key] = []
            }
            buckets[key]?.append(friend)
        }
        return order.map { (letter: $0, items: buckets[$0] ?? []) }
    }

    private var friendsSectionView: some View {
        let items = filteredFriends
        return VStack(alignment: .leading, spacing: 12) {
            Text("Bạn bè (\(items.count))")
                .font(.googleSans(size: 13.5, weight: .semibold))

            VStack(spacing: 0) {
                toolbarRow(
                    searchPlaceholder: "Tìm bạn",
                    query: $friendQuery,
                    sortMenu: {
                        Menu {
                            Button { friendSortAscending = true } label: {
                                Label("Tên (A-Z)", systemImage: friendSortAscending ? "checkmark" : "")
                            }
                            Button { friendSortAscending = false } label: {
                                Label("Tên (Z-A)", systemImage: !friendSortAscending ? "checkmark" : "")
                            }
                        } label: {
                            toolbarMenuLabel(icon: "arrow.up.arrow.down", text: friendSortAscending ? "Tên (A-Z)" : "Tên (Z-A)")
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                    },
                    filterMenu: {
                        Menu {
                            Button { friendCategoryID = nil } label: {
                                Label("Tất cả", systemImage: friendCategoryID == nil ? "checkmark" : "")
                            }
                            if !store.categories.isEmpty {
                                Divider()
                                ForEach(store.categories) { cat in
                                    Button { friendCategoryID = cat.id } label: {
                                        Label(cat.name, systemImage: friendCategoryID == cat.id ? "checkmark" : "")
                                    }
                                }
                            }
                        } label: {
                            let label = store.categories.first(where: { $0.id == friendCategoryID })?.name ?? "Tất cả"
                            toolbarMenuLabel(icon: "line.3.horizontal.decrease", text: label)
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                    }
                )
                .padding(14)

                if items.isEmpty && !isLoading {
                    emptyCardMessage("Không tìm thấy bạn bè phù hợp")
                } else {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(sectionedFriends, id: \.letter) { section in
                            Text(section.letter)
                                .font(.googleSans(size: 12.5, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 16)
                                .padding(.top, 10)
                                .padding(.bottom, 4)

                            ForEach(section.items) { friend in
                                friendRow(friend)
                                Divider().opacity(0.25).padding(.leading, 68)
                            }
                        }
                    }
                    .padding(.bottom, 8)
                }
            }
            .background(cardSurface(cornerRadius: 12))
        }
    }

    private func friendRow(_ friend: ZaloContactChoice) -> some View {
        HStack(spacing: 12) {
            CachedAvatarView(
                urlString: friend.avatarURL.isEmpty ? nil : friend.avatarURL,
                title: friend.title,
                size: 40
            )
            VStack(alignment: .leading, spacing: 2) {
                Text(friend.title)
                    .font(.googleSans(size: 14, weight: .medium))
                    .lineLimit(1)
                if let cats = friend.categories, !cats.isEmpty {
                    HStack(spacing: 4) {
                        ForEach(cats.prefix(3)) { cat in
                            Text(cat.name)
                                .font(.googleSans(size: 10.5, weight: .medium))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color(hex: cat.color)?.opacity(0.18) ?? accent.opacity(0.15),
                                            in: Capsule())
                        }
                    }
                }
            }
            Spacer()
            ZaloRowMenuButton { point in
                actionMenu.show(at: point, actions: [
                    AppMenuAction(title: "Nhắn tin", icon: .chatRound) {
                        store.openDirectThread(userID: friend.userID, title: friend.title, avatarURL: friend.avatarURL)
                    },
                    AppMenuAction(title: "Xóa bạn", icon: .trash, destructive: true) {
                        pendingConfirm = .removeFriend(friend)
                    },
                    AppMenuAction(title: "Chặn người này", icon: .shield, destructive: true) {
                        pendingConfirm = .blockFriend(friend)
                    },
                ], width: 190)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .onTapGesture {
            store.openDirectThread(userID: friend.userID, title: friend.title, avatarURL: friend.avatarURL)
        }
    }

    // MARK: - Tab 2: Groups & Communities

    private var filteredGroups: [ZaloGroupDirectoryItem] {
        let query = groupQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let list = groups.filter { group in
            let matchesQuery = query.isEmpty || group.title.localizedCaseInsensitiveContains(query)
            let matchesFilter: Bool
            switch groupFilter {
            case .all:
                matchesFilter = true
            case .managedByMe:
                matchesFilter = group.isAdminOrCreator == true
            case .category(let catID):
                matchesFilter = group.categories?.contains(where: { $0.id == catID }) == true
            }
            return matchesQuery && matchesFilter
        }
        return list.sorted {
            switch groupSort {
            case .activityNewest:
                if $0.updatedAt != $1.updatedAt { return $0.updatedAt > $1.updatedAt }
                return $0.title.localizedStandardCompare($1.title) == .orderedAscending
            case .activityOldest:
                if $0.updatedAt != $1.updatedAt { return $0.updatedAt < $1.updatedAt }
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
        return VStack(alignment: .leading, spacing: 12) {
            Text("Nhóm và cộng đồng (\(items.count))")
                .font(.googleSans(size: 13.5, weight: .semibold))

            VStack(spacing: 0) {
                toolbarRow(
                    searchPlaceholder: "Tìm kiếm...",
                    query: $groupQuery,
                    sortMenu: {
                        Menu {
                            ForEach(GroupSortOrder.allCases) { option in
                                Button { groupSort = option } label: {
                                    Label(option.rawValue, systemImage: groupSort == option ? "checkmark" : "")
                                }
                            }
                        } label: {
                            toolbarMenuLabel(icon: "arrow.up.arrow.down", text: groupSort.rawValue)
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                    },
                    filterMenu: {
                        Menu {
                            Button { groupFilter = .all } label: {
                                Label("Tất cả", systemImage: groupFilter == .all ? "checkmark" : "")
                            }
                            Button { groupFilter = .managedByMe } label: {
                                Label("Nhóm tôi quản lý", systemImage: groupFilter == .managedByMe ? "checkmark" : "")
                            }
                            if !store.categories.isEmpty {
                                Divider()
                                ForEach(store.categories) { cat in
                                    Button { groupFilter = .category(cat.id) } label: {
                                        Label(cat.name, systemImage: groupFilter == .category(cat.id) ? "checkmark" : "")
                                    }
                                }
                            }
                        } label: {
                            let label: String = switch groupFilter {
                            case .all: "Tất cả"
                            case .managedByMe: "Nhóm tôi quản lý"
                            case .category(let id): store.categories.first(where: { $0.id == id })?.name ?? "Phân loại"
                            }
                            toolbarMenuLabel(icon: "line.3.horizontal.decrease", text: label)
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                    }
                )
                .padding(14)

                if items.isEmpty && !isLoading {
                    emptyCardMessage("Không có nhóm hoặc cộng đồng nào")
                } else {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(items) { group in
                            groupRow(group)
                            Divider().opacity(0.25).padding(.leading, 72)
                        }
                    }
                    .padding(.bottom, 8)
                }
            }
            .background(cardSurface(cornerRadius: 12))
        }
    }

    private func groupRow(_ group: ZaloGroupDirectoryItem) -> some View {
        HStack(spacing: 12) {
            ConversationAvatarView(
                urlString: group.avatarURL.isEmpty ? nil : group.avatarURL,
                title: group.title,
                members: group.members,
                size: 44,
                memberCount: group.memberCount
            )
            VStack(alignment: .leading, spacing: 3) {
                Text(group.title)
                    .font(.googleSans(size: 14, weight: .medium))
                    .lineLimit(1)
                Text("\(max(group.memberCount, group.members?.count ?? 0)) thành viên")
                    .font(.googleSans(size: 12))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            ZaloRowMenuButton { point in
                actionMenu.show(at: point, actions: [
                    AppMenuAction(title: "Nhắn tin", icon: .chatRound) {
                        store.openGroupThread(
                            groupID: group.groupID,
                            title: group.title,
                            avatarURL: group.avatarURL,
                            memberCount: group.memberCount,
                            members: group.members
                        )
                    },
                    AppMenuAction(title: "Rời nhóm", icon: .trash, destructive: true) {
                        pendingConfirm = .leaveGroup(group)
                    },
                ], width: 180)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .contentShape(Rectangle())
        .onTapGesture {
            store.openGroupThread(
                groupID: group.groupID,
                title: group.title,
                avatarURL: group.avatarURL,
                memberCount: group.memberCount,
                members: group.members
            )
        }
    }

    // MARK: - Tab 3: Friend Requests & Suggestions

    private var friendRequestsSectionView: some View {
        let received = requests?.received ?? []
        let sent = requests?.sent ?? []
        let suggestions = (requests?.recommendations ?? []).filter { !dismissedSuggestions.contains($0.id) }

        return VStack(alignment: .leading, spacing: 20) {
            // Received requests
            VStack(alignment: .leading, spacing: 10) {
                if !received.isEmpty {
                    Text("Lời mời đã nhận (\(received.count))")
                        .font(.googleSans(size: 13.5, weight: .semibold))
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 250, maximum: 340), spacing: 12)], spacing: 12) {
                        ForEach(received) { req in
                            receivedRequestCard(req)
                        }
                    }
                } else {
                    VStack(spacing: 10) {
                        Image(systemName: "tray")
                            .font(.system(size: 36, weight: .light))
                            .foregroundStyle(.secondary.opacity(0.6))
                        Text("Bạn không có lời mời nào")
                            .font(.googleSans(size: 13.5))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 36)
                }
            }

            // Sent requests
            if !sent.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Lời mời đã gửi (\(sent.count))")
                        .font(.googleSans(size: 13.5, weight: .semibold))
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 250, maximum: 340), spacing: 12)], spacing: 12) {
                        ForEach(sent) { req in
                            sentRequestCard(req)
                        }
                    }
                }
            }

            // Friend suggestions
            if !suggestions.isEmpty {
                DisclosureGroup(isExpanded: $showSuggestions) {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 250, maximum: 340), spacing: 12)], spacing: 12) {
                        ForEach(suggestions) { item in
                            suggestionCard(item)
                        }
                    }
                    .padding(.top, 8)
                } label: {
                    Text("Gợi ý kết bạn (\(suggestions.count))")
                        .font(.googleSans(size: 13.5, weight: .semibold))
                        .foregroundStyle(.primary)
                }
            }
        }
    }

    private func receivedRequestCard(_ req: ZaloFriendRequestUser) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                CachedAvatarView(urlString: req.avatar, title: req.title, size: 42)
                VStack(alignment: .leading, spacing: 2) {
                    Text(req.title)
                        .font(.googleSans(size: 13.5, weight: .semibold))
                        .lineLimit(1)
                    if let time = req.time, time > 0 {
                        Text(relativeTimeText(time))
                            .font(.googleSans(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button {
                    if let uid = req.userId {
                        store.openDirectThread(userID: uid, title: req.title, avatarURL: req.avatar)
                    }
                } label: {
                    SolarIcon(name: .chatRoundDots, size: 16)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
            if let message = req.message, !message.isEmpty {
                Text(message)
                    .font(.googleSans(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.primary.opacity(colorScheme == .dark ? 0.06 : 0.04),
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            HStack(spacing: 8) {
                Button("Từ chối") {
                    if let uid = req.userId { Task { await performFriendAction(uid, action: "reject") } }
                }
                .frame(maxWidth: .infinity)
                .buttonStyle(LiquidGlassCompactButtonStyle())

                Button("Đồng ý") {
                    if let uid = req.userId { Task { await performFriendAction(uid, action: "accept") } }
                }
                .frame(maxWidth: .infinity)
                .buttonStyle(LiquidGlassCompactButtonStyle(accent: accent))
            }
        }
        .padding(14)
        .background(cardSurface(cornerRadius: 12))
    }

    private func sentRequestCard(_ req: ZaloFriendRequestUser) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                CachedAvatarView(urlString: req.avatar, title: req.title, size: 42)
                VStack(alignment: .leading, spacing: 2) {
                    Text(req.title)
                        .font(.googleSans(size: 13.5, weight: .semibold))
                        .lineLimit(1)
                    if let time = req.time, time > 0 {
                        Text(relativeTimeText(time))
                            .font(.googleSans(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button {
                    if let uid = req.userId {
                        store.openDirectThread(userID: uid, title: req.title, avatarURL: req.avatar)
                    }
                } label: {
                    SolarIcon(name: .chatRoundDots, size: 16)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
            Button {
                if let uid = req.userId { Task { await performFriendAction(uid, action: "undo") } }
            } label: {
                Text("Thu hồi lời mời")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(LiquidGlassCompactButtonStyle())
        }
        .padding(14)
        .background(cardSurface(cornerRadius: 12))
    }

    private func suggestionCard(_ item: ZaloFriendRequestUser) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                CachedAvatarView(urlString: item.avatar, title: item.title, size: 42)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title)
                        .font(.googleSans(size: 13.5, weight: .semibold))
                        .lineLimit(1)
                    Text("Gợi ý kết bạn")
                        .font(.googleSans(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            HStack(spacing: 8) {
                Button("Bỏ qua") {
                    dismissedSuggestions.insert(item.id)
                }
                .frame(maxWidth: .infinity)
                .buttonStyle(LiquidGlassCompactButtonStyle())

                Button("Kết bạn") {
                    if let uid = item.userId { Task { await performFriendAction(uid, action: "send") } }
                }
                .frame(maxWidth: .infinity)
                .buttonStyle(LiquidGlassCompactButtonStyle(accent: accent))
            }
        }
        .padding(14)
        .background(cardSurface(cornerRadius: 12))
    }

    // MARK: - Tab 4: Group Invitations

    private var groupInvitationsSectionView: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Lời mời vào nhóm và cộng đồng (\(groupInvitations.count))")
                .font(.googleSans(size: 13.5, weight: .semibold))

            if groupInvitations.isEmpty && !isLoading {
                VStack(spacing: 10) {
                    Image(systemName: "person.3")
                        .font(.system(size: 36, weight: .light))
                        .foregroundStyle(.secondary.opacity(0.6))
                    Text("Chưa có lời mời vào nhóm nào")
                        .font(.googleSans(size: 13.5))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 40)
                .background(cardSurface(cornerRadius: 12))
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 260, maximum: 360), spacing: 12)], spacing: 12) {
                    ForEach(groupInvitations) { item in
                        VStack(alignment: .leading, spacing: 12) {
                            HStack(spacing: 10) {
                                CachedAvatarView(
                                    urlString: item.avatar.isEmpty ? nil : item.avatar,
                                    title: item.title,
                                    size: 42
                                )
                                Text(item.title)
                                    .font(.googleSans(size: 13.5, weight: .semibold))
                                    .lineLimit(2)
                                Spacer()
                            }
                            HStack(spacing: 8) {
                                Button("Từ chối") {
                                    Task { await rejectGroupInvite(item) }
                                }
                                .frame(maxWidth: .infinity)
                                .buttonStyle(LiquidGlassCompactButtonStyle())

                                Button("Tham gia") {
                                    Task { await joinGroupInvite(item) }
                                }
                                .frame(maxWidth: .infinity)
                                .buttonStyle(LiquidGlassCompactButtonStyle(accent: accent))
                            }
                        }
                        .padding(14)
                        .background(cardSurface(cornerRadius: 12))
                    }
                }
            }
        }
    }

    // MARK: - Shared UI Helpers

    @ViewBuilder
    private func cardSurface(cornerRadius: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if liquidGlassEnabled {
            Color.clear
                .nativeGlass(in: shape)
                .overlay {
                    shape.strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.08), lineWidth: 0.75)
                }
                .shadow(color: .black.opacity(colorScheme == .dark ? 0.22 : 0.06), radius: 6, y: 2)
        } else {
            shape
                .fill(colorScheme == .dark ? Color(white: 0.185) : Color.white)
                .overlay {
                    shape.strokeBorder(
                        colorScheme == .dark ? Color.white.opacity(0.09) : Color.black.opacity(0.08),
                        lineWidth: 0.75
                    )
                }
                .shadow(color: .black.opacity(colorScheme == .dark ? 0.18 : 0.05), radius: 4, y: 1)
        }
    }

    private func toolbarRow<SortMenu: View, FilterMenu: View>(
        searchPlaceholder: String,
        query: Binding<String>,
        @ViewBuilder sortMenu: () -> SortMenu,
        @ViewBuilder filterMenu: () -> FilterMenu
    ) -> some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                SolarIcon(name: .magnifier, size: 13)
                    .foregroundStyle(.secondary)
                TextField(searchPlaceholder, text: query)
                    .textFieldStyle(.plain)
                    .font(.googleSans(size: 12.5))
                if !query.wrappedValue.isEmpty {
                    Button { query.wrappedValue = "" } label: {
                        SolarIcon(name: .closeCircle, size: 13)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .liquidGlassSingleLineInput(cornerRadius: 10, isFocused: false, accent: accent)

            sortMenu()
            filterMenu()
        }
    }

    private func toolbarMenuLabel(icon: String, text: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)
            Text(text)
                .font(.googleSans(size: 12.5, weight: .medium))
                .lineLimit(1)
            Image(systemName: "chevron.down")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 10)
        .frame(height: 32)
        .background(
            Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.06),
            in: RoundedRectangle(cornerRadius: 9, style: .continuous)
        )
    }

    private func emptyCardMessage(_ text: String) -> some View {
        Text(text)
            .font(.googleSans(size: 13))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 36)
    }

    private static let relativeDateFormatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: "vi_VN")
        formatter.unitsStyle = .short
        return formatter
    }()

    private func relativeTimeText(_ rawTime: Int64) -> String {
        let seconds = rawTime > 10_000_000_000 ? Double(rawTime) / 1000.0 : Double(rawTime)
        let date = Date(timeIntervalSince1970: seconds)
        return Self.relativeDateFormatter.localizedString(for: date, relativeTo: Date())
    }

    // MARK: - Data Loading & Actions

    @MainActor
    private func loadCurrentSection(refresh: Bool) async {
        guard let api = store.api else { return }
        isLoading = true
        errorMessage = nil
        defer { if !Task.isCancelled { isLoading = false } }
        do {
            switch store.selectedContactsSection {
            case .friends:
                let loaded = try await api.contacts(refresh: refresh)
                guard !Task.isCancelled else { return }
                friends = loaded
            case .groups:
                let loaded = try await api.groups(refresh: refresh)
                guard !Task.isCancelled else { return }
                groups = loaded
            case .friendRequests:
                let loaded = try await api.friendRequests()
                guard !Task.isCancelled else { return }
                requests = loaded
            case .groupInvitations:
                let loaded = try await api.groupInvitations().items
                guard !Task.isCancelled else { return }
                groupInvitations = loaded
            }
        } catch is CancellationError {
            return
        } catch {
            if !Task.isCancelled {
                errorMessage = error.localizedDescription
            }
        }
    }

    @MainActor
    private func performFriendAction(_ userID: String, action: String) async {
        guard let api = store.api else { return }
        do {
            try await api.friendAction(userID: userID, action: action)
            requests = try await api.friendRequests()
            if action == "accept" {
                friends = try await api.contacts(refresh: true)
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    @MainActor
    private func joinGroupInvite(_ item: ZaloDirectoryItem) async {
        guard let api = store.api else { return }
        do {
            try await api.joinGroupInvitation(item.id)
            groupInvitations.removeAll { $0.id == item.id }
            await store.refreshInbox()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    @MainActor
    private func rejectGroupInvite(_ item: ZaloDirectoryItem) async {
        guard let api = store.api else { return }
        do {
            try await api.rejectGroupInvitation(item.id)
            groupInvitations.removeAll { $0.id == item.id }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    @MainActor
    private func executeConfirmAction(_ action: ContactConfirmAction) async {
        guard let api = store.api else { return }
        do {
            switch action {
            case .removeFriend(let friend):
                try await api.friendAction(userID: friend.userID, action: "remove")
                friends.removeAll { $0.id == friend.id }
            case .blockFriend(let friend):
                try await api.friendAction(userID: friend.userID, action: "block")
                friends.removeAll { $0.id == friend.id }
            case .leaveGroup(let group):
                try await api.leaveGroup(groupID: group.groupID)
                groups.removeAll { $0.id == group.id }
                await store.refreshInbox()
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - Helper Views

private struct ZaloRowMenuButton: View {
    let onOpen: (CGPoint) -> Void
    @State private var anchor = CGRect.zero

    var body: some View {
        Button {
            onOpen(CGPoint(x: anchor.maxX - 180, y: anchor.maxY + 4))
        } label: {
            SolarIcon(name: .menuDots, size: 15)
                .foregroundStyle(.secondary)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background {
            GeometryReader { geo in
                let frame = geo.frame(in: .global)
                Color.clear
                    .onAppear { anchor = frame }
                    .onChange(of: frame) { _, newValue in anchor = newValue }
            }
            .allowsHitTesting(false)
        }
    }
}

private struct ZaloAddFriendSheet: View {
    let api: ZaloAPI
    let accent: Color
    let onSent: () async -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var phone = ""
    @State private var result: ZaloPhoneLookupResult?
    @State private var error: String?
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Thêm bạn qua số điện thoại")
                    .font(.googleSans(size: 16, weight: .semibold))
                Spacer()
                CloseCircleButton { dismiss() }
            }
            HStack(spacing: 8) {
                TextField("Nhập số điện thoại...", text: $phone)
                    .textFieldStyle(LiquidGlassTextFieldStyle())
                    .onSubmit { Task { await lookup() } }
                Button("Tìm") { Task { await lookup() } }
                    .buttonStyle(LiquidGlassCompactButtonStyle(accent: accent))
                    .disabled(phone.trimmingCharacters(in: .whitespacesAndNewlines).count < 8 || busy)
            }
            if let result, let uid = result.uid, !uid.isEmpty {
                let name = result.displayName ?? result.zaloName ?? uid
                HStack(spacing: 10) {
                    CachedAvatarView(urlString: result.avatar, title: name, size: 38)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(name).font(.googleSans(size: 13.5, weight: .medium))
                        if let p = result.phoneNumber, !p.isEmpty {
                            Text(p).font(.googleSans(size: 11.5)).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Button("Kết bạn") { Task { await sendRequest(uid) } }
                        .buttonStyle(LiquidGlassCompactButtonStyle(accent: accent))
                        .disabled(busy)
                }
                .padding(10)
                .liquidGlassSurface(cornerRadius: 10, shadowRadius: 0, shadowY: 0)
            } else if let error {
                Text(error).font(.googleSans(size: 12.5)).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(18)
        .frame(width: 380, height: 220)
    }

    @MainActor
    private func lookup() async {
        busy = true
        error = nil
        defer { busy = false }
        do {
            result = try await api.lookupPhone(phone.trimmingCharacters(in: .whitespacesAndNewlines))
        } catch {
            result = nil
            self.error = "Không tìm thấy tài khoản Zalo."
        }
    }

    @MainActor
    private func sendRequest(_ uid: String) async {
        busy = true
        defer { busy = false }
        do {
            try await api.friendAction(userID: uid, action: "send")
            await onSent()
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

private extension Color {
    init?(hex: String) {
        let trimmed = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        guard trimmed.count == 6, let value = UInt64(trimmed, radix: 16) else { return nil }
        let r = Double((value >> 16) & 0xFF) / 255.0
        let g = Double((value >> 8) & 0xFF) / 255.0
        let b = Double(value & 0xFF) / 255.0
        self.init(red: r, green: g, blue: b)
    }
}
