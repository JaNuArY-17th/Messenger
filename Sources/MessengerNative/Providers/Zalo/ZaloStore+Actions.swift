import Foundation

extension ZaloStore {
    func openNewChat() {
        newChatGroupMode = false; newChatSearchQuery = ""; newChatSearchResults = []
        newChatSearchHasCompleted = false; showNewChatSheet = true
    }
    func closeNewChat() { searchTask?.cancel(); showNewChatSheet = false }
    func finishNewChatSheetDismissal() { showNewChatSheet = false }
    func searchNewChatRecipients(_ query: String) {
        searchTask?.cancel()
        newChatSearchHasCompleted = false
        guard query.trimmingCharacters(in: .whitespacesAndNewlines).count >= 2, let api else {
            newChatSearchResults = []; return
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
            } catch { if !Task.isCancelled { newChatSearchResults = []; newChatSearchHasCompleted = true } }
        }
    }
    func triggerRemoteSearch() {
        remoteSearchTask?.cancel()
        let query = searchQuery
        guard query.trimmingCharacters(in: .whitespacesAndNewlines).count >= 2, let api else {
            remoteSearchResults = []; isSearchingRemote = false; return
        }
        isSearchingRemote = true
        remoteSearchTask = Task {
            do {
                try await Task.sleep(for: .milliseconds(300))
                let users = try await api.search(query)
                guard !Task.isCancelled, searchQuery == query else { return }
                remoteSearchResults = users.enumerated().map {
                    RemoteSearchResult(index: $0.offset, title: $0.element.title, avatarURL: $0.element.avatarURL, nativeUserID: $0.element.userID)
                }
            } catch {
                if !Task.isCancelled { remoteSearchResults = [] }
            }
            if !Task.isCancelled { isSearchingRemote = false }
        }
    }
    func selectNewChatRecipient(_ result: RemoteSearchResult) {
        guard let user = result.nativeUserID, user.allSatisfy(\.isNumber) else { return }
        let id = "u-" + user
        let thread = threads.first { $0.id == id } ?? Conversation(id: id, href: "", title: result.title,
            snippet: "", timestampText: "", avatarURL: result.avatarURL)
        if !threads.contains(where: { $0.id == id }) {
            draftThreads.insert(id)
            threads.insert(thread, at: 0)
        }
        showNewChatSheet = false
        selectThread(thread)
    }
    func selectRemoteSearchResult(_ result: RemoteSearchResult) { selectNewChatRecipient(result) }
    func clearGroupDraftSelections() { groupDraftSelections = [] }
    func isGroupSelected(_ result: RemoteSearchResult) -> Bool { false }
    func toggleNewChatGroupSelection(_ result: RemoteSearchResult) {}
    func createGroupFromDraft() {}
    func loadThreadParticipants() {
        if let id = selectedThreadID, !isThreadParticipantsLoading { loadZaloThreadParticipants(threadID: id) }
    }

    func setThreadNickname(_ nickname: String, contactID: String, threadID: String) async throws {
        guard let api, selectedThreadID == threadID,
              threadParticipants.contains(where: { $0.contactID == contactID && $0.canEditNickname == true }) else { throw ZaloError.unsupported }
        let current = generation
        let path = "/v1/zalo/threads/\(api.client.encodedPathSegment(threadID))/aliases/\(api.client.encodedPathSegment(contactID))"
        let _: BackendMutationResult = try await api.client.request("PUT", path: path, body: JSONEncoder().encode(["alias": nickname]))
        guard current == generation, selectedThreadID == threadID else { throw CancellationError() }
        if let i = threadParticipants.firstIndex(where: { $0.contactID == contactID }) {
            threadParticipants[i].nickname = nickname
        }
    }
    func addThreadParticipant(_ contactID: String) {}
    func removeThreadParticipant(_ contactID: String) {}
    func renameActiveThread(_ name: String) {}
    func searchThreadParticipantsToAdd(_ query: String) {}
    func updateThreadParticipantAdmin(_ contactID: String, isAdmin: Bool) {}
    func closeReactionDetails() { inspectingReactionsForMessage = nil; reactionDetails = [] }
    func openReactionDetails(for message: Message) {}
    func react(to message: Message, emoji: String) {}
    func startEditingMessage(_ message: Message) {}
    func startReply(to message: Message) {
        guard !message.text.isEmpty, message.attachments.isEmpty else { return }
        editingMessageID = nil
        replyingToMessage = message
        composerFocusTrigger += 1
    }
    func unsendMessage(_ message: Message) {}
    func sendQuickReaction() {}
    func addPastedImages(_ images: [PastedChatImage]) { fileSendErrorMessage = ZaloError.unsupported.localizedDescription }
    func removePastedImage(_ id: UUID) {}
    func sendFile(at url: URL) { fileSendErrorMessage = ZaloError.unsupported.localizedDescription }
    func sendFile(data: Data, filename: String, mimeType: String) { fileSendErrorMessage = ZaloError.unsupported.localizedDescription }
    func cancelEditing() { editingMessageID = nil }
    func cancelReply() { replyingToMessage = nil }
    func dismissE2EEPinChallenge() {}
    func openRestoreMessagesSheet() {}
    func deleteFailedMessage(_ message: Message) {}
    func retryFailedMessage(_ message: Message) {}
    func jumpToLatest() {}
    func refreshProfileAvatar() {}
    func forwardMessage(_ messageID: String, to threadID: String, requestID: String) async -> String { "failed" }
    func forwardTargets(for messageID: String, query: String) async throws -> [ForwardTarget] { [] }
    func submitPoll(question: String, options: [String]) {}
    func voteOnPoll(_ message: Message, option: PollOptionContent) {}
    func fetchStickerPack(_ id: String) async throws -> [PackSticker] { [] }
    func fetchStickerPacks() async throws -> [StickerPack] { [] }
    func searchPackStickers(_ query: String) async throws -> StickerSearchResult { StickerSearchResult(items: [], partial: false) }
    func isGiphyEnabled() async -> Bool { false }
    func loadGifCatalog(force: Bool) {}
    func loadStickerCatalog(force: Bool) {}
    func searchGiphy(_ query: String) async throws -> [RemoteGIF] { [] }
    func sendGif(_ item: RecentGIF) {}
    func sendGiphy(_ item: RemoteGIF) {}
    func sendPackSticker(_ item: PackSticker) {}
    func sendSticker(_ item: StickerItem) {}
}
