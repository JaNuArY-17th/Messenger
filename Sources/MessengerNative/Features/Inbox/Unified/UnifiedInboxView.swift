import SwiftUI

struct UnifiedInboxView: View {
    @Bindable var store: WorkspaceStore
    var onCollapseChatList: (() -> Void)? = nil
    @FocusState private var searchFocused: Bool
    @State private var scrollMetrics = ScrollMetricsModel()
    @State private var deletion: WorkspaceConversation?
    @State private var blocking: WorkspaceConversation?
    @State private var menuConversationID: WorkspaceConversationID?
    @Environment(AppActionMenuController.self) private var actionMenu
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 10) {
                HStack(alignment: .center, spacing: 8) {
                    Text(store.allInboxTitle)
                        .font(.googleSans(size: 20, weight: .bold))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .layoutPriority(1)
                    Spacer(minLength: 8)
                    HStack(spacing: 6) {
                        InboxSyncButton(
                            state: store.unifiedRecoveryState,
                            l10n: store.l10n,
                            onSync: { store.syncConnectedProviders() },
                            onReconnectExpired: { store.signOutExpiredProviders() }
                        )
                        UnifiedNewChatButton(store: store)
                        if store.selectedConversationID != nil, let onCollapseChatList {
                            InboxCollapseButton(action: onCollapseChatList)
                        }
                    }
                }
                HStack(spacing: 7) {
                    SolarIcon(name: .magnifier, size: 13).foregroundStyle(.secondary)
                    TextField(store.l10n.text("Tìm hội thoại", "Search conversations"), text: $store.unifiedSearch)
                        .textFieldStyle(.plain)
                        .font(.googleSans(size: 12))
                        .focused($searchFocused)
                        .onChange(of: store.searchFocusTrigger) { _, _ in searchFocused = true }
                    if !store.unifiedSearch.isEmpty {
                        Button { store.unifiedSearch = "" } label: {
                            SolarIcon(name: .closeCircle, size: 13).foregroundStyle(.secondary)
                        }.buttonStyle(.plain)
                    } else {
                        Button { store.showQuickSwitcher = true } label: {
                            Text("⌘K").font(.googleSans(size: 10.5, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }.buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 11)
                .liquidGlassSingleLineInput(cornerRadius: 14, isFocused: searchFocused, accent: store.accentTheme.color)
                HStack(spacing: 7) {
                    InboxFilterPill(title: store.l10n.filterAll, isSelected: !store.unifiedUnreadOnly, accent: store.accentTheme.color) {
                        store.unifiedUnreadOnly = false
                    }
                    InboxFilterPill(title: store.l10n.filterUnread(store.totalUnreadCount), isSelected: store.unifiedUnreadOnly, accent: store.accentTheme.color) {
                        store.unifiedUnreadOnly = true
                    }
                    Spacer()
                    if let zalo = store.zaloSession, let adapter = store.zaloAdapter,
                       !adapter.connectedStores.isEmpty {
                        ZaloCategoryFilterButton(store: zalo, accounts: adapter.connectedAccountOptions,
                                                 accountSelection: $store.unifiedZaloAccountIDs)
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 8)
            .padding(.bottom, 6)
            Rectangle().fill(Color.primary.opacity(0.08)).frame(height: 0.5).padding(.horizontal, 14)

            if store.unifiedConversations.isEmpty && store.isLoadingThreads {
                ThreadListSkeletonView(count: 9, isCompact: store.bubbleDensity == .compact)
            } else if store.unifiedConversations.isEmpty {
                Text(store.l10n.text("Không có hội thoại", "No conversations"))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                let isCompact = store.bubbleDensity == .compact
                let rows = buildUnifiedRows(isCompact: isCompact)
                let config = InboxTableRenderConfig(
                    routeKey: "unified",
                    isCompact: isCompact,
                    colorScheme: colorScheme,
                    liquidGlassEnabled: liquidGlassEnabled,
                    accentColor: store.accentTheme.color
                )
                let tableActions = makeUnifiedTableActions()
                NativeInboxTableView(
                    rows: rows,
                    config: config,
                    scrollMetrics: scrollMetrics,
                    restoredOffset: store.inboxScrollOffset(for: .unified),
                    actions: tableActions
                )
                .overlay(alignment: .trailing) {
                    CustomScrollbarOverlay(model: scrollMetrics)
                }
            }
        }
        .onChange(of: actionMenu.presentation != nil) { _, showing in
            if !showing { menuConversationID = nil }
        }
        .confirmationDialog(
            store.l10n.text("Xóa hội thoại?", "Delete conversation?"),
            isPresented: Binding(get: { deletion != nil }, set: { if !$0 { deletion = nil } }),
            presenting: deletion
        ) { item in
            Button(store.l10n.text("Xóa", "Delete"), role: .destructive) { store.perform(.delete, on: item) }
            Button(store.l10n.cancel, role: .cancel) {}
        } message: { item in
            if item.id.account.provider == .instagram {
                Text("Deleting an Instagram group also leaves the group.")
            }
        }
        .alert(store.l10n.text("Chặn hội thoại?", "Block conversation?"), isPresented: Binding(
            get: { blocking != nil }, set: { if !$0 { blocking = nil } }
        )) {
            if let item = blocking {
                Button(store.l10n.text("Xác nhận", "Confirm"), role: .destructive) {
                    store.perform(.block(!store.isThreadBlockedLocally(item)), on: item)
                    blocking = nil
                }
            }
            Button(store.l10n.cancel, role: .cancel) { blocking = nil }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func makeUnifiedTableActions() -> InboxTableActions {
        InboxTableActions(
            onSelectRow: { model in
                if let item = store.unifiedConversations.first(where: { $0.id.storageKey == model.stableID }) {
                    store.selectConversation(item)
                }
            },
            onSelectRemoteResult: { _ in },
            onOpenMenu: { model, point in
                if let item = store.unifiedConversations.first(where: { $0.id.storageKey == model.stableID }) {
                    showActions(for: item, at: point)
                }
            },
            onContextMenu: { model in
                guard let item = store.unifiedConversations.first(where: { $0.id.storageKey == model.stableID }) else { return nil }
                let menu = NSMenu()
                for act in actions(for: item) {
                    if act.startsSection { menu.addItem(.separator()) }
                    let mi = NSMenuItem(title: act.title, action: #selector(InboxMenuTarget.invoke(_:)), keyEquivalent: "")
                    mi.representedObject = InboxMenuActionBox(act.action)
                    mi.target = InboxMenuTarget.shared
                    menu.addItem(mi)
                }
                return menu
            },
            onLoadMore: {
                if store.hasMoreUnified && store.unifiedSearch.isEmpty && !store.unifiedUnreadOnly {
                    store.loadMoreUnified()
                }
            },
            onScrollOffsetChanged: { offset in
                store.rememberInboxScroll(offset, for: .unified)
            }
        )
    }

    private func buildUnifiedRows(isCompact: Bool) -> [InboxTableRow] {
        var rows: [InboxTableRow] = []
        let list = store.unifiedConversations
        rows.reserveCapacity(list.count + 1)
        for item in list {
            let provider = item.id.account.provider
            rows.append(.thread(InboxRowModel(
                stableID: item.id.storageKey,
                thread: item.conversation,
                accountAvatar: store.zaloAccountAvatar(for: item.id.account),
                isSelected: store.selectedConversationID == item.id,
                accentColor: store.accentTheme.color,
                selectionColor: provider.inboxThemeColor,
                isCompact: isCompact,
                tapToOpenText: store.l10n.tapToOpen,
                youLabel: store.l10n.selfBadgeLabel,
                draftPreview: item.id == store.selectedConversationID ? nil : store.savedDraftText(for: item),
                draftStatusText: store.l10n.unsentDraftLabel,
                hasUncertainSend: false,
                uncertainSendHelp: "",
                isPinned: store.isPinned(item),
                isSelecting: false,
                isChecked: false,
                isMenuOpen: menuConversationID == item.id,
                provider: provider
            )))
        }
        if store.hasMoreUnified && store.unifiedSearch.isEmpty && !store.unifiedUnreadOnly {
            rows.append(.loadMoreUnifiedButton(store.l10n.text("Tải thêm", "Load more")))
        }
        return rows
    }

    private func showActions(for item: WorkspaceConversation, at point: CGPoint) {
        menuConversationID = item.id
        actionMenu.show(at: point, actions: actions(for: item), width: 236)
    }

    private func actions(for item: WorkspaceConversation) -> [AppMenuAction] {
        let l = store.l10n
        let thread = item.conversation
        let capabilities = store.capabilities(for: item.id.account.provider)
        let direct = store.isKnownDirectThread(item)
        var actions: [AppMenuAction] = []
        if thread.isUnread {
            actions.append(AppMenuAction(title: l.text("Đánh dấu đã đọc", "Mark as read"), icon: .letter) {
                store.perform(.read, on: item)
            })
        }
        actions.append(AppMenuAction(title: thread.isMuted ? l.unmuteButton : l.muteButton, icon: thread.isMuted ? .bell : .bellOff) {
            store.perform(.mute(!thread.isMuted), on: item)
        })
        if direct {
            actions.append(AppMenuAction(title: l.text("Xem trang cá nhân", "View profile"), icon: .userCircle) {
                store.perform(.profile, on: item)
            })
        }
        if capabilities.contains(.pinning) {
            let pinned = store.isPinned(item)
            actions.append(AppMenuAction(title: pinned ? l.text("Bỏ ghim chat", "Unpin chat") : l.text("Ghim chat", "Pin chat"), icon: .pin, startsSection: true) {
                store.setPinned(!pinned, on: item)
            })
        }
        if capabilities.contains(.conversationManagement) {
            actions.append(AppMenuAction(title: l.archiveThreadLabel, icon: .inboxArchive, startsSection: !direct) {
                store.perform(.archive, on: item)
            })
        }
        if capabilities.contains(.blocking), direct {
            let blocked = store.isThreadBlockedLocally(item)
            actions.append(AppMenuAction(title: blocked ? l.text("Bỏ chặn", "Unblock") : l.text("Chặn", "Block"), icon: .shield, startsSection: true) {
                if blocked { store.perform(.block(false), on: item) }
                else { blocking = item }
            })
        }
        if capabilities.contains(.deletion) {
            actions.append(AppMenuAction(title: l.text("Xóa đoạn chat", "Delete chat"), icon: .trash, destructive: true) {
                deletion = item
            })
        }
        return actions
    }

}

private struct UnifiedChatHoverActions: ViewModifier {
    let isSelected: Bool
    let selectionColor: Color
    let isMenuOpen: Bool
    let onOpen: (CGPoint) -> Void
    @State private var hovering = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled

    func body(content: Content) -> some View {
        content
            .overlay {
                InboxHoverActionsOverlay(
                    isVisible: hovering || isMenuOpen,
                    overlayColor: inboxHoverOverlayColor(
                        isSelected: isSelected, selectionColor: selectionColor,
                        liquidGlassEnabled: liquidGlassEnabled, colorScheme: colorScheme
                    ),
                    onOpen: onOpen
                )
            }
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
    }
}

private struct UnifiedNewChatButton: View {
    let store: WorkspaceStore
    @Environment(AppActionMenuController.self) private var menu
    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled
    @State private var anchor = CGRect.zero

    var body: some View {
        Button {
            let providers = store.connectedProviders
            if providers.count == 1, let provider = providers.first {
                store.openNewChat(for: provider)
            } else {
                let actions = providers.map { provider in
                    AppMenuAction(title: provider.title, icon: .penNewSquare) {
                        store.openNewChat(for: provider)
                    }
                }
                menu.show(at: CGPoint(x: anchor.minX, y: anchor.maxY + 5), actions: actions)
            }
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
        .background {
            GeometryReader { geometry in
                let frame = geometry.frame(in: .global)
                Color.clear.onAppear { anchor = frame }.onChange(of: frame) { _, value in anchor = value }
            }.allowsHitTesting(false)
        }
    }
}
