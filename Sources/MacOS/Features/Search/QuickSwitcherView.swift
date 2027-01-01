import SwiftUI

struct QuickSwitcherView: View {
    @Bindable var store: WorkspaceStore
    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled
    @Environment(\.colorScheme) private var colorScheme
    @State private var query = ""
    @State private var selectedIndex = 0
    @State private var remoteMatches: [QuickSwitchRemoteItem] = []
    @State private var isSearchingRemote = false
    @State private var remoteSearchTask: Task<Void, Never>?
    @FocusState private var isFocused: Bool

    private enum Entry: Identifiable {
        case local(WorkspaceConversation)
        case remote(QuickSwitchRemoteItem)

        var id: String {
            switch self {
            case .local(let conv): return "local:\(conv.id.storageKey)"
            case .remote(let item): return "remote:\(item.id)"
            }
        }
    }

    private var accent: Color {
        store.accentTheme.color
    }

    private var localMatches: [WorkspaceConversation] {
        let items = WorkspaceInbox.sorted(store.quickSwitchConversations, query: query)
        if case .provider(let provider) = store.route {
            return Array(items.filter { $0.id.account.provider == provider }.prefix(query.isEmpty ? 8 : Int.max))
        }
        return Array(items.prefix(query.isEmpty ? 8 : Int.max))
    }

    private var entries: [Entry] {
        let locals = localMatches
        var result: [Entry] = locals.map { .local($0) }
        guard query.trimmingCharacters(in: .whitespacesAndNewlines).count >= 2 else { return result }
        var existingKeys: Set<String> = []
        for conv in locals {
            existingKeys.insert("\(conv.id.account.provider.rawValue):\(conv.conversation.id)")
        }
        for item in remoteMatches {
            let tidKey = item.result.nativeThreadID.map { "\(item.provider.rawValue):\($0)" }
            let uidKey = item.result.nativeUserID.map { "\(item.provider.rawValue):\($0)" }
            let zaloUIDKey = (item.provider == .zalo ? item.result.nativeUserID.map { "\(item.provider.rawValue):u-\($0)" } : nil)
            if let k = tidKey, existingKeys.contains(k) { continue }
            if let k = uidKey, existingKeys.contains(k) { continue }
            if let k = zaloUIDKey, existingKeys.contains(k) { continue }
            result.append(.remote(item))
        }
        return result
    }

    var body: some View {
        Group {
            if liquidGlassEnabled {
                ZStack {
                    LiquidGlassBackground(accent: accent)

                    switcherContent
                        .padding(16)
                        .liquidGlassSurface(cornerRadius: 14, shadowRadius: 20, shadowY: 10)
                        .padding(12)
                }
            } else {
                switcherContent
                    .padding(16)
                    .background(Color(nsColor: .controlBackgroundColor))
            }
        }
        .frame(width: 468)
        .onKeyPress(.upArrow) {
            if selectedIndex > 0 { selectedIndex -= 1 }
            return .handled
        }
        .onKeyPress(.downArrow) {
            if selectedIndex + 1 < entries.count { selectedIndex += 1 }
            return .handled
        }
        .onAppear {
            selectedIndex = 0
            isFocused = true
        }
        .onDisappear {
            remoteSearchTask?.cancel()
            remoteSearchTask = nil
        }
    }

    private func scheduleRemoteSearch(for rawQuery: String) {
        remoteSearchTask?.cancel()
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else {
            remoteMatches = []
            isSearchingRemote = false
            return
        }
        isSearchingRemote = true
        remoteSearchTask = Task {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            let found = await store.quickSwitchRemoteSearch(trimmed)
            guard !Task.isCancelled else { return }
            remoteMatches = found
            isSearchingRemote = false
        }
    }

    private func selectEntry(_ entry: Entry) {
        switch entry {
        case .local(let item):
            store.selectQuickSwitchConversation(item)
        case .remote(let item):
            store.selectQuickSwitchRemoteItem(item)
        }
        store.showQuickSwitcher = false
    }

    private var switcherContent: some View {
        let allEntries = entries
        return VStack(spacing: 12) {
            HStack(spacing: 9) {
                SolarIcon(name: .magnifier, size: 14)
                    .foregroundStyle(.secondary)

                TextField(store.l10n.searchUI.jumpToConversation, text: $query)
                    .textFieldStyle(.plain)
                    .font(.googleSans(size: 12))
                    .focused($isFocused)
                    .onChange(of: query) { _, newValue in
                        selectedIndex = 0
                        scheduleRemoteSearch(for: newValue)
                    }
                    .onSubmit {
                        guard !allEntries.isEmpty else { return }
                        let idx = min(max(0, selectedIndex), allEntries.count - 1)
                        selectEntry(allEntries[idx])
                    }

                if isSearchingRemote {
                    ProgressView()
                        .controlSize(.mini)
                }

                Button("Esc") {
                    store.showQuickSwitcher = false
                }
                .font(.googleSans(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    liquidGlassEnabled
                        ? AnyShapeStyle(Color.clear)
                        : AnyShapeStyle(Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.08)),
                    in: Capsule()
                )
                .modifier(ConditionalGlassPillModifier(enabled: liquidGlassEnabled, accent: accent))
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 12)
            .liquidGlassSingleLineInput(cornerRadius: 14, isFocused: isFocused, accent: accent)

            CustomScrollView {
                LazyVStack(spacing: 4) {
                    if allEntries.isEmpty {
                        Text(isSearchingRemote ? store.l10n.search : store.l10n.chat.noMatchingConversations)
                            .font(.googleSans(size: 13, weight: .regular))
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 32)
                    } else {
                        ForEach(Array(allEntries.enumerated()), id: \.element.id) { idx, entry in
                            switch entry {
                            case .local(let item):
                                QuickSwitcherRow(thread: item.conversation, isHighlighted: idx == selectedIndex, accent: accent) {
                                    selectEntry(entry)
                                }
                            case .remote(let item):
                                QuickSwitcherRemoteRow(item: item, isHighlighted: idx == selectedIndex, accent: accent) {
                                    selectEntry(entry)
                                }
                            }
                        }
                    }
                }
            }
            .frame(height: 270)
        }
    }
}

private struct ConditionalGlassPillModifier: ViewModifier {
    let enabled: Bool
    let accent: Color

    func body(content: Content) -> some View {
        if enabled {
            content.liquidGlassPill(accent: accent)
        } else {
            content
        }
    }
}

private struct QuickSwitcherRow: View {
    let thread: Conversation
    var isHighlighted: Bool = false
    let accent: Color
    let onSelect: () -> Void

    @State private var isHovering = false
    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        HStack(spacing: 10) {
            ConversationAvatarView(urlString: thread.avatarURL, title: thread.title, members: thread.avatarMembers, size: 30, memberCount: thread.memberCount)
            VStack(alignment: .leading, spacing: 2) {
                Text(thread.title)
                    .font(.googleSans(size: 13.5, weight: .semibold))
                    .lineLimit(1)
                if !thread.snippet.isEmpty {
                    Text(thread.snippet)
                        .font(.googleSans(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer()
            if thread.isUnread {
                Circle()
                    .fill(accent)
                    .frame(width: 8, height: 8)
                    .shadow(color: accent.opacity(0.6), radius: 4)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            (isHighlighted || isHovering)
                ? (liquidGlassEnabled ? accent.opacity(isHighlighted ? 0.16 : 0.08) : Color(nsColor: .controlBackgroundColor))
                : Color.clear,
            in: shape
        )
        .contentShape(shape)
        .onHover { isHovering = $0 }
        .onTapGesture(perform: onSelect)
    }
}

private struct QuickSwitcherRemoteRow: View {
    let item: QuickSwitchRemoteItem
    var isHighlighted: Bool = false
    let accent: Color
    let onSelect: () -> Void

    @State private var isHovering = false
    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        HStack(spacing: 10) {
            CachedAvatarView(
                urlString: (item.result.avatarURL?.isEmpty == false) ? item.result.avatarURL : nil,
                title: item.result.title,
                size: 30
            )
            VStack(alignment: .leading, spacing: 2) {
                Text(item.result.title)
                    .font(.googleSans(size: 13.5, weight: .semibold))
                    .lineLimit(1)
                Text(providerLabel)
                    .font(.googleSans(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            (isHighlighted || isHovering)
                ? (liquidGlassEnabled ? accent.opacity(isHighlighted ? 0.16 : 0.08) : Color(nsColor: .controlBackgroundColor))
                : Color.clear,
            in: shape
        )
        .contentShape(shape)
        .onHover { isHovering = $0 }
        .onTapGesture(perform: onSelect)
    }

    private var providerLabel: String {
        switch item.provider {
        case .messenger: "Messenger"
        case .zalo: "Zalo"
        case .instagram: "Instagram"
        case .telegram: "Telegram"
        case .whatsapp: "WhatsApp"
        }
    }
}
