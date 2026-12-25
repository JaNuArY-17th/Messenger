import Foundation

// Unsupported operations are unavailable through the provider capabilities.
extension InstagramStore {
    func archiveActiveThread() {  }
    func closeReactionDetails() {
        inspectingReactionsForMessage = nil
        reactionDetails = []
        isLoadingReactionDetails = false
    }
    func deleteFailedMessage(_ message: Message) {  }
    func dismissE2EEPinChallenge() {  }
    func hasUncertainSend(threadID: String) -> Bool { uncertainSends.contains { $0.threadID == threadID } }
    func isGiphyEnabled() async -> Bool { false }
    func isKnownDirectThread(_ id: String) -> Bool {
        !id.hasPrefix("new-") && !groupIDs.contains(id) && threads.contains { $0.id == id }
    }
    func isThreadBlockedLocally(_ id: String) -> Bool { blockedThreads[id] ?? false }
    func loadGifCatalog(force: Bool) {  }
    func openReactionDetails(for message: Message) {
        inspectingReactionsForMessage = message
        reactionDetails = message.reactions.flatMap { reaction in
            reaction.actorIDs.map { actor in
                MessageReactionDetail(id: actor + ":" + reaction.emoji,
                    reactorName: actor == account ? "You" : actor,
                    emoji: reaction.emoji, canRemove: actor == account)
            }
        }
        isLoadingReactionDetails = false
    }
    func openRestoreMessagesSheet() {  }
    func retryFailedMessage(_ message: Message) {  }
    func searchGiphy(_ query: String) async throws -> [RemoteGIF] { throw InstagramError.unsupported }
    func sendGif(_ item: RecentGIF) {  }
    func sendGiphy(_ item: RemoteGIF) {  }
    func setThreadsPinned(_ ids: [String], pinned: Bool) {
        guard let api else { return }
        Task {
            do {
                for id in ids { try await api.pin(id, pinned: pinned) }
            } catch { threadActionErrorMessage = error.localizedDescription }
            await refreshInbox()
        }
    }
    func submitPoll(question: String, options: [String]) {  }
    func voteOnPoll(_ message: Message, option: PollOptionContent) {  }
}
