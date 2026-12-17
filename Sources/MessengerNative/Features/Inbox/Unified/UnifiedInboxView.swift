import SwiftUI

struct UnifiedInboxView: View {
    @Bindable var store: WorkspaceStore
    var onCollapseChatList: (() -> Void)? = nil
    @FocusState private var searchFocused: Bool
    @State private var deletion: WorkspaceConversation?

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 10) {
                HStack(alignment: .center, spacing: 8) {
                    Text(store.l10n.text("Inbox chung", "Unified inbox"))
                        .font(.googleSans(size: 20, weight: .bold))
                    Spacer()
                    UnifiedNewChatButton(store: store)
                    if store.selectedConversationID != nil, let onCollapseChatList {
                        InboxCollapseButton(action: onCollapseChatList)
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
                CustomScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(store.unifiedConversations) { item in
                            Button {
                                store.selectConversation(item)
                            } label: {
                                VStack(alignment: .trailing, spacing: 0) {
                                    ThreadRowView(
                                        thread: item.conversation,
                                        isSelected: store.selectedConversationID == item.id,
                                        accentColor: store.accentTheme.color,
                                        isCompact: store.bubbleDensity == .compact,
                                        tapToOpenText: store.l10n.tapToOpen
                                    )
                                    Text(item.id.account.provider.title)
                                        .font(.googleSans(size: 10, weight: .medium))
                                        .foregroundStyle(.secondary)
                                        .padding(.trailing, 12)
                                }
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                if item.conversation.isUnread {
                                    Button(store.l10n.text("Đánh dấu đã đọc", "Mark as read")) { store.perform(.read, on: item) }
                                }
                                Button(item.conversation.isMuted ? store.l10n.unmuteButton : store.l10n.muteButton) {
                                    store.perform(.mute(!item.conversation.isMuted), on: item)
                                }
                                Button(store.isPinned(item) ? store.l10n.text("Bỏ ghim", "Unpin") : store.l10n.text("Ghim", "Pin")) {
                                    store.setPinned(!store.isPinned(item), on: item)
                                }
                                Button(store.l10n.archiveThreadLabel) { store.perform(.archive, on: item) }
                                Button(store.l10n.text("Xóa hội thoại", "Delete conversation"), role: .destructive) { deletion = item }
                            }
                        }
                        if store.hasMoreUnified && store.unifiedSearch.isEmpty && !store.unifiedUnreadOnly {
                            Button(store.l10n.text("Tải thêm", "Load more")) { store.loadMoreUnified() }
                                .buttonStyle(.plain)
                                .padding(8)
                        }
                    }
                    .padding(.leading, 10)
                    .padding(.trailing, 17)
                    .padding(.vertical, 8)
                }
            }
        }
        .confirmationDialog(
            store.l10n.text("Xóa hội thoại?", "Delete conversation?"),
            isPresented: Binding(get: { deletion != nil }, set: { if !$0 { deletion = nil } }),
            presenting: deletion
        ) { item in
            Button(store.l10n.text("Xóa", "Delete"), role: .destructive) { store.perform(.delete, on: item) }
            Button(store.l10n.cancel, role: .cancel) {}
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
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
