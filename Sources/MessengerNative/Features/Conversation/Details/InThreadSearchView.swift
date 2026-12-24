import SwiftUI

extension Notification.Name {
    static let jumpToThreadMessage = Notification.Name("JumpToThreadMessage")
}

struct InThreadSearchView: View {
    @Bindable var store: WorkspaceStore
    let threadID: String
    let back: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var query = ""
    @State private var matches: [InThreadMessageMatch] = []
    @State private var isSearching = false
    @State private var searchTask: Task<Void, Never>?
    @State private var hoveredID: String?
    @State private var selectedMatchIndex: Int?
    @FocusState private var isFocused: Bool

    private var accent: Color { store.accentTheme.color }
    private var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(spacing: 12) {
            header
            searchField
            resultsArea
        }
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, 10)
        .onAppear { isFocused = true }
        .onDisappear {
            if store.zaloSearchHighlightThreadID == threadID {
                store.zaloSearchHighlightThreadID = nil
                store.zaloSearchHighlightQuery = ""
            }
            searchTask?.cancel()
        }
        .onExitCommand(perform: back)
        .onChange(of: query) { _, newValue in
            runSearch(for: newValue)
        }
        .onChange(of: store.threadInfoSearchRequestID) { _, _ in
            isFocused = true
        }
        .onChange(of: threadID) { _, _ in
            searchTask?.cancel()
            query = ""
            matches = []
            isSearching = false
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Button(action: back) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(store.l10n.close)

            Text(store.l10n.search)
                .font(.googleSans(size: 15.5, weight: .bold))

            Spacer()
        }
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)

            TextField(
                store.l10n.text("Tìm kiếm trong cuộc trò chuyện", "Search in conversation"),
                text: $query
            )
            .textFieldStyle(.plain)
            .font(.googleSans(size: 13))
            .focused($isFocused)
            .onKeyPress(.return, phases: .down) { press in
                guard store.activeProviderID == .zalo, !matches.isEmpty else { return .ignored }
                advanceMatch(backwards: press.modifiers.contains(.shift))
                return .handled
            }

            if !trimmedQuery.isEmpty {
                Text(store.activeProviderID == .zalo && selectedMatchIndex != nil
                     ? "\((selectedMatchIndex ?? 0) + 1)/\(matches.count)"
                     : store.l10n.text("\(matches.count) kết quả", "\(matches.count) results"))
                    .font(.googleSans(size: 11.5, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .fixedSize()

                Button {
                    query = ""
                    matches = []
                    isFocused = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            Color.primary.opacity(colorScheme == .dark ? 0.11 : 0.06),
            in: Capsule()
        )
    }

    @ViewBuilder
    private var resultsArea: some View {
        if trimmedQuery.isEmpty {
            Spacer()
        } else if isSearching && matches.isEmpty {
            VStack {
                Spacer()
                ProgressView()
                    .controlSize(.small)
                Spacer()
            }
        } else if matches.isEmpty {
            VStack(spacing: 6) {
                Spacer()
                Text(store.l10n.text("Không tìm thấy tin nhắn nào", "No messages found"))
                    .font(.googleSans(size: 13.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                if store.activeProviderID == .messenger {
                    Text(store.l10n.text("Tìm trong tin nhắn đã đồng bộ", "Searched synced messages"))
                        .font(.googleSans(size: 11.5))
                        .foregroundStyle(.tertiary)
                }
                Spacer()
            }
            .frame(maxWidth: .infinity)
        } else {
            ScrollViewReader { proxy in
                CustomScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(matches) { match in
                            resultRow(match).id(match.id)
                        }
                    }
                    .padding(.vertical, 2)
                }
                .onChange(of: selectedMatchIndex) { _, index in
                    if let index, matches.indices.contains(index) {
                        proxy.scrollTo(matches[index].id, anchor: .center)
                    }
                }
            }
        }
    }

    private func resultRow(_ match: InThreadMessageMatch) -> some View {
        let sender = match.senderName.isEmpty
            ? (match.outgoing ? store.l10n.text("Bạn", "You") : (store.activeThread?.title ?? ""))
            : match.senderName
        let timeText = InThreadSearchFormatting.relativeTime(
            timestampMs: match.timestamp,
            isVietnamese: store.l10n.isVietnamese
        )

        return Button {
            if store.activeProviderID == .zalo { selectedMatchIndex = matches.firstIndex(where: { $0.id == match.id }) }
            NotificationCenter.default.post(name: .jumpToThreadMessage, object: match)
        } label: {
            HStack(alignment: .center, spacing: 10) {
                CachedAvatarView(urlString: match.senderAvatarURL, title: sender, size: 36)

                VStack(alignment: .leading, spacing: 2) {
                    Text(sender)
                        .font(.googleSans(size: 13.5, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    snippetText(body: match.body, query: trimmedQuery, timeText: timeText)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(store.activeProviderID == .zalo && selectedMatchIndex.flatMap { matches.indices.contains($0) ? matches[$0].id : nil } == match.id
                          ? accent.opacity(0.16)
                          : (hoveredID == match.id ? Color.primary.opacity(colorScheme == .dark ? 0.09 : 0.06) : Color.clear))
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            hoveredID = hovering ? match.id : (hoveredID == match.id ? nil : hoveredID)
        }
    }

    private func snippetText(body: String, query: String, timeText: String?) -> Text {
        let snippet = InThreadSearchFormatting.snippet(body: body, query: query)
        var attributed = AttributedString(snippet)
        attributed.font = .googleSans(size: 12.5)
        attributed.foregroundColor = .secondary

        if !query.isEmpty {
            var searchStart = attributed.startIndex
            while searchStart < attributed.endIndex,
                  let range = attributed[searchStart...].range(
                    of: query,
                    options: [.caseInsensitive, .diacriticInsensitive]
                  ) {
                attributed[range].font = .googleSans(size: 12.5, weight: .bold)
                attributed[range].foregroundColor = .primary
                searchStart = range.upperBound
            }
        }

        if let timeText, !timeText.isEmpty {
            var suffix = AttributedString(" · \(timeText)")
            suffix.font = .googleSans(size: 12)
            suffix.foregroundColor = .secondary
            attributed.append(suffix)
        }
        return Text(attributed)
    }

    private func runSearch(for rawValue: String) {
        searchTask?.cancel()
        selectedMatchIndex = nil
        let q = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if store.activeProviderID == .zalo {
            store.zaloSearchHighlightThreadID = threadID
            store.zaloSearchHighlightQuery = q
        }
        guard !q.isEmpty else {
            matches = []
            isSearching = false
            return
        }
        let targetThreadID = threadID
        matches = []
        isSearching = true
        searchTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(140))
            guard !Task.isCancelled, store.selectedThreadID == targetThreadID else { return }
            let results = await store.searchMessagesInThread(threadID: targetThreadID, query: q)
            guard !Task.isCancelled,
                  store.selectedThreadID == targetThreadID,
                  trimmedQuery == q else { return }
            matches = results
            isSearching = false
        }
    }

    private func advanceMatch(backwards: Bool) {
        guard !matches.isEmpty else { return }
        let next = InThreadSearchFormatting.nextIndex(current: selectedMatchIndex, count: matches.count, backwards: backwards)
        guard let next else { return }
        selectedMatchIndex = next
        NotificationCenter.default.post(name: .jumpToThreadMessage, object: matches[next])
    }
}

enum InThreadSearchFormatting {
    static func nextIndex(current: Int?, count: Int, backwards: Bool) -> Int? {
        guard count > 0 else { return nil }
        guard let current, (0..<count).contains(current) else { return backwards ? count - 1 : 0 }
        return (current + (backwards ? count - 1 : 1)) % count
    }
    static func snippet(body: String, query: String, maxLength: Int = 90) -> String {
        let singleLine = body
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard singleLine.count > maxLength,
              let range = singleLine.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) else {
            return singleLine
        }
        let matchDistance = singleLine.distance(from: singleLine.startIndex, to: range.lowerBound)
        if matchDistance <= 28 {
            return String(singleLine.prefix(maxLength))
        }
        let start = singleLine.index(range.lowerBound, offsetBy: -22, limitedBy: singleLine.startIndex) ?? singleLine.startIndex
        let end = singleLine.index(start, offsetBy: maxLength, limitedBy: singleLine.endIndex) ?? singleLine.endIndex
        let prefix = start > singleLine.startIndex ? "…" : ""
        return prefix + String(singleLine[start..<end])
    }

    static func relativeTime(timestampMs: Int64, isVietnamese: Bool, now: Date = Date()) -> String? {
        guard timestampMs > 0 else { return nil }
        let seconds = max(0, Int(now.timeIntervalSince1970 - Double(timestampMs) / 1000.0))
        if seconds < 60 {
            return isVietnamese ? "Vừa xong" : "Just now"
        }
        let minutes = seconds / 60
        if minutes < 60 {
            return isVietnamese ? "\(minutes) phút" : "\(minutes)m"
        }
        let hours = minutes / 60
        if hours < 24 {
            return isVietnamese ? "\(hours) giờ" : "\(hours)h"
        }
        let days = hours / 24
        if days < 7 {
            return isVietnamese ? "\(days) ngày" : "\(days)d"
        }
        let weeks = days / 7
        if weeks < 52 {
            return isVietnamese ? "\(weeks) tuần" : "\(weeks)w"
        }
        let years = max(1, days / 365)
        return isVietnamese ? "\(years) năm" : "\(years)y"
    }
}
