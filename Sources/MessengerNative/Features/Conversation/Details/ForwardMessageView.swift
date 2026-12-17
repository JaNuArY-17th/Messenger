import SwiftUI

struct ForwardMessageView: View {
    @Bindable var store: WorkspaceStore
    let message: Message
    let onClose: () -> Void
    @State private var query = ""
    @State private var results: [ForwardTarget] = []
    @State private var selected: [String: ForwardTarget] = [:]
    @State private var outcomes: [String: String] = [:]
    @State private var isLoading = false
    @State private var isSending = false
    @State private var searchFailed = false
    @State private var retrySearch = 0
    @Environment(\.colorScheme) private var colorScheme

    private var pending: [ForwardTarget] {
        selected.values.filter { outcomes[$0.threadID] == nil || outcomes[$0.threadID] == "failed" }
            .sorted { $0.title < $1.title }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(store.l10n.forwardTo).font(.googleSans(size: 19, weight: .bold))
                Spacer()
                CloseCircleButton(accessibilityLabelText: store.l10n.close, action: onClose)
                    .disabled(isSending)
                    .keyboardShortcut(.cancelAction)
            }
            TextField(store.l10n.searchConversations, text: $query)
                .textFieldStyle(.plain)
                .liquidGlassSingleLineInput(cornerRadius: 14, isFocused: false, accent: store.accentTheme.color)
                .disabled(isSending)
            if !selected.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(selected.values.sorted { $0.title < $1.title }, id: \.threadID) { target in
                            HStack {
                                Text(target.title).lineLimit(1)
                                Spacer()
                                if let outcome = outcomes[target.threadID] {
                                    Text(outcomeLabel(outcome)).font(.caption).foregroundStyle(.secondary)
                                }
                                if outcomes[target.threadID] == nil || outcomes[target.threadID] == "failed" {
                                    Button { selected.removeValue(forKey: target.threadID); outcomes.removeValue(forKey: target.threadID) } label: {
                                        SolarIcon(name: .closeCircle, size: 14)
                                    }.buttonStyle(.plain).disabled(isSending)
                                }
                            }
                        }
                    }
                }.frame(maxHeight: 100)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    if isLoading { ProgressView().frame(maxWidth: .infinity) }
                    else if searchFailed {
                        Button(store.l10n.retry) { retrySearch += 1 }
                        Text(store.l10n.forwardSearchFailed).font(.caption).foregroundStyle(.secondary)
                    }
                    else if results.isEmpty { Text(store.l10n.noMatchingConversations).foregroundStyle(.secondary) }
                    ForEach(results, id: \.threadID) { target in
                        Button {
                            guard outcomes[target.threadID] == nil else { return }
                            if selected[target.threadID] == nil { selected[target.threadID] = target }
                            else { selected.removeValue(forKey: target.threadID) }
                        } label: {
                            HStack(spacing: 10) {
                                CachedAvatarView(urlString: target.avatarURL, title: target.title, size: 30)
                                Text(target.title).lineLimit(1)
                                Spacer()
                                if selected[target.threadID] != nil { Image(systemName: "checkmark.circle.fill").foregroundStyle(store.accentTheme.color) }
                            }
                            .padding(6)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(isSending)
                    }
                }
            }.frame(height: 210)
            if outcomes.values.contains("uncertain") {
                Text(store.l10n.forwardUncertain).font(.caption).foregroundStyle(.orange)
            }
            HStack {
                Spacer()
                Button {
                    Task { await send() }
                } label: {
                    Text(isSending ? store.l10n.sendingStatus : store.l10n.forwardMessage)
                }
                .buttonStyle(LiquidGlassPrimaryButtonStyle(accent: store.accentTheme.color))
                .frame(width: 130)
                .disabled(isSending || pending.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 420)
        .liquidGlassSurface(cornerRadius: 14, shadowRadius: 18, shadowY: 8)
        .task(id: "\(query)|\(retrySearch)") {
            isLoading = true
            searchFailed = false
            do {
                try await Task.sleep(for: .milliseconds(220))
                let targets = try await store.forwardTargets(for: message.id, query: query)
                guard !Task.isCancelled else { return }
                results = targets
            } catch {
                guard !Task.isCancelled else { return }
                results = []
                searchFailed = true
            }
            isLoading = false
        }
    }

    private func send() async {
        guard !isSending else { return }
        isSending = true
        for target in pending {
            outcomes[target.threadID] = await store.forwardMessage(message.id, to: target.threadID, requestID: UUID().uuidString)
        }
        isSending = false
    }

    private func outcomeLabel(_ outcome: String) -> String {
        switch outcome {
        case "sent": return store.l10n.forwardSent
        case "failed": return store.l10n.forwardFailed
        default: return store.l10n.forwardUnknown
        }
    }
}
