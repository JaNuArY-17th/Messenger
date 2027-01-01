import AppKit
import Foundation
import OSLog
import SwiftUI

extension MessengerStore {
    func notifyNewUnread(_ candidates: [Conversation]) {
        guard settingsService.isNotificationsEnabled(for: .messenger) else { return }
        for thread in candidates {
            NotificationManager.shared.notifyIncomingMessage(
                threadTitle: thread.title,
                body: thread.snippet,
                threadId: thread.id,
                accountID: BackendProcess.shared.activeAccountID,
                isSelectedThread: thread.id == selectedThreadID,
                senderName: thread.lastSenderName,
                isGroup: threadIsGroupByID[thread.id] ?? false
            )
        }
    }

    func updateUnreadCount(titleCount: Int?) {
        let total = titleCount ?? threads.lazy.filter(\.isUnread).count
        unreadTotalCount = total
    }

    func cacheUnifiedInboxIfNeeded() {
        guard selectedFolder == .chats, !showUnreadOnly,
              let account = BackendProcess.shared.activeAccountID else { return }
        inboxService.unifiedInboxAccountID = account
        inboxService.unifiedInboxThreads = threads
    }

    func syncUnifiedInboxThread(_ updated: Conversation, in folder: InboxFolder) {
        if selectedFolder == folder, let index = threads.firstIndex(where: { $0.id == updated.id }) {
            threads[index] = updated
            cacheUnifiedInboxIfNeeded()
            threadGeneration &+= 1
        }
        if folder == .chats,
           let unifiedIndex = inboxService.unifiedInboxThreads.firstIndex(where: { $0.id == updated.id }) {
            inboxService.unifiedInboxThreads[unifiedIndex] = updated
        }
    }

    func removeUnifiedInboxThread(id threadID: String, in folder: InboxFolder) {
        if selectedFolder == folder {
            threads.removeAll { $0.id == threadID }
            cacheUnifiedInboxIfNeeded()
            threadGeneration &+= 1
        }
        if folder == .chats {
            inboxService.unifiedInboxThreads.removeAll { $0.id == threadID }
        }
    }

    // MARK: - Inbox loading

    func loadNativeThreads(socketPath: String) async throws {
        let folder = selectedFolder
        let unreadOnly = showUnreadOnly
        if threads.isEmpty {
            isLoadingThreads = true
        }
        defer { isLoadingThreads = false }
        let page = try await BackendAPIClient(socketPath: socketPath).threadPage(folder: folder, unreadOnly: unreadOnly)
        let pinIDs = pinnedThreadIDs
        var pinnedRows: [BackendThread] = []
        let api = BackendAPIClient(socketPath: socketPath)
        for start in stride(from: 0, to: pinIDs.count, by: 200) {
            let batch = Array(pinIDs[start..<min(start + 200, pinIDs.count)])
            if let rows = try? await api.threads(folder: folder, ids: batch) {
                pinnedRows.append(contentsOf: rows)
            }
        }
        guard selectedFolder == folder, showUnreadOnly == unreadOnly, nativeBackendSocketPath == socketPath else { return }
        let pageIDs = Set(page.threads.map(\.id))
        let combinedRows = page.threads + pinnedRows.filter { !pageIDs.contains($0.id) && (!unreadOnly || $0.unread) }
        var existing: [Conversation] = []
        var generation: UInt64 = 0
        var merge: ThreadPageMergeResult?
        for _ in 0..<3 {
            generation = threadGeneration
            let existingSnapshot = threads
            existing = existingSnapshot
            let retainExistingPages = threadPageFolder == folder
            let candidate = await Task.detached(priority: .userInitiated) {
                ThreadPageMerger.replacingFirstPage(combinedRows, in: existingSnapshot, retainExistingPages: retainExistingPages)
            }.value
            guard selectedFolder == folder, showUnreadOnly == unreadOnly, nativeBackendSocketPath == socketPath else { return }
            if threadGeneration == generation {
                merge = candidate
                break
            }
        }
        guard threadGeneration == generation, let merge else { return }
        for row in combinedRows {
            if let isGroup = row.isGroup {
                threadIsGroupByID[row.id] = isGroup
            }
        }
        if !existing.isEmpty { notifyNewUnread(merge.unreadNotificationCandidates.filter { pageIDs.contains($0.id) }) }
        if threads != merge.threads {
            threads = merge.threads
            cacheUnifiedInboxIfNeeded()
            threadGeneration &+= 1
        }
        threadPageFolder = folder
        threadPageCursor = page.nextCursor
        if hasMoreThreads != page.hasMore {
            hasMoreThreads = page.hasMore
        }
        updateUnreadCount(titleCount: page.unreadCount)
        if unreadMessageCount != page.unreadMessageCount {
            unreadMessageCount = page.unreadMessageCount
        }
        syncActiveHeaderFromThreads()
    }

    func syncActiveHeaderFromThreads() {
        guard let tid = selectedThreadID ?? activeHeader?.threadId,
              let thread = threads.first(where: { $0.id == tid }) else { return }
        let updated = ActiveThreadHeader(
            threadId: thread.id,
            href: thread.href,
            title: thread.title.isEmpty ? (activeHeader?.title ?? "") : thread.title,
            subtitle: activeHeader?.subtitle ?? "",
            avatarURL: thread.avatarURL ?? activeHeader?.avatarURL,
            isGroup: threadIsGroupByID[thread.id] ?? activeHeader?.isGroup,
            isE2EE: thread.isE2EE,
            customEmoji: thread.customEmoji,
            customEmojiImageURL: thread.customEmojiImageURL,
            theme: activeHeader?.threadId == thread.id ? activeHeader?.theme : nil
        )
        if activeHeader != updated {
            activeHeader = updated
        }
    }

    func loadMoreNativeThreads() {
        guard !isLoadingMoreThreads,
              let socketPath = nativeBackendSocketPath else { return }
        if !hasMoreThreads || threadPageCursor == nil {
            let folder = selectedFolder
            let generation = threadGeneration
            isLoadingMoreThreads = true
            Task { [weak self] in
                guard let self else { return }
                defer { self.isLoadingMoreThreads = false }
                do {
                    let result = try await BackendAPIClient(socketPath: socketPath).fetchMoreRemoteThreads()
                    guard self.nativeBackendSocketPath == socketPath,
                          self.selectedFolder == folder,
                          self.threadGeneration == generation else { return }
                    if result.threadsFetched > 0 {
                        try await self.loadNativeThreads(socketPath: socketPath)
                    } else {
                        self.hasMoreThreads = result.hasMore
                    }
                } catch {
                    self.fileSendErrorMessage = error.localizedDescription
                }
            }
            return
        }
        guard let cursor = threadPageCursor else { return }
        let folder = selectedFolder
        let unreadOnly = showUnreadOnly
        let generation = threadGeneration
        isLoadingMoreThreads = true
        Task { [weak self] in
            guard let self else { return }
            defer { self.isLoadingMoreThreads = false }
            do {
                let page = try await BackendAPIClient(socketPath: socketPath).threadPage(folder: folder, cursor: cursor, unreadOnly: unreadOnly)
                guard self.nativeBackendSocketPath == socketPath,
                      self.selectedFolder == folder,
                      self.showUnreadOnly == unreadOnly,
                      self.threadGeneration == generation else { return }
                let existing = self.threads
                let appended = await Task.detached(priority: .userInitiated) {
                    ThreadPageMerger.appending(page.threads, to: existing)
                }.value
                guard self.nativeBackendSocketPath == socketPath,
                      self.selectedFolder == folder,
                      self.showUnreadOnly == unreadOnly,
                      self.threadGeneration == generation else { return }
                for row in page.threads {
                    if let isGroup = row.isGroup {
                        self.threadIsGroupByID[row.id] = isGroup
                    }
                }
                self.threads.append(contentsOf: appended)
                self.cacheUnifiedInboxIfNeeded()
                self.threadGeneration &+= 1
                self.threadPageCursor = page.nextCursor
                self.hasMoreThreads = page.hasMore
                self.updateUnreadCount(titleCount: page.unreadCount)
                self.unreadMessageCount = page.unreadMessageCount
                self.syncActiveHeaderFromThreads()
            } catch {
                self.fileSendErrorMessage = error.localizedDescription
            }
        }
    }

    public func selectThreadByIndex(_ index: Int) {
        let list = filteredThreads
        guard index >= 0 && index < list.count else { return }
        selectThread(list[index])
    }

    public func selectRemoteSearchResult(_ result: RemoteSearchResult) {
        searchQuery = ""
        remoteSearchResults = []
        replyingToMessage = nil
        composerFocusTrigger += 1
        if selectedFolder == .contacts {
            selectedFolder = .chats
            threadPageFolder = .chats
        }
        if let threadID = result.nativeThreadID, !threadID.isEmpty {
            let thread = threads.first(where: { $0.id == threadID }) ?? Conversation(
                id: threadID,
                href: "/t/\(threadID)",
                title: result.title.isEmpty ? threadID : result.title,
                snippet: "",
                timestampText: "",
                avatarURL: result.avatarURL
            )
            selectThread(thread)
            return
        }
        if let userID = result.nativeUserID, !userID.isEmpty {
            openDirectChat(userID: userID, name: result.title, avatarURL: result.avatarURL)
            return
        }
        fileSendErrorMessage = "This search result cannot be opened because it has no native thread identifier."
    }

    public func switchFolder(_ folder: InboxFolder) {
        selectedFolder = folder
        if folder == .contacts {
            loadMessengerContacts(refresh: false)
            return
        }
        threads = []
        threadGeneration &+= 1
        threadPageFolder = folder
        threadPageCursor = nil
        hasMoreThreads = false
        pendingThreadSwitchID = nil
        pendingThreadSwitchAt = nil
        guard let socketPath = nativeBackendSocketPath else { return }
        Task { [weak self] in
            do {
                try await self?.loadNativeThreads(socketPath: socketPath)
            } catch {
                self?.fileSendErrorMessage = error.localizedDescription
            }
        }
    }

    public func loadMessengerContacts(refresh: Bool = false) {
        guard let socketPath = nativeBackendSocketPath else {
            contactsErrorMessage = nil
            return
        }
        isLoadingContacts = true
        contactsErrorMessage = nil
        Task { [weak self] in
            defer { Task { @MainActor in self?.isLoadingContacts = false } }
            do {
                let directory = try await BackendAPIClient(socketPath: socketPath).fetchContacts(refresh: refresh)
                await MainActor.run {
                    guard let self else { return }
                    self.messengerContacts = directory.contacts
                    self.messengerContactGroups = directory.groups
                    self.contactsErrorMessage = nil
                }
            } catch {
                await MainActor.run {
                    self?.contactsErrorMessage = error.localizedDescription
                }
            }
        }
    }

    public func openGroupFromContacts(_ group: MessengerGroupItem) {
        if selectedFolder != .chats {
            selectedFolder = .chats
            threadPageFolder = .chats
        }
        if let existing = threads.first(where: { $0.id == group.id }) {
            selectThread(existing)
            return
        }
        let fallback = Conversation(
            id: group.id,
            href: "/t/\(group.id)",
            title: group.title,
            snippet: "",
            timestampText: "",
            avatarURL: group.avatarURL.isEmpty ? nil : group.avatarURL,
            memberCount: group.memberCount > 0 ? group.memberCount : nil,
            lastActivityTimestampMs: group.updatedAt > 0 ? group.updatedAt : nil
        )
        threadIsGroupByID[group.id] = true
        threads.insert(fallback, at: 0)
        selectThread(fallback)
        guard let socketPath = nativeBackendSocketPath else { return }
        Task { [weak self] in
            try? await self?.loadNativeThreads(socketPath: socketPath)
        }
    }

    func setUnreadFilter(_ enabled: Bool) {
        guard showUnreadOnly != enabled else { return }
        showUnreadOnly = enabled
        threads = []
        threadGeneration &+= 1
        threadPageFolder = selectedFolder
        threadPageCursor = nil
        hasMoreThreads = false
        guard let socketPath = nativeBackendSocketPath else { return }
        Task { [weak self] in
            do {
                try await self?.loadNativeThreads(socketPath: socketPath)
            } catch {
                self?.fileSendErrorMessage = error.localizedDescription
            }
        }
    }

    public func loadThreadParticipants() {
        guard activeThreadIsGroup,
              let tid = selectedThreadID ?? activeHeader?.threadId,
              let socketPath = nativeBackendSocketPath else {
            threadParticipants = []
            return
        }
        isThreadParticipantsLoading = true
        Task { [weak self] in
            defer { Task { @MainActor in self?.isThreadParticipantsLoading = false } }
            do {
                let rows = try await BackendAPIClient(socketPath: socketPath).listParticipants(threadID: tid)
                await MainActor.run {
                    guard let self, (self.selectedThreadID ?? self.activeHeader?.threadId) == tid else { return }
                    self.threadParticipants = rows
                }
            } catch {
                // Best-effort load; keep any previously shown list.
            }
        }
    }

    public func searchThreadParticipantsToAdd(_ query: String) {
        participantSearchQuery = query
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard activeThreadIsGroup, trimmed.count >= 2, let socketPath = nativeBackendSocketPath else {
            participantSearchResults = []
            return
        }
        Task { [weak self] in
            do {
                let rows = try await BackendAPIClient(socketPath: socketPath).searchUsers(trimmed)
                await MainActor.run {
                    guard let self, self.participantSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines) == trimmed else { return }
                    self.participantSearchResults = rows.enumerated().map { index, row in
                        RemoteSearchResult(index: index, title: row.title, avatarURL: row.avatarURL, nativeUserID: row.userID)
                    }
                }
            } catch {
                await MainActor.run { self?.participantSearchResults = [] }
            }
        }
    }

    public func addThreadParticipant(_ contactID: String) {
        guard activeThreadIsGroup,
              let tid = selectedThreadID ?? activeHeader?.threadId,
              let socketPath = nativeBackendSocketPath,
              let numericID = Int64(contactID),
              !isThreadActionRunning else { return }
        isThreadActionRunning = true
        participantActionErrorMessage = nil
        Task { [weak self] in
            defer { Task { @MainActor in self?.isThreadActionRunning = false } }
            do {
                try await BackendAPIClient(socketPath: socketPath).addParticipants(threadID: tid, contactIDs: [numericID])
                await MainActor.run {
                    self?.participantSearchQuery = ""
                    self?.participantSearchResults = []
                    // Membership becomes authoritative through sync events
                    // (LSAddParticipantIdToGroupThread); reload in case the
                    // task response already carried the delta.
                    self?.loadThreadParticipants()
                }
            } catch {
                await MainActor.run { self?.participantActionErrorMessage = error.localizedDescription }
            }
        }
    }

    public func removeThreadParticipant(_ contactID: String) {
        guard activeThreadIsGroup,
              let tid = selectedThreadID ?? activeHeader?.threadId,
              let socketPath = nativeBackendSocketPath,
              let numericID = Int64(contactID),
              !isThreadActionRunning else { return }
        isThreadActionRunning = true
        participantActionErrorMessage = nil
        let removedLocally = threadParticipants.filter { $0.contactID != contactID }
        Task { [weak self] in
            defer { Task { @MainActor in self?.isThreadActionRunning = false } }
            do {
                try await BackendAPIClient(socketPath: socketPath).removeParticipant(threadID: tid, contactID: numericID)
                await MainActor.run {
                    guard let self else { return }
                    // Optimistic removal; the LSRemoveParticipantFromThread sync
                    // event is the authoritative correction (persisted since §16).
                    if (self.selectedThreadID ?? self.activeHeader?.threadId) == tid {
                        self.threadParticipants = removedLocally
                    }
                }
            } catch {
                await MainActor.run { self?.participantActionErrorMessage = error.localizedDescription }
            }
        }
    }

    public func updateThreadParticipantAdmin(_ contactID: String, isAdmin: Bool) {
        guard activeThreadIsGroup,
              let tid = selectedThreadID ?? activeHeader?.threadId,
              let socketPath = nativeBackendSocketPath,
              let numericID = Int64(contactID),
              !isThreadActionRunning else { return }
        isThreadActionRunning = true
        participantActionErrorMessage = nil
        Task { [weak self] in
            defer { Task { @MainActor in self?.isThreadActionRunning = false } }
            do {
                try await BackendAPIClient(socketPath: socketPath).updateParticipantAdmin(threadID: tid, contactID: numericID, isAdmin: isAdmin)
                await MainActor.run {
                    guard let self else { return }
                    // Optimistic flag; LSUpdateThreadParticipantAdminStatus sync
                    // events correct the local state authoritatively.
                    if (self.selectedThreadID ?? self.activeHeader?.threadId) == tid {
                        self.threadParticipants = self.threadParticipants.map { participant in
                            guard participant.contactID == contactID else { return participant }
                            var updated = participant
                            updated.isAdmin = isAdmin
                            return updated
                        }
                    }
                }
            } catch {
                await MainActor.run { self?.participantActionErrorMessage = error.localizedDescription }
            }
        }
    }

    public var activeThreadIsGroup: Bool {
        guard let tid = selectedThreadID ?? activeHeader?.threadId else { return false }
        return threadIsGroupByID[tid] ?? activeHeader?.isGroup ?? false
    }


    public func renameActiveThread(_ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let tid = selectedThreadID ?? activeHeader?.threadId,
              let socketPath = nativeBackendSocketPath,
              !isThreadActionRunning else { return }
        isThreadActionRunning = true
        threadActionErrorMessage = nil
        Task { [weak self] in
            defer { Task { @MainActor in self?.isThreadActionRunning = false } }
            do {
                try await BackendAPIClient(socketPath: socketPath).renameThread(threadID: tid, name: trimmed)
                try? await self?.loadNativeThreads(socketPath: socketPath)
            } catch {
                await MainActor.run { self?.threadActionErrorMessage = error.localizedDescription }
            }
        }
    }

    public func archiveActiveThread() {
        guard let tid = selectedThreadID ?? activeHeader?.threadId,
              let socketPath = nativeBackendSocketPath,
              !isThreadActionRunning else { return }
        isThreadActionRunning = true
        threadActionErrorMessage = nil
        Task { [weak self] in
            defer { Task { @MainActor in self?.isThreadActionRunning = false } }
            do {
                try await BackendAPIClient(socketPath: socketPath).archiveThread(threadID: tid, removeType: 1)
                try? await self?.loadNativeThreads(socketPath: socketPath)
            } catch {
                await MainActor.run { self?.threadActionErrorMessage = error.localizedDescription }
            }
        }
    }

    public func acceptActiveMessageRequest() {
        guard let tid = selectedThreadID ?? activeHeader?.threadId,
              let socketPath = nativeBackendSocketPath,
              !isThreadActionRunning else { return }
        isThreadActionRunning = true
        threadActionErrorMessage = nil
        Task { [weak self] in
            defer { Task { @MainActor in self?.isThreadActionRunning = false } }
            do {
                try await BackendAPIClient(socketPath: socketPath).acceptMessageRequest(threadID: tid)
                try? await self?.loadNativeThreads(socketPath: socketPath)
            } catch {
                await MainActor.run { self?.threadActionErrorMessage = error.localizedDescription }
            }
        }
    }

    /// Messenger polls are group-only (pinned mautrix-meta ROADMAP.md);
    /// the composer poll button is gated on this.
    public var canCreatePollInActiveThread: Bool {
        guard let tid = selectedThreadID ?? activeHeader?.threadId else { return false }
        return threadIsGroupByID[tid] ?? activeHeader?.isGroup ?? false
    }


    public func submitPoll(question: String, options: [String]) {
        let trimmedQuestion = question.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedOptions = options.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard !trimmedQuestion.isEmpty, trimmedOptions.count >= 2,
              trimmedOptions.allSatisfy({ !$0.isEmpty }),
              let tid = selectedThreadID ?? activeHeader?.threadId,
              let socketPath = nativeBackendSocketPath else { return }
        guard !isPollSending else { return }
        isPollSending = true
        pollSendErrorMessage = nil
        let accountID = BackendProcess.shared.activeAccountID
        Task { [weak self] in
            defer { Task { @MainActor in self?.isPollSending = false } }
            do {
                let api = BackendAPIClient(socketPath: socketPath)
                try await api.createPoll(threadID: tid, question: trimmedQuestion, options: trimmedOptions)
                guard BackendProcess.shared.activeAccountID == accountID else { return }
                // The poll itself arrives through sync events; reload the
                // thread once so the UI picks it up if sync is already ahead.
                if self?.selectedThreadID == tid {
                    try? await self?.loadNativeMessages(threadID: tid, socketPath: socketPath)
                }
            } catch {
                guard BackendProcess.shared.activeAccountID == accountID else { return }
                await MainActor.run { self?.pollSendErrorMessage = error.localizedDescription }
            }
        }
    }

    public func voteOnPoll(_ message: Message, option: PollOptionContent) {
        guard let tid = selectedThreadID ?? activeHeader?.threadId,
              let poll = message.poll,
              let socketPath = nativeBackendSocketPath else { return }
        // Messenger sends the full selection set; tapping an option votes
        // for exactly it (UpdatePollTask.SelectedOptions replaces the prior).
        let selections: [Int64] = [option.optionID]
        let api = BackendAPIClient(socketPath: socketPath)
        Task { [weak self] in
            do {
                try await api.votePoll(pollID: poll.pollID, optionIDs: selections)
                await MainActor.run {
                    guard var list = self?.messagesByThread[tid] else { return }
                    if let idx = list.firstIndex(where: { $0.id == message.id }),
                       let existing = list[idx].poll {
                        let updatedOptions = existing.options.map { opt -> PollOptionContent in
                            if opt.optionID == option.optionID {
                                return PollOptionContent(optionID: opt.optionID, text: opt.text,
                                                         voteCount: opt.voteCount + (opt.voted ? 0 : 1), voted: true)
                            }
                            return PollOptionContent(optionID: opt.optionID, text: opt.text,
                                                     voteCount: max(0, opt.voteCount - (opt.voted ? 1 : 0)), voted: false)
                        }
                        list[idx] = Message(
                            id: list[idx].id, senderName: list[idx].senderName,
                            senderID: list[idx].senderID, senderAvatarURL: list[idx].senderAvatarURL,
                            isOutgoing: list[idx].isOutgoing, text: list[idx].text,
                            timestampText: list[idx].timestampText, timestampMs: list[idx].timestampMs,
                            offlineThreadingID: list[idx].offlineThreadingID, sectionTimestamp: list[idx].sectionTimestamp,
                            attachments: list[idx].attachments, reactions: list[idx].reactions,
                            replyTo: list[idx].replyTo, deliveryStatus: list[idx].deliveryStatus,
                            seenByAvatars: list[idx].seenByAvatars, readReceipts: list[idx].readReceipts,
                            dataSource: list[idx].dataSource, isOptimistic: list[idx].isOptimistic,
                            isEdited: list[idx].isEdited,
                            isPinned: list[idx].isPinned, canForward: list[idx].canForward,
                            isAdmin: list[idx].isAdmin,
                            poll: PollContent(pollID: existing.pollID, question: existing.question, options: updatedOptions),
                            mentions: list[idx].mentions)
                        self?.setMessages(list, for: tid)
                    }
                }
            } catch {
                await MainActor.run { self?.pollSendErrorMessage = error.localizedDescription }
            }
        }
    }

    public func toggleMuteActiveThread() {
        guard let tid = selectedThreadID ?? activeHeader?.threadId,
              let thread = threads.first(where: { $0.id == tid }) else { return }
        performSidebarAction(.mute(!thread.isMuted), threadID: tid)
    }

    func setThreadEmoji(_ emoji: String, threadID: String) async throws {
        guard selectedThreadID == threadID, let socketPath = nativeBackendSocketPath else {
            throw BackendTransportError.invalidResponse
        }
        let account = BackendProcess.shared.activeAccountID
        try await BackendAPIClient(socketPath: socketPath).setThreadEmoji(threadID: threadID, emoji: emoji)
        guard BackendProcess.shared.activeAccountID == account, nativeBackendSocketPath == socketPath else { return }
        if selectedThreadID == threadID, activeHeader?.threadId == threadID {
            activeHeader?.customEmoji = emoji
            activeHeader?.customEmojiImageURL = nil
        }
        try? await loadNativeThreads(socketPath: socketPath)
        if selectedThreadID == threadID {
            try? await loadNativeMessages(threadID: threadID, socketPath: socketPath)
        }
    }

    public func sendQuickReaction() {
        guard let threadID = selectedThreadID ?? activeHeader?.threadId else { return }
        let header = activeHeader?.threadId == threadID ? activeHeader : nil
        let replyPreview = replyingToMessage.map {
            ReplyPreview(message: $0)
        }
        if replyPreview != nil {
            replyingToMessage = nil
        }
        sendTextMessage(
            QuickChatEmoji.resolve(header?.customEmoji),
            clearDraft: false,
            retryReply: replyPreview,
            threadID: threadID
        )
    }

    public func forceSync() {
        scheduleRecovery(ignorePathMonitor: true)
    }

    public func refreshThreadBackfillSettings() {
        guard let socketPath = nativeBackendSocketPath else { return }
        Task { [weak self] in
            guard let self,
                  let snapshot = try? await BackendAPIClient(socketPath: socketPath).threadBackfillSettings() else { return }
            self.threadBackfillBatchCount = snapshot.batchCount
            self.threadBackfillDelayMs = snapshot.batchDelayMs
            self.threadBackfillStatus = snapshot.status
            self.threadBackfillPagesLoaded = snapshot.regularPagesLoaded + snapshot.e2eePagesLoaded
        }
    }

    public func updateThreadBackfillSettings(batchCount: Int, batchDelayMs: Int) {
        threadBackfillBatchCount = batchCount
        threadBackfillDelayMs = batchDelayMs
        guard let socketPath = nativeBackendSocketPath else { return }
        Task { [weak self] in
            do {
                let snapshot = try await BackendAPIClient(socketPath: socketPath).updateThreadBackfillSettings(
                    batchCount: batchCount,
                    batchDelayMs: batchDelayMs
                )
                self?.threadBackfillBatchCount = snapshot.batchCount
                self?.threadBackfillDelayMs = snapshot.batchDelayMs
                self?.threadBackfillStatus = snapshot.status
                self?.threadBackfillPagesLoaded = snapshot.regularPagesLoaded + snapshot.e2eePagesLoaded
            } catch {
                self?.fileSendErrorMessage = error.localizedDescription
            }
        }
    }

    public func triggerRemoteSearch() {
        if let socketPath = nativeBackendSocketPath {
            let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !query.isEmpty else {
                isSearchingRemote = false
                remoteSearchResults = []
                return
            }
            isSearchingRemote = true
            Task { [weak self] in
                guard let self else { return }
                let results = await self.performMessengerSearch(query: query, socketPath: socketPath)
                guard self.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines) == query else { return }
                self.isSearchingRemote = false
                self.remoteSearchResults = results
            }
            return
        }
        isSearchingRemote = false
        remoteSearchResults = []
        fileSendErrorMessage = "The local Messenger backend is not connected."
    }

    public func quickSwitchSearch(_ query: String) async -> [RemoteSearchResult] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let socketPath = nativeBackendSocketPath else { return [] }
        return await performMessengerSearch(query: trimmed, socketPath: socketPath)
    }

    private func performMessengerSearch(query: String, socketPath: String) async -> [RemoteSearchResult] {
        let api = BackendAPIClient(socketPath: socketPath)
        async let threadRows = (try? await api.searchThreads(query)) ?? []
        async let userRows: [BackendUserSearchResult] = query.count >= 2
            ? ((try? await api.searchUsers(query)) ?? [])
            : []
        let threadsFound = await threadRows
        let usersFound = await userRows

        var results: [RemoteSearchResult] = []
        var seenIDs: Set<String> = []
        for row in threadsFound {
            guard seenIDs.insert(row.threadID).inserted else { continue }
            results.append(RemoteSearchResult(
                index: results.count,
                title: row.title,
                avatarURL: row.avatarURL,
                nativeThreadID: row.threadID
            ))
        }
        for user in usersFound {
            guard !user.userID.isEmpty, seenIDs.insert(user.userID).inserted else { continue }
            results.append(RemoteSearchResult(
                index: results.count,
                title: user.title,
                avatarURL: user.avatarURL,
                nativeUserID: user.userID
            ))
        }
        return results
    }

    public func openReactionDetails(for message: Message) {
        guard !message.reactions.isEmpty else { return }
        inspectingReactionsForMessage = message
        reactionDetails = reactionDetailsByMessageID[message.id] ?? []
        isLoadingReactionDetails = false
    }

    public func closeReactionDetails() {
        inspectingReactionsForMessage = nil
        reactionDetails = []
        isLoadingReactionDetails = false
    }

    func readHistory() {
        // Native backend keeps history window in memory; no DOM scrollback lock needed.
    }

    func jumpToLatest() {
        if let threadID = selectedThreadID,
           isViewingSearchSliceByThread[threadID] == true,
           let socketPath = nativeBackendSocketPath {
            isViewingSearchSliceByThread[threadID] = false
            isJumpingToMessage = true
            Task { [weak self] in
                defer {
                    self?.isJumpingToMessage = false
                    self?.latestRevision &+= 1
                }
                try? await self?.loadNativeMessages(threadID: threadID, socketPath: socketPath)
            }
            return
        }
        latestRevision &+= 1
    }

    public func retryActiveThreadLoad() {
        guard let threadID = selectedThreadID ?? activeHeader?.threadId,
              let socketPath = nativeBackendSocketPath else {
            forceSync()
            return
        }
        initialHistoryFetchedThreads.remove(threadID)
        threadLoadState = .recovering(threadID: threadID)
        Task { [weak self] in
            do {
                try await self?.loadNativeMessages(threadID: threadID, socketPath: socketPath)
            } catch {
                self?.fileSendErrorMessage = error.localizedDescription
            }
        }
    }

    public func openNewChat() {
        isNewChatSearchActive = true
        newChatSearchQuery = ""
        newChatSearchResults = []
        newChatSearchHasCompleted = false
        newChatGroupMode = false
        groupDraftSelections = []
        groupCreateErrorMessage = nil
        showNewChatSheet = true
        if nativeBackendSocketPath == nil {
            newChatSearchHasCompleted = true
            fileSendErrorMessage = "The local Messenger backend is not connected."
        }
    }

    public func searchNewChatRecipients(_ query: String) {
        newChatSearchQuery = query
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else {
            newChatSearchResults = []
            newChatSearchHasCompleted = false
            if nativeBackendSocketPath == nil {
                newChatSearchHasCompleted = true
                fileSendErrorMessage = "The local Messenger backend is not connected."
            }
            return
        }
        newChatSearchHasCompleted = false
        if let socketPath = nativeBackendSocketPath {
            Task { [weak self] in
                do {
                    let rows = try await BackendAPIClient(socketPath: socketPath).searchUsers(trimmed)
                    guard let self, self.newChatSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines) == trimmed else { return }
                    self.newChatSearchResults = rows.enumerated().map { index, row in
                        RemoteSearchResult(index: index, title: row.title, avatarURL: row.avatarURL, nativeUserID: row.userID)
                    }
                    self.newChatSearchHasCompleted = true
                } catch {
                    self?.newChatSearchResults = []
                    self?.newChatSearchHasCompleted = true
                    self?.fileSendErrorMessage = error.localizedDescription
                }
            }
            return
        }
        newChatSearchHasCompleted = true
        fileSendErrorMessage = "The local Messenger backend is not connected."
    }

    // MARK: - Group creation (CreateGroupTask via POST /v1/groups)


    public func clearGroupDraftSelections() {
        groupDraftSelections = []
        groupCreateErrorMessage = nil
    }

    public func toggleNewChatGroupSelection(_ result: RemoteSearchResult) {
        if let idx = groupDraftSelections.firstIndex(where: { $0.nativeUserID == result.nativeUserID }) {
            groupDraftSelections.remove(at: idx)
        } else {
            groupDraftSelections.append(result)
        }
    }

    public func isGroupSelected(_ result: RemoteSearchResult) -> Bool {
        groupDraftSelections.contains { $0.nativeUserID == result.nativeUserID }
    }

    public func createGroupFromDraft() {
        guard !isCreatingGroup, let socketPath = nativeBackendSocketPath else { return }
        let ids: [Int64] = groupDraftSelections.compactMap { result in
            guard let raw = result.nativeUserID else { return nil }
            return Int64(raw)
        }
        guard !ids.isEmpty, ids.count == groupDraftSelections.count else {
            groupCreateErrorMessage = "One or more selected people have no native user ID."
            return
        }
        isCreatingGroup = true
        groupCreateErrorMessage = nil
        let accountID = BackendProcess.shared.activeAccountID
        Task { [weak self] in
            defer { Task { @MainActor in self?.isCreatingGroup = false } }
            do {
                let api = BackendAPIClient(socketPath: socketPath)
                let threadID = try await api.createGroup(participantIDs: ids)
                guard BackendProcess.shared.activeAccountID == accountID else { return }
                try? await self?.loadNativeThreads(socketPath: socketPath)
                await MainActor.run {
                    guard let self else { return }
                    if let thread = self.threads.first(where: { $0.id == threadID }) {
                        self.selectThread(thread)
                        self.closeNewChat()
                    } else {
                        // Group may still be syncing; it will appear via events.
                        self.closeNewChat()
                    }
                }
            } catch {
                guard BackendProcess.shared.activeAccountID == accountID else { return }
                await MainActor.run { self?.groupCreateErrorMessage = error.localizedDescription }
            }
        }
    }

    public func openDirectChat(userID: String, name: String, avatarURL: String?) {
        let cleanID = userID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanID.isEmpty else { return }
        if selectedFolder == .contacts {
            selectedFolder = .chats
            threadPageFolder = .chats
        }
        if let existing = threads.first(where: { $0.id == cleanID && !(threadIsGroupByID[$0.id] ?? false) }) {
            selectThread(existing)
            return
        }
        let contactMatch = messengerContacts.first(where: { $0.id == cleanID })
        let participantMatch = threadParticipants.first(where: { $0.contactID == cleanID })
        let resolvedTitle = !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? name
            : (contactMatch?.name ?? participantMatch?.primaryName ?? cleanID)
        let resolvedAvatar = (avatarURL?.isEmpty == false ? avatarURL : nil)
            ?? (contactMatch?.avatarURL.isEmpty == false ? contactMatch?.avatarURL : nil)
            ?? (participantMatch?.avatarURL.isEmpty == false ? participantMatch?.avatarURL : nil)

        guard let socketPath = nativeBackendSocketPath else {
            let fallback = Conversation(
                id: cleanID,
                href: "/t/\(cleanID)",
                title: resolvedTitle,
                snippet: "",
                timestampText: "",
                avatarURL: resolvedAvatar
            )
            threadIsGroupByID[cleanID] = false
            selectThread(fallback)
            return
        }
        Task { [weak self] in
            do {
                let api = BackendAPIClient(socketPath: socketPath)
                let threadID = try await api.openChat(userID: cleanID)
                guard let self else { return }
                let thread = self.threads.first(where: { $0.id == threadID }) ?? Conversation(
                    id: threadID,
                    href: "/t/\(threadID)",
                    title: resolvedTitle,
                    snippet: "",
                    timestampText: "",
                    avatarURL: resolvedAvatar
                )
                self.threadIsGroupByID[threadID] = false
                self.selectThread(thread)
            } catch {
                self?.fileSendErrorMessage = error.localizedDescription
            }
        }
    }

    public func selectNewChatRecipient(_ result: RemoteSearchResult) {
        if let socketPath = nativeBackendSocketPath, let userID = result.nativeUserID {
            Task { [weak self] in
                do {
                    let api = BackendAPIClient(socketPath: socketPath)
                    let threadID = try await api.openChat(userID: userID)
                    guard let self else { return }
                    let thread = self.threads.first(where: { $0.id == threadID }) ?? Conversation(
                        id: threadID,
                        href: "/t/\(threadID)",
                        title: result.title.isEmpty ? threadID : result.title,
                        snippet: "",
                        timestampText: "",
                        avatarURL: result.avatarURL
                    )
                    self.threadIsGroupByID[threadID] = false
                    self.selectThread(thread)
                    self.showNewChatSheet = false
                    self.isNewChatSearchActive = false
                    self.newChatSearchQuery = ""
                    self.newChatSearchResults = []
                    self.newChatSearchHasCompleted = false
                    self.remoteSearchResults = []
                } catch {
                    self?.fileSendErrorMessage = error.localizedDescription
                }
            }
            return
        }
        fileSendErrorMessage = "The local Messenger backend cannot open this recipient without a native user ID."
        showNewChatSheet = false
        isNewChatSearchActive = false
        newChatSearchQuery = ""
        newChatSearchResults = []
        newChatSearchHasCompleted = false
        remoteSearchResults = []
    }

    public func closeNewChat() {
        showNewChatSheet = false
    }

    public func finishNewChatSheetDismissal() {
        isNewChatSearchActive = false
        newChatSearchQuery = ""
        newChatSearchResults = []
        newChatSearchHasCompleted = false
        newChatGroupMode = false
        groupDraftSelections = []
        groupCreateErrorMessage = nil
        if nativeBackendSocketPath != nil { triggerRemoteSearch() }
    }
}

extension MessengerStore {
    func threadNicknames(threadID: String, refresh: Bool) async throws -> ThreadNicknames {
        guard let socketPath = nativeBackendSocketPath else { throw BackendTransportError.invalidSocketPath }
        let account = BackendProcess.shared.activeAccountID
        let api = BackendAPIClient(socketPath: socketPath)
        var changed = false
        if refresh {
            let cached = try await api.threadNicknames(threadID: threadID)
            if cached.supported { changed = try await api.refreshThreadNicknames(threadID: threadID) }
        }
        let result = try await api.threadNicknames(threadID: threadID)
        guard BackendProcess.shared.activeAccountID == account, nativeBackendSocketPath == socketPath else {
            throw CancellationError()
        }
        if selectedThreadID == threadID {
            if changed || !result.participants.isEmpty {
                if let messages = messagesByThread[threadID] {
                    let updated = ThreadNicknameDisplay.apply(result.participants, to: messages)
                    if updated != messages { messagesByThread[threadID] = updated }
                }
            }
            if !result.participants.isEmpty {
                let existing = Dictionary(threadParticipants.map { ($0.contactID, $0) }, uniquingKeysWith: { a, _ in a })
                threadParticipants = result.participants.map { member in
                    var row = member
                    row.isAdmin = existing[member.contactID]?.isAdmin ?? member.isAdmin
                    return row
                }
            }
        }
        return result
    }

    func setThreadNickname(_ nickname: String, contactID: String, threadID: String) async throws {
        guard let socketPath = nativeBackendSocketPath else { throw BackendTransportError.invalidSocketPath }
        let account = BackendProcess.shared.activeAccountID
        try await BackendAPIClient(socketPath: socketPath).setThreadNickname(threadID: threadID, contactID: contactID, nickname: nickname)
        guard BackendProcess.shared.activeAccountID == account, nativeBackendSocketPath == socketPath else { throw CancellationError() }
        _ = try await threadNicknames(threadID: threadID, refresh: false)
    }
}
