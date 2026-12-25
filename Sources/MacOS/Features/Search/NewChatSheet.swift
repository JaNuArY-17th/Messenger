import SwiftUI

struct NewChatSheet: View {
    @Bindable var store: WorkspaceStore
    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled
    @Environment(\.colorScheme) private var colorScheme
    @FocusState private var isSearchFocused: Bool
    @State private var searchDebounceTask: Task<Void, Never>?

    private var accent: Color { store.accentTheme.color }
    private var trimmedQuery: String {
        store.newChatSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        Group {
            if liquidGlassEnabled {
                sheetContent
                    .padding(18)
                    .liquidGlassSurface(cornerRadius: 14, shadowRadius: 18, shadowY: 8)
            } else {
                sheetContent
                    .padding(18)
                    .background(Color(nsColor: .controlBackgroundColor))
            }
        }
        .frame(minWidth: 420, minHeight: 460)
        .onAppear { isSearchFocused = true }
    }

    private var sheetContent: some View {
        VStack(spacing: 14) {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(store.newChatGroupMode ? "New group" : "New chat")
                            .font(.googleSans(size: 19, weight: .bold))
                        Text(store.newChatGroupMode ? "Select people, then create the group" : "Choose someone on \(store.activeProviderTitle)")
                            .font(.googleSans(size: 12, weight: .regular))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    HStack(spacing: 4) {
                        modeButton(title: "Chats", selected: !store.newChatGroupMode) {
                            store.newChatGroupMode = false
                            store.clearGroupDraftSelections()
                        }
                        modeButton(title: "Groups", selected: store.newChatGroupMode) {
                            store.newChatGroupMode = true
                        }
                    }
                    CloseCircleButton(size: 28, iconSize: 11, accessibilityLabelText: "Close") {
                        store.closeNewChat()
                    }
                    .keyboardShortcut(.cancelAction)
                }

                if store.activeProviderID == .zalo, let zalo = store.zaloAdapter, zalo.connectedStores.count > 1 {
                    ZaloAccountSelector(title: "Tài khoản gửi", allTitle: nil, options: zalo.connectedAccountOptions,
                                        selection: Binding(get: { zalo.store.account }, set: {
                                            if let account = $0 { store.selectNewChatZaloAccount(account) }
                                        }), accent: accent)
                }

                HStack(spacing: 9) {
                    SolarIcon(name: .magnifier, size: 13)
                        .foregroundStyle(.secondary)
                    TextField(store.l10n.searchUI.people, text: $store.newChatSearchQuery)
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
                        .help(store.l10n.searchUI.clear)
                    }
                }
                .padding(.horizontal, 12)
                .liquidGlassSingleLineInput(cornerRadius: 14, isFocused: isSearchFocused, accent: accent)

                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(store.newChatSearchResults) { result in
                            if store.newChatGroupMode {
                                groupRecipientRow(result)
                            } else {
                                recipientRow(result)
                            }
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

                if store.newChatGroupMode {
                    VStack(spacing: 6) {
                        if let error = store.groupCreateErrorMessage {
                            Text(error)
                                .font(.googleSans(size: 11.5, weight: .medium))
                                .foregroundStyle(.red)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        HStack {
                            Text(store.groupDraftSelections.isEmpty
                                 ? "No one selected"
                                 : "\(store.groupDraftSelections.count) selected")
                                .font(.googleSans(size: 12, weight: .medium))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button {
                                store.createGroupFromDraft()
                            } label: {
                                if store.isCreatingGroup {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Text(store.l10n.searchUI.createGroup)
                                        .font(.googleSans(size: 12.5, weight: .semibold))
                                }
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(store.groupDraftSelections.isEmpty || store.isCreatingGroup ? Color.secondary : accent)
                            .disabled(store.groupDraftSelections.isEmpty || store.isCreatingGroup)
                        }
                    }
                    .padding(.top, 4)
                }
        }
    }

    private func modeButton(title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.googleSans(size: 11.5, weight: .semibold))
                .foregroundStyle(selected ? Color.white : Color.secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(selected ? AnyShapeStyle(accent) : AnyShapeStyle(Color.primary.opacity(0.07)), in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private func groupRecipientRow(_ result: RemoteSearchResult) -> some View {
        Button {
            store.toggleNewChatGroupSelection(result)
        } label: {
            HStack(spacing: 11) {
                CachedAvatarView(urlString: result.avatarURL, title: result.title, size: 38)
                Text(result.title)
                    .font(.googleSans(size: 13.5, weight: .medium))
                    .lineLimit(1)
                Spacer()
                if store.isGroupSelected(result) {
                    Text("\u{2713}")
                        .font(.googleSans(size: 13, weight: .bold))
                        .foregroundStyle(accent)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .contentShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
        }
        .buttonStyle(.plain)
        .background(liquidGlassEnabled ? Color.primary.opacity(0.035) : Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
    }

    @ViewBuilder
    private var emptySearchState: some View {
        if trimmedQuery.count < 2 {
            VStack(spacing: 8) {
                SolarIcon(name: .usersGroupRounded, size: 25)
                    .foregroundStyle(.secondary)
                Text(store.l10n.searchUI.forPerson)
                    .font(.googleSans(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)
                Text(store.l10n.searchUI.minTwoChars)
                    .font(.googleSans(size: 11.5, weight: .regular))
                    .foregroundStyle(.tertiary)
            }
        } else {
            VStack(spacing: 8) {
                SolarIcon(name: .userCircle, size: 25)
                    .foregroundStyle(.secondary)
                Text(store.l10n.searchUI.noPeopleFound)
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
