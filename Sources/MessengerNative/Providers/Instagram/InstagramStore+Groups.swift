import Foundation

extension InstagramStore {
    func loadThreadParticipants() {
        guard activeThreadIsGroup, let id = selectedThreadID, let api else {
            threadParticipants = []
            return
        }
        isThreadParticipantsLoading = true
        Task {
            defer { if selectedThreadID == id { isThreadParticipantsLoading = false } }
            do {
                let members = try await api.members(id)
                guard selectedThreadID == id else { return }
                threadParticipants = members
            } catch {
                if selectedThreadID == id { participantActionErrorMessage = error.localizedDescription }
            }
        }
    }

    func searchThreadParticipantsToAdd(_ query: String) {
        participantSearchQuery = query
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard activeThreadIsGroup, trimmed.count >= 2, let api else {
            participantSearchResults = []
            return
        }
        Task {
            do {
                let users = try await api.search(trimmed)
                guard participantSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines) == trimmed else { return }
                participantSearchResults = users.enumerated().map {
                    RemoteSearchResult(index: $0.offset, title: $0.element.title, avatarURL: $0.element.avatarURL, nativeUserID: $0.element.userID)
                }
            } catch {
                if participantSearchQuery == query { participantSearchResults = [] }
            }
        }
    }

    private func manageGroup(_ action: String, target: String) {
        guard activeThreadIsGroup, let id = selectedThreadID, let api, !isThreadActionRunning else { return }
        isThreadActionRunning = true
        participantActionErrorMessage = nil
        threadActionErrorMessage = nil
        Task {
            defer { isThreadActionRunning = false }
            do {
                try await api.manageGroup(id, action: action, target: target)
                guard selectedThreadID == id else { return }
                participantSearchQuery = ""
                participantSearchResults = []
                loadThreadParticipants()
                await refreshInbox()
            } catch {
                participantActionErrorMessage = error.localizedDescription
                threadActionErrorMessage = error.localizedDescription
            }
        }
    }
    func addThreadParticipant(_ contactID: String) { manageGroup("add", target: contactID) }
    func removeThreadParticipant(_ contactID: String) { manageGroup("remove", target: contactID) }
    func renameActiveThread(_ name: String) { manageGroup("rename", target: name) }
    func updateThreadParticipantAdmin(_ contactID: String, isAdmin: Bool) {
        manageGroup(isAdmin ? "promote" : "demote", target: contactID)
    }
}
