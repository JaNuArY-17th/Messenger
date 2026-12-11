import SwiftUI

struct SidebarView: View {
    @Bindable var store: MessengerStore
    @FocusState private var isSearchFocused: Bool

    private var accent: Color {
        store.accentTheme.color
    }

    var body: some View {
        VStack(spacing: 0) {
            // Liquid Glass Sidebar Header
            VStack(spacing: 10) {
                HStack(alignment: .center, spacing: 8) {
                    Text(store.selectedFolder.title)
                        .font(.system(size: 20, weight: .bold, design: .rounded))
                    Spacer()

                    // Floating Liquid Glass icon folder switcher
                    HStack(spacing: 2) {
                        ForEach(InboxFolder.allCases) { folder in
                            let isSelected = store.selectedFolder == folder
                            Button {
                                store.switchFolder(folder)
                            } label: {
                                Image(systemName: folder.systemImage)
                                    .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                                    .foregroundStyle(isSelected ? accent : .secondary)
                                    .frame(width: 28, height: 26)
                                    .background {
                                        if isSelected {
                                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                .fill(accent.opacity(0.18))
                                                .overlay {
                                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                        .strokeBorder(accent.opacity(0.35), lineWidth: 0.7)
                                                }
                                        }
                                    }
                            }
                            .buttonStyle(.plain)
                            .help(folder.title)
                        }
                    }
                    .padding(3)
                    .liquidGlassPill(accent: accent)
                }

                // Squircle Liquid Glass Search Bar (14pt continuous)
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.secondary)

                    TextField("Search Messenger", text: $store.searchQuery)
                        .textFieldStyle(.plain)
                        .font(.system(size: 13))
                        .focused($isSearchFocused)
                        .onChange(of: store.searchQuery) { _, newValue in
                            if newValue.trimmingCharacters(in: .whitespaces).count >= 2 {
                                store.triggerRemoteSearch()
                            } else if newValue.isEmpty {
                                store.remoteSearchResults = []
                                store.triggerRemoteSearch()
                            }
                        }
                        .onSubmit {
                            store.triggerRemoteSearch()
                        }

                    if !store.searchQuery.isEmpty {
                        Button {
                            store.searchQuery = ""
                            store.remoteSearchResults = []
                            store.triggerRemoteSearch()
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 13))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    } else {
                        Button {
                            store.showQuickSwitcher = true
                        } label: {
                            Text("⌘K")
                                .font(.system(size: 10.5, weight: .semibold, design: .rounded))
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
                .padding(.vertical, 8)
                .liquidGlassInputContainer(cornerRadius: 14, isFocused: isSearchFocused, accent: accent)

                // All / Unread Liquid Glass pills
                HStack(spacing: 7) {
                    filterPill(title: "All", isSelected: !store.showUnreadOnly) {
                        store.showUnreadOnly = false
                    }
                    filterPill(
                        title: store.unreadTotalCount > 0 ? "Unread (\(store.unreadTotalCount))" : "Unread",
                        isSelected: store.showUnreadOnly
                    ) {
                        store.showUnreadOnly = true
                    }
                    Spacer()
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 24)
            .padding(.bottom, 10)

            Rectangle()
                .fill(Color.primary.opacity(0.08))
                .frame(height: 0.5)
                .padding(.horizontal, 14)

            if store.filteredThreads.isEmpty && store.remoteSearchResults.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "bubble.left.and.bubble.right")
                        .font(.system(size: 28, weight: .light))
                        .foregroundStyle(.secondary)
                    Text(store.authState == .ready ? "No Conversations" : "Connecting…")
                        .font(.system(size: 14, weight: .semibold, design: .rounded))
                    Text(store.authState == .ready ? "Try another search or filter." : "Waiting for Messenger session.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 4) {
                        // Remote search results from Messenger's [role="listbox"] portal
                        if !store.searchQuery.isEmpty && !store.remoteSearchResults.isEmpty {
                            HStack {
                                Text("MESSENGER RESULTS")
                                    .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                                    .foregroundStyle(.secondary)
                                Spacer()
                            }
                            .padding(.horizontal, 10)
                            .padding(.top, 6)
                            .padding(.bottom, 2)

                            ForEach(store.remoteSearchResults) { result in
                                RemoteSearchRowView(result: result, accentColor: accent) {
                                    store.selectRemoteSearchResult(result)
                                }
                            }
                        }

                        ForEach(store.filteredThreads) { thread in
                            ThreadRowView(
                                thread: thread,
                                isSelected: store.selectedThreadID == thread.id,
                                accentColor: accent,
                                isCompact: store.bubbleDensity == .compact
                            )
                            .onTapGesture {
                                store.selectThread(thread)
                            }
                        }
                    }
                    .padding(.horizontal, 10)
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
                .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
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
                .font(.system(size: 13, weight: .medium))
                .lineLimit(1)
            Spacer()
            Image(systemName: "arrow.up.right")
                .font(.system(size: 10.5, weight: .semibold))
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

struct ThreadRowView: View {
    let thread: ThreadItem
    let isSelected: Bool
    let accentColor: Color
    let isCompact: Bool

    @State private var isHovering = false
    @Environment(\.colorScheme) private var colorScheme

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
                if thread.isUnread {
                    Circle()
                        .strokeBorder(accentColor.opacity(0.65), lineWidth: 1.5)
                }
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Text(thread.title)
                        .font(.system(size: isCompact ? 13 : 13.5, weight: thread.isUnread ? .bold : .semibold))
                        .lineLimit(1)

                    if thread.isE2EE {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 8.5))
                            .foregroundStyle(.tertiary)
                            .help("End-to-end encrypted")
                    }

                    Spacer(minLength: 4)

                    if !thread.timestampText.isEmpty {
                        Text(thread.timestampText)
                            .font(.system(size: 11, weight: thread.isUnread ? .semibold : .regular))
                            .foregroundStyle(thread.isUnread ? accentColor : .secondary)
                    }
                }

                HStack(spacing: 5) {
                    Text(thread.snippet.isEmpty ? "Tap to open" : thread.snippet)
                        .font(.system(size: 12, weight: thread.isUnread ? .medium : .regular))
                        .foregroundStyle(thread.isUnread ? .primary : .secondary)
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    if thread.isMuted {
                        Image(systemName: "bell.slash.fill")
                            .font(.system(size: 10))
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
                    .fill(accentColor.opacity(colorScheme == .dark ? 0.22 : 0.14))
                    .overlay {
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
