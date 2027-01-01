import AppKit
import SwiftUI

struct SidebarView: View {
    @Bindable var store: WorkspaceStore
    var onCollapseChatList: (() -> Void)? = nil
    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled
    @Environment(\.colorScheme) private var colorScheme
    @Environment(AppActionMenuController.self) private var actionMenu
    @AppStorage("zalo.accountBar.enabled") private var showZaloAccountBar = false
    @FocusState private var isSearchFocused: Bool
    @State private var scrollMetrics = ScrollMetricsModel()
    @State private var searchDebounceTask: Task<Void, Never>?
    @State private var menuThreadID: String?
    @State private var isSelecting = false
    @State private var selectedIDs: Set<String> = []
    @State private var confirmation: SidebarConfirmation?

    private struct SidebarConfirmation: Identifiable {
        let id = UUID()
        let threadID: String
        var workspaceItem: WorkspaceConversation? = nil
        let action: SidebarAction
        let title: String
    }

    private var accent: Color {
        store.accentTheme.color
    }

    private var isZaloContactsMode: Bool {
        store.activeProviderID == .zalo && store.selectedFolder == .contacts && store.zaloSession != nil
    }

    private var isMessengerContactsMode: Bool {
        store.activeProviderID == .messenger && store.selectedFolder == .contacts && store.messengerSession != nil
    }

    private var isContactsMode: Bool {
        isZaloContactsMode || isMessengerContactsMode
    }

    private var hasSelectedChat: Bool {
        store.selectedThreadID != nil || store.activeHeader != nil || isContactsMode
    }

    var body: some View {
        let zaloItems = store.activeProviderID == .zalo ? store.zaloInboxConversations : []
        let filteredThreads = store.activeProviderID == .zalo ? zaloItems.map(\.conversation) : store.filteredThreads
        VStack(spacing: 0) {
            // Liquid Glass Sidebar Header
            VStack(spacing: 10) {
                if store.activeProviderID == .zalo, showZaloAccountBar, let zalo = store.zaloAdapter {
                    ZaloAccountBar(adapter: zalo)
                }
                HStack(alignment: .center, spacing: 8) {
                    InboxFolderTitle(store: store)
                    Spacer()
                    HStack(spacing: 6) {
                        InboxSyncButton(
                            state: store.recoveryState,
                            l10n: store.l10n,
                            onSync: { store.forceSync() },
                            onReconnectExpired: { store.promptReauthentication() }
                        )

                        Button {
                            store.openNewChat()
                        } label: {
                            SolarIcon(name: .penNewSquare, size: 15)
                                .foregroundStyle(.primary.opacity(0.85))
                                .frame(width: 34, height: 34)
                                .nativeGlass(in: Circle())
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
                                    .nativeGlass(in: Circle())
                            }
                            .buttonStyle(.plain)
                            .help(store.l10n.inbox.hideChatList)
                            .accessibilityLabel(store.l10n.inbox.hideChatList)
                            .transition(.move(edge: .trailing).combined(with: .opacity))
                        }
                    }
                    .animation(.easeInOut(duration: 0.22), value: hasSelectedChat)
                }

                // Squircle Liquid Glass Search Bar (14pt continuous)
                if !isMessengerContactsMode {
                if isSelecting {
                    HStack {
                        Text(store.l10n.inbox.selectedCount(selectedIDs.count))
                            .font(.googleSans(size: 12, weight: .semibold))
                        Spacer()
                        Button(store.l10n.inbox.pin) {
                            if store.activeProviderID == .zalo {
                                for item in zaloItems where selectedIDs.contains(item.id.storageKey) {
                                    store.setPinned(true, on: item)
                                }
                            } else {
                                let ids = store.filteredThreads.map(\.id).filter { selectedIDs.contains($0) }
                                store.setThreadsPinned(ids, pinned: true)
                            }
                            finishSelection()
                        }
                        .disabled(selectedIDs.isEmpty)
                        Button(store.l10n.inbox.unpin) {
                            if store.activeProviderID == .zalo {
                                for item in zaloItems where selectedIDs.contains(item.id.storageKey) {
                                    store.setPinned(false, on: item)
                                }
                            } else {
                                store.setThreadsPinned(Array(selectedIDs), pinned: false)
                            }
                            finishSelection()
                        }
                        .disabled(selectedIDs.isEmpty)
                        Button(store.l10n.cancel) { finishSelection() }
                    }
                    .buttonStyle(.borderless)
                } else {
                HStack(spacing: 3) {
                    SolarIcon(name: .magnifier, size: 13)
                        .foregroundStyle(.secondary)

                    TextField(store.l10n.chat.searchConversations, text: $store.searchQuery)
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
                        .onChange(of: store.activeProviderID) { _, _ in
                            searchDebounceTask?.cancel()
                            searchDebounceTask = nil
                        }
                        .onDisappear {
                            searchDebounceTask?.cancel()
                            searchDebounceTask = nil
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
                        .help(store.l10n.inbox.quickSwitcherHelp)
                    }
                }
                .padding(.horizontal, 11)
                .liquidGlassSingleLineInput(cornerRadius: 14, isFocused: isSearchFocused, accent: accent)

                // All / Unread Liquid Glass pills
                if store.activeProviderID == .whatsapp, let wa = store.session as? WhatsAppStore {
                    if let sync = wa.historySync, sync.isActive {
                        WhatsAppHistorySyncCard(
                            sync: sync,
                            compact: true,
                            onRefresh: { Task { await wa.refreshSyncStatus() } }
                        )
                    }
                    WhatsAppInboxFilterStrip(store: wa)
                } else if !isContactsMode {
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
                        if store.activeProviderID == .zalo, let zalo = store.zaloSession {
                            ZaloCategoryFilterButton(store: zalo, accounts: store.zaloAdapter?.connectedAccountOptions ?? [],
                                                     accountSelection: $store.zaloInboxAccountIDs)
                                .layoutPriority(1)
                        }
                    }
                }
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

            if store.activeProviderID == .whatsapp, let wa = store.session as? WhatsAppStore,
               wa.selectedInboxFilter != .all && wa.selectedInboxFilter != .unread {
                switch wa.selectedInboxFilter {
                case .communities:
                    WhatsAppCommunitiesView(store: wa)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                case .newsletters:
                    WhatsAppNewslettersView(store: wa)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                case .status:
                    WhatsAppStatusView(store: wa)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                case .broadcasts:
                    WhatsAppBroadcastsView(store: wa)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                case .starred:
                    WhatsAppStarredMessagesView(store: wa) { msg in
                        if let thread = wa.rawThreadsByID[msg.threadId] {
                            wa.selectInboxFilter(.all)
                            wa.selectThread(thread.conversation)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                case .all, .unread:
                    EmptyView()
                }
            } else if isZaloContactsMode, let zalo = store.zaloSession {
                ZaloContactsSidebarList(store: zalo, accent: accent)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if isMessengerContactsMode, let messenger = store.messengerSession {
                MessengerContactsSidebarList(store: messenger, accent: accent, l10n: store.l10n)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if filteredThreads.isEmpty && store.remoteSearchResults.isEmpty {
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
                        if false, case .provider(.zalo) = store.route, let zalo = store.zaloSession,
                           store.searchQuery.isEmpty && !store.showUnreadOnly {
                            ZaloPhoneSyncControls(store: zalo)
                        }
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
                let isCompact = store.bubbleDensity == .compact
                let pinnedSet = store.activeProviderID == .zalo
                    ? Set(store.unifiedPinnedStorageKeys)
                    : Set(store.pinnedThreadIDs)
                let rows = buildInboxRows(
                    filteredThreads: filteredThreads,
                    isCompact: isCompact,
                    pinnedSet: pinnedSet,
                    workspaceItems: zaloItems
                )
                let config = InboxTableRenderConfig(
                    routeKey: "\(store.route):\(store.selectedFolder.rawValue)",
                    isCompact: isCompact,
                    colorScheme: colorScheme,
                    liquidGlassEnabled: liquidGlassEnabled,
                    accentColor: accent
                )
                let actions = InboxTableActions(
                    onSelectRow: { model in
                        if isSelecting {
                            if !selectedIDs.insert(model.stableID).inserted { selectedIDs.remove(model.stableID) }
                        } else if let item = zaloItems.first(where: { $0.id.storageKey == model.stableID }) {
                            store.selectConversation(item)
                        } else {
                            store.selectThread(model.thread)
                        }
                    },
                    onSelectRemoteResult: { result in
                        store.selectRemoteSearchResult(result)
                    },
                    onOpenMenu: { model, point in
                        let item = zaloItems.first(where: { $0.id.storageKey == model.stableID })
                        showMenu(for: model.thread, workspaceItem: item, at: point)
                    },
                    onContextMenu: { model in
                        let item = zaloItems.first(where: { $0.id.storageKey == model.stableID })
                        return buildContextMenu(for: model.thread, workspaceItem: item)
                    },
                    onLoadMore: {
                        store.loadMoreNativeThreads()
                    },
                    onScrollOffsetChanged: { offset in
                        store.rememberInboxScroll(offset, for: store.route)
                    }
                )
                NativeInboxTableView(
                    rows: rows,
                    config: config,
                    scrollMetrics: scrollMetrics,
                    restoredOffset: store.inboxScrollOffset(for: store.route),
                    actions: actions
                )
                .overlay(alignment: .trailing) {
                    CustomScrollbarOverlay(model: scrollMetrics)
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
                message: Text(store.activeProviderID == .instagram && {
                    if case .delete = item.action { return true }; return false
                }() ? store.l10n.inbox.deleteInstagramGroupNote : store.l10n.common.confirmContinue),
                primaryButton: .destructive(Text(store.l10n.common.confirm)) {
                    if let conversation = item.workspaceItem { store.perform(item.action, on: conversation) }
                    else { store.performSidebarAction(item.action, threadID: item.threadID) }
                },
                secondaryButton: .cancel(Text(store.l10n.common.cancel))
            )
        }
        .alert(store.l10n.common.actionFailed, isPresented: Binding(
            get: { store.threadActionErrorMessage != nil },
            set: { if !$0 { store.threadActionErrorMessage = nil } }
        )) {
            Button(store.l10n.close) { store.threadActionErrorMessage = nil }
        } message: {
            Text(store.threadActionErrorMessage ?? "")
        }
        .sheet(isPresented: Binding(
            get: { store.zaloSession?.showCategoryManagement ?? false },
            set: { store.zaloSession?.showCategoryManagement = $0 }
        )) {
            if let zalo = store.zaloSession {
                ZaloCategoryManagementView(store: zalo)
                    .frame(minWidth: 390, minHeight: 462)
            }
        }
    }

    private func buildInboxRows(
        filteredThreads: [Conversation],
        isCompact: Bool,
        pinnedSet: Set<String>,
        workspaceItems: [WorkspaceConversation] = []
    ) -> [InboxTableRow] {
        var rows: [InboxTableRow] = []
        rows.reserveCapacity(filteredThreads.count + 6)
        if !store.searchQuery.isEmpty && (!store.remoteSearchResults.isEmpty || store.isSearchingRemote) {
            rows.append(.remoteSearchHeader(store.l10n.remoteResultsHeader))
            if store.remoteSearchResults.isEmpty && store.isSearchingRemote {
                rows.append(.remoteSearchSkeleton(id: "0", titleWidth: 132))
                rows.append(.remoteSearchSkeleton(id: "1", titleWidth: 164))
                rows.append(.remoteSearchSkeleton(id: "2", titleWidth: 118))
            } else {
                for result in store.remoteSearchResults {
                    rows.append(.remoteSearchResult(result))
                }
            }
        }
        let selColor = store.activeProviderID.inboxThemeColor
        for (index, thread) in filteredThreads.enumerated() {
            let workspaceItem = workspaceItems.indices.contains(index) ? workspaceItems[index] : nil
            let categoryStore = workspaceItem.flatMap { item in
                store.zaloAdapter?.connectedStores.first { $0.account == item.id.account.value }
            } ?? store.zaloSession
            let categoryBadges = store.activeProviderID == .zalo
                ? (categoryStore?.threadCategories[thread.id] ?? []).map { InboxCategoryBadge(name: $0.name, color: $0.color) }
                : []
            rows.append(.thread(InboxRowModel(
                stableID: workspaceItem?.id.storageKey ?? thread.id,
                thread: thread,
                accountAvatar: workspaceItem.flatMap { store.zaloAccountAvatar(for: $0.id.account) },
                isSelected: workspaceItem.map { $0.id == store.selectedConversationID } ?? (store.selectedThreadID == thread.id),
                accentColor: accent,
                selectionColor: selColor,
                isCompact: isCompact,
                tapToOpenText: store.l10n.tapToOpen,
                youLabel: store.l10n.selfBadgeLabel,
                photoLabel: store.l10n.chat.inboxMediaPhoto,
                fileLabel: store.l10n.chat.mediaFile,
                draftPreview: workspaceItem.map { $0.id == store.selectedConversationID ? nil : store.savedDraftText(for: $0) }
                    ?? (thread.id == store.selectedThreadID ? nil : store.session.savedDraftText(for: thread.id)),
                draftStatusText: store.l10n.unsentDraftLabel,
                hasUncertainSend: workspaceItem.map { store.hasUncertainSend(for: $0) } ?? store.hasUncertainSend(threadID: thread.id),
                uncertainSendHelp: store.l10n.uncertainSendBadge,
                isPinned: pinnedSet.contains(workspaceItem?.id.storageKey ?? thread.id),
                isSelecting: isSelecting,
                isChecked: selectedIDs.contains(workspaceItem?.id.storageKey ?? thread.id),
                isMenuOpen: menuThreadID == (workspaceItem?.id.storageKey ?? thread.id),
                provider: nil,
                categoryBadges: categoryBadges
            )))
        }
        if store.isLoadingMoreThreads && store.selectedFolder == .chats {
            rows.append(.loadingMoreSkeleton(count: 3, isCompact: isCompact))
        }
        return rows
    }

    private func buildContextMenu(for thread: Conversation, workspaceItem: WorkspaceConversation? = nil) -> NSMenu {
        let menu = NSMenu()
        for item in sidebarActions(for: thread, workspaceItem: workspaceItem) {
            if item.startsSection { menu.addItem(.separator()) }
            let menuItem = NSMenuItem(title: item.title, action: #selector(InboxMenuTarget.invoke(_:)), keyEquivalent: "")
            let box = InboxMenuActionBox(item.action)
            menuItem.representedObject = box
            menuItem.target = InboxMenuTarget.shared
            menu.addItem(menuItem)
        }
        return menu
    }

    private func finishSelection() {
        isSelecting = false
        selectedIDs = []
    }

    private func sidebarActions(for thread: Conversation, workspaceItem: WorkspaceConversation? = nil) -> [AppMenuAction] {
        let l = store.l10n
        func perform(_ action: SidebarAction) {
            if let workspaceItem { store.perform(action, on: workspaceItem) }
            else { store.performSidebarAction(action, threadID: thread.id) }
        }
        let pinned = workspaceItem.map { store.isPinned($0) } ?? store.pinnedThreadIDs.contains(thread.id)
        let direct = workspaceItem.map { store.isKnownDirectThread($0) } ?? store.isKnownDirectThread(thread.id)
        var actions: [AppMenuAction] = []
        if thread.isUnread {
            actions.append(AppMenuAction(title: l.inbox.markAsRead, icon: .letter) {
                perform(.read)
            })
        }
        actions.append(AppMenuAction(title: thread.isMuted ? l.unmuteButton : l.muteButton, icon: thread.isMuted ? .bell : .bellOff) {
            perform(.mute(!thread.isMuted))
        })
        if direct {
            actions.append(AppMenuAction(title: l.inbox.viewProfile, icon: .userCircle) {
                perform(.profile)
            })
        }
        if store.capabilities.contains(.pinning) {
            actions.append(AppMenuAction(title: pinned ? l.inbox.unpinChat : l.inbox.pinChat, icon: .pin, startsSection: true) {
                if let workspaceItem { store.setPinned(!pinned, on: workspaceItem) }
                else { store.setThreadsPinned([thread.id], pinned: !pinned) }
            })
        }
        let menuZaloStore = workspaceItem.map { item in
            store.zaloAdapter?.connectedStores.first { $0.account == item.id.account.value }
        } ?? store.zaloSession
        if store.activeProviderID == .zalo, let zalo = menuZaloStore {
            let assigned = Set(zalo.threadCategories[thread.id, default: []].map(\.id))
            let categoryActions = zalo.categories.map { category in
                AppMenuAction(title: category.name, icon: .tagHorizontal, iconColor: Color(categoryHex: category.color), showsCheckmark: assigned.contains(category.id)) {
                    var updated = Set(zalo.threadCategories[thread.id, default: []].map(\.id))
                    if updated.contains(category.id) { updated.remove(category.id) }
                    else { updated.insert(category.id) }
                    Task { await zalo.assignCategories(Array(updated), to: thread.id) }
                }
            } + [AppMenuAction(title: l.inbox.manageCategories, icon: .settings, startsSection: true) {
                zalo.showCategoryManagement = true
            }]
            actions.append(AppMenuAction(title: l.inbox.category, icon: .layersMinimalistic, isSelected: !assigned.isEmpty, children: categoryActions))
        }
        if store.capabilities.contains(.conversationManagement) {
            actions.append(AppMenuAction(title: l.inbox.selectChats, icon: .checkCircle) {
                isSelecting = true
                selectedIDs = [workspaceItem?.id.storageKey ?? thread.id]
            })
            if let url = store.conversationURL(for: thread.href) {
                actions.append(AppMenuAction(title: l.inbox.copyLink, icon: .link) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(url.absoluteString, forType: .string)
                })
            }
            actions.append(AppMenuAction(title: l.archiveThreadLabel, icon: .inboxArchive, startsSection: !direct) {
                perform(.archive)
            })
        }
        if store.capabilities.contains(.blocking), direct {
            let blocked = workspaceItem.map { store.isThreadBlockedLocally($0) } ?? store.isThreadBlockedLocally(thread.id)
            actions.append(AppMenuAction(title: blocked ? l.inbox.unblock : l.inbox.block, icon: .shield, startsSection: true) {
                confirmation = SidebarConfirmation(threadID: thread.id, workspaceItem: workspaceItem, action: .block(!blocked), title: blocked ? l.inbox.unblock : l.inbox.block)
            })
        }
        if store.capabilities.contains(.deletion) {
            actions.append(AppMenuAction(title: l.inbox.deleteChat, icon: .trash, destructive: true) {
                confirmation = SidebarConfirmation(threadID: thread.id, workspaceItem: workspaceItem, action: .delete, title: l.inbox.deleteChat)
            })
        }
        return actions
    }

    private func showMenu(for thread: Conversation, workspaceItem: WorkspaceConversation? = nil, at point: CGPoint) {
        menuThreadID = workspaceItem?.id.storageKey ?? thread.id
        actionMenu.show(at: point, actions: sidebarActions(for: thread, workspaceItem: workspaceItem), width: 236)
    }

    private func filterPill(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        InboxFilterPill(title: title, isSelected: isSelected, accent: accent, action: action)
    }
}

private struct SidebarThreadCell: View {
    let thread: Conversation
    let isSelected: Bool
    let accentColor: Color
    let selectionColor: Color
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
    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled

    private var showsMenu: Bool { hovering || isMenuOpen }

    private var overlayColor: Color {
        inboxHoverOverlayColor(isSelected: isSelected, selectionColor: selectionColor,
                               liquidGlassEnabled: liquidGlassEnabled, colorScheme: colorScheme)
    }

    var body: some View {
        ZStack(alignment: .trailing) {
            ThreadRowView(thread: thread, isSelected: isSelected, accentColor: accentColor,
                          isCompact: isCompact, tapToOpenText: tapToOpenText,
                          hasUncertainSend: hasUncertainSend, uncertainSendHelp: uncertainSendHelp,
                          isPinned: isPinned, trailingInset: isSelecting ? 38 : 0,
                          isHoveredExternally: hovering, selectionColor: selectionColor)
                .contentShape(Rectangle())
                .onTapGesture(perform: onSelect)
            if isSelecting {
                Image(systemName: isChecked ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(isChecked ? accentColor : Color.secondary)
                    .font(.system(size: 19))
                    .padding(.trailing, 12)
                    .allowsHitTesting(false)
            } else {
                InboxHoverActionsOverlay(isVisible: showsMenu, overlayColor: overlayColor, onOpen: onMenu)
            }
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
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
    var youLabel: String = "You"
    var draftPreview: String? = nil
    var draftStatusText: String = "Draft"
    var hasUncertainSend: Bool = false
    var uncertainSendHelp: String = "Send status needs checking"
    var isPinned: Bool = false
    var trailingInset: CGFloat = 0
    var isHoveredExternally: Bool? = nil
    var provider: MessagingProviderID? = nil
    var selectionColor: Color? = nil

    static func == (lhs: ThreadRowView, rhs: ThreadRowView) -> Bool {
        lhs.thread == rhs.thread &&
        lhs.isSelected == rhs.isSelected &&
        lhs.accentColor == rhs.accentColor &&
        lhs.isCompact == rhs.isCompact &&
        lhs.tapToOpenText == rhs.tapToOpenText &&
        lhs.youLabel == rhs.youLabel &&
        lhs.draftPreview == rhs.draftPreview &&
        lhs.draftStatusText == rhs.draftStatusText &&
        lhs.hasUncertainSend == rhs.hasUncertainSend &&
        lhs.uncertainSendHelp == rhs.uncertainSendHelp &&
        lhs.isPinned == rhs.isPinned && lhs.trailingInset == rhs.trailingInset &&
        lhs.isHoveredExternally == rhs.isHoveredExternally && lhs.provider == rhs.provider &&
        lhs.selectionColor == rhs.selectionColor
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

    private var avatarSize: CGFloat { isCompact ? 36 : 44 }
    private var selectionTint: Color { provider?.inboxThemeColor ?? selectionColor ?? accentColor }

    var body: some View {
        HStack(spacing: 11) {
            ConversationAvatarView(
                urlString: thread.avatarURL,
                title: thread.title,
                members: thread.avatarMembers,
                size: avatarSize,
                memberCount: thread.memberCount
            )
            .overlay {
                if liquidGlassEnabled && thread.isUnread {
                    Circle()
                        .strokeBorder(accentColor.opacity(0.65), lineWidth: 1.5)
                }
            }
            .providerBadgeCutout(
                provider: provider,
                markSize: avatarSize * 0.576,
                offset: CGSize(width: -avatarSize * 0.30, height: -avatarSize * 0.30),
                gap: 1
            )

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
                            .help(L10n(language: AppLanguage(rawValue: UserDefaults.standard.string(forKey: SettingsService.PrefKey.appLanguage) ?? "") ?? .system).inbox.pinned)
                    }

                    if hasUncertainSend {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.orange)
                            .help(uncertainSendHelp)
                            .accessibilityLabel(uncertainSendHelp)
                    }

                    Spacer(minLength: 4)

                    if let draft = draftPreview, !draft.isEmpty {
                        Text(draftStatusText)
                            .font(.googleSans(size: 11, weight: .medium))
                            .foregroundStyle(selectedTextIsWhite ? Color.white : Color.red)
                    } else if !thread.timestampText.isEmpty {
                        Text(thread.timestampText)
                            .font(.googleSans(size: 11, weight: thread.isUnread ? .semibold : .regular))
                            .foregroundStyle(selectedTextIsWhite ? Color.white : (selectedTextIsBlack ? Color.black.opacity(0.75) : (thread.isUnread ? accentColor : .secondary)))
                    }
                }

                HStack(spacing: 5) {
                    let rowL10n = L10n(language: AppLanguage(rawValue: UserDefaults.standard.string(forKey: SettingsService.PrefKey.appLanguage) ?? "") ?? .system)
                    let snippetColor: Color = selectedTextIsWhite ? Color.white.opacity(0.84) : (selectedTextIsBlack ? Color.black.opacity(0.84) : (thread.isUnread ? Color.primary : Color.secondary))
                    if let draft = draftPreview, !draft.isEmpty {
                        Text(draft)
                            .font(.googleSans(size: 12, weight: thread.isUnread ? .medium : .regular))
                            .foregroundStyle(snippetColor)
                            .lineLimit(1)
                    } else {
                        let display = thread.snippetDisplay(
                            youLabel: youLabel,
                            fallback: tapToOpenText,
                            photoLabel: rowL10n.chat.inboxMediaPhoto,
                            fileLabel: rowL10n.chat.mediaFile
                        )
                        HStack(spacing: 4) {
                            if !display.prefix.isEmpty {
                                Text(display.prefix)
                                    .font(.googleSans(size: 12, weight: thread.isUnread ? .medium : .regular))
                                    .foregroundStyle(snippetColor)
                                    .lineLimit(1)
                            }
                            if let icon = display.icon {
                                Group {
                                    switch icon {
                                    case .gallery:
                                        SolarIcon(name: .gallery, size: 12)
                                    case .paperclip:
                                        SolarIcon(name: .paperclip, size: 12)
                                    }
                                }
                                .foregroundStyle(snippetColor)
                            }
                            Text(display.text)
                                .font(.googleSans(size: 12, weight: thread.isUnread ? .medium : .regular))
                                .foregroundStyle(snippetColor)
                                .lineLimit(1)
                        }
                    }

                    Spacer(minLength: 4)

                    if thread.isMuted {
                        SolarIcon(name: .bellOff, size: 10)
                            .foregroundStyle(.tertiary)
                            .help(L10n(language: AppLanguage(rawValue: UserDefaults.standard.string(forKey: SettingsService.PrefKey.appLanguage) ?? "") ?? .system).inbox.mutedBadge)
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
            if isSelected && liquidGlassEnabled {
                if #available(macOS 26.0, *) {
                    Color.clear
                        .glassEffect(
                            .regular.tint(selectionTint.opacity(colorScheme == .dark ? 0.30 : 0.20)),
                            in: rowShape
                        )
                } else {
                    rowShape
                        .fill(.regularMaterial)
                        .overlay {
                            rowShape.fill(selectionTint.opacity(colorScheme == .dark ? 0.22 : 0.14))
                        }
                }
            } else if isSelected {
                rowShape
                    .fill(selectionTint.opacity(colorScheme == .dark ? 0.18 : 0.12))
            } else if isHoveredExternally ?? isHovering {
                rowShape
                    .fill(Color.primary.opacity(colorScheme == .dark ? 0.07 : 0.045))
            }
        }
        .background(alignment: .leading) {
            if let provider {
                LinearGradient(stops: [
                    .init(color: provider.inboxThemeColor.opacity(0.72), location: 0),
                    .init(color: provider.inboxThemeColor.opacity(0.56), location: 0.25),
                    .init(color: provider.inboxThemeColor.opacity(0.30), location: 0.52),
                    .init(color: provider.inboxThemeColor.opacity(0.09), location: 0.78),
                    .init(color: provider.inboxThemeColor.opacity(0), location: 1)
                ], startPoint: .leading, endPoint: .trailing)
                    .frame(width: avatarSize * 3)
                    .allowsHitTesting(false)
            }
        }
        .clipShape(rowShape)
        .contentShape(rowShape)
        .onHover { isHovering = $0 }
        .animation(.easeOut(duration: 0.14), value: isSelected)
    }
}
