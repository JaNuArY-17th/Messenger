import SwiftUI

struct SidebarView: View {
    @Bindable var store: MessengerStore
    var onCollapseChatList: (() -> Void)? = nil
    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled
    @Environment(\.colorScheme) private var colorScheme
    @Environment(AppActionMenuController.self) private var actionMenu
    @FocusState private var isSearchFocused: Bool
    @State private var searchDebounceTask: Task<Void, Never>?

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
                    Text(store.l10n.folderTitle(store.selectedFolder))
                        .font(.googleSans(size: 20, weight: .bold))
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
                HStack(spacing: 7) {
                    SolarIcon(name: .magnifier, size: 13)
                        .foregroundStyle(.secondary)

                    TextField(store.l10n.searchMessenger, text: $store.searchQuery)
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
                            ThreadRowView(
                                thread: thread,
                                isSelected: store.selectedThreadID == thread.id,
                                accentColor: accent,
                                isCompact: store.bubbleDensity == .compact,
                                tapToOpenText: store.l10n.tapToOpen,
                                hasUncertainSend: store.hasUncertainSend(threadID: thread.id),
                                uncertainSendHelp: store.l10n.uncertainSendBadge
                            )
                            .equatable()
                            .onTapGesture {
                                store.selectThread(thread)
                            }
                            .onAppear {
                                if thread.id == filteredThreads.last?.id {
                                    store.loadMoreNativeThreads()
                                }
                            }
                            .overlay {
                                AppContextMenuTrigger { point in
                                    var actions = [AppMenuAction(
                                        title: thread.isMuted ? store.l10n.unmuteButton : store.l10n.muteButton,
                                        icon: thread.isMuted ? .bell : .bellOff
                                    ) {
                                        store.selectThread(thread)
                                        store.toggleMuteActiveThread()
                                    }]
                                    if let url = URL(string: "https://www.messenger.com\(thread.href)") {
                                        actions.append(AppMenuAction(title: store.l10n.copyMessengerLink, icon: .link) {
                                            NSPasteboard.general.clearContents()
                                            NSPasteboard.general.setString(url.absoluteString, forType: .string)
                                        })
                                    }
                                    actionMenu.show(at: point, actions: actions)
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
    }

    private func filterPill(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.googleSans(size: 11.5, weight: isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected ? accent : .secondary)
                .padding(.horizontal, 11)
                .padding(.vertical, 5)
                .liquidGlassPill(selected: isSelected, accent: accent)
        }
        .buttonStyle(.plain)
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
    let thread: ThreadItem
    let isSelected: Bool
    let accentColor: Color
    let isCompact: Bool
    var tapToOpenText: String = "Tap to open"
    var hasUncertainSend: Bool = false
    var uncertainSendHelp: String = "Send status needs checking"

    static func == (lhs: ThreadRowView, rhs: ThreadRowView) -> Bool {
        lhs.thread == rhs.thread &&
        lhs.isSelected == rhs.isSelected &&
        lhs.accentColor == rhs.accentColor &&
        lhs.isCompact == rhs.isCompact &&
        lhs.tapToOpenText == rhs.tapToOpenText &&
        lhs.hasUncertainSend == rhs.hasUncertainSend &&
        lhs.uncertainSendHelp == rhs.uncertainSendHelp
    }

    @State private var isHovering = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled

    private var rowShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: 14, style: .continuous)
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
                        .foregroundStyle(isSelected && !liquidGlassEnabled ? Color.white : Color.primary)
                        .lineLimit(1)

                    if thread.isE2EE {
                        SolarIcon(name: .lock, size: 9)
                            .foregroundStyle(.tertiary)
                            .help("End-to-end encrypted")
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
                            .foregroundStyle(isSelected && !liquidGlassEnabled ? Color.white : (thread.isUnread ? accentColor : .secondary))
                    }
                }

                HStack(spacing: 5) {
                    Text(thread.snippet.isEmpty ? tapToOpenText : thread.snippet)
                        .font(.googleSans(size: 12, weight: thread.isUnread ? .medium : .regular))
                        .foregroundStyle(isSelected && !liquidGlassEnabled ? Color.white.opacity(0.84) : (thread.isUnread ? Color.primary : Color.secondary))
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
            } else if isHovering {
                rowShape
                    .fill(Color.primary.opacity(colorScheme == .dark ? 0.07 : 0.045))
            }
        }
        .contentShape(rowShape)
        .onHover { isHovering = $0 }
        .animation(.easeOut(duration: 0.14), value: isSelected)
    }
}
