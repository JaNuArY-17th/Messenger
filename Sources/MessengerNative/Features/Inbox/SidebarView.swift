import AppKit
import SwiftUI

struct SidebarView: View {
    @Bindable var store: WorkspaceStore
    var onCollapseChatList: (() -> Void)? = nil
    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled
    @Environment(\.colorScheme) private var colorScheme
    @Environment(AppActionMenuController.self) private var actionMenu
    @FocusState private var isSearchFocused: Bool
    @State private var searchDebounceTask: Task<Void, Never>?
    @State private var menuThreadID: String?
    @State private var isSelecting = false
    @State private var selectedIDs: Set<String> = []
    @State private var confirmation: SidebarConfirmation?

    private struct SidebarConfirmation: Identifiable {
        let id = UUID()
        let threadID: String
        let action: SidebarAction
        let title: String
    }

    private var accent: Color {
        store.accentTheme.color
    }

    private var hasSelectedChat: Bool {
        store.selectedThreadID != nil || store.activeHeader != nil
    }

    var body: some View {
        let filteredThreads = store.filteredThreads
        VStack(spacing: 0) {
            // Liquid Glass Sidebar Header
            VStack(spacing: 10) {
                HStack(alignment: .center, spacing: 8) {
                    InboxFolderTitle(store: store)
                    Spacer()
                    HStack(spacing: 6) {
                        Button {
                            store.openNewChat()
                        } label: {
                            SolarIcon(name: .penNewSquare, size: 15)
                                .foregroundStyle(.white)
                                .frame(width: 34, height: 34)
                                .background(Color(nsColor: .systemGray), in: Circle())
                                .overlay(Circle().fill(.ultraThinMaterial).opacity(liquidGlassEnabled ? 0.28 : 0))
                        }
                        .buttonStyle(.plain)
                        .help(store.l10n.newChat)
                        .accessibilityLabel(store.l10n.newChat)

                        if hasSelectedChat, let onCollapseChatList {
                            Button(action: onCollapseChatList) {
                                Image(systemName: "sidebar.left")
                                    .font(.system(size: 14, weight: .medium))
                                    .foregroundStyle(.primary.opacity(0.85))
                                    .frame(width: 34, height: 34)
                                    .background(
                                        Color.primary.opacity(colorScheme == .dark ? 0.13 : 0.08),
                                        in: Circle()
                                    )
                                    .overlay {
                                        if liquidGlassEnabled {
                                            Circle()
                                                .fill(.ultraThinMaterial)
                                                .opacity(0.28)
                                        }
                                    }
                            }
                            .buttonStyle(.plain)
                            .help("Hide chat list")
                            .accessibilityLabel("Hide chat list")
                            .transition(.move(edge: .trailing).combined(with: .opacity))
                        }
                    }
                    .animation(.easeInOut(duration: 0.22), value: hasSelectedChat)
                }

                // Squircle Liquid Glass Search Bar (14pt continuous)
                if isSelecting {
                    HStack {
                        Text(store.l10n.text("Đã chọn", "Selected") + " \(selectedIDs.count)")
                            .font(.googleSans(size: 12, weight: .semibold))
                        Spacer()
                        Button(store.l10n.text("Ghim", "Pin")) {
                            let ids = store.filteredThreads.map(\.id).filter { selectedIDs.contains($0) }
                            store.setThreadsPinned(ids, pinned: true)
                            finishSelection()
                        }
                        .disabled(selectedIDs.isEmpty)
                        Button(store.l10n.text("Bỏ ghim", "Unpin")) {
                            store.setThreadsPinned(Array(selectedIDs), pinned: false)
                            finishSelection()
                        }
                        .disabled(selectedIDs.isEmpty)
                        Button(store.l10n.cancel) { finishSelection() }
                    }
                    .buttonStyle(.borderless)
                } else {
                HStack(spacing: 7) {
                    SolarIcon(name: .magnifier, size: 13)
                        .foregroundStyle(.secondary)

                    TextField(store.l10n.text("Tìm hội thoại", "Search conversations"), text: $store.searchQuery)
                        .textFieldStyle(.plain)
                        .font(.googleSans(size: 12))
                        .focused($isSearchFocused)
                        .onChange(of: store.searchQuery) { _, newValue in
                            searchDebounceTask?.cancel()
                            let trimmed = newValue.trimmingCharacters(in: .whitespaces)
                            if trimmed.count >= 2 {
                                searchDebounceTask = Task {
                                    try? await Task.sleep(for: .milliseconds(280))
                                    guard !Task.isCancelled else { return }
                                    store.triggerRemoteSearch()
                                }
                            } else if newValue.isEmpty {
                                store.remoteSearchResults = []
                                store.triggerRemoteSearch()
                            }
                        }
                        .onSubmit {
                            searchDebounceTask?.cancel()
                            store.triggerRemoteSearch()
                        }

                    if !store.searchQuery.isEmpty {
                        Button {
                            searchDebounceTask?.cancel()
                            store.searchQuery = ""
                            store.remoteSearchResults = []
                            store.triggerRemoteSearch()
                        } label: {
                            SolarIcon(name: .closeCircle, size: 13)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(store.l10n.close)
                    } else {
                        Button {
                            store.showQuickSwitcher = true
                        } label: {
                            Text("⌘K")
                                .font(.googleSans(size: 10.5, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .help("Quick Switcher (⌘K)")
                    }
                }
                .padding(.horizontal, 11)
                .liquidGlassSingleLineInput(cornerRadius: 14, isFocused: isSearchFocused, accent: accent)

                // All / Unread Liquid Glass pills
                HStack(spacing: 7) {
                    filterPill(title: store.l10n.filterAll, isSelected: !store.showUnreadOnly) {
                        store.setUnreadFilter(false)
                    }
                    filterPill(
                        title: store.l10n.filterUnread(store.unreadTotalCount),
                        isSelected: store.showUnreadOnly
                    ) {
                        store.setUnreadFilter(true)
                    }
                    Spacer()
                }
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 8)
            .padding(.bottom, 6)

            Rectangle()
                .fill(Color.primary.opacity(0.08))
                .frame(height: 0.5)
                .padding(.horizontal, 14)

            if filteredThreads.isEmpty && store.remoteSearchResults.isEmpty {
                if store.isSearchingRemote {
                    VStack(spacing: 4) {
                        RemoteSearchRowSkeleton(titleWidth: 132)
                        RemoteSearchRowSkeleton(titleWidth: 164)
                        RemoteSearchRowSkeleton(titleWidth: 118)
                        Spacer()
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if store.isLoadingThreads || store.authState != .ready {
                    ScrollView {
                        ThreadListSkeletonView(count: 9, isCompact: store.bubbleDensity == .compact)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                    }
                    .scrollIndicators(.hidden)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    VStack(spacing: 10) {
                        SolarIcon(name: .chatRoundDots, size: 28)
                            .foregroundStyle(.secondary)
                        Text(store.l10n.noConversations)
                            .font(.googleSans(size: 14, weight: .semibold))
                        Text(store.l10n.tryAnotherFilter)
                            .font(.googleSans(size: 12))
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                        if store.hasMoreThreads {
                            Button(store.l10n.loadMoreConversations) {
                                store.loadMoreNativeThreads()
                            }
                            .buttonStyle(.plain)
                            .font(.googleSans(size: 12, weight: .semibold))
                            .foregroundStyle(accent)
                            .disabled(store.isLoadingMoreThreads)
                        }
                    }
                    .padding(24)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                CustomScrollView {
                    LazyVStack(spacing: 4) {
                        if !store.searchQuery.isEmpty && (!store.remoteSearchResults.isEmpty || store.isSearchingRemote) {
                            HStack {
                                Text(store.l10n.remoteResultsHeader)
                                    .font(.googleSans(size: 10.5, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                Spacer()
                            }
                            .padding(.horizontal, 10)
                            .padding(.top, 6)
                            .padding(.bottom, 2)

                            if store.remoteSearchResults.isEmpty && store.isSearchingRemote {
                                RemoteSearchRowSkeleton(titleWidth: 132)
                                RemoteSearchRowSkeleton(titleWidth: 164)
                                RemoteSearchRowSkeleton(titleWidth: 118)
                            } else {
                                ForEach(store.remoteSearchResults) { result in
                                    RemoteSearchRowView(result: result, accentColor: accent) {
                                        store.selectRemoteSearchResult(result)
                                    }
                                }
                            }
                        }

                        ForEach(filteredThreads) { thread in
                            SidebarThreadCell(
                                thread: thread,
                                isSelected: store.selectedThreadID == thread.id,
                                accentColor: accent,
                                isCompact: store.bubbleDensity == .compact,
                                tapToOpenText: store.l10n.tapToOpen,
                                hasUncertainSend: store.hasUncertainSend(threadID: thread.id),
                                uncertainSendHelp: store.l10n.uncertainSendBadge,
                                isPinned: store.pinnedThreadIDs.contains(thread.id),
                                isSelecting: isSelecting,
                                isChecked: selectedIDs.contains(thread.id),
                                isMenuOpen: menuThreadID == thread.id,
                                onSelect: {
                                    if isSelecting {
                                        if !selectedIDs.insert(thread.id).inserted { selectedIDs.remove(thread.id) }
                                    } else {
                                        store.selectThread(thread)
                                    }
                                },
                                onMenu: { point in showMenu(for: thread, at: point) }
                            )
                            .onAppear {
                                if thread.id == filteredThreads.last?.id {
                                    store.loadMoreNativeThreads()
                                }
                            }
                        }
                        if store.isLoadingMoreThreads && store.selectedFolder == .chats {
                            ThreadListSkeletonView(count: 3, isCompact: store.bubbleDensity == .compact)
                                .padding(.top, 4)
                        }
                    }
                    .padding(.leading, 10)
                    .padding(.trailing, 17)
                    .padding(.vertical, 8)
                }
            }
        }
        .onChange(of: store.searchFocusTrigger) { _, _ in
            isSearchFocused = true
        }
        .onChange(of: actionMenu.presentation != nil) { _, showing in
            if !showing { menuThreadID = nil }
        }
        .onChange(of: store.selectedFolder) { _, _ in finishSelection() }
        .alert(item: $confirmation) { item in
            Alert(
                title: Text(item.title),
                message: Text(store.l10n.text("Bạn có chắc muốn thực hiện thao tác này?", "Are you sure you want to continue?")),
                primaryButton: .destructive(Text(store.l10n.text("Xác nhận", "Confirm"))) {
                    store.performSidebarAction(item.action, threadID: item.threadID)
                },
                secondaryButton: .cancel(Text(store.l10n.cancel))
            )
        }
        .alert(store.l10n.text("Không thể thực hiện", "Action failed"), isPresented: Binding(
            get: { store.threadActionErrorMessage != nil },
            set: { if !$0 { store.threadActionErrorMessage = nil } }
        )) {
            Button(store.l10n.close) { store.threadActionErrorMessage = nil }
        } message: {
            Text(store.threadActionErrorMessage ?? "")
        }
    }

    private func finishSelection() {
        isSelecting = false
        selectedIDs = []
    }

    private func showMenu(for thread: Conversation, at point: CGPoint) {
        let l = store.l10n
        let pinned = store.pinnedThreadIDs.contains(thread.id)
        var actions: [AppMenuAction] = []
        if thread.isUnread {
            actions.append(AppMenuAction(title: l.text("Đánh dấu đã đọc", "Mark as read"), icon: .letter) {
                store.performSidebarAction(.read, threadID: thread.id)
            })
        }
        actions.append(AppMenuAction(title: thread.isMuted ? l.unmuteButton : l.muteButton, icon: thread.isMuted ? .bell : .bellOff) {
            store.performSidebarAction(.mute(!thread.isMuted), threadID: thread.id)
        })
        if store.isKnownDirectThread(thread.id) {
            actions.append(AppMenuAction(title: l.text("Xem trang cá nhân", "View profile"), icon: .userCircle) {
                store.performSidebarAction(.profile, threadID: thread.id)
            })
        }
        actions.append(AppMenuAction(title: pinned ? l.text("Bỏ ghim chat", "Unpin chat") : l.text("Ghim chat", "Pin chat"), icon: .pin, startsSection: true) {
            store.setThreadsPinned([thread.id], pinned: !pinned)
        })
        actions.append(AppMenuAction(title: l.text("Chọn đoạn chat", "Select chats"), icon: .checkCircle) {
            isSelecting = true
            selectedIDs = [thread.id]
        })
        if let url = store.conversationURL(for: thread.href) {
            actions.append(AppMenuAction(title: l.text("Sao chép liên kết", "Copy link"), icon: .link) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(url.absoluteString, forType: .string)
            })
        }
        if store.isKnownDirectThread(thread.id) {
            let blocked = store.isThreadBlockedLocally(thread.id)
            actions.append(AppMenuAction(title: blocked ? l.text("Bỏ chặn", "Unblock") : l.text("Chặn", "Block"), icon: .shield, startsSection: true) {
                confirmation = SidebarConfirmation(threadID: thread.id, action: .block(!blocked), title: blocked ? l.text("Bỏ chặn", "Unblock") : l.text("Chặn", "Block"))
            })
        }
        actions.append(AppMenuAction(title: l.archiveThreadLabel, icon: .inboxArchive, startsSection: !store.isKnownDirectThread(thread.id)) {
            store.performSidebarAction(.archive, threadID: thread.id)
        })
        actions.append(AppMenuAction(title: l.text("Xóa đoạn chat", "Delete chat"), icon: .trash, destructive: true) {
            confirmation = SidebarConfirmation(threadID: thread.id, action: .delete, title: l.text("Xóa đoạn chat", "Delete chat"))
        })
        menuThreadID = thread.id
        actionMenu.show(at: point, actions: actions, width: 236)
    }

    private func filterPill(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        InboxFilterPill(title: title, isSelected: isSelected, accent: accent, action: action)
    }
}

private struct SidebarThreadCell: View {
    private let menuDiameter: CGFloat = 30
    let thread: Conversation
    let isSelected: Bool
    let accentColor: Color
    let isCompact: Bool
    let tapToOpenText: String
    let hasUncertainSend: Bool
    let uncertainSendHelp: String
    let isPinned: Bool
    let isSelecting: Bool
    let isChecked: Bool
    let isMenuOpen: Bool
    let onSelect: () -> Void
    let onMenu: (CGPoint) -> Void
    @State private var hovering = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled

    private var showsMenu: Bool { hovering || isMenuOpen }

    private var overlayColor: Color {
        let base = NSColor.windowBackgroundColor
        let tint = isSelected ? NSColor(accentColor) : NSColor.labelColor
        let amount: CGFloat = isSelected
            ? (liquidGlassEnabled ? (colorScheme == .dark ? 0.22 : 0.14) : (colorScheme == .dark ? 0.18 : 0.12))
            : (colorScheme == .dark ? 0.07 : 0.045)
        return Color(nsColor: base.blended(withFraction: amount, of: tint) ?? base)
    }

    var body: some View {
        ZStack(alignment: .trailing) {
            ThreadRowView(thread: thread, isSelected: isSelected, accentColor: accentColor,
                          isCompact: isCompact, tapToOpenText: tapToOpenText,
                          hasUncertainSend: hasUncertainSend, uncertainSendHelp: uncertainSendHelp,
                          isPinned: isPinned, trailingInset: isSelecting ? 38 : 0,
                          isHoveredExternally: hovering)
                .contentShape(Rectangle())
                .onTapGesture(perform: onSelect)
            if isSelecting {
                Image(systemName: isChecked ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(isChecked ? accentColor : Color.secondary)
                    .font(.system(size: 19))
                    .padding(.trailing, 12)
                    .allowsHitTesting(false)
            } else {
                GeometryReader { geometry in
                    ZStack(alignment: .trailing) {
                        Rectangle().fill(overlayColor)
                        .frame(width: menuDiameter * 3)
                        .mask {
                            LinearGradient(colors: [.clear, .black],
                                           startPoint: .leading, endPoint: .trailing)
                        }
                        .scaleEffect(x: showsMenu ? 1 : 0, y: 1, anchor: .trailing)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: showsMenu)
                        .allowsHitTesting(false)

                        Button {
                            let frame = geometry.frame(in: .global)
                            onMenu(CGPoint(x: frame.maxX - 244, y: frame.maxY + 4))
                        } label: {
                            SolarIcon(name: .menuDots, size: 16)
                                .foregroundStyle(colorScheme == .dark ? Color(white: 0.15) : Color.white)
                                .frame(width: menuDiameter, height: menuDiameter)
                                .background { menuButtonSurface }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Chat actions")
                        .scaleEffect(showsMenu ? 1 : 0.72)
                        .opacity(showsMenu ? 1 : 0)
                        .animation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.72).delay(showsMenu ? 0.10 : 0), value: showsMenu)
                        .allowsHitTesting(showsMenu)
                        .accessibilityHidden(!showsMenu)
                        .padding(.trailing, 7)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                }
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }

    @ViewBuilder
    private var menuButtonSurface: some View {
        if liquidGlassEnabled {
            Circle()
                .fill(.regularMaterial)
                .overlay {
                    Circle().fill(colorScheme == .dark ? Color.white.opacity(0.65) : Color.black.opacity(0.38))
                }
                .overlay {
                    Circle().strokeBorder(Color.white.opacity(colorScheme == .dark ? 0.5 : 0.35), lineWidth: 0.75)
                }
                .shadow(color: .black.opacity(0.22), radius: 3, y: 1)
        } else {
            Circle()
                .fill(Color(white: colorScheme == .dark ? 0.72 : 0.58))
                .overlay {
                    Circle().strokeBorder(
                        colorScheme == .dark ? Color.white.opacity(0.5) : Color.black.opacity(0.22),
                        lineWidth: 0.75
                    )
                }
                .shadow(color: .black.opacity(0.12), radius: 3, y: 1)
        }
    }
}

private struct RemoteSearchRowView: View {
    let result: RemoteSearchResult
    let accentColor: Color
    let onTap: () -> Void

    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 10) {
            CachedAvatarView(urlString: result.avatarURL, title: result.title, size: 34)
            Text(result.title)
                .font(.googleSans(size: 13, weight: .medium))
                .lineLimit(1)
            Spacer()
            SolarIcon(name: .arrowToTopRight, size: 11)
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            isHovering ? Color.primary.opacity(0.06) : Color.clear,
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .onHover { isHovering = $0 }
        .onTapGesture(perform: onTap)
    }
}

struct ThreadRowView: View, @MainActor Equatable {
    let thread: Conversation
    let isSelected: Bool
    let accentColor: Color
    let isCompact: Bool
    var tapToOpenText: String = "Tap to open"
    var hasUncertainSend: Bool = false
    var uncertainSendHelp: String = "Send status needs checking"
    var isPinned: Bool = false
    var trailingInset: CGFloat = 0
    var isHoveredExternally: Bool? = nil

    static func == (lhs: ThreadRowView, rhs: ThreadRowView) -> Bool {
        lhs.thread == rhs.thread &&
        lhs.isSelected == rhs.isSelected &&
        lhs.accentColor == rhs.accentColor &&
        lhs.isCompact == rhs.isCompact &&
        lhs.tapToOpenText == rhs.tapToOpenText &&
        lhs.hasUncertainSend == rhs.hasUncertainSend &&
        lhs.uncertainSendHelp == rhs.uncertainSendHelp &&
        lhs.isPinned == rhs.isPinned && lhs.trailingInset == rhs.trailingInset &&
        lhs.isHoveredExternally == rhs.isHoveredExternally
    }

    @State private var isHovering = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled

    private var rowShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: 14, style: .continuous)
    }

    private var selectedTextIsWhite: Bool {
        isSelected && !liquidGlassEnabled && colorScheme == .dark
    }

    private var selectedTextIsBlack: Bool {
        isSelected && colorScheme == .light
    }

    var body: some View {
        HStack(spacing: 11) {
            CachedAvatarView(
                urlString: thread.avatarURL,
                title: thread.title,
                size: isCompact ? 36 : 44
            )
            .overlay {
                if liquidGlassEnabled && thread.isUnread {
                    Circle()
                        .strokeBorder(accentColor.opacity(0.65), lineWidth: 1.5)
                }
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Text(thread.title)
                        .font(.googleSans(size: isCompact ? 13 : 13.5, weight: thread.isUnread ? .bold : .semibold))
                        .foregroundStyle(selectedTextIsWhite ? Color.white : (selectedTextIsBlack ? Color.black : Color.primary))
                        .lineLimit(1)

                    if isPinned {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 9))
                            .foregroundStyle(.secondary)
                            .help("Pinned")
                    }

                    if hasUncertainSend {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.orange)
                            .help(uncertainSendHelp)
                            .accessibilityLabel(uncertainSendHelp)
                    }

                    Spacer(minLength: 4)

                    if !thread.timestampText.isEmpty {
                        Text(thread.timestampText)
                            .font(.googleSans(size: 11, weight: thread.isUnread ? .semibold : .regular))
                            .foregroundStyle(selectedTextIsWhite ? Color.white : (selectedTextIsBlack ? Color.black.opacity(0.75) : (thread.isUnread ? accentColor : .secondary)))
                    }
                }

                HStack(spacing: 5) {
                    Text(thread.snippet.isEmpty ? tapToOpenText : thread.snippet)
                        .font(.googleSans(size: 12, weight: thread.isUnread ? .medium : .regular))
                        .foregroundStyle(selectedTextIsWhite ? Color.white.opacity(0.84) : (selectedTextIsBlack ? Color.black.opacity(0.84) : (thread.isUnread ? Color.primary : Color.secondary)))
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    if thread.isMuted {
                        SolarIcon(name: .bellOff, size: 10)
                            .foregroundStyle(.tertiary)
                            .help("Muted")
                    }

                    if thread.isUnread {
                        Circle()
                            .fill(accentColor)
                            .frame(width: 9, height: 9)
                            .shadow(color: accentColor.opacity(0.65), radius: 5, y: 0)
                    }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.trailing, trailingInset)
        .padding(.vertical, isCompact ? 6 : 8)
        .background {
            if isSelected {
                rowShape
                    .fill(liquidGlassEnabled ? accentColor.opacity(colorScheme == .dark ? 0.22 : 0.14) : accentColor.opacity(colorScheme == .dark ? 0.18 : 0.12))
                    .overlay {
                        if liquidGlassEnabled {
                            rowShape.strokeBorder(
                                LinearGradient(
                                    colors: [
                                        accentColor.opacity(0.45),
                                        Color.white.opacity(colorScheme == .dark ? 0.16 : 0.45)
                                    ],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                ),
                                lineWidth: 0.85
                            )
                        }
                    }
            } else if isHoveredExternally ?? isHovering {
                rowShape
                    .fill(Color.primary.opacity(colorScheme == .dark ? 0.07 : 0.045))
            }
        }
        .contentShape(rowShape)
        .onHover { isHovering = $0 }
        .animation(.easeOut(duration: 0.14), value: isSelected)
    }
}
