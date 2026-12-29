import AppKit
import Foundation
import OSLog
import UniformTypeIdentifiers

private let instagramLog = Logger(subsystem: "com.local.messengernative", category: "Instagram")

extension InstagramStore {
    var api: InstagramAPI? {
        guard let path = process.socketPath else { return nil }
        return InstagramAPI(path: path, account: account)
    }

    func start(loadSession: @escaping @Sendable () throws -> StoredSessionCredentials? = {
        try SessionCredentialStore.loadChecked(provider: .instagram)
    }) async {
        guard !restoringSession, !connectingSession, authState != .ready, !Task.isCancelled else { return }
        restoringSession = true
        defer { restoringSession = false }
        let current = generation
        do {
            let saved = try await Task.detached(priority: .userInitiated) {
                try loadSession()
            }.value
            guard !Task.isCancelled, generation == current else { return }
            if let saved, !saved.cookies.isEmpty {
                do {
                    try await connect(cookies: saved.cookies, save: false)
                    return
                } catch BackendTransportError.httpFailure(401, let message) {
                    guard generation == current, !Task.isCancelled else { return }
                    instagramLog.error("Instagram restore rejected with HTTP 401: \(message, privacy: .public)")
                    authState = .needsAuth(AuthPromptInfo(stage: "instagram", title: "Sign in to Instagram",
                        message: "Your Instagram session has expired.", errorMessage: message))
                    return
                } catch BackendTransportError.httpFailure(403, let message) {
                    guard generation == current, !Task.isCancelled else { return }
                    instagramLog.error("Instagram restore requires verification (HTTP 403): \(message, privacy: .public)")
                    authState = .needsAuth(AuthPromptInfo(stage: "instagram", title: "Verify your Instagram account",
                        message: "Open Instagram in a browser to complete verification, then retry.", errorMessage: message))
                    return
                } catch {
                    guard generation == current, !Task.isCancelled else { return }
                    instagramLog.error("Instagram restore temporarily failed: \(error.localizedDescription, privacy: .public)")
                    authState = .needsAuth(AuthPromptInfo(stage: "instagram", title: "Instagram temporarily unavailable",
                        message: "Check your connection and retry. Your saved session is still kept.", errorMessage: error.localizedDescription))
                    return
                }
            }
            authState = .needsAuth(AuthPromptInfo(stage: "instagram", title: "Sign in to Instagram", message: ""))
        } catch {
            guard generation == current, !Task.isCancelled else { return }
            authState = .needsAuth(AuthPromptInfo(stage: "instagram", title: "Instagram unavailable",
                message: "Check the local backend and try again.", errorMessage: error.localizedDescription))
        }
    }

    func connect(cookies: [String: String], save: Bool = true) async throws {
        guard !connectingSession else { throw BackendAPIError.notReady }
        connectingSession = true
        defer { connectingSession = false }
        // An interactive login supersedes any outstanding Keychain read.
        if save { generation = UUID() }
        let current = generation
        func checkAttempt() throws {
            try Task.checkCancellation()
            guard current == generation else { throw CancellationError() }
        }
        await logoutTask?.value
        try checkAttempt()
        logoutTask = nil
        try await process.start()
        try checkAttempt()
        guard let api else { throw BackendAPIError.notReady }
        var ready = false
        for _ in 0..<100 {
            try checkAttempt()
            if (try? await api.client.health().status) == "ready" { ready = true; break }
            try await Task.sleep(for: .milliseconds(100))
        }
        try checkAttempt()
        guard ready else { throw BackendAPIError.notReady }
        let login = try await api.login(cookies)
        try checkAttempt()
        let id = String(login.userID)
        guard login.userID > 0 else { throw InstagramError.invalidSession }
        if save {
            try SessionCredentialStore.save(cookies, platform: "instagram", accountID: id, provider: .instagram)
        }
        account = id
        savedCookies = cookies
        generation = UUID()
        profile = MessagingProfile(name: login.name, avatarURL: login.avatarURL, username: login.username)
        authState = .ready
        recoveryState = .online
        let active = generation
        await refreshInbox()
        guard generation == active else { return }
        await refreshOutbox()
        guard generation == active else { return }
        startEvents()
    }

    func refreshOutbox() async {
        guard let api, let account, let items = try? await api.outbox(), self.account == account else { return }
        uncertainSends = items
        for item in items where item.threadID.hasPrefix("new-") && !threads.contains(where: { $0.id == item.threadID }) {
            draftThreadIDs.insert(item.threadID)
            threads.append(Conversation(id: item.threadID, href: "", title: "Unconfirmed Instagram chat", snippet: item.body, timestampText: ""))
        }
    }

    func refreshInbox(notify: Bool = false) async {
        guard let api, let account else { return }
        let folder = selectedFolder
        inboxRefreshSequence &+= 1
        let sequence = inboxRefreshSequence
        refreshUnreadCount()
        if folder == .requests, let chats = try? await api.inbox() {
            guard self.account == account, selectedFolder == folder, inboxRefreshSequence == sequence else { return }
            let fresh = chats.threads.map(\.conversation)
            let older = chatThreads.filter { item in !fresh.contains { $0.id == item.id } }
            chatThreads = fresh + (chatHasLoadedMore ? older : [])
            // The badge counts all inbox conversations, including unloaded pages.
            if !chatHasLoadedMore { chatCursor = chats.hasMore && !chats.nextCursor.isEmpty ? chats.nextCursor : nil }
            pinnedThreadIDs = chats.threads.filter(\.pinned).map(\.id)
        }
        do {
            let page = try await api.inbox(requests: folder == .requests)
            guard self.account == account, selectedFolder == folder, inboxRefreshSequence == sequence else { return }
            let previousChats = chatThreads
            let fresh = page.threads.map(\.conversation)
            let older = threads.filter { item in !page.threads.contains { $0.id == item.id } }
            threads = fresh + (hasLoadedMoreThreads ? older : older.filter { draftThreadIDs.contains($0.id) })
            groupIDs.formUnion(page.threads.filter(\.isGroup).map(\.id))
            for thread in page.threads { if let blocked = thread.blocked { blockedThreads[thread.id] = blocked } }
            let pinned = page.threads.filter(\.pinned).map(\.id)
            if folder == .chats {
                pinnedThreadIDs = pinned + (hasLoadedMoreThreads ? pinnedThreadIDs.filter { id in !page.threads.contains { $0.id == id } } : [])
            }
            if !hasLoadedMoreThreads {
                inboxCursor = page.hasMore && !page.nextCursor.isEmpty ? page.nextCursor : nil
                hasMoreThreads = inboxCursor != nil
            }
            if folder == .chats {
                chatThreads = threads
                chatCursor = inboxCursor
                chatHasLoadedMore = hasLoadedMoreThreads
                if notify {
                    for thread in ZaloNotificationCandidates.newMessages(previous: previousChats, current: fresh) {
                        NotificationManager.shared.notifyInstagramMessage(
                            thread,
                            account: account,
                            isSelectedThread: thread.id == selectedThreadID,
                            isGroup: groupIDs.contains(thread.id)
                        )
                    }
                }
            }
            recoveryState = .online
            if let target = visibleReadTarget {
                setReadVisibility(threadID: target.threadID, messageID: target.messageID, timestamp: target.timestamp)
            }
        } catch {
            if self.account == account, selectedFolder == folder, inboxRefreshSequence == sequence {
                recoveryState = .offline
                if folder == .requests { threadActionErrorMessage = error.localizedDescription }
            }
        }
    }

    func startEvents() {
        eventTask?.cancel()
        let current = generation
        eventTask = Task { [weak self] in
            var last: Int64?
            var ticks = 0
            while !Task.isCancelled {
                guard let self, self.generation == current, let api = self.api else { return }
                do {
                    let status = try await api.status()
                    if status == "expired" || status == "verification_required" {
                        instagramLog.error("Instagram event stream stopped with status=\(status, privacy: .public); preserving Keychain credentials")
                        self.eventTask?.cancel()
                        self.eventTask = nil
                        self.recoveryState = .expired
                        self.authState = .needsAuth(AuthPromptInfo(
                            stage: "instagram",
                            title: status == "verification_required" ? "Verify your Instagram account" : "Sign in to Instagram",
                            message: status == "verification_required"
                                ? "Open Instagram in a browser to complete verification, then retry."
                                : "Your Instagram session has expired."
                        ))
                        return
                    }
                    let revision = try await api.revision()
                    if ticks >= 30, let account = self.account,
                       let rawCookies = try? await api.cookies(), !rawCookies.isEmpty {
                        if let valid = InstagramStore.validatedCookies(rawCookies), valid["ds_user_id"] == account {
                            if valid != self.savedCookies {
                                do {
                                    try SessionCredentialStore.save(valid, platform: "instagram", accountID: account, provider: .instagram)
                                    self.savedCookies = valid
                                    let names = valid.keys.sorted().joined(separator: ",")
                                    instagramLog.info("Updated Instagram Keychain cookies (names=\(names, privacy: .public))")
                                } catch {
                                    instagramLog.debug("Skipped Instagram Keychain refresh: \(error.localizedDescription, privacy: .public)")
                                }
                            }
                        } else {
                            let names = rawCookies.keys.sorted().joined(separator: ",")
                            instagramLog.warning("Refusing to overwrite Instagram Keychain with incomplete cookies (names=\(names, privacy: .public))")
                        }
                    }
                    if let id = self.selectedThreadID, !id.hasPrefix("new-") {
                        let typing = try? await api.typing(id)
                        if self.selectedThreadID == id { self.isOtherTyping = typing ?? false }
                    }
                    if last != revision || ticks >= 30 {
                        await self.refreshInbox(notify: last != nil)
                        await self.refreshOutbox()
                        if let id = self.selectedThreadID { await self.loadMessages(id, refresh: true) }
                        last = revision
                        ticks = 0
                    }
                    self.recoveryState = status == "online" ? .online : .reconnecting
                } catch { self.recoveryState = .offline }
                ticks += 1
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
            }
        }
    }

    func loadMoreNativeThreads() {
        guard !isLoadingMoreThreads, let cursor = inboxCursor, let api else { return }
        isLoadingMoreThreads = true
        let current = generation
        let folder = selectedFolder
        Task {
            defer { isLoadingMoreThreads = false }
            do {
                let page = try await api.inbox(cursor: cursor, requests: folder == .requests)
                guard generation == current, selectedFolder == folder else { return }
                hasLoadedMoreThreads = true
                let known = Set(threads.map(\.id))
                threads += page.threads.filter { !known.contains($0.id) }.map(\.conversation)
                groupIDs.formUnion(page.threads.filter(\.isGroup).map(\.id))
                for thread in page.threads { if let blocked = thread.blocked { blockedThreads[thread.id] = blocked } }
                if folder == .chats {
                    pinnedThreadIDs += page.threads.filter { $0.pinned && !pinnedThreadIDs.contains($0.id) }.map(\.id)
                }
                inboxCursor = page.hasMore && !page.nextCursor.isEmpty && page.nextCursor != cursor ? page.nextCursor : nil
                hasMoreThreads = inboxCursor != nil
                if folder == .chats {
                    chatThreads = threads
                    chatCursor = inboxCursor
                    chatHasLoadedMore = true
                }
            } catch { threadActionErrorMessage = error.localizedDescription }
        }
    }

    func selectThread(_ thread: Conversation) {
        stopTyping()
        olderHistoryRequestID = nil
        isLoadingOlderMessages = false
        historyLoadNeedsRetry = false
        if let previous = selectedThreadID { drafts[previous] = currentDraft }
        visibleReadTarget = nil
        selectedThreadID = thread.id
        isOtherTyping = false
        activeHeader = nil
        threadParticipants = []
        participantSearchResults = []
        participantSearchQuery = ""
        participantActionErrorMessage = nil
        isThreadParticipantsLoading = false
        showThreadInfo = false
        currentDraft = drafts[thread.id] ?? ""
        pendingDraftMentions = []
        fileSendErrorMessage = nil
        if draftThreadIDs.contains(thread.id) {
            threadLoadState = .idle
            return
        }
        let hasCached = !(messageCache[thread.id] ?? []).isEmpty
        if hasCached {
            threadLoadState = .idle
            historyHasMoreBefore = messageCursors[thread.id] != nil
            hasMoreCachedHistory = messageCursors[thread.id] != nil
            Task { await loadMessages(thread.id, refresh: true) }
        } else {
            threadLoadState = .loading(threadID: thread.id)
            Task { await loadMessages(thread.id) }
        }
    }

    func setInstagramMessages(_ messages: [Message], for threadID: String) {
        if messageCache[threadID] == messages {
            return
        }
        messageCache[threadID] = messages
        let generation = (groupingGenerationByThread[threadID] ?? 0) &+ 1
        groupingGenerationByThread[threadID] = generation
        let cache = groupingByThread[threadID] ?? MessageGroupingCache()
        groupingByThread[threadID] = cache
        if messages.count <= 250 {
            cache.replace(with: MessageGrouping.indexByMessageID(for: messages))
            groupingRevisionByThread[threadID] = (groupingRevisionByThread[threadID] ?? 0) &+ 1
            return
        }
        Task { [weak self] in
            guard let self, self.groupingGenerationByThread[threadID] == generation else { return }
            let index = await Task.detached(priority: .utility) {
                MessageGrouping.indexByMessageID(for: messages)
            }.value
            guard self.groupingGenerationByThread[threadID] == generation else { return }
            cache.replace(with: index)
            self.groupingRevisionByThread[threadID] = (self.groupingRevisionByThread[threadID] ?? 0) &+ 1
        }
    }

    func loadMessages(_ id: String, refresh: Bool = false) async {
        guard let api, let account else { return }
        messageLoadSequence[id, default: 0] &+= 1
        let sequence = messageLoadSequence[id]
        do {
            let page = try await api.messages(id, refresh: refresh)
            guard self.account == account, messageLoadSequence[id] == sequence else { return }
            let existing = messageCache[id] ?? []
            let combined = await Task.detached(priority: .userInitiated) {
                let incoming = InstagramMessage.orderedMessages(page.messages)
                if refresh, !existing.isEmpty {
                    return Self.mergeRefreshMessages(existing: existing, incoming: incoming)
                }
                return incoming
            }.value
            guard self.account == account, messageLoadSequence[id] == sequence else { return }
            if !refresh {
                messageCursors[id] = page.hasMore && !page.nextCursor.isEmpty ? page.nextCursor : nil
            }
            setInstagramMessages(combined, for: id)
            if selectedThreadID == id {
                threadLoadState = .idle
                historyHasMoreBefore = messageCursors[id] != nil
                hasMoreCachedHistory = messageCursors[id] != nil
            }
        } catch {
            if selectedThreadID == id, self.account == account, messageLoadSequence[id] == sequence {
                if !refresh && (messageCache[id] ?? []).isEmpty {
                    threadLoadState = .emptyTimeout(threadID: id)
                    historyLoadNeedsRetry = true
                }
            }
        }
    }

    func loadOlderPage(for threadID: String) async -> Bool {
        guard !Task.isCancelled, selectedThreadID == threadID, !isLoadingOlderMessages,
              let cursor = messageCursors[threadID], let api else { return false }
        let requestID = UUID()
        let currentGeneration = generation
        olderHistoryRequestID = requestID
        isLoadingOlderMessages = true
        historyLoadNeedsRetry = false
        defer {
            if olderHistoryRequestID == requestID {
                olderHistoryRequestID = nil
                isLoadingOlderMessages = false
            }
        }
        do {
            let page = try await api.messages(threadID, cursor: cursor)
            guard !Task.isCancelled, generation == currentGeneration, selectedThreadID == threadID,
                  olderHistoryRequestID == requestID else { return false }
            let existing = messageCache[threadID] ?? []
            let initialGen = groupingGenerationByThread[threadID]
            let (older, combined) = await Task.detached(priority: .userInitiated) {
                let mapped = InstagramMessage.orderedMessages(page.messages)
                let merged = MessageSectionSeam.prepend(mapped, to: existing)
                return (mapped, merged)
            }.value
            guard !Task.isCancelled, generation == currentGeneration, selectedThreadID == threadID,
                  olderHistoryRequestID == requestID else { return false }
            let current = messageCache[threadID] ?? []
            let finalMessages = groupingGenerationByThread[threadID] == initialGen
                ? combined
                : MessageSectionSeam.prepend(older, to: current)
            if let existingFirst = current.first,
               finalMessages.count == older.count + current.count,
               let cache = groupingByThread[threadID],
               let existingFirstGrouping = cache.info(for: existingFirst.id),
               let updates = MessageGrouping.prependedPageUpdates(older, existing: current, existingFirstGrouping: existingFirstGrouping) {
                groupingGenerationByThread[threadID] = (groupingGenerationByThread[threadID] ?? 0) &+ 1
                messageCache[threadID] = finalMessages
                cache.merge(updates)
                groupingRevisionByThread[threadID] = (groupingRevisionByThread[threadID] ?? 0) &+ 1
            } else {
                setInstagramMessages(finalMessages, for: threadID)
            }
            messageCursors[threadID] = page.hasMore && !page.nextCursor.isEmpty && page.nextCursor != cursor ? page.nextCursor : nil
            historyHasMoreBefore = messageCursors[threadID] != nil
            hasMoreCachedHistory = historyHasMoreBefore == true
            historyLoadNeedsRetry = false
            return !older.isEmpty
        } catch {
            if !Task.isCancelled, generation == currentGeneration, olderHistoryRequestID == requestID {
                historyLoadNeedsRetry = true
            }
            return false
        }
    }
    func loadOlderMessages() {
        guard let id = selectedThreadID else { return }
        Task { _ = await loadOlderPage(for: id) }
    }
    func retryActiveThreadLoad() {
        guard let id = selectedThreadID else { return }
        Task { await loadMessages(id) }
    }
    func indexForVisibleMessage(_ id: String) -> Int? { renderedMessages.firstIndex { $0.id == id } }
    func messageGroupingInfo(for messageID: String) -> MessageGroupInfo {
        guard let tid = selectedThreadID else {
            return MessageGroupInfo(position: .single, samePrev: false, sameNext: false, isThreadFinal: true)
        }
        _ = groupingRevisionByThread[tid]
        if let info = groupingByThread[tid]?.info(for: messageID) {
            return info
        }
        // Populate cache lazily if messages were injected directly (e.g. unit tests).
        let messages = messageCache[tid] ?? []
        guard !messages.isEmpty else {
            return MessageGroupInfo(position: .single, samePrev: false, sameNext: false, isThreadFinal: true)
        }
        let cache = groupingByThread[tid] ?? MessageGroupingCache()
        cache.replace(with: MessageGrouping.indexByMessageID(for: messages))
        groupingByThread[tid] = cache
        return cache.info(for: messageID)
            ?? MessageGroupInfo(position: .single, samePrev: false, sameNext: false, isThreadFinal: true)
    }

    func sendCurrentDraft() {
        if editingMessageID == nil && !pastedImages.isEmpty {
            sendPastedImages()
            return
        }
        guard let id = selectedThreadID, let api, !currentDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        guard !hasUncertainSend(threadID: id) else {
            fileSendErrorMessage = InstagramError.uncertainSend.localizedDescription
            return
        }
        guard activeThread?.folder != "pending" else {
            fileSendErrorMessage = "Accept the message request before replying."
            return
        }
        let body = currentDraft.trimmingTrailingEmptyLines()
        let mentionsToSend = Message.clampMentions(pendingDraftMentions, toUTF16Length: body.utf16.count) ?? []
        let requestID = UUID().uuidString
        let replyMessage = replyingToMessage
        let replyID = replyMessage?.id
        let editID = editingMessageID
        let current = generation
        currentDraft = ""
        pendingDraftMentions = []
        drafts[id] = nil
        replyingToMessage = nil
        editingMessageID = nil
        fileSendErrorMessage = nil

        if let editID {
            if let existing = messageCache[id] {
                setInstagramMessages(Self.applyOptimisticEdit(existing, messageID: editID, text: body), for: id)
            }
            Task {
                do {
                    try await api.action("edit", thread: id, message: editID, text: body)
                } catch {
                    if generation == current { fileSendErrorMessage = error.localizedDescription }
                }
                guard generation == current else { return }
                await loadMessages(id, refresh: true)
            }
            return
        }

        let optimisticID = "opt_\(requestID)"
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        var currentMessages = messageCache[id] ?? []
        let dates = InstagramDates.message(nowMs, previous: currentMessages.last?.timestampMs)
        currentMessages.append(Message(
            id: optimisticID,
            senderName: "You",
            senderID: account,
            isOutgoing: true,
            text: body,
            timestampText: dates.time,
            timestampMs: nowMs,
            sectionTimestamp: dates.section,
            replyTo: replyMessage.map { ReplyPreview(message: $0) },
            deliveryStatus: "sending",
            isOptimistic: true,
            mentions: mentionsToSend.isEmpty ? nil : mentionsToSend
        ))
        setInstagramMessages(currentMessages, for: id)
        outgoingSendThreadID = id
        outgoingSendRevision &+= 1

        Task {
            do {
                let result = try await api.send(body, thread: id, requestID: requestID, replyTo: replyID, mentions: mentionsToSend)
                let state = result.state
                guard generation == current else { return }
                if state != "sent" { throw InstagramError.uncertainSend }
                let serverID = result.messageID?.isEmpty == false ? result.messageID : nil
                if let serverID, let existing = messageCache[id] {
                    setInstagramMessages(Self.promoteOptimisticMessage(existing, optimisticID: optimisticID, serverID: serverID), for: id)
                }
                if id.hasPrefix("new-") {
                    draftThreadIDs.remove(id)
                    threads.removeAll { $0.id == id }
                    if let realID = result.threadID, selectedThreadID == id {
                        selectedThreadID = realID
                        await loadMessages(realID)
                    } else if selectedThreadID == id {
                        selectedThreadID = nil
                    }
                    await refreshInbox()
                } else {
                    async let refreshMessages: Void = loadMessages(id, refresh: true)
                    async let refreshThreads: Void = refreshInbox()
                    _ = await (refreshMessages, refreshThreads)
                    if serverID == nil, var updated = messageCache[id] {
                        updated.removeAll { $0.id == optimisticID }
                        setInstagramMessages(updated, for: id)
                    }
                }
            } catch {
                guard generation == current else { return }
                if var updated = messageCache[id] {
                    updated.removeAll { $0.id == optimisticID }
                    setInstagramMessages(updated, for: id)
                }
                fileSendErrorMessage = InstagramError.uncertainSend.localizedDescription
                await refreshOutbox()
            }
        }
    }

    nonisolated static func mergeRefreshMessages(existing: [Message], incoming: [Message]) -> [Message] {
        let ids = Set(incoming.map(\.id))
        let oldest = incoming.first?.timestampMs ?? Int64.min
        let older = existing.filter { !ids.contains($0.id) && !$0.isOptimistic && ($0.timestampMs ?? 0) < oldest }
        let inFlight = existing.filter { !ids.contains($0.id) && $0.isOptimistic }
        return older + incoming + inFlight
    }

    nonisolated static func promoteOptimisticMessage(_ messages: [Message], optimisticID: String, serverID: String) -> [Message] {
        messages.map { msg in
            guard msg.id == optimisticID else { return msg }
            return Message(
                id: serverID,
                senderName: msg.senderName,
                senderID: msg.senderID,
                senderAvatarURL: msg.senderAvatarURL,
                isOutgoing: msg.isOutgoing,
                text: msg.text,
                timestampText: msg.timestampText,
                timestampMs: msg.timestampMs,
                offlineThreadingID: msg.offlineThreadingID,
                sectionTimestamp: msg.sectionTimestamp,
                attachments: msg.attachments,
                reactions: msg.reactions,
                replyTo: msg.replyTo,
                deliveryStatus: "sent",
                seenByAvatars: msg.seenByAvatars,
                readReceipts: msg.readReceipts,
                dataSource: msg.dataSource,
                isOptimistic: false,
                isEdited: msg.isEdited,
                isPinned: msg.isPinned,
                canForward: msg.canForward,
                isAdmin: msg.isAdmin,
                poll: msg.poll,
                mentions: msg.mentions
            )
        }
    }

    nonisolated static func applyOptimisticEdit(_ messages: [Message], messageID: String, text: String) -> [Message] {
        messages.map { msg in
            guard msg.id == messageID else { return msg }
            return Message(
                id: msg.id,
                senderName: msg.senderName,
                senderID: msg.senderID,
                senderAvatarURL: msg.senderAvatarURL,
                isOutgoing: msg.isOutgoing,
                text: text,
                timestampText: msg.timestampText,
                timestampMs: msg.timestampMs,
                offlineThreadingID: msg.offlineThreadingID,
                sectionTimestamp: msg.sectionTimestamp,
                attachments: msg.attachments,
                reactions: msg.reactions,
                replyTo: msg.replyTo,
                deliveryStatus: msg.deliveryStatus,
                seenByAvatars: msg.seenByAvatars,
                readReceipts: msg.readReceipts,
                dataSource: msg.dataSource,
                isOptimistic: msg.isOptimistic,
                isEdited: true,
                isPinned: msg.isPinned,
                canForward: msg.canForward,
                isAdmin: msg.isAdmin,
                poll: msg.poll,
                mentions: msg.mentions
            )
        }
    }
    func forceSync() {
        Task {
            await refreshInbox()
            if let id = selectedThreadID { await loadMessages(id, refresh: true) }
        }
    }
    func stop() {
        stopTyping()
        generation = UUID()
        countTask?.cancel(); countTask = nil
        unreadScanTask?.cancel(); unreadScanTask = nil
        visibleReadTarget = nil; readInFlight = []; completedReads = []; unreadTotalCount = 0
        inboxRefreshSequence &+= 1; messageLoadSequence = [:]
        eventTask?.cancel()
        searchTask?.cancel()
        process.stop()
    }
    func signOut() {
        stopTyping()
        let oldAPI = api
        generation = UUID()
        countTask?.cancel(); countTask = nil
        unreadScanTask?.cancel(); unreadScanTask = nil
        visibleReadTarget = nil; readInFlight = []; completedReads = []; unreadTotalCount = 0
        inboxRefreshSequence &+= 1; messageLoadSequence = [:]
        eventTask?.cancel()
        eventTask = nil
        account = nil
        threads = []; messageCache = [:]; messageCursors = [:]; groupIDs = []
        groupingByThread = [:]; groupingRevisionByThread = [:]; groupingGenerationByThread = [:]
        selectedThreadID = nil; activeHeader = nil; profile = nil
        inboxCursor = nil; hasMoreThreads = false; currentDraft = ""; draftThreadIDs = []; drafts = [:]; hasLoadedMoreThreads = false; savedCookies = [:]; pinnedThreadIDs = []
        chatThreads = []; chatCursor = nil; chatHasLoadedMore = false; selectedFolder = .chats
        stickerSections = []; stickerCatalog = []
        blockedThreads = [:]
        uncertainSends = []
        pastedImagesByThread = [:]; sendingPastedThreadID = nil
        InstagramCDNLoader.clearRegisteredURLs()
        SessionCredentialStore.delete(provider: .instagram)
        authState = .needsAuth(AuthPromptInfo(stage: "instagram", title: "Sign in to Instagram", message: ""))
        logoutTask = Task { [process] in
            if let oldAPI {
                let _: BackendMutationResult? = try? await oldAPI.client.request("POST", path: "/v1/logout", body: Data("{}".utf8))
            }
            await process.stopAndWait()
        }
    }
    func confirmUncertainSendWasDelivered(_ item: UncertainSend) { resolveSend(item, delivered: true) }
    func resolveUncertainSendAsNotSent(_ item: UncertainSend) { resolveSend(item, delivered: false) }
    private func resolveSend(_ item: UncertainSend, delivered: Bool) {
        guard let api else { return }
        Task {
            do {
                try await api.resolveSend(item.clientRequestID, delivered: delivered)
                uncertainSends.removeAll { $0.clientRequestID == item.clientRequestID }
                if item.body == "Media" {
                    pastedImagesByThread[item.threadID]?.removeAll { $0.requestID.uuidString == item.clientRequestID }
                }
                if delivered && item.threadID.hasPrefix("new-") {
                    draftThreadIDs.remove(item.threadID)
                    threads.removeAll { $0.id == item.threadID }
                    if selectedThreadID == item.threadID { selectedThreadID = nil }
                } else if !delivered && selectedThreadID == item.threadID && item.body != "Media" && item.body != "Sticker" {
                    currentDraft = item.body
                }
                await refreshInbox()
            } catch { fileSendErrorMessage = error.localizedDescription }
        }
    }
    func switchFolder(_ folder: InboxFolder) {
        guard folder == .chats || folder == .requests, selectedFolder != folder else { return }
        if selectedFolder == .chats {
            chatThreads = threads
            chatCursor = inboxCursor
            chatHasLoadedMore = hasLoadedMoreThreads
        }
        selectedFolder = folder
        threads = folder == .chats ? chatThreads : []
        inboxCursor = folder == .chats ? chatCursor : nil
        hasLoadedMoreThreads = folder == .chats && chatHasLoadedMore
        hasMoreThreads = inboxCursor != nil
        threadActionErrorMessage = nil
        selectedThreadID = nil
        stopTyping()
        isOtherTyping = false
        Task { await refreshInbox() }
    }
    func acceptActiveMessageRequest() {
        guard let id = selectedThreadID, activeThread?.folder == "pending", let api, !isThreadActionRunning else { return }
        isThreadActionRunning = true
        Task {
            defer { isThreadActionRunning = false }
            do {
                try await api.accept(id)
                if selectedThreadID == id { selectedThreadID = nil }
                await refreshInbox()
            } catch { threadActionErrorMessage = error.localizedDescription }
        }
    }
    func setUnreadFilter(_ enabled: Bool) {
        showUnreadOnly = enabled
        if enabled { loadUnreadConversations() }
    }

    func loadUnreadConversations() {
        guard unreadScanTask == nil, let api, let account else { return }
        let current = generation
        let inboxSequence = inboxRefreshSequence
        unreadScanTask = Task { [weak self] in
            defer {
                if let self, self.generation == current { self.unreadScanTask = nil }
            }
            var cursor: String?
            var cursors = Set<String>()
            var all: [Conversation] = []
            do {
                repeat {
                    let page = try await api.inbox(cursor: cursor)
                    guard !Task.isCancelled else { return }
                    all += page.threads.map(\.conversation)
                    guard page.hasMore, !page.nextCursor.isEmpty else { break }
                    guard cursors.insert(page.nextCursor).inserted else { return }
                    cursor = page.nextCursor
                } while true
                guard let self, self.account == account, self.generation == current else { return }
                var seen = Set<String>()
                let unique = all.filter { seen.insert($0.id).inserted }
                let existing = self.selectedFolder == .chats ? self.threads : self.chatThreads
                let currentByID = Dictionary(existing.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                let merged = unique.map { row in
                    if let newer = currentByID[row.id] {
                        let currentTime = newer.lastActivityTimestampMs ?? 0
                        let scannedTime = row.lastActivityTimestampMs ?? 0
                        if currentTime > scannedTime || (currentTime == scannedTime && self.inboxRefreshSequence != inboxSequence) {
                            return newer
                        }
                    }
                    return row
                }
                self.chatThreads = merged
                self.chatCursor = nil
                self.chatHasLoadedMore = true
                if self.selectedFolder == .chats {
                    self.threads = merged
                    self.inboxCursor = nil
                    self.hasMoreThreads = false
                    self.hasLoadedMoreThreads = true
                }
            } catch { /* The next filter activation can retry. */ }
        }
    }
    func performSidebarAction(_ action: SidebarAction, threadID: String) {
        switch action {
        case .read:
            guard let api else { return }
            Task {
                do {
                    if let cached = messageCache[threadID]?.last {
                        try await api.read(threadID, message: cached.id, timestamp: cached.timestampMs ?? 0)
                    } else if let latest = try await api.messages(threadID).messages.first {
                        try await api.read(threadID, message: latest.id, timestamp: latest.timestamp)
                    }
                    await refreshInbox()
                }
                catch { threadActionErrorMessage = error.localizedDescription }
            }
        case .mute(let muted):
            guard let api else { return }
            Task {
                do { try await api.mute(threadID, muted: muted); await refreshInbox() }
                catch { threadActionErrorMessage = error.localizedDescription }
            }
        case .delete:
            guard let api else { return }
            Task {
                do {
                    try await api.delete(threadID)
                    if selectedThreadID == threadID { selectedThreadID = nil }
                    threads.removeAll { $0.id == threadID }
                    chatThreads.removeAll { $0.id == threadID }
                    await refreshInbox()
                } catch {
                    threadActionErrorMessage = error.localizedDescription
                    await refreshInbox()
                }
            }
        case .block(let blocked):
            guard let api else { return }
            Task {
                do {
                    try await api.block(threadID, blocked: blocked)
                    blockedThreads[threadID] = blocked
                    await refreshInbox()
                } catch { threadActionErrorMessage = error.localizedDescription }
            }
        case .profile:
            guard let api else { return }
            Task {
                do {
                    let url = try await api.profileURL(threadID)
                    if url.scheme == "https", url.host == "www.instagram.com" { NSWorkspace.shared.open(url) }
                } catch { threadActionErrorMessage = error.localizedDescription }
            }
        default: threadActionErrorMessage = InstagramError.unsupported.localizedDescription
        }
    }
    func toggleMuteActiveThread() {
        guard let thread = activeThread else { return }
        performSidebarAction(.mute(!thread.isMuted), threadID: thread.id)
    }
    func refreshUnreadCount() {
        guard countTask == nil, let api, let account else { return }
        countTask = Task { [weak self] in
            let count = try? await api.unreadCount()
            guard let self, self.account == account else { return }
            if let count { self.unreadTotalCount = count }
            self.countTask = nil
        }
    }

    func setReadVisibility(threadID: String?, messageID: String?, timestamp: Int64) {
        guard let threadID, let messageID, timestamp > 0, selectedThreadID == threadID,
              activeThread?.folder != "pending" else {
            visibleReadTarget = nil
            return
        }
        let target = InstagramReadTarget(threadID: threadID, messageID: messageID, timestamp: timestamp)
        visibleReadTarget = target
        guard activeThread?.isUnread == true, !completedReads.contains(target.key),
              !readInFlight.contains(target.key), let api, let account else { return }
        readInFlight.insert(target.key)
        Task { [weak self] in
            guard let self else { return }
            defer { self.readInFlight.remove(target.key) }
            guard self.account == account, self.visibleReadTarget == target else { return }
            do {
                try await api.read(threadID, message: messageID, timestamp: timestamp)
                guard self.account == account else { return }
                self.completedReads.insert(target.key)
                self.refreshUnreadCount()
                await self.refreshInbox()
            } catch {
                // Retry on the next visibility change or inbox refresh.
            }
        }
    }

    func readHistory() {
        // Scrolling into history must leave incoming messages unread.
    }
    func openAttachment(_ attachment: MessageAttachment) {
        guard let url = URL(string: attachment.url), url.scheme == "https" else { return }
        if attachment.kind == "image" { previewImageURL = attachment.url }
        else { NSWorkspace.shared.open(url) }
    }
    func refreshProfileAvatar() {}
    func cancelEditing() { editingMessageID = nil }
    func cancelReply() { replyingToMessage = nil }
    func jumpToLatest() {}
}
