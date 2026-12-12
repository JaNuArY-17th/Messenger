import SwiftUI

struct NewChatSheet: View {
    @Bindable var store: MessengerStore
    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled
    @FocusState private var isSearchFocused: Bool
    @State private var searchDebounceTask: Task<Void, Never>?

    private var accent: Color { store.accentTheme.color }
    private var trimmedQuery: String {
        store.newChatSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        ZStack {
            LiquidGlassBackground(accent: accent)

            VStack(spacing: 14) {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("New chat")
                            .font(.googleSans(size: 19, weight: .bold))
                        Text("Choose someone on Messenger")
                            .font(.googleSans(size: 12, weight: .regular))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        store.closeNewChat()
                    } label: {
                        SolarIcon(name: .close, size: 11)
                            .frame(width: 28, height: 28)
                            .liquidGlassPill(accent: accent)
                    }
                    .buttonStyle(.plain)
                    .help("Close")
                    .keyboardShortcut(.cancelAction)
                }

                HStack(spacing: 9) {
                    SolarIcon(name: .magnifier, size: 13)
                        .foregroundStyle(.secondary)
                    TextField("Search people", text: $store.newChatSearchQuery)
                        .textFieldStyle(.plain)
                        .font(.googleSans(size: 12))
                        .focused($isSearchFocused)
                        .onChange(of: store.newChatSearchQuery) { _, query in
                            searchDebounceTask?.cancel()
                            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
                            if trimmed.count < 2 {
                                store.searchNewChatRecipients(query)
                            } else {
                                searchDebounceTask = Task {
                                    try? await Task.sleep(for: .milliseconds(280))
                                    guard !Task.isCancelled else { return }
                                    store.searchNewChatRecipients(query)
                                }
                            }
                        }
                    if !store.newChatSearchQuery.isEmpty {
                        Button {
                            store.newChatSearchQuery = ""
                        } label: {
                            SolarIcon(name: .closeCircle, size: 13)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help("Clear search")
                    }
                }
                .padding(.horizontal, 12)
                .liquidGlassSingleLineInput(cornerRadius: 14, isFocused: isSearchFocused, accent: accent)

                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(store.newChatSearchResults) { result in
                            recipientRow(result)
                        }

                        if store.newChatSearchResults.isEmpty {
                            emptySearchState
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 34)
                        }
                    }
                    .padding(.vertical, 4)
                }
                .frame(maxHeight: .infinity)
            }
            .padding(18)
            .liquidGlassSurface(cornerRadius: 14, shadowRadius: 18, shadowY: 8)
            .padding(12)
        }
        .frame(minWidth: 420, minHeight: 460)
        .onAppear { isSearchFocused = true }
    }

    @ViewBuilder
    private var emptySearchState: some View {
        if trimmedQuery.count < 2 {
            VStack(spacing: 8) {
                SolarIcon(name: .usersGroupRounded, size: 25)
                    .foregroundStyle(.secondary)
                Text("Search for a person")
                    .font(.googleSans(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)
                Text("Enter at least two characters.")
                    .font(.googleSans(size: 11.5, weight: .regular))
                    .foregroundStyle(.tertiary)
            }
        } else if !store.newChatSearchHasCompleted {
            ProgressView()
                .controlSize(.small)
                .tint(accent)
        } else {
            VStack(spacing: 8) {
                SolarIcon(name: .userCircle, size: 25)
                    .foregroundStyle(.secondary)
                Text("No people found")
                    .font(.googleSans(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func recipientRow(_ result: RemoteSearchResult) -> some View {
        Button {
            store.selectNewChatRecipient(result)
        } label: {
            HStack(spacing: 11) {
                CachedAvatarView(urlString: result.avatarURL, title: result.title, size: 38)
                Text(result.title)
                    .font(.googleSans(size: 13.5, weight: .medium))
                    .lineLimit(1)
                Spacer()
                SolarIcon(name: .arrowToTopRight, size: 11)
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .contentShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
        }
        .buttonStyle(.plain)
        .background(liquidGlassEnabled ? Color.primary.opacity(0.035) : Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
    }
}
