import AppKit
import Foundation

extension ZaloStore {
    func deleteMessageForGroup(_ message: Message) {
        guard let api, let thread = selectedThreadID, moderationThreadID == thread,
              !message.isOutgoing, !message.isOptimistic else { return }
        let alert = NSAlert()
        alert.messageText = "Xóa tin nhắn cho cả nhóm?"
        alert.informativeText = "Thành viên khác cũng sẽ không còn thấy tin nhắn này."
        alert.addButton(withTitle: "Xóa cho cả nhóm")
        alert.addButton(withTitle: "Hủy")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let current = generation
        Task {
            do {
                try await api.deleteForGroup(thread: thread, messageID: message.id)
                guard generation == current else { return }
                await loadMessages(thread, refresh: true)
                await refreshInbox()
            } catch {
                if generation == current { fileSendErrorMessage = error.localizedDescription }
            }
        }
    }
    func sendContactCard(_ contact: ZaloContactChoice) {
        guard let api, let thread = selectedThreadID, !isSendingFile else { return }
        let current = generation
        isSendingFile = true
        fileSendErrorMessage = nil
        Task {
            defer { if generation == current { isSendingFile = false } }
            do {
                try await api.sendContact(thread: thread, contactID: contact.userID)
                guard generation == current else { return }
                await loadMessages(thread, refresh: true)
                await refreshInbox()
                outgoingSendThreadID = thread; outgoingSendRevision += 1
            } catch {
                if generation == current { fileSendErrorMessage = error.localizedDescription }
            }
        }
    }
    func sendStagedAttachment(_ url: URL, thread: String, api: ZaloAPI) async throws {
        let images = ["png", "jpg", "jpeg", "webp", "gif", "bmp"]
        if images.contains(url.pathExtension.lowercased()) {
            _ = try await api.sendPhoto(thread: thread, filePath: url.path, caption: "")
        } else {
            _ = try await api.sendAttachment(thread: thread, filePath: url.path)
        }
    }
    func sendQuickMedia(_ item: ZaloQuickMessage) {
        guard let api, let threadID = selectedThreadID, !isSendingFile else { return }
        let current = generation
        isSendingFile = true
        fileSendErrorMessage = nil
        Task {
            defer { if generation == current { isSendingFile = false } }
            do {
                let result = try await api.sendQuickMedia(thread: threadID, id: item.id)
                guard generation == current else { return }
                await loadMessages(threadID, refresh: true)
                await refreshInbox()
                outgoingSendThreadID = threadID; outgoingSendRevision += 1
                if result.failed > 0 {
                    fileSendErrorMessage = "Đã gửi \(result.sent) ảnh, \(result.failed) ảnh không gửi được."
                }
            } catch {
                if generation == current { fileSendErrorMessage = error.localizedDescription }
            }
        }
    }
    func pinMessageLocally(_ message: Message) {
        guard let api, let threadID = selectedThreadID, !message.isOptimistic else { return }
        Task {
            do { try await api.setMessageFlag(threadID: threadID, messageID: message.id, pinned: true) }
            catch { fileSendErrorMessage = error.localizedDescription }
        }
    }
    func saveMessageLocally(_ message: Message) {
        guard let api, let threadID = selectedThreadID, !message.isOptimistic else { return }
        Task {
            do { try await api.setMessageFlag(threadID: threadID, messageID: message.id, starred: true) }
            catch { fileSendErrorMessage = error.localizedDescription }
        }
    }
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
    func quickSwitchSearch(_ query: String) async -> [RemoteSearchResult] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2, let api else { return [] }
        let users = (try? await api.search(trimmed)) ?? []
        return users.enumerated().map {
            RemoteSearchResult(index: $0.offset, title: $0.element.title, avatarURL: $0.element.avatarURL, nativeUserID: $0.element.userID)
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
    func isGroupSelected(_ result: RemoteSearchResult) -> Bool {
        guard let uid = result.nativeUserID, !uid.isEmpty else { return false }
        return groupDraftSelections.contains { $0.nativeUserID == uid }
    }
    func toggleNewChatGroupSelection(_ result: RemoteSearchResult) {
        guard let uid = result.nativeUserID, !uid.isEmpty else { return }
        if let idx = groupDraftSelections.firstIndex(where: { $0.nativeUserID == uid }) {
            groupDraftSelections.remove(at: idx)
        } else {
            groupDraftSelections.append(result)
        }
    }
    func createGroupFromDraft() {
        let members = groupDraftSelections.compactMap(\.nativeUserID).filter { !$0.isEmpty }
        guard let api, !members.isEmpty, !isCreatingGroup else { return }
        isCreatingGroup = true
        groupCreateErrorMessage = nil
        Task {
            defer { isCreatingGroup = false }
            do {
                let res = try await api.createGroup(name: "", members: members)
                groupDraftSelections = []
                showNewChatSheet = false
                await refreshInbox()
                if let gid = res, !gid.isEmpty {
                    let key = gid.hasPrefix("g-") ? gid : "g-\(gid)"
                    if let created = threads.first(where: { $0.id == key }) {
                        selectThread(created)
                    }
                }
            } catch {
                groupCreateErrorMessage = error.localizedDescription
            }
        }
    }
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
    func addThreadParticipant(_ contactID: String) {
        guard let api, let threadID = selectedThreadID else { return }
        let current = generation
        Task {
            try? await api.manageGroupMembers(groupID: threadID, action: "add", members: [contactID])
            guard generation == current, selectedThreadID == threadID else { return }
            loadZaloThreadParticipants(threadID: threadID)
        }
    }
    func removeThreadParticipant(_ contactID: String) {
        guard let api, let threadID = selectedThreadID else { return }
        let current = generation
        Task {
            try? await api.manageGroupMembers(groupID: threadID, action: "remove", members: [contactID])
            guard generation == current, selectedThreadID == threadID else { return }
            loadZaloThreadParticipants(threadID: threadID)
        }
    }
    func renameActiveThread(_ name: String) {
        guard let api, let threadID = selectedThreadID, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        Task { try? await api.renameGroup(groupID: threadID, name: name) }
    }
    func searchThreadParticipantsToAdd(_ query: String) {
        participantSearchQuery = query
        participantSearchTask?.cancel()
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2, let api else {
            participantSearchTask = nil
            participantSearchResults = []
            return
        }
        let current = generation
        participantSearchTask = Task {
            do {
                try await Task.sleep(for: .milliseconds(250))
                let users = try await api.search(trimmed)
                guard !Task.isCancelled, generation == current, participantSearchQuery == query else { return }
                let existing = Set(threadParticipants.map(\.contactID))
                participantSearchResults = users.enumerated().compactMap { idx, user in
                    guard !existing.contains(user.userID) else { return nil }
                    return RemoteSearchResult(index: idx, title: user.title, avatarURL: user.avatarURL, nativeUserID: user.userID)
                }
            } catch is CancellationError {
                return
            } catch {
                if !Task.isCancelled, generation == current, participantSearchQuery == query {
                    participantSearchResults = []
                }
            }
        }
    }
    func updateThreadParticipantAdmin(_ contactID: String, isAdmin: Bool) {
        guard let api, let threadID = selectedThreadID else { return }
        let action = isAdmin ? "add_deputy" : "remove_deputy"
        let current = generation
        Task {
            try? await api.manageGroupMembers(groupID: threadID, action: action, members: [contactID])
            guard generation == current, selectedThreadID == threadID else { return }
            loadZaloThreadParticipants(threadID: threadID)
        }
    }
    func closeReactionDetails() { inspectingReactionsForMessage = nil; reactionDetails = [] }
    func openReactionDetails(for message: Message) {
        guard !message.reactions.isEmpty else { return }
        inspectingReactionsForMessage = message
        let selfID = api?.client.accountID ?? ""
        var details: [MessageReactionDetail] = []
        for reaction in message.reactions {
            let actors = reaction.actorIDs.isEmpty ? [""] : reaction.actorIDs
            for actorID in actors {
                let isSelf = !selfID.isEmpty && (actorID == selfID || actorID == "0")
                let participant = threadParticipants.first { $0.contactID == actorID }
                let peerThread = actorID.isEmpty ? nil : threads.first { $0.id == "u-\(actorID)" }
                let name: String = if isSelf {
                    profile?.name ?? "You"
                } else if let pName = participant?.displayName, !pName.isEmpty {
                    pName
                } else if let tTitle = peerThread?.title, !tTitle.isEmpty {
                    tTitle
                } else if !actorID.isEmpty {
                    actorID
                } else {
                    "Zalo user"
                }
                let avatar = isSelf ? profile?.avatarURL : (participant?.avatarURL ?? peerThread?.avatarURL)
                details.append(MessageReactionDetail(
                    id: "\(message.id)#\(reaction.emoji)#\(actorID)#\(details.count)",
                    reactorName: name,
                    avatarURL: avatar,
                    emoji: reaction.emoji,
                    canRemove: isSelf
                ))
            }
        }
        reactionDetails = details
    }
    func react(to message: Message, emoji: String) {
        guard !message.isOptimistic, let api, let threadID = selectedThreadID else { return }
        let selfID = api.client.accountID ?? ""
        let payloadEmoji = ReactionToggle.sendEmoji(tapped: emoji, on: message, selfID: selfID)
        let previousMessages = messageCache[threadID]
        let previousReactions = previousMessages?.first(where: { $0.id == message.id })?.reactions
        if var list = previousMessages, let idx = list.firstIndex(where: { $0.id == message.id }) {
            let updatedReactions = Self.optimisticallyToggledReactions(
                list[idx].reactions,
                emoji: payloadEmoji,
                selfID: selfID
            )
            let old = list[idx]
            list[idx] = Message(
                id: old.id, senderName: old.senderName, senderID: old.senderID,
                senderAvatarURL: old.senderAvatarURL,
                isOutgoing: old.isOutgoing, text: old.text, timestampText: old.timestampText,
                timestampMs: old.timestampMs, sectionTimestamp: old.sectionTimestamp,
                attachments: old.attachments, reactions: updatedReactions,
                replyTo: old.replyTo, deliveryStatus: old.deliveryStatus,
                seenByAvatars: old.seenByAvatars, readReceipts: old.readReceipts,
                isOptimistic: old.isOptimistic, poll: old.poll, mentions: old.mentions
            )
            messageCache[threadID] = list
        }
        let current = generation
        Task {
            do {
                try await api.react(thread: threadID, messageID: message.id, emoji: payloadEmoji)
                guard generation == current else { return }
                await loadMessages(threadID, refresh: true)
            } catch {
                guard generation == current else { return }
                // Revert only the target message's reactions so newer messages are preserved.
                if let previousReactions, var list = messageCache[threadID],
                   let idx = list.firstIndex(where: { $0.id == message.id }) {
                    let old = list[idx]
                    list[idx] = Message(
                        id: old.id, senderName: old.senderName, senderID: old.senderID,
                        senderAvatarURL: old.senderAvatarURL,
                        isOutgoing: old.isOutgoing, text: old.text, timestampText: old.timestampText,
                        timestampMs: old.timestampMs, sectionTimestamp: old.sectionTimestamp,
                        attachments: old.attachments, reactions: previousReactions,
                        replyTo: old.replyTo, deliveryStatus: old.deliveryStatus,
                        seenByAvatars: old.seenByAvatars, readReceipts: old.readReceipts,
                        isOptimistic: old.isOptimistic, poll: old.poll, mentions: old.mentions
                    )
                    messageCache[threadID] = list
                }
                fileSendErrorMessage = error.localizedDescription
            }
        }
    }

    private static func optimisticallyToggledReactions(_ current: [MessageReaction], emoji: String, selfID: String) -> [MessageReaction] {
        var result: [MessageReaction] = []
        for r in current {
            let remaining = r.actorIDs.filter { $0 != selfID && $0 != "0" }
            let newCount = r.count - (r.actorIDs.count - remaining.count)
            if newCount > 0 {
                result.append(MessageReaction(emoji: r.emoji, count: newCount, actorIDs: remaining))
            }
        }
        if !emoji.isEmpty {
            if let idx = result.firstIndex(where: { ReactionSummary.normalizeEmoji($0.emoji) == ReactionSummary.normalizeEmoji(emoji) }) {
                let existing = result[idx]
                result[idx] = MessageReaction(emoji: existing.emoji, count: existing.count + 1, actorIDs: existing.actorIDs + [selfID])
            } else {
                result.append(MessageReaction(emoji: emoji, count: 1, actorIDs: [selfID]))
            }
        }
        return result
    }
    func startEditingMessage(_ message: Message) {}
    func startReply(to message: Message) {
        editingMessageID = nil
        replyingToMessage = message
        composerFocusTrigger += 1
    }
    func unsendMessage(_ message: Message) {
        guard let api, let threadID = selectedThreadID else { return }
        Task { try? await api.unsend(thread: threadID, messageID: message.id) }
    }
    func deleteMessageForMe(_ message: Message) {
        guard let api, let threadID = selectedThreadID else { return }
        let current = generation
        Task {
            try? await api.deleteForMe(thread: threadID, messageID: message.id)
            if generation == current { await loadMessages(threadID, refresh: true) }
        }
    }
    func setThreadUnread(_ threadID: String, unread: Bool) {
        guard let api else { return }
        let current = generation
        Task {
            try? await api.setThreadUnread(threadID: threadID, unread: unread)
            if generation == current { await refreshInbox() }
        }
    }
    func deleteConversation(_ threadID: String) {
        guard let api else { return }
        let current = generation
        Task {
            try? await api.deleteThread(threadID: threadID)
            if generation == current {
                if selectedThreadID == threadID { clearSelectedThreadState() }
                await refreshInbox()
            }
        }
    }
    func sendQuickReaction() {
        guard let api, let threadID = selectedThreadID else { return }
        let current = generation
        Task {
            do {
                let res = try await api.send("👍", thread: threadID, requestID: UUID().uuidString)
                guard generation == current else { return }
                if res.state != "sent" {
                    fileSendErrorMessage = ZaloError.uncertain.localizedDescription
                    await refreshOutbox()
                } else {
                    await loadMessages(threadID, refresh: true)
                    await refreshInbox()
                }
            } catch {
                if generation == current { fileSendErrorMessage = error.localizedDescription }
            }
        }
    }
    func addPastedImages(_ images: [PastedChatImage]) {
        guard !images.isEmpty, !isSendingPastedImages, editingMessageID == nil, let tid = selectedThreadID else { return }
        let maxBytes = 50 * 1024 * 1024
        if images.contains(where: { $0.data.count > maxBytes }) {
            fileSendErrorMessage = "An image exceeds the 50 MB limit."
            return
        }
        var current = pastedImagesByThread[tid] ?? []
        current.append(contentsOf: images)
        pastedImagesByThread[tid] = current
    }
    func removePastedImage(_ id: UUID) {
        guard !isSendingPastedImages, let tid = selectedThreadID else { return }
        pastedImagesByThread[tid]?.removeAll { $0.id == id }
        if pastedImagesByThread[tid]?.isEmpty == true {
            pastedImagesByThread.removeValue(forKey: tid)
        }
    }
    func sendFile(at url: URL) {
        guard let api, let threadID = selectedThreadID, !isSendingFile else { return }
        isSendingFile = true
        fileSendErrorMessage = nil
        let current = generation
        Task {
            defer { if generation == current { isSendingFile = false } }
            let didAccess = url.startAccessingSecurityScopedResource()
            defer { if didAccess { url.stopAccessingSecurityScopedResource() } }
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("zalo-upload-\(UUID().uuidString)", isDirectory: true)
            let stagedURL = directory.appendingPathComponent(url.lastPathComponent)
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                defer { try? FileManager.default.removeItem(at: directory) }
                try FileManager.default.copyItem(at: url, to: stagedURL)
                try await sendStagedAttachment(stagedURL, thread: threadID, api: api)
                guard generation == current else { return }
                await loadMessages(threadID, refresh: true)
                await refreshInbox()
                outgoingSendThreadID = threadID; outgoingSendRevision += 1
            } catch {
                guard generation == current else { return }
                fileSendErrorMessage = error.localizedDescription
            }
        }
    }
    func sendFile(data: Data, filename: String, mimeType: String) {
        guard let api, let threadID = selectedThreadID, !isSendingFile else { return }
        let maxBytes = 50 * 1024 * 1024
        guard data.count <= maxBytes else {
            fileSendErrorMessage = "An image exceeds the 50 MB limit."
            return
        }
        isSendingFile = true
        fileSendErrorMessage = nil
        let current = generation
        Task {
            defer { if generation == current { isSendingFile = false } }
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("zalo-upload-\(UUID().uuidString)", isDirectory: true)
            let name = (filename as NSString).lastPathComponent
            let stagedURL = directory.appendingPathComponent(name.isEmpty ? "image.jpg" : name)
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                defer { try? FileManager.default.removeItem(at: directory) }
                try data.write(to: stagedURL)
                try await sendStagedAttachment(stagedURL, thread: threadID, api: api)
                guard generation == current else { return }
                await loadMessages(threadID, refresh: true)
                await refreshInbox()
                outgoingSendThreadID = threadID; outgoingSendRevision += 1
            } catch {
                guard generation == current else { return }
                fileSendErrorMessage = error.localizedDescription
            }
        }
    }
    func cancelEditing() { editingMessageID = nil }
    func cancelReply() { replyingToMessage = nil }
    func openRestoreMessagesSheet() {}
    func deleteFailedMessage(_ message: Message) {
        guard let api else { return }
        let current = generation
        Task {
            try? await api.resolve(message.id, delivered: false)
            if generation == current { await refreshOutbox() }
        }
    }
    func retryFailedMessage(_ message: Message) {
        guard let api, let item = uncertainSends.first(where: { $0.id == message.id }) else { return }
        let current = generation
        Task {
            do {
                let result = try await api.send(item.body, thread: item.threadID, requestID: UUID().uuidString)
                guard result.state == "sent" else { throw ZaloError.uncertain }
                try? await api.resolve(item.clientRequestID, delivered: true)
                guard generation == current else { return }
                await refreshOutbox()
                await loadMessages(item.threadID, refresh: true)
            } catch {
                if generation == current { fileSendErrorMessage = error.localizedDescription }
            }
        }
    }
    func jumpToLatest() {
        guard let threadID = selectedThreadID else { return }
        Task { await loadMessages(threadID, refresh: true) }
    }
    func refreshProfileAvatar() {}
    func forwardMessage(_ messageID: String, to threadID: String, requestID: String) async -> String {
        guard let api, let fromThread = selectedThreadID else { return "failed" }
        do {
            let ok = try await api.forward(fromThread: fromThread, messageID: messageID, toThreads: [threadID])
            return ok > 0 ? "sent" : "failed"
        } catch {
            return "failed"
        }
    }
    func forwardTargets(for messageID: String, query: String) async throws -> [ForwardTarget] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return threads.filter { q.isEmpty || $0.title.localizedCaseInsensitiveContains(q) }.map {
            ForwardTarget(threadID: $0.id, title: $0.title, snippet: $0.snippet, avatarURL: $0.avatarURL)
        }
    }
    func submitPoll(question: String, options: [String]) {
        guard let api, let threadID = selectedThreadID, !isPollSending else { return }
        isPollSending = true
        pollSendErrorMessage = nil
        Task {
            defer { isPollSending = false }
            do {
                try await api.createPoll(groupID: threadID, question: question, options: options)
            } catch {
                pollSendErrorMessage = error.localizedDescription
            }
        }
    }
    func voteOnPoll(_ message: Message, option: PollOptionContent) {
        guard let api, let threadID = selectedThreadID, let poll = message.poll else { return }
        let current = generation
        Task {
            do {
                try await api.votePoll(pollID: Int(poll.pollID), optionIDs: [Int(option.id)])
                guard generation == current else { return }
                await loadMessages(threadID, refresh: true)
            } catch {
                if generation == current { pollSendErrorMessage = error.localizedDescription }
            }
        }
    }
    func fetchStickerPack(_ id: String) async throws -> [PackSticker] {
        guard let api else { return [] }
        return try await api.stickerPack(id)
    }
    func fetchStickerPacks() async throws -> [StickerPack] {
        guard let api else { return [] }
        return try await api.stickerPacks()
    }
    func searchPackStickers(_ query: String) async throws -> StickerSearchResult {
        guard let api else { return StickerSearchResult(items: [], partial: false) }
        return try await api.searchStickers(query)
    }
    func isGiphyEnabled() async -> Bool { false }
    func loadGifCatalog(force: Bool) {}
    func loadStickerCatalog(force: Bool) {
        guard let api else { return }
        if !force, !stickerCatalog.isEmpty { return }
        let current = generation
        Task {
            guard let items = try? await api.recentStickers(), generation == current else { return }
            stickerCatalog = items
        }
    }
    func searchGiphy(_ query: String) async throws -> [RemoteGIF] { [] }
    func sendGif(_ item: RecentGIF) {}
    func sendGiphy(_ item: RemoteGIF) {}
    func sendPackSticker(_ item: PackSticker) {
        guard let api, let threadID = selectedThreadID, !isSendingPickerMedia else { return }
        guard let stickerID = Int(item.stickerID), stickerID > 0 else {
            fileSendErrorMessage = "Sticker không hợp lệ; hãy tải lại gói sticker."
            return
        }
        isSendingPickerMedia = true
        fileSendErrorMessage = nil
        let current = generation
        let reply = replyingToMessage
        Task {
            defer { if generation == current { isSendingPickerMedia = false } }
            do {
                _ = try await api.sendSticker(
                    thread: threadID,
                    id: stickerID,
                    cateID: item.cateID ?? (Int(item.packID) ?? 0),
                    type: item.stickerType ?? 7,
                    url: item.url,
                    spriteURL: item.spriteURL,
                    totalFrames: item.totalFrames,
                    frameDurationMs: item.frameDurationMs,
                    replyTo: reply?.id
                )
                guard generation == current else { return }
                if selectedThreadID == threadID, replyingToMessage?.id == reply?.id { replyingToMessage = nil }
                loadStickerCatalog(force: true)
                await loadMessages(threadID, refresh: true)
                await refreshInbox()
                outgoingSendThreadID = threadID; outgoingSendRevision += 1
            } catch {
                guard generation == current else { return }
                fileSendErrorMessage = error.localizedDescription
            }
        }
    }
    func sendSticker(_ item: StickerItem) {
        guard let api, let threadID = selectedThreadID, !isSendingPickerMedia else { return }
        guard let stickerID = Int(item.stickerID), stickerID > 0 else {
            fileSendErrorMessage = "Sticker không hợp lệ; hãy tải lại danh sách sticker."
            return
        }
        isSendingPickerMedia = true
        fileSendErrorMessage = nil
        let current = generation
        let reply = replyingToMessage
        Task {
            defer { if generation == current { isSendingPickerMedia = false } }
            do {
                _ = try await api.sendSticker(
                    thread: threadID,
                    id: stickerID,
                    cateID: item.cateID ?? 0,
                    type: item.stickerType ?? 7,
                    url: item.url,
                    spriteURL: item.spriteURL,
                    totalFrames: item.totalFrames,
                    frameDurationMs: item.frameDurationMs,
                    replyTo: reply?.id
                )
                guard generation == current else { return }
                if selectedThreadID == threadID, replyingToMessage?.id == reply?.id { replyingToMessage = nil }
                loadStickerCatalog(force: true)
                await loadMessages(threadID, refresh: true)
                await refreshInbox()
                outgoingSendThreadID = threadID; outgoingSendRevision += 1
            } catch {
                guard generation == current else { return }
                fileSendErrorMessage = error.localizedDescription
            }
        }
    }
}
