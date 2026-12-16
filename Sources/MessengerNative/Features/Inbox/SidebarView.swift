import SwiftUI

struct SidebarView: View {
    @Bindable var store: MessengerStore
    var focusOnAppear = false
    let onCollapse: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @FocusState private var isSearchFocused: Bool
    @State private var searchDebounceTask: Task<Void, Never>?

    private var accent: Color {
        store.accentTheme == .messengerBlue ? palette.brand : store.accentTheme.color
    }

    private var palette: MessengerDesktop { MessengerDesktop(scheme: colorScheme) }

    private func headerIcon(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(.primary)
            .frame(width: 36, height: 36)
            .background(palette.field, in: Circle())
            .contentShape(Circle())
    }

    #if DEBUG && INJECTION
    @ObservedObject var injection = InjectionObserver.shared
    #endif

    var body: some View {
        let filteredThreads = store.filteredThreads
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Text(store.showUnreadOnly ? store.l10n.filterUnread(store.unreadTotalCount) : store.l10n.folderTitle(store.selectedFolder))
                    .font(.system(size: 24, weight: .bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
                Spacer(minLength: 8)
                HStack(spacing: 12) {
                    Menu {
                        Toggle(store.l10n.filterUnread(store.unreadTotalCount), isOn: Binding(
                            get: { store.showUnreadOnly }, set: { store.setUnreadFilter($0) }
                        ))
                        Button(store.l10n.search) { store.showQuickSwitcher = true }
                    } label: {
                        headerIcon("ellipsis")
                    }
                    .menuStyle(.button)
                    .menuIndicator(.hidden)
                    .accessibilityLabel(store.l10n.text("Tùy chọn", "Options"))

                    Button { store.openNewChat() } label: {
                        headerIcon("square.and.pencil")
                    }
                    .help(store.l10n.newChat)
                    .accessibilityLabel(store.l10n.newChat)

                    let collapseLabel = store.l10n.text("Ẩn danh sách chat", "Hide chat list")
                    Button(action: onCollapse) { headerIcon("sidebar.left") }
                        .help(collapseLabel)
                        .accessibilityLabel(collapseLabel)
                        .keyboardShortcut("s", modifiers: [.control, .command])
                        .disabled(store.isE2EEPinChallengeActive || (store.selectedThreadID == nil && store.activeHeader == nil))
                }
                .buttonStyle(.plain)
                .fixedSize()
            }
            .frame(height: 56)
            .padding(.horizontal, 16)

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(palette.secondary)
                TextField("", text: $store.searchQuery, prompt: Text(store.l10n.searchMessenger).foregroundColor(palette.secondary))
                    .accessibilityLabel(store.l10n.searchMessenger)
                    .textFieldStyle(.plain)
                    .font(.system(size: 15))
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
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 36)
            .background(palette.field, in: Capsule())
            .overlay {
                if isSearchFocused {
                    Capsule().strokeBorder(palette.brand, lineWidth: 1.5)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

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
                            .padding(.horizontal, 8)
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
                    LazyVStack(spacing: 0) {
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
                            .contextMenu {
                                Button {
                                    store.selectThread(thread)
                                    store.toggleMuteActiveThread()
                                } label: {
                                    Label(
                                        thread.isMuted ? store.l10n.unmuteButton : store.l10n.muteButton,
                                        systemImage: thread.isMuted ? "bell" : "bell.slash"
                                    )
                                }
                                if let url = URL(string: "https://www.messenger.com\(thread.href)") {
                                    Button {
                                        NSPasteboard.general.clearContents()
                                        NSPasteboard.general.setString(url.absoluteString, forType: .string)
                                    } label: {
                                        Label(store.l10n.copyMessengerLink, systemImage: "link")
                                    }
                                }
                            }
                        }
                        if store.isLoadingMoreThreads && store.selectedFolder == .chats {
                            ThreadListSkeletonView(count: 3, isCompact: store.bubbleDensity == .compact)
                                .padding(.top, 4)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.bottom, 8)
                }
            }
        }
        .onAppear { if focusOnAppear { isSearchFocused = true } }
        .onChange(of: store.searchFocusTrigger) { _, _ in
            isSearchFocused = true
        }
    }
}

private struct RemoteSearchRowView: View {
    let result: RemoteSearchResult
    let accentColor: Color
    let onTap: () -> Void

    @State private var isHovering = false

    #if DEBUG && INJECTION
    @ObservedObject var injection = InjectionObserver.shared
    #endif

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
    #if DEBUG && INJECTION
    @ObservedObject var injection = InjectionObserver.shared
    #endif

    var body: some View {
        let palette = MessengerDesktop(scheme: colorScheme)
        HStack(spacing: 12) {
            CachedAvatarView(urlString: thread.avatarURL, title: thread.title,
                             size: isCompact ? 42 : MessengerDesktop.avatarSize)
            VStack(alignment: .leading, spacing: 3) {
                Text(thread.title)
                    .font(.googleSans(size: isCompact ? 13 : 14, weight: thread.isUnread ? .bold : .medium))
                    .lineLimit(1)
                HStack(spacing: 4) {
                    if hasUncertainSend {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.orange)
                            .help(uncertainSendHelp)
                            .accessibilityLabel(uncertainSendHelp)
                    }

                    Text(thread.snippet.isEmpty ? tapToOpenText : thread.snippet)
                        .font(.googleSans(size: 12, weight: thread.isUnread ? .semibold : .regular))
                        .foregroundStyle(thread.isUnread ? Color.primary : palette.secondary)
                        .lineLimit(1)
                    if !thread.timestampText.isEmpty {
                        Text("· " + thread.timestampText)
                            .font(.system(size: 12))
                            .foregroundStyle(palette.secondary)
                            .lineLimit(1)
                            .layoutPriority(1)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if thread.isMuted {
                Image(systemName: "bell.slash.fill").font(.system(size: 12))
                    .foregroundStyle(palette.secondary)
                    .accessibilityLabel("Muted")
            }
            if thread.isUnread {
                Circle().fill(accentColor).frame(width: 10, height: 10)
            }
        }
        .padding(.horizontal, 8)
        .frame(height: isCompact ? 52 : MessengerDesktop.rowHeight)
        .background(isSelected ? palette.selection : isHovering ? Color.primary.opacity(0.05) : .clear,
                    in: RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle())
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .onHover { isHovering = $0 }
    }
}
