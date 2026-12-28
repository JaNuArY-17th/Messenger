import AppKit
import Foundation
import OSLog
import SwiftUI

extension MessengerStore {
    public func selectThread(_ thread: Conversation) {
        activeThreadLoadTask?.cancel()
        activeThreadSelectionGeneration &+= 1
        let selectionGen = activeThreadSelectionGeneration
        pendingThreadSwitchID = thread.id
        pendingThreadSwitchAt = Date()
        if selectedThreadID != thread.id {
            NativeResponsivenessMetrics.shared.beginConversationSelection(threadID: thread.id)
        }
        selectedThreadID = thread.id
        replyingToMessage = nil
        isOtherTyping = false
        typingSenders = []
        composerFocusTrigger += 1
        if let socketPath = nativeBackendSocketPath {
            let preservedTheme = (activeHeader?.threadId == thread.id ? activeHeader?.theme : nil)
                ?? conversationService.themeByThread[thread.id]
            activeHeader = ActiveThreadHeader(
                threadId: thread.id,
                href: thread.href,
                title: thread.title,
                avatarURL: thread.avatarURL,
                isGroup: threadIsGroupByID[thread.id],
                isE2EE: thread.isE2EE,
                customEmoji: thread.customEmoji,
                customEmojiImageURL: thread.customEmojiImageURL,
                theme: preservedTheme
            )
            if let accountID = BackendProcess.shared.activeAccountID {
                loadDraft(accountID: accountID, threadID: thread.id, socketPath: socketPath)
            }
            activeThreadLoadTask = Task { [weak self] in
                guard let self else { return }
                let api = BackendAPIClient(socketPath: socketPath)
                let typingTask = Task { @MainActor [weak self] in
                    try? await self?.refreshNativeTypingIndicator(threadID: thread.id, socketPath: socketPath)
                }
                do {
                    try await self.loadNativeMessages(threadID: thread.id, socketPath: socketPath)
                } catch is CancellationError {
                    typingTask.cancel()
                    return
                } catch {
                    if self.activeThreadSelectionGeneration == selectionGen {
                        self.fileSendErrorMessage = error.localizedDescription
                    }
                }
                await typingTask.value
                guard !Task.isCancelled, self.activeThreadSelectionGeneration == selectionGen else { return }
                // Mark read only after the local cache reflects the newest
                // messages, so the upstream watermark is never stale. When no
                // messages are cached yet the backend answers "noop" instead
                // of sending a zero watermark upstream.
                _ = try? await api.markThreadRead(threadID: thread.id)
                guard !Task.isCancelled, self.activeThreadSelectionGeneration == selectionGen else { return }
                try? await self.loadNativeThreads(socketPath: socketPath)
                await self.refreshSelectedThreadEmoji(threadID: thread.id, socketPath: socketPath, generation: selectionGen)
            }
            return
        }
        fileSendErrorMessage = "The local Messenger backend is not connected."
    }

    func selectThreadByID(_ threadID: String) {
        guard let socketPath = nativeBackendSocketPath else { return }
        activeThreadLoadTask?.cancel()
        activeThreadSelectionGeneration &+= 1
        let selectionGen = activeThreadSelectionGeneration
        if selectedThreadID != threadID {
            NativeResponsivenessMetrics.shared.beginConversationSelection(threadID: threadID)
        }
        selectedThreadID = threadID
        let preservedTheme = (activeHeader?.threadId == threadID ? activeHeader?.theme : nil)
            ?? conversationService.themeByThread[threadID]
        activeHeader = ActiveThreadHeader(
            threadId: threadID,
            href: "/t/\(threadID)/",
            title: "Messenger",
            theme: preservedTheme
        )
        if let accountID = BackendProcess.shared.activeAccountID {
            loadDraft(accountID: accountID, threadID: threadID, socketPath: socketPath)
        }
        activeThreadLoadTask = Task { [weak self] in
            guard let self else { return }
            try? await self.refreshNativeTypingIndicator(threadID: threadID, socketPath: socketPath)
            guard !Task.isCancelled, self.activeThreadSelectionGeneration == selectionGen else { return }
            do {
                try await self.loadNativeMessages(threadID: threadID, socketPath: socketPath)
                guard !Task.isCancelled, self.activeThreadSelectionGeneration == selectionGen else { return }
                try await self.loadNativeThreads(socketPath: socketPath)
                await self.refreshSelectedThreadEmoji(threadID: threadID, socketPath: socketPath, generation: selectionGen)
            } catch is CancellationError {
                return
            } catch {
                if self.activeThreadSelectionGeneration == selectionGen {
                    self.fileSendErrorMessage = error.localizedDescription
                }
            }
        }
    }

    func refreshSelectedThreadEmoji(threadID: String, socketPath: String, generation: UInt64) async {
        let accountID = BackendProcess.shared.activeAccountID
        guard let result = try? await BackendAPIClient(socketPath: socketPath).refreshThreadEmoji(threadID: threadID),
              !Task.isCancelled, activeThreadSelectionGeneration == generation,
              BackendProcess.shared.activeAccountID == accountID,
              nativeBackendSocketPath == socketPath, selectedThreadID == threadID,
              var header = activeHeader, header.threadId == threadID else { return }
        header.customEmoji = result.customEmoji.isEmpty ? nil : result.customEmoji
        header.customEmojiImageURL = result.customEmojiImageURL.isEmpty ? nil : result.customEmojiImageURL
        if let theme = result.theme {
            conversationService.themeByThread[threadID] = theme
            if header.theme != theme {
                header.theme = theme
            }
        }
        if activeHeader != header {
            activeHeader = header
        }
    }

    nonisolated static func confirmText(_ messages: [Message], optimisticID: String, serverID: String) -> [Message] {
        let alreadySynced = messages.contains { $0.id == serverID }
        return messages.compactMap { message in
            guard message.id == optimisticID || message.id == "uncertain_" + optimisticID else { return message }
            guard !alreadySynced else { return nil }
            return Message(id: serverID, senderName: message.senderName, isOutgoing: true,
                               text: message.text, timestampText: message.timestampText,
                               replyTo: message.replyTo, deliveryStatus: "sent",
                               mentions: message.mentions)
        }
    }

    nonisolated static func mergeLatestPage(_ fetched: [Message], with existing: [Message]) -> [Message] {
        guard !existing.isEmpty else { return fetched }
        guard !fetched.isEmpty else {
            return MessageReconciler.reconcileMessages(existing: existing, incoming: [])
        }
        let fetchedIDs = Set(fetched.map(\.id))
        let oldestFetchedTimestamp = fetched.first?.timestampMs ?? Int64.max
        var preservedOlder: [Message] = []
        for msg in existing {
            if msg.isOptimistic || msg.id.hasPrefix("failed_") || msg.id.hasPrefix("uncertain_") {
                continue
            }
            if fetchedIDs.contains(msg.id) {
                continue
            }
            if let ts = msg.timestampMs, ts <= oldestFetchedTimestamp {
                preservedOlder.append(msg)
            } else if msg.timestampMs == nil {
                // Keep older cached items before the first fetched item if timestamps are absent.
                if let firstFetchedIdx = existing.firstIndex(where: { fetchedIDs.contains($0.id) }),
                   let msgIdx = existing.firstIndex(where: { $0.id == msg.id }),
                   msgIdx < firstFetchedIdx {
                    preservedOlder.append(msg)
                }
            }
        }
        let merged = preservedOlder + fetched
        return MessageReconciler.reconcileMessages(existing: existing, incoming: merged)
    }

    func loadNativeMessages(threadID: String, socketPath: String, before: Int64? = nil, beforeMessageID: String? = nil, around: Int64? = nil, aroundMessageID: String? = nil, fetchRemote: Bool = false) async throws {
        if before == nil, around == nil, (messagesByThread[threadID] ?? []).isEmpty {
            threadLoadState = .loading(threadID: threadID)
        }
        defer {
            if threadLoadState == .loading(threadID: threadID) || threadLoadState == .recovering(threadID: threadID) {
                threadLoadState = .idle
            }
        }
        do {
            var page = try await BackendAPIClient(socketPath: socketPath).messages(
                threadID: threadID,
                before: before,
                beforeMessageID: beforeMessageID,
                around: around,
                aroundMessageID: aroundMessageID,
                limit: (before == nil && around == nil) ? 50 : MessageHistoryPage.size,
                fetchRemote: fetchRemote
            )
            guard selectedThreadID == threadID else { return }
            if before == nil, around == nil,
               page.messages.isEmpty,
               page.connectionStatus == "connected",
               page.historyState != "exhausted",
               page.historyState != "restore_required",
               !initialHistoryFetchedThreads.contains(threadID) {
                initialHistoryFetchedThreads.insert(threadID)
                threadLoadState = .recovering(threadID: threadID)
                if let result = try? await BackendAPIClient(socketPath: socketPath).loadOlderMessages(threadID: threadID, beforeMessageID: nil),
                   result.messagesFetched > 0 {
                    page = try await BackendAPIClient(socketPath: socketPath).messages(
                        threadID: threadID,
                        before: nil,
                        beforeMessageID: nil
                    )
                    guard selectedThreadID == threadID else { return }
                } else {
                    // Refresh status page in case backend transitioned to restore_required or exhausted.
                    if let updatedPage = try? await BackendAPIClient(socketPath: socketPath).messages(threadID: threadID, before: nil, beforeMessageID: nil) {
                        guard selectedThreadID == threadID else { return }
                        page = updatedPage
                    }
                }
            }
            let existing = messagesByThread[threadID] ?? []
            let fallbackPeerTitle = (threadIsGroupByID[threadID] == true) ? nil : activeThread?.title
            let isVietnamese = appLanguage == .vietnamese
            let initialGeneration = groupingGenerationByThread[threadID]
            let (fetched, mergedPage, reactionDetailsMap) = await Task.detached(priority: .userInitiated) {
                let formatter = DateFormatter()
                formatter.timeStyle = .short
                formatter.dateStyle = .none
                let sectionFormatter = DateFormatter()
                sectionFormatter.locale = Locale(identifier: isVietnamese ? "vi_VN" : "en_US")
                let calendar = Calendar.current
                let now = Date()

                let ordered = Array(page.messages.reversed())
                var prevTimestampMs: Int64 = 0
                var detailsMap: [String: [MessageReactionDetail]] = [:]
                let fetched: [Message] = ordered.enumerated().map { idx, row in
                    let date = Date(timeIntervalSince1970: Double(row.timestamp) / 1000.0)
                    var sectionTS: String? = nil
                    let gapMs = row.timestamp - prevTimestampMs
                    if row.timestamp > 0 && (idx == 0 || gapMs >= 20 * 60 * 1000 || !calendar.isDate(date, inSameDayAs: Date(timeIntervalSince1970: Double(prevTimestampMs) / 1000.0))) {
                        if calendar.isDate(date, inSameDayAs: now) {
                            sectionFormatter.dateFormat = "HH:mm"
                        } else if calendar.component(.year, from: date) == calendar.component(.year, from: now) {
                            sectionFormatter.dateFormat = "EEE, dd/MM HH:mm"
                        } else {
                            sectionFormatter.dateFormat = "dd/MM/yyyy HH:mm"
                        }
                        sectionTS = sectionFormatter.string(from: date)
                    }
                    if row.timestamp > 0 {
                        prevTimestampMs = row.timestamp
                    }

                    let resolvedSenderName: String
                    if row.outgoing {
                        resolvedSenderName = "You"
                    } else if let name = row.senderName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty, name != row.senderID {
                        resolvedSenderName = name
                    } else if let peer = fallbackPeerTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !peer.isEmpty {
                        resolvedSenderName = peer
                    } else {
                        resolvedSenderName = row.senderName ?? row.senderID
                    }

                    let cleanBody = (row.body == "[Attachment]" && !row.attachments.isEmpty) ? "" : row.body
                    if let details = row.reactionDetails, !details.isEmpty {
                        detailsMap[row.id] = details
                    }
                    return Message(
                        id: row.id,
                        senderName: resolvedSenderName,
                        senderID: row.senderID,
                        senderAvatarURL: row.senderAvatarURL?.isEmpty == false ? row.senderAvatarURL : nil,
                        isOutgoing: row.outgoing,
                        text: cleanBody,
                        timestampText: formatter.string(from: date),
                        timestampMs: row.timestamp > 0 ? row.timestamp : nil,
                        sectionTimestamp: sectionTS,
                        attachments: row.attachments,
                        reactions: row.reactions.map { MessageReaction(emoji: $0.emoji, count: $0.count, actorIDs: $0.actorIDs ?? []) },
                        replyTo: row.replyTo,
                        deliveryStatus: row.deliveryStatus,
                        readReceipts: row.readReceipts ?? [],
                        isEdited: row.isEdited ?? false,
                        isPinned: row.isPinned ?? false,
                        canForward: row.canForward ?? false,
                        isAdmin: row.isAdmin ?? false,
                        poll: row.poll,
                        mentions: row.mentions
                    )
                }
                // Cursor order is already authoritative. Keep mapping, seam normalization,
                // and O(n) overlap filter off MainActor so large histories never stall UI.
                let combined: [Message]
                if around != nil {
                    combined = fetched
                } else if before == nil {
                    combined = Self.mergeLatestPage(fetched, with: existing)
                } else {
                    combined = MessageSectionSeam.prepend(fetched, to: existing)
                }
                return (fetched, combined, detailsMap)
            }.value
            guard selectedThreadID == threadID, nativeBackendSocketPath == socketPath else { return }
            // A send may have settled while the detached page mapper was running.
            let current = messagesByThread[threadID] ?? []
            let combined: [Message]
            if groupingGenerationByThread[threadID] == initialGeneration {
                combined = mergedPage
            } else if around != nil {
                combined = fetched
            } else if before == nil {
                combined = Self.mergeLatestPage(fetched, with: current)
            } else {
                combined = MessageSectionSeam.prepend(fetched, to: current)
            }
            for (messageID, details) in reactionDetailsMap {
                reactionDetailsByMessageID[messageID] = details
            }
        let senders = Set(fetched.filter { !$0.isOutgoing && !$0.senderName.isEmpty }.map(\.senderName))
        if !senders.isEmpty {
            let existingSenders = incomingSendersByThread[threadID] ?? []
            if !senders.isSubset(of: existingSenders) {
                incomingSendersByThread[threadID] = existingSenders.union(senders)
            }
        }
        if hasMoreCachedHistory != page.hasMoreCached {
            hasMoreCachedHistory = page.hasMoreCached
        }
        if historyHasMoreBefore != page.hasMoreBefore {
            historyHasMoreBefore = page.hasMoreBefore
        }
        if around != nil {
            let viewingSlice = (page.hasMoreAfter == true)
            if isViewingSearchSliceByThread[threadID] != viewingSlice {
                isViewingSearchSliceByThread[threadID] = viewingSlice
            }
        } else if before == nil {
            if isViewingSearchSliceByThread[threadID] != false {
                isViewingSearchSliceByThread[threadID] = false
            }
        }
        if before == nil, around == nil {
            conversationService.themeByThread[threadID] = page.theme
        }
        if before == nil, around == nil, var header = activeHeader, header.threadId == threadID {
            var headerChanged = false
            if let emoji = page.threadEmoji {
                let nextEmoji = emoji.customEmoji.isEmpty ? nil : emoji.customEmoji
                let nextImageURL = emoji.customEmojiImageURL.isEmpty ? nil : emoji.customEmojiImageURL
                if header.customEmoji != nextEmoji {
                    header.customEmoji = nextEmoji
                    headerChanged = true
                }
                if header.customEmojiImageURL != nextImageURL {
                    header.customEmojiImageURL = nextImageURL
                    headerChanged = true
                }
            }
            if header.theme != page.theme {
                header.theme = page.theme
                headerChanged = true
            }
            if headerChanged {
                activeHeader = header
            }
        }
        if historyAvailability != page.historyState {
            historyAvailability = page.historyState
        }
        if historyConnectionStatus != page.connectionStatus {
            historyConnectionStatus = page.connectionStatus
        }
        let timestampIndex = messageTimestampsByThread[threadID] ?? MessageTimestampIndex()
        for row in page.messages { timestampIndex.values[row.id] = row.timestamp }
        messageTimestampsByThread[threadID] = timestampIndex
        if before != nil, around == nil,
           let existing = messagesByThread[threadID],
           combined.count == fetched.count + existing.count,
           let existingFirst = existing.first,
           let groupingCache = groupingByMessageIDByThread[threadID],
           let existingFirstGrouping = groupingCache.info(for: existingFirst.id),
           let updates = MessageGrouping.prependedPageUpdates(
               fetched,
               existing: existing,
               existingFirstGrouping: existingFirstGrouping
           ) {
            groupingGenerationByThread[threadID] = (groupingGenerationByThread[threadID] ?? 0) &+ 1
            messagesByThread[threadID] = combined
            groupingCache.merge(updates)
            groupingRevisionByThread[threadID] = (groupingRevisionByThread[threadID] ?? 0) &+ 1
        } else {
            setMessages(combined, for: threadID)
        }
        } catch {
            if before == nil, (messagesByThread[threadID] ?? []).isEmpty {
                threadLoadState = .emptyTimeout(threadID: threadID)
            }
            throw error
        }
    }

    func setMessages(_ messages: [Message], for threadID: String) {
        if messagesByThread[threadID] == messages,
           groupingByMessageIDByThread[threadID] != nil {
            return
        }
        messagesByThread[threadID] = messages
        let generation = (groupingGenerationByThread[threadID] ?? 0) &+ 1
        groupingGenerationByThread[threadID] = generation

        let groupingCache = groupingByMessageIDByThread[threadID] ?? MessageGroupingCache()
        groupingByMessageIDByThread[threadID] = groupingCache

        if messages.count <= 250 {
            groupingCache.replace(with: MessageGrouping.indexByMessageID(for: messages))
            groupingRevisionByThread[threadID] = (groupingRevisionByThread[threadID] ?? 0) &+ 1
            return
        }

        Task { [weak self] in
            guard let self,
                  self.groupingGenerationByThread[threadID] == generation else { return }
            let groupsByID = await Task.detached(priority: .utility) {
                MessageGrouping.indexByMessageID(for: messages)
            }.value
            guard self.groupingGenerationByThread[threadID] == generation else { return }
            groupingCache.replace(with: groupsByID)
            self.groupingRevisionByThread[threadID] = (self.groupingRevisionByThread[threadID] ?? 0) &+ 1
        }
    }

    func markMessageAsFailed(id messageID: String, in threadID: String) {
        guard var list = messagesByThread[threadID],
              let idx = list.firstIndex(where: { $0.id == messageID && $0.isOptimistic }) else { return }
        let old = list[idx]
        list[idx] = Message(
            id: "failed_\(old.id)",
            senderName: old.senderName,
            senderAvatarURL: old.senderAvatarURL,
            isOutgoing: true,
            text: old.text,
            timestampText: old.timestampText,
            sectionTimestamp: old.sectionTimestamp,
            attachments: old.attachments,
            reactions: old.reactions,
            replyTo: old.replyTo,
            deliveryStatus: "Failed",
            seenByAvatars: old.seenByAvatars,
            isOptimistic: false,
            mentions: old.mentions
        )
        setMessages(list, for: threadID)
    }

    func markMessageAsUncertain(id messageID: String, in threadID: String) {
        guard var list = messagesByThread[threadID],
              let idx = list.firstIndex(where: { $0.id == messageID && $0.isOptimistic }) else { return }
        let old = list[idx]
        list[idx] = Message(
            id: "uncertain_\(old.id)",
            senderName: old.senderName,
            senderAvatarURL: old.senderAvatarURL,
            isOutgoing: true,
            text: old.text,
            timestampText: old.timestampText,
            sectionTimestamp: old.sectionTimestamp,
            attachments: old.attachments,
            reactions: old.reactions,
            replyTo: old.replyTo,
            deliveryStatus: "Result unknown — check chat before retrying",
            seenByAvatars: old.seenByAvatars,
            isOptimistic: false,
            mentions: old.mentions
        )
        setMessages(list, for: threadID)
    }

    func markLatestOptimisticAsFailed(in threadID: String) {
        guard let opt = (messagesByThread[threadID] ?? []).last(where: { $0.isOptimistic }) else { return }
        markMessageAsFailed(id: opt.id, in: threadID)
    }

    public func unsendMessage(_ message: Message) {
        guard let tid = selectedThreadID ?? activeHeader?.threadId,
              let socketPath = nativeBackendSocketPath else { return }
        Task { [weak self] in
            do {
                let api = BackendAPIClient(socketPath: socketPath)
                try await api.unsendMessage(threadID: tid, messageID: message.id, scope: "everyone")
                await MainActor.run {
                    guard var list = self?.messagesByThread[tid] else { return }
                    list.removeAll { $0.id == message.id }
                    self?.setMessages(list, for: tid)
                }
            } catch {
                self?.fileSendErrorMessage = error.localizedDescription
            }
        }
    }

    // MARK: - Group conversation actions


    /// Loads the member list from the local sync store. Best-effort: errors are
    /// not surfaced here (the list is informational); mutations report errors
    /// through `participantActionErrorMessage`.

    public func loadOlderMessages() {
        guard let threadID = selectedThreadID ?? activeHeader?.threadId else { return }
        Task { [weak self] in
            _ = await self?.loadOlderPage(for: threadID)
        }
    }

    /// Loads one page and reports whether the oldest cached message changed.
    /// Reply navigation uses the same cursor and recovery path as manual paging.
    func loadOlderPage(for threadID: String) async -> Bool {
        guard !Task.isCancelled, selectedThreadID == threadID, historyRequest == nil,
              hasMoreCachedHistory || (historyConnectionStatus == "connected" && historyHasMoreBefore != false),
              let oldestID = activeMessages.first(where: { !$0.isOptimistic })?.id,
              let socketPath = nativeBackendSocketPath else { return false }
        let requestID = UUID()
        historyRequest = requestID
        isLoadingOlderMessages = true
        historyLoadNeedsRetry = false
        defer {
            if historyRequest == requestID {
                historyRequest = nil
                isLoadingOlderMessages = false
            }
        }
        do {
            guard let timestamp = messageTimestampsByThread[threadID]?.values[oldestID] else {
                throw URLError(.cannotDecodeContentData)
            }
            try await loadNativeMessages(
                threadID: threadID,
                socketPath: socketPath,
                before: timestamp,
                beforeMessageID: oldestID,
                fetchRemote: !hasMoreCachedHistory
            )
            guard !Task.isCancelled, historyRequest == requestID, selectedThreadID == threadID else { return false }
            if historyAvailability == "restore_required" {
                historyHasMoreBefore = nil
                return false
            }
            return activeMessages.first(where: { !$0.isOptimistic })?.id != oldestID
        } catch {
            if historyRequest == requestID && !Task.isCancelled { historyLoadNeedsRetry = true }
            return false
        }
    }

    func setReadVisibility(threadID: String?, messageID: String?, timestamp: Int64) {
        guard let threadID, let messageID,
              threadID == selectedThreadID,
              activeThread?.isUnread == true,
              lastAutoReadMessageIDByThread[threadID] != messageID,
              let socketPath = nativeBackendSocketPath else { return }
        lastAutoReadMessageIDByThread[threadID] = messageID
        Task {
            _ = try? await BackendAPIClient(socketPath: socketPath).markThreadRead(threadID: threadID)
        }
    }

    func loadMessagesAround(threadID: String, messageID: String, timestampMs: Int64) async -> Bool {
        guard !Task.isCancelled, selectedThreadID == threadID,
              let socketPath = nativeBackendSocketPath else { return false }
        isJumpingToMessage = true
        defer { isJumpingToMessage = false }
        do {
            try await loadNativeMessages(
                threadID: threadID,
                socketPath: socketPath,
                around: timestampMs,
                aroundMessageID: messageID
            )
            return activeMessages.contains(where: { $0.id == messageID })
        } catch {
            return false
        }
    }

    func searchMessagesInThread(threadID: String, query: String) async -> [InThreadMessageMatch] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        if let socketPath = nativeBackendSocketPath {
            do {
                return try await BackendAPIClient(socketPath: socketPath)
                    .searchMessagesInThread(threadID: threadID, query: trimmed)
            } catch {
                // Fall back to loaded messages if the backend request fails.
            }
        }
        return (messagesByThread[threadID] ?? []).reversed()
            .filter { !$0.text.isEmpty && $0.text.localizedStandardContains(trimmed) }
            .map {
                InThreadMessageMatch(
                    id: $0.id,
                    threadID: threadID,
                    senderID: $0.senderID ?? "",
                    senderName: $0.senderName,
                    body: $0.text,
                    timestamp: $0.timestampMs ?? 0,
                    outgoing: $0.isOutgoing
                )
            }
    }
}
