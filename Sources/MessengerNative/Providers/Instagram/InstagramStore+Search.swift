import Foundation

extension InstagramStore {
    func openNewChat() {
        newChatGroupMode = false
        groupDraftSelections = []
        newChatSearchQuery = ""
        newChatSearchResults = []
        newChatSearchHasCompleted = false
        showNewChatSheet = true
    }
    func closeNewChat() {
        searchTask?.cancel()
        showNewChatSheet = false
    }
    func finishNewChatSheetDismissal() { showNewChatSheet = false }
    func triggerRemoteSearch() {
        let query = searchQuery
        Task {
            guard let api else { return }
            let users = (try? await api.search(query)) ?? []
            guard searchQuery == query else { return }
            remoteSearchResults = users.enumerated().map {
                RemoteSearchResult(index: $0.offset, title: $0.element.title, avatarURL: $0.element.avatarURL, nativeUserID: $0.element.userID)
            }
        }
    }
    func searchNewChatRecipients(_ query: String) {
        searchTask?.cancel()
        newChatSearchHasCompleted = false
        guard query.trimmingCharacters(in: .whitespacesAndNewlines).count >= 2, let api else {
            newChatSearchResults = []
            return
        }
        searchTask = Task {
            do {
                try await Task.sleep(for: .milliseconds(300))
                let users = try await api.search(query)
                guard !Task.isCancelled else { return }
                newChatSearchResults = users.enumerated().map {
                    RemoteSearchResult(index: $0.offset, title: $0.element.title, avatarURL: $0.element.avatarURL, nativeUserID: $0.element.userID)
                }
                newChatSearchHasCompleted = true
            } catch {
                if !Task.isCancelled { newChatSearchResults = []; newChatSearchHasCompleted = true }
            }
        }
    }
    func selectNewChatRecipient(_ result: RemoteSearchResult) { resolveChat(result) }
    func selectRemoteSearchResult(_ result: RemoteSearchResult) { resolveChat(result) }
    func clearGroupDraftSelections() { groupDraftSelections = [] }
    func isGroupSelected(_ result: RemoteSearchResult) -> Bool {
        groupDraftSelections.contains { $0.nativeUserID == result.nativeUserID }
    }
    func toggleNewChatGroupSelection(_ result: RemoteSearchResult) {
        if isGroupSelected(result) {
            groupDraftSelections.removeAll { $0.nativeUserID == result.nativeUserID }
        } else if result.nativeUserID != nil {
            groupDraftSelections.append(result)
        }
    }
    func createGroupFromDraft() {
        let users = groupDraftSelections.compactMap(\.nativeUserID)
        guard users.count >= 2, let api, !isCreatingGroup else {
            groupCreateErrorMessage = "Select at least two people."
            return
        }
        isCreatingGroup = true
        Task {
            defer { isCreatingGroup = false }
            do {
                let id = try await api.createGroup(users)
                await refreshInbox()
                showNewChatSheet = false
                if let thread = threads.first(where: { $0.id == id }) { selectThread(thread) }
                groupDraftSelections = []
            } catch { groupCreateErrorMessage = error.localizedDescription }
        }
    }
    private func resolveChat(_ result: RemoteSearchResult) {
        guard let api, let user = result.nativeUserID else { return }
        let current = generation
        Task {
            do {
                let id = try await api.resolve(user)
                guard generation == current else { return }
                let thread: Conversation
                if let existing = threads.first(where: { $0.id == id }) {
                    thread = existing
                } else {
                    thread = Conversation(id: id, href: "", title: result.title, snippet: "", timestampText: "", avatarURL: result.avatarURL)
                    threads.insert(thread, at: 0)
                    if id.hasPrefix("new-") { draftThreadIDs.insert(id) }
                }
                showNewChatSheet = false
                selectThread(thread)
            } catch { groupCreateErrorMessage = error.localizedDescription; threadActionErrorMessage = error.localizedDescription }
        }
    }
}
