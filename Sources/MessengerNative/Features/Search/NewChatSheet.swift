import SwiftUI

struct NewChatSheet: View {
    @Bindable var store: MessengerStore
    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled
    @Environment(\.colorScheme) private var colorScheme
    @FocusState private var isSearchFocused: Bool
    @State private var searchDebounceTask: Task<Void, Never>?

    private var accent: Color { store.accentTheme.color }
    private var trimmedQuery: String {
        store.newChatSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    #if DEBUG && INJECTION
    @ObservedObject var injection = InjectionObserver.shared
    #endif

    var body: some View {
        Group {
            if liquidGlassEnabled {
                sheetContent
                    .padding(18)
                    .liquidGlassSurface(cornerRadius: 14, shadowRadius: 18, shadowY: 8)
            } else {
                sheetContent
                    .padding(18)
                    .background(MessengerDesktop(scheme: colorScheme).canvas)
            }
        }
        .frame(minWidth: 420, minHeight: 460)
        .onAppear { isSearchFocused = true }
    }

    private var sheetContent: some View {
        VStack(spacing: 14) {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(store.l10n.newChat)
                            .font(.googleSans(size: 19, weight: .bold))
                        Text(store.l10n.text("Chọn người nhận trên Messenger", "Choose someone on Messenger"))
                            .font(.googleSans(size: 12, weight: .regular))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    CloseCircleButton(size: 28, iconSize: 11, accessibilityLabelText: "Close") {
                        store.closeNewChat()
                    }
                    .keyboardShortcut(.cancelAction)
                }

                HStack(spacing: 9) {
                    SolarIcon(name: .magnifier, size: 13)
                        .foregroundStyle(.secondary)
                    TextField(store.l10n.text("Tìm người", "Search people"), text: $store.newChatSearchQuery)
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
                .frame(height: 36)
                .background(MessengerDesktop(scheme: colorScheme).field, in: RoundedRectangle(cornerRadius: 10))

                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(store.newChatSearchResults) { result in
                            recipientRow(result)
                        }

                        if store.newChatSearchResults.isEmpty {
                            if trimmedQuery.count >= 2 && !store.newChatSearchHasCompleted {
                                VStack(spacing: 4) {
                                    NewChatRecipientSkeleton(titleWidth: 146)
                                    NewChatRecipientSkeleton(titleWidth: 118)
                                    NewChatRecipientSkeleton(titleWidth: 162)
                                    NewChatRecipientSkeleton(titleWidth: 130)
                                    NewChatRecipientSkeleton(titleWidth: 150)
                                }
                            } else {
                                emptySearchState
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 34)
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
                .frame(maxHeight: .infinity)
        }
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
