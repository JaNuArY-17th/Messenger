import AppKit
import Foundation
import LocalAuthentication

extension ZaloStore {
    var api: ZaloAPI? {
        guard let path = process.socketPath else { return nil }
        return ZaloAPI(path: path, account: account)
    }
    func restoreAtLaunch() async {
        // Legacy sessions can exist on disk without a recorded account slot.
        if fixedAccountSlot == "default", !process.isRunning,
           let directory = try? process.resolvedSupportDirectory(),
           !FileManager.default.fileExists(atPath: directory.appendingPathComponent("messenger.sqlite").path) {
            authState = .needsAuth(AuthPromptInfo(stage: "zalo", title: "Sign in to Zalo", message: ""))
            return
        }
        await start()
    }

    func start(makeProcess: @escaping @MainActor (URL?, [String: String]) -> BackendProcess = {
        BackendProcess(provider: .zalo, supportDirectory: $0, environmentOverrides: $1)
    }) async {
        guard !Task.isCancelled, account == nil || !process.isRunning || authState != .ready else { return }
        // A retry must wait for the canceled helper to release its socket.
        if let previous = backendStartTask, previous.isCancelled {
            await previous.value
            if backendStartTask == previous { backendStartTask = nil }
            guard !Task.isCancelled else { return }
        }
        let task: Task<Void, Never>
        if let backendStartTask {
            task = backendStartTask
        } else {
            backendStartWaiters.removeAll()
            task = Task { await self.startAndRestore(makeProcess: makeProcess) }
            backendStartTask = task
        }
        let waiter = UUID()
        backendStartWaiters.insert(waiter)
        defer {
            backendStartWaiters.remove(waiter)
            if backendStartTask == task { backendStartTask = nil }
        }
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            Task { @MainActor in
                guard self.backendStartWaiters.remove(waiter) != nil,
                      self.backendStartWaiters.isEmpty, self.backendStartTask == task else { return }
                task.cancel()
            }
        }
    }

    private func startAndRestore(makeProcess: @MainActor (URL?, [String: String]) -> BackendProcess) async {
        await logoutTask?.value
        guard !Task.isCancelled else { return }
        var launched: BackendProcess?
        let startingGeneration = generation
        let previousAccount = account
        if accountSlots.isEmpty { restoreAccountSlots() }
        selectedAccountSlot = fixedAccountSlot
        do {
            if !process.isRunning {
                let directory = fixedAccountSlot == "default" ? nil : try accountDirectory(fixedAccountSlot)
                let expectedAccount = accountSlots.first(where: { $0.id == fixedAccountSlot })?.accountID
                var environment = [String: String]()
                if let expectedAccount, !expectedAccount.isEmpty { environment["MESSENGER_ZALO_EXPECTED_ACCOUNT"] = expectedAccount }
                let otherAccounts = accountSlots.filter { $0.id != fixedAccountSlot }.compactMap(\.accountID)
                if !otherAccounts.isEmpty { environment["MESSENGER_ZALO_EXCLUDED_ACCOUNTS"] = otherAccounts.joined(separator: ",") }
                process = makeProcess(directory, environment)
                launched = process
                try await process.start()
            }
            try Task.checkCancellation()
            guard let api else { throw BackendAPIError.notReady }
            var ready = false
            for _ in 0..<100 {
                if (try? await api.client.health().status) == "ready" { ready = true; break }
                try await Task.sleep(for: .milliseconds(100))
            }
            try Task.checkCancellation()
            guard ready else { throw BackendAPIError.notReady }
            var restoreError: Error?
            for attempt in 0..<2 {
                do {
                    let login = try await api.restore()
                    try Task.checkCancellation()
                    guard generation == startingGeneration else { return }
                    if !login.userID.isEmpty {
                        await activate(login)
                        return
                    }
                    break
                } catch BackendTransportError.httpFailure(let status, _) where status == 401 {
                    restoreError = nil
                    break
                } catch {
                    try Task.checkCancellation()
                    restoreError = error
                    if attempt == 0 {
                        try await Task.sleep(for: .milliseconds(1500))
                    }
                }
            }
            try Task.checkCancellation()
            guard generation == startingGeneration else { return }
            if let restoreError {
                authState = .needsAuth(AuthPromptInfo(
                    stage: "zalo",
                    title: "Sign in to Zalo",
                    message: "Could not restore your saved Zalo session right now.",
                    errorMessage: restoreError.localizedDescription
                ))
            } else {
                if previousAccount != nil {
                    account = nil
                    profile = nil
                    recoveryState = .expired
                }
                authState = .needsAuth(AuthPromptInfo(stage: "zalo", title: "Sign in to Zalo", message: ""))
            }
        } catch {
            if Task.isCancelled {
                if let launched { await launched.stopAndWait() }
                return
            }
            authState = .needsAuth(AuthPromptInfo(stage: "zalo", title: "Zalo unavailable",
                message: "Check the local backend and try again.", errorMessage: error.localizedDescription))
        }
    }
    func activate(_ login: ZaloLogin, interactive: Bool = false) async {
        let savedSlots = UserDefaults.standard.data(forKey: "zalo.accountSlots.v1")
            .flatMap { try? JSONDecoder().decode([ZaloAccountSlot].self, from: $0) } ?? accountSlots
        if savedSlots.contains(where: { $0.id != selectedAccountSlot && $0.accountID == login.userID }) {
            await process.stopAndWait()
            account = nil
            authState = .needsAuth(AuthPromptInfo(stage: "zalo", title: "Account already connected",
                message: "This Zalo account is already connected in another slot."))
            return
        }
        if interactive { needsPostLoginImportPrompt = true }
        account = login.userID
        recordAccountSlot(name: login.name, avatarURL: login.avatarURL)
        if let api {
            let avatar = login.avatarURL.isEmpty
                ? accountSlots.first(where: { $0.id == fixedAccountSlot })?.avatarURL ?? ""
                : login.avatarURL
            ZaloMediaLoader.shared.register(avatar, client: api.client)
        }
        profile = MessagingProfile(name: login.name, avatarURL: login.avatarURL.isEmpty ? nil : login.avatarURL)
        authState = .ready
        recoveryState = .syncing
        generation = UUID()
        let active = generation
        await refreshCategories()
        guard generation == active, account == login.userID else { return }
        await refreshInbox()
        guard generation == active, account == login.userID else { return }
        await refreshOutbox()
        guard generation == active, account == login.userID else { return }
        startEvents()
        Task {
            guard generation == active, account == login.userID else { return }
            await rescheduleLocalReminders()
        }
        if let api { zaloCalls.startListening(api: api, account: login.userID) }
    }
    @discardableResult
    func refreshInbox(notify: Bool = false) async -> Bool {
        guard let api, let account else { return false }
        do {
            let rows = try await api.inbox()
            guard self.account == account else { return false }
            let fresh = rows.map(\.conversation)
            let previousVisible = visibleZaloThreads
            threadCategories = Dictionary(uniqueKeysWithValues: rows.compactMap {
                guard hiddenThreadsUnlocked || $0.hiddenLocal != true else { return nil }
                let assigned = $0.categories ?? []
                return assigned.isEmpty ? nil : ($0.id, assigned)
            })
            strangerFilterAvailable = rows.contains { !$0.isGroup && $0.isStranger != nil }
            strangerThreadIDs = Set(rows.filter { $0.isStranger == true }.map(\.id))
            let priorities = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0.priority ?? 0) })
            let pinned = Set(rows.filter(\.pinned).map(\.id))
            visibleZaloThreads = rows.filter { $0.hiddenLocal != true }.map(\.conversation)
            hiddenZaloThreads = rows.filter { $0.hiddenLocal == true }.map(\.conversation)
            visibleZaloThreads.sort {
                if pinned.contains($0.id) != pinned.contains($1.id) { return pinned.contains($0.id) }
                let a = priorities[$0.id] ?? 0, b = priorities[$1.id] ?? 0
                if a != b { return a > b }
                return ($0.lastActivityTimestampMs ?? 0) > ($1.lastActivityTimestampMs ?? 0)
            }
            let unsent = threads.filter { draft in
                draftThreads.contains(draft.id) && !fresh.contains(where: { $0.id == draft.id })
            }
            threads = visibleZaloThreads + (hiddenThreadsUnlocked ? hiddenZaloThreads : []) + unsent
            groupIDs = Set(rows.filter(\.isGroup).map(\.id))
            pinnedThreadIDs = rows.filter(\.pinned).map(\.id)
            unreadTotalCount = visibleZaloThreads.filter(\.isUnread).count
            if notify {
                for thread in ZaloNotificationCandidates.newMessages(previous: previousVisible, current: visibleZaloThreads) {
                    NotificationManager.shared.notifyZaloMessage(
                        thread,
                        account: account,
                        isSelectedThread: thread.id == selectedThreadID,
                        isGroup: groupIDs.contains(thread.id) || thread.id.hasPrefix("g-")
                    )
                }
            }
            return true
        } catch {
            if self.account == account { recoveryState = .offline }
            return false
        }
    }

    func unlockHiddenThreads() async {
        let context = LAContext()
        do {
            let allowed = try await context.evaluatePolicy(.deviceOwnerAuthentication,
                localizedReason: "Mở hội thoại Zalo đã ẩn")
            guard allowed else { return }
            hiddenThreadsUnlocked = true
            await refreshInbox()
        } catch { /* Authentication cancelled or unavailable. */ }
    }

    func clearSelectedThreadState() {
        selectedThreadID = nil
        setCurrentDraftProgrammatically("")
        replyingToMessage = nil
        pendingDraftMentions = []
        isOtherTyping = false
        typingExpiryTask?.cancel()
        typingExpiryTask = nil
        zaloWallpaper = nil
        moderationThreadID = nil
        threadParticipants = []
        participantSearchTask?.cancel()
        participantSearchTask = nil
        participantSearchQuery = ""
        participantSearchResults = []
        isThreadParticipantsLoading = false
        olderHistoryRequestID = nil
        isLoadingOlderMessages = false
    }

    func lockHiddenThreads() {
        guard hiddenThreadsUnlocked else { return }
        hiddenThreadsUnlocked = false
        let hiddenIDs = Set(hiddenZaloThreads.map(\.id))
        if selectedFolder == .hidden { selectedFolder = .chats }
        if let selectedThreadID, hiddenIDs.contains(selectedThreadID) {
            clearSelectedThreadState()
        }
        threads.removeAll { hiddenIDs.contains($0.id) }
        for id in hiddenIDs { threadCategories.removeValue(forKey: id) }
        selectedZaloCategoryIDs = []
        strangerFilterEnabled = false
        for id in hiddenIDs { messageCache.removeValue(forKey: id) }
    }

    func setThreadHidden(_ id: String, hidden: Bool) async {
        guard let api else { return }
        do {
            try await api.setHiddenLocally(id, hidden: hidden)
            if hidden && selectedThreadID == id { clearSelectedThreadState() }
            await refreshInbox()
        } catch { threadActionErrorMessage = error.localizedDescription }
    }
    func refreshOutbox() async {
        guard let api, let account, let items = try? await api.outbox(), self.account == account else { return }
        uncertainSends = items
    }
    func startEvents() {
        eventTask?.cancel()
        let current = generation
        eventTask = Task { [weak self] in
            var last: Int64?
            var backoff = RetryBackoff()
            while !Task.isCancelled {
                guard let self, self.generation == current else { return }
                if !self.process.isRunning || self.authState != .ready {
                    self.recoveryState = .reconnecting
                    do { try await Task.sleep(for: .seconds(backoff.nextDelay())) } catch { return }
                    guard self.generation == current, self.account != nil else { return }
                    await self.start()
                    guard self.generation == current, self.account != nil else { return }
                    continue
                }
                guard let api = self.api else { return }
                if let status = try? await api.connectionStatus() {
                    backoff.reset()
                    self.phoneSyncStatus = status.phoneSync
                    if status.state == "online" {
                        if status.syncState == "ready" {
                            self.recoveryState = .online
                        } else if status.syncState == "preload_error" {
                            self.recoveryState = .failed
                        } else {
                            self.recoveryState = .syncing
                        }
                    } else {
                        self.recoveryState = .reconnecting
                        self.historyExhausted.removeAll()
                    }
                    self.historyConnectionStatus = status.state == "online" ? "connected" : "disconnected"
                } else { self.recoveryState = .offline; self.historyConnectionStatus = "disconnected" }
                if let revision = try? await api.revision(), revision != last {
                    let inboxOK = await self.refreshInbox(notify: true)
                    await self.refreshOutbox()
                    if let id = self.selectedThreadID { await self.loadMessages(id, refresh: true) }
                    if inboxOK { last = revision }
                }
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
            }
        }
    }
    func selectThread(_ thread: Conversation) {
        zaloWallpaper = nil
        moderationThreadID = nil
        zaloWallpaperDim = UserDefaults.standard.object(forKey: wallpaperDimKey(thread.id)) as? Double ?? 0.15
        if let api {
            Task {
                let prefs = try? await api.threadPreferences(thread.id)
                if selectedThreadID == thread.id { zaloWallpaper = prefs?.wallpaper }
            }
        }
        if let previous = selectedThreadID { drafts[previous] = currentDraft }
        olderHistoryRequestID = nil
        isLoadingOlderMessages = false
        selectedThreadID = thread.id
        if (groupIDs.contains(thread.id) || thread.id.hasPrefix("g-")), let api {
            Task {
                let allowed = (try? await api.canModerate(thread: thread.id)) == true
                if selectedThreadID == thread.id { moderationThreadID = allowed ? thread.id : nil }
            }
        }
        setCurrentDraftProgrammatically(drafts[thread.id] ?? "")
        pendingDraftMentions = []
        replyingToMessage = nil
        threadParticipants = []
        showThreadInfo = false
        isOtherTyping = false
        historyLoadNeedsRetry = false
        if groupIDs.contains(thread.id) || thread.id.hasPrefix("g-") {
            loadZaloThreadParticipants(threadID: thread.id)
        }
        let hasCached = !(messageCache[thread.id] ?? []).isEmpty
        if hasCached {
            threadLoadState = .idle
            Task { await loadMessages(thread.id, refresh: true) }
        } else {
            threadLoadState = .loading(threadID: thread.id)
            Task { await loadMessages(thread.id) }
        }
    }

    private func wallpaperDimKey(_ threadID: String) -> String {
        "zalo.wallpaper.dim.\(selectedAccountSlot).\(threadID)"
    }

    func setWallpaperDim(_ value: Double, threadID: String) {
        let dim = min(0.8, max(0, value))
        UserDefaults.standard.set(dim, forKey: wallpaperDimKey(threadID))
        if selectedThreadID == threadID { zaloWallpaperDim = dim }
    }

    func updateWallpaper(threadID: String, color: String? = nil, image: URL? = nil, avatar: Bool = false) async {
        guard let api else { return }
        do {
            var value = avatar ? "avatar" : (color.map { "color:" + $0 } ?? "")
            if let image {
                let folder = try accountDirectory(selectedAccountSlot).appendingPathComponent("Wallpapers", isDirectory: true)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let target = folder.appendingPathComponent(UUID().uuidString).appendingPathExtension(image.pathExtension)
                try FileManager.default.copyItem(at: image, to: target)
                value = target.absoluteString
            }
            try await api.setWallpaper(threadID, value: value)
            if selectedThreadID == threadID { zaloWallpaper = value }
        } catch { threadActionErrorMessage = error.localizedDescription }
    }

    func loadZaloThreadParticipants(threadID: String) {
        guard (groupIDs.contains(threadID) || threadID.hasPrefix("g-")), let api else {
            threadParticipants = []
            return
        }
        isThreadParticipantsLoading = true
        let current = generation
        Task {
            defer { if selectedThreadID == threadID { isThreadParticipantsLoading = false } }
            do {
                let members = try await api.members(threadID)
                guard generation == current, selectedThreadID == threadID else { return }
                participantActionErrorMessage = nil
                threadParticipants = members
                applyZaloSenderAvatars(members, to: threadID)
            } catch {
                if generation == current, selectedThreadID == threadID {
                    threadParticipants = []
                    participantActionErrorMessage = error.localizedDescription
                }
            }
        }
    }

    func applyZaloSenderAvatars(_ members: [ThreadParticipant], to threadID: String) {
        var avatars: [String: String] = [:]
        var names: [String: String] = [:]
        for member in members {
            if !member.avatarURL.isEmpty { avatars[member.contactID] = member.avatarURL }
            if !member.displayName.isEmpty { names[member.contactID] = member.displayName }
        }
        guard (!avatars.isEmpty || !names.isEmpty), var list = messageCache[threadID] else { return }
        var changed = false
        for i in list.indices where !list[i].isOutgoing {
            guard let sid = list[i].senderID else { continue }
            if let url = avatars[sid], list[i].senderAvatarURL != url {
                list[i].senderAvatarURL = url
                changed = true
            }
            if let resolvedName = names[sid],
               list[i].senderName.isEmpty || list[i].senderName == sid || list[i].senderName.allSatisfy(\.isNumber) {
                let old = list[i]
                list[i] = Message(
                    id: old.id, senderName: resolvedName, senderID: old.senderID,
                    senderAvatarURL: old.senderAvatarURL,
                    isOutgoing: old.isOutgoing, text: old.text, timestampText: old.timestampText,
                    timestampMs: old.timestampMs, sectionTimestamp: old.sectionTimestamp,
                    attachments: old.attachments, reactions: old.reactions,
                    replyTo: old.replyTo, deliveryStatus: old.deliveryStatus,
                    seenByAvatars: old.seenByAvatars, readReceipts: old.readReceipts,
                    isOptimistic: old.isOptimistic, poll: old.poll, mentions: old.mentions
                )
                changed = true
            }
        }
        if changed {
            setZaloMessages(list, for: threadID)
        }
    }

    func setZaloMessages(_ messages: [Message], for threadID: String) {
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

    private nonisolated static func isMessageBefore(_ lhs: Message, _ rhs: Message) -> Bool {
        let lts = lhs.timestampMs ?? 0
        let rts = rhs.timestampMs ?? 0
        return lts < rts || (lts == rts && lhs.id < rhs.id)
    }

    private nonisolated static func isMessageAfter(_ lhs: Message, _ rhs: Message) -> Bool {
        let lts = lhs.timestampMs ?? 0
        let rts = rhs.timestampMs ?? 0
        return lts > rts || (lts == rts && lhs.id > rhs.id)
    }

    private nonisolated static func mergeRefreshedMessages(_ mapped: [Message], with existing: [Message], first: Message) -> [Message] {
        let known = Set(mapped.map(\.id))
        let olderPrefix = existing.filter { !known.contains($0.id) && isMessageBefore($0, first) }
        return MessageSectionSeam.prepend(olderPrefix, to: mapped)
    }

    func loadMessages(_ id: String, refresh: Bool = false) async {
        guard let api, let account else { return }
        let current = generation
        do {
            let page = try await api.messages(id, fetchRemote: !refresh)
            guard self.account == account, self.generation == current else { return }
            if refresh && page.messages.isEmpty { return }
            if page.historyState == "exhausted" {
                historyExhausted.insert(id)
            }
            let existing = messageCache[id] ?? []
            let initialGen = groupingGenerationByThread[id]
            let (fresh, combined) = await Task.detached(priority: .userInitiated) {
                let mapped = ZaloMessage.ordered(page.messages)
                if refresh, !existing.isEmpty, let first = mapped.first {
                    return (mapped, Self.mergeRefreshedMessages(mapped, with: existing, first: first))
                }
                return (mapped, mapped)
            }.value
            guard self.account == account, self.generation == current else { return }
            let finalCombined: [Message]
            if refresh, groupingGenerationByThread[id] != initialGen, let first = fresh.first {
                finalCombined = Self.mergeRefreshedMessages(fresh, with: messageCache[id] ?? [], first: first)
            } else {
                finalCombined = combined
            }
            let avatarMap: [String: String] = selectedThreadID == id
                ? Dictionary(uniqueKeysWithValues: threadParticipants.compactMap { $0.avatarURL.isEmpty ? nil : ($0.contactID, $0.avatarURL) })
                : [:]
            let enriched = avatarMap.isEmpty ? finalCombined : finalCombined.map { msg -> Message in
                guard !msg.isOutgoing, let sid = msg.senderID, let url = avatarMap[sid], msg.senderAvatarURL != url else { return msg }
                var copy = msg
                copy.senderAvatarURL = url
                return copy
            }
            setZaloMessages(enriched, for: id)
            if selectedThreadID == id {
                isOtherTyping = !(page.typing ?? []).isEmpty
                typingExpiryTask?.cancel()
                if isOtherTyping {
                    typingExpiryTask = Task { [weak self] in
                        do { try await Task.sleep(for: .seconds(6)) } catch { return }
                        guard let self, self.selectedThreadID == id else { return }
                        self.isOtherTyping = false
                    }
                }
                historyLoadNeedsRetry = false
                let remoteMore = page.hasMoreRemote ?? !historyExhausted.contains(id)
                historyHasMoreBefore = page.hasMore || (messageCache[id]?.count ?? 0) > fresh.count || remoteMore
                hasMoreCachedHistory = page.hasMore
                threadLoadState = .idle
            }
        } catch {
            if selectedThreadID == id && !refresh && (messageCache[id] ?? []).isEmpty {
                threadLoadState = .emptyTimeout(threadID: id)
                historyLoadNeedsRetry = true
            }
        }
    }

    func loadOlderPage(for threadID: String) async -> Bool {
        guard !Task.isCancelled, selectedThreadID == threadID, !isLoadingOlderMessages,
              let first = messageCache[threadID]?.first,
              let timestamp = first.timestampMs, let api else { return false }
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
            let page = try await api.messages(threadID, before: timestamp, beforeID: first.id, fetchRemote: true)
            guard !Task.isCancelled, generation == currentGeneration, selectedThreadID == threadID,
                  olderHistoryRequestID == requestID else { return false }
            if page.historyState == "exhausted" {
                historyExhausted.insert(threadID)
            } else if page.historyState == "unavailable" && page.messages.isEmpty {
                historyLoadNeedsRetry = true
                return false
            }
            let existing = messageCache[threadID] ?? []
            let initialGen = groupingGenerationByThread[threadID]
            let (older, combined) = await Task.detached(priority: .userInitiated) {
                let mapped = ZaloMessage.ordered(page.messages)
                let merged = MessageSectionSeam.prepend(mapped, to: existing)
                return (mapped, merged)
            }.value
            guard !Task.isCancelled, generation == currentGeneration, selectedThreadID == threadID,
                  olderHistoryRequestID == requestID else { return false }
            let current = messageCache[threadID] ?? []
            let finalMessages = groupingGenerationByThread[threadID] == initialGen
                ? combined
                : MessageSectionSeam.prepend(older, to: current)
            if !older.isEmpty {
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
                    setZaloMessages(finalMessages, for: threadID)
                }
            }
            historyLoadNeedsRetry = false
            let remoteMore = page.hasMoreRemote ?? !historyExhausted.contains(threadID)
            historyHasMoreBefore = page.hasMore || remoteMore
            hasMoreCachedHistory = page.hasMore
            return !older.isEmpty
        } catch {
            if !Task.isCancelled, generation == currentGeneration, olderHistoryRequestID == requestID {
                historyLoadNeedsRetry = true
            }
            return false
        }
    }
    func loadOlderMessages() {
        if let id = selectedThreadID { Task { _ = await loadOlderPage(for: id) } }
    }
    func searchMessagesInThread(threadID: String, query: String) async -> [InThreadMessageMatch] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, let api else { return [] }
        var avatarBySender: [String: String] = [:]
        var nameBySender: [String: String] = [:]
        var selfAvatarURL: String?
        if selectedThreadID == threadID {
            for member in threadParticipants {
                if !member.avatarURL.isEmpty {
                    avatarBySender[member.contactID] = member.avatarURL
                    if member.isSelf { selfAvatarURL = member.avatarURL }
                }
                if !member.displayName.isEmpty { nameBySender[member.contactID] = member.displayName }
            }
        }
        for msg in messageCache[threadID] ?? [] {
            guard let sid = msg.senderID, !sid.isEmpty else { continue }
            if let url = msg.senderAvatarURL, !url.isEmpty, avatarBySender[sid] == nil {
                avatarBySender[sid] = url
            }
            if !msg.senderName.isEmpty, msg.senderName != sid, !msg.senderName.allSatisfy(\.isNumber), nameBySender[sid] == nil {
                nameBySender[sid] = msg.senderName
            }
        }
        let directThreadAvatar = threadID.hasPrefix("u-") ? threads.first(where: { $0.id == threadID })?.avatarURL : nil

        if let hits = try? await api.searchHistory(q, threadID: threadID), !hits.isEmpty {
            return hits.map { hit in
                let sid = hit.senderID ?? ""
                let isOutgoing = hit.outgoing ?? false
                let resolvedName: String = {
                    if !sid.isEmpty, let mapped = nameBySender[sid],
                       hit.senderName.isEmpty || hit.senderName == sid || hit.senderName.allSatisfy(\.isNumber) {
                        return mapped
                    }
                    return hit.senderName
                }()
                let resolvedAvatar: String? = {
                    if let url = hit.senderAvatarURL, !url.isEmpty { return url }
                    if !sid.isEmpty, let url = avatarBySender[sid] { return url }
                    if isOutgoing { return selfAvatarURL }
                    return directThreadAvatar
                }()
                return InThreadMessageMatch(
                    id: hit.messageID,
                    threadID: hit.threadID,
                    senderID: sid,
                    senderName: resolvedName,
                    senderAvatarURL: resolvedAvatar,
                    body: hit.body,
                    timestamp: hit.timestamp,
                    outgoing: isOutgoing
                )
            }
        }
        return (messageCache[threadID] ?? []).reversed()
            .filter { $0.text.localizedStandardContains(q) }
            .map { msg in
                let sid = msg.senderID ?? ""
                let resolvedAvatar = msg.senderAvatarURL ?? (!sid.isEmpty ? avatarBySender[sid] : nil) ?? (msg.isOutgoing ? selfAvatarURL : directThreadAvatar)
                return InThreadMessageMatch(
                    id: msg.id,
                    threadID: threadID,
                    senderID: sid,
                    senderName: msg.senderName,
                    senderAvatarURL: resolvedAvatar,
                    body: msg.text,
                    timestamp: msg.timestampMs ?? 0,
                    outgoing: msg.isOutgoing
                )
            }
    }

    func loadMessagesAround(threadID: String, messageID: String, timestampMs: Int64) async -> Bool {
        guard selectedThreadID == threadID else { return false }
        if messageCache[threadID]?.contains(where: { $0.id == messageID }) == true { return true }
        guard let api, timestampMs > 0, timestampMs < Int64.max else { return false }
        let current = generation
        do {
            let page = try await api.messages(threadID, before: timestampMs + 1, beforeID: "~")
            guard generation == current, selectedThreadID == threadID, !Task.isCancelled else { return false }
            let around = ZaloMessage.ordered(page.messages)
            guard around.contains(where: { $0.id == messageID }),
                  let aroundFirst = around.first, let aroundLast = around.last else { return false }
            if page.historyState == "exhausted" {
                historyExhausted.insert(threadID)
            }
            let existing = messageCache[threadID] ?? []
            let aroundIDs = Set(around.map(\.id))
            let olderPrefix = existing.filter { !aroundIDs.contains($0.id) && Self.isMessageBefore($0, aroundFirst) }
            let newerSuffix = existing.filter { !aroundIDs.contains($0.id) && Self.isMessageAfter($0, aroundLast) }
            let merged = MessageSectionSeam.prepend(
                olderPrefix,
                to: MessageSectionSeam.prepend(around, to: newerSuffix)
            )
            setZaloMessages(merged, for: threadID)
            let remoteMore = page.hasMoreRemote ?? !historyExhausted.contains(threadID)
            historyHasMoreBefore = page.hasMore || !olderPrefix.isEmpty || remoteMore
            hasMoreCachedHistory = page.hasMore || !olderPrefix.isEmpty
            return true
        } catch { return false }
    }

    func retryActiveThreadLoad() {
        if let id = selectedThreadID { Task { await loadMessages(id) } }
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
        guard let id = selectedThreadID, let api, !hasUncertainSend(threadID: id) else { return }
        if !(pendingFilesByThread[id] ?? []).isEmpty {
            sendQueuedFilesDraft()
            return
        }
        let body = currentDraft.trimmingTrailingEmptyLines()
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        let imagesToSend = pastedImagesByThread[id] ?? []
        guard imagesToSend.allSatisfy({ $0.state == .ready }), !isSendingFile, sendingPastedThreadID == nil else { return }
        guard !trimmed.isEmpty || !imagesToSend.isEmpty else { return }
        let mentionsToSend = Message.clampMentions(pendingDraftMentions, toUTF16Length: body.utf16.count) ?? []
        let replyID = replyingToMessage?.id
        let replyMessageSnapshot = replyingToMessage
        let current = generation
        currentDraft = ""; pendingDraftMentions = []; drafts[id] = nil; replyingToMessage = nil
        if !imagesToSend.isEmpty {
            pastedImagesByThread.removeValue(forKey: id)
            sendingPastedThreadID = id
            Task {
                defer { if generation == current && sendingPastedThreadID == id { sendingPastedThreadID = nil } }
                var sentCount = 0
                var uncertainImage: UUID?
                var textSent = trimmed.isEmpty
                do {
                    if !textSent {
                        let result = try await api.send(body, thread: id, requestID: UUID().uuidString, replyTo: replyID, mentions: mentionsToSend)
                        guard result.state == "sent" else { throw ZaloError.uncertain }
                        textSent = true
                        draftThreads.remove(id)
                    }
                    for img in imagesToSend {
                        guard generation == current else { return }
                        let ext = (img.filename as NSString).pathExtension.isEmpty ? "png" : (img.filename as NSString).pathExtension
                        let stagedURL = FileManager.default.temporaryDirectory.appendingPathComponent("zalo-paste-\(UUID().uuidString).\(ext)")
                        try img.data.write(to: stagedURL)
                        defer { try? FileManager.default.removeItem(at: stagedURL) }
                        do { _ = try await api.sendPhoto(thread: id, filePath: stagedURL.path, caption: "") }
                        catch {
                            if !Self.isDefiniteFileFailure(error) { uncertainImage = img.id }
                            throw error
                        }
                        sentCount += 1
                    }
                    guard generation == current else { return }
                    draftThreads.remove(id)
                    await loadMessages(id, refresh: true)
                    await refreshInbox()
                    outgoingSendThreadID = id; outgoingSendRevision += 1
                } catch {
                    guard generation == current else { return }
                    var remaining = Array(imagesToSend.dropFirst(sentCount))
                    if let uncertainImage, let index = remaining.firstIndex(where: { $0.id == uncertainImage }) {
                        remaining[index].state = .uncertain
                    }
                    if !remaining.isEmpty {
                        pastedImagesByThread[id] = remaining + (pastedImagesByThread[id] ?? [])
                    }
                    if !textSent {
                        if Self.isDefiniteFileFailure(error) {
                            if selectedThreadID == id && currentDraft.isEmpty {
                                setCurrentDraftProgrammatically(body)
                                replyingToMessage = replyMessageSnapshot
                                pendingDraftMentions = mentionsToSend
                            } else {
                                drafts[id] = body
                            }
                        } else {
                            await refreshOutbox()
                        }
                    }
                    fileSendErrorMessage = error.localizedDescription
                }
            }
            return
        }
        Task {
            do {
                let result = try await api.send(body, thread: id, requestID: UUID().uuidString, replyTo: replyID, mentions: mentionsToSend)
                guard generation == current else { return }
                guard result.state == "sent" else { throw ZaloError.uncertain }
                draftThreads.remove(id)
                await loadMessages(id, refresh: true)
                await refreshInbox()
                outgoingSendThreadID = id; outgoingSendRevision += 1
            } catch {
                guard generation == current else { return }
                if case BackendTransportError.httpFailure(let code, _) = error, (400..<500).contains(code) {
                    if selectedThreadID == id, currentDraft.isEmpty {
                        setCurrentDraftProgrammatically(body)
                        replyingToMessage = replyMessageSnapshot
                        pendingDraftMentions = mentionsToSend
                    } else {
                        drafts[id] = body
                    }
                    fileSendErrorMessage = error.localizedDescription
                } else {
                    fileSendErrorMessage = ZaloError.uncertain.localizedDescription
                    await refreshOutbox()
                }
            }
        }
    }
    func startPhoneSync() async {
        guard let api, !phoneSyncBusy else { return }
        phoneSyncBusy = true
        defer { phoneSyncBusy = false }
        do {
            phoneSyncError = nil
            phoneSyncStatus = try await api.startPhoneSync()
        } catch {
            phoneSyncError = "Could not request phone sync. Check the Zalo connection and try again."
        }
    }
    func cancelPhoneSync() async {
        guard let api, !phoneSyncBusy else { return }
        phoneSyncBusy = true
        defer { phoneSyncBusy = false }
        do {
            try await api.cancelPhoneSync()
            phoneSyncStatus = ZaloPhoneSyncStatus(state: "canceled", imported: 0, skipped: 0)
        } catch {
            phoneSyncError = "Could not cancel phone sync."
        }
    }
    func forceSync() {
        if recoveryState != .offline {
            recoveryState = .syncing
        }
        Task {
            if let api {
                try? await api.sync()
                try? await Task.sleep(for: .milliseconds(350))
                if let status = try? await api.connectionStatus() {
                    phoneSyncStatus = status.phoneSync
                    if status.state == "online" {
                        if status.syncState == "ready" {
                            recoveryState = .online
                        } else if status.syncState == "preload_error" {
                            recoveryState = .failed
                        } else {
                            recoveryState = .syncing
                        }
                    } else {
                        recoveryState = .reconnecting
                    }
                }
            }
            await refreshInbox()
            if let id = selectedThreadID { await loadMessages(id, refresh: true) }
        }
    }
    func stop() {
        backendStartTask?.cancel()
        cancelAccountMonitoring()
        clearPendingFiles()
        zaloCalls.stop()
        generation = UUID(); eventTask?.cancel(); searchTask?.cancel(); remoteSearchTask?.cancel(); participantSearchTask?.cancel(); process.stop()
    }
    func signOut() {
        signOut(logoutBackend: true, wipeLocalData: false)
    }
    func signOut(logoutBackend: Bool, wipeLocalData: Bool = false) {
        if let account { NotificationManager.shared.removeZaloReminders(account: account) }
        cancelAccountMonitoring()
        inactiveUnreadCounts = [:]
        zaloCalls.stop()
        clearPendingFiles()
        let oldAPI = api
        backendStartTask?.cancel(); backendStartTask = nil; backendStartWaiters.removeAll()
        generation = UUID(); eventTask?.cancel(); searchTask?.cancel(); remoteSearchTask?.cancel(); participantSearchTask?.cancel(); participantSearchTask = nil
        typingExpiryTask?.cancel(); typingExpiryTask = nil
        hiddenThreadsUnlocked = false; hiddenZaloThreads = []; visibleZaloThreads = []
        if let oldAPI { ZaloMediaLoader.shared.clear(client: oldAPI.client) }
        phoneSyncStatus = nil; phoneSyncError = nil; phoneSyncBusy = false
        needsPostLoginImportPrompt = false; backupImport.reset()
        isSendingFile = false; isSendingPickerMedia = false; isLoadingOlderMessages = false; isThreadParticipantsLoading = false
        categories = []; threadCategories = [:]; selectedZaloCategoryIDs = []
        strangerFilterAvailable = false; strangerFilterEnabled = false; strangerThreadIDs = []
        zaloWallpaper = nil; moderationThreadID = nil; blockedThreads = [:]
        isOtherTyping = false; lastTypingThread = nil; lastTypingSentAt = nil
        participantSearchQuery = ""; participantSearchResults = []
        account = nil; profile = nil; draftThreads = []; threads = []; messageCache = [:]; groupIDs = []
        groupingByThread = [:]; groupingRevisionByThread = [:]; groupingGenerationByThread = [:]; olderHistoryRequestID = nil
        selectedThreadID = nil; setCurrentDraftProgrammatically(""); replyingToMessage = nil; drafts = [:]; uncertainSends = []
        pastedImagesByThread = [:]; sendingPastedThreadID = nil; groupDraftSelections = []
        threadParticipants = []; pendingDraftMentions = []; pinnedThreadIDs = []; stickerCatalog = []
        historyExhausted = []; historyLoadNeedsRetry = false
        unreadTotalCount = 0; showThreadInfo = false
        authState = .needsAuth(AuthPromptInfo(stage: "zalo", title: "Sign in to Zalo", message: ""))
        // Keep the old helper alive through logout and wait for it to release SQLite.
        logoutTask = Task { [process] in
            if logoutBackend, let oldAPI { try? await oldAPI.logout(wipeLocalData: wipeLocalData) }
            await process.stopAndWait()
        }
    }
    func confirmUncertainSendWasDelivered(_ item: UncertainSend) { resolveSend(item, delivered: true) }
    func resolveUncertainSendAsNotSent(_ item: UncertainSend) { resolveSend(item, delivered: false) }
    private func resolveSend(_ item: UncertainSend, delivered: Bool) {
        guard let api else { return }
        Task {
            do {
                try await api.resolve(item.clientRequestID, delivered: delivered)
                uncertainSends.removeAll { $0.clientRequestID == item.clientRequestID }
                if !delivered {
                    if selectedThreadID == item.threadID {
                        if currentDraft.isEmpty { setCurrentDraftProgrammatically(item.body) }
                    } else if (drafts[item.threadID] ?? "").isEmpty {
                        drafts[item.threadID] = item.body
                    }
                }
            } catch { fileSendErrorMessage = error.localizedDescription }
        }
    }
    func setReadVisibility(threadID: String?, messageID: String?, timestamp: Int64) {
        guard let id = threadID, messageID != nil, selectedThreadID == id,
              activeThread?.isUnread == true, let api else { return }
        Task { try? await api.read(id); await refreshInbox() }
    }
    func readHistory() {}
    func setUnreadFilter(_ enabled: Bool) { showUnreadOnly = enabled }
    func switchFolder(_ folder: InboxFolder) {
        if folder == .chats || folder == .contacts || (folder == .hidden && hiddenThreadsUnlocked) {
            selectedFolder = folder
        }
    }

    func openDirectThread(userID: String, title: String, avatarURL: String?) {
        let clean = userID.hasPrefix("u-") ? String(userID.dropFirst(2)) : userID
        guard !clean.isEmpty else { return }
        let id = "u-" + clean
        let thread = threads.first { $0.id == id } ?? Conversation(
            id: id,
            href: "",
            title: title,
            snippet: "",
            timestampText: "",
            avatarURL: (avatarURL?.isEmpty == false) ? avatarURL : nil
        )
        if !threads.contains(where: { $0.id == id }) {
            draftThreads.insert(id)
            threads.insert(thread, at: 0)
        }
        selectedFolder = .chats
        selectThread(thread)
    }

    func openGroupThread(groupID: String, title: String, avatarURL: String?, memberCount: Int, members: [ConversationAvatarMember]? = nil) {
        let clean = groupID.hasPrefix("g-") ? String(groupID.dropFirst(2)) : groupID
        guard !clean.isEmpty else { return }
        let id = "g-" + clean
        let thread = threads.first { $0.id == id } ?? Conversation(
            id: id,
            href: "",
            title: title,
            snippet: "",
            timestampText: "",
            avatarURL: (avatarURL?.isEmpty == false) ? avatarURL : nil,
            avatarMembers: members,
            memberCount: memberCount > 0 ? memberCount : nil
        )
        if !threads.contains(where: { $0.id == id }) {
            draftThreads.insert(id)
            threads.insert(thread, at: 0)
        }
        selectedFolder = .chats
        selectThread(thread)
    }
    func loadMoreNativeThreads() {}
    func performSidebarAction(_ action: SidebarAction, threadID: String) {
        guard let api else { return }
        switch action {
        case .read:
            Task { try? await api.read(threadID); await refreshInbox() }
        case .mute(let muted):
            Task {
                do { try await api.flags(threadID, muted: muted); await refreshInbox() }
                catch { threadActionErrorMessage = error.localizedDescription }
            }
        case .delete:
            Task {
                do {
                    try await api.deleteThread(threadID: threadID)
                    if selectedThreadID == threadID { clearSelectedThreadState() }
                    await refreshInbox()
                } catch { threadActionErrorMessage = error.localizedDescription }
            }
        case .block(let blocked):
            let uid = threadID.hasPrefix("u-") ? String(threadID.dropFirst(2)) : threadID
            Task {
                do {
                    try await api.friendAction(userID: uid, action: blocked ? "block" : "unblock")
                    await refreshInbox()
                } catch { threadActionErrorMessage = error.localizedDescription }
            }
        case .profile:
            guard threadID.hasPrefix("u-"), let url = URL(string: "https://zalo.me/" + String(threadID.dropFirst(2))) else { return }
            NSWorkspace.shared.open(url)
        case .archive: break
        }
    }
    func acceptActiveMessageRequest() {}
    func archiveActiveThread() {}
    func hasUncertainSend(threadID: String) -> Bool { uncertainSends.contains { $0.threadID == threadID } }
    func isKnownDirectThread(_ id: String) -> Bool { id.hasPrefix("u-") }
    func isThreadBlockedLocally(_ id: String) -> Bool { false }
    func toggleMuteActiveThread() {
        if let thread = activeThread { performSidebarAction(.mute(!thread.isMuted), threadID: thread.id) }
    }
    func setThreadsPinned(_ ids: [String], pinned: Bool) {
        guard let api else { return }
        Task {
            do { for id in ids { try await api.flags(id, pinned: pinned) } }
            catch { threadActionErrorMessage = error.localizedDescription }
            await refreshInbox()
        }
    }
}

extension ZaloStore {
    func openAttachment(_ attachment: MessageAttachment) {
        if attachment.kind == "image" {
            previewImageURL = attachment.url
            return
        }
        if let local = URL(string: attachment.url), ZaloMediaLoader.shared.isImportedFile(local),
           FileManager.default.fileExists(atPath: local.path) {
            ZaloQuickLookController.shared.show(local)
            return
        }
        if let url = URL(string: attachment.url), ZaloMediaLoader.accepts(url) {
            NSWorkspace.shared.open(url)
        }
    }

    func openDirectChat(userID: String, name: String, avatarURL: String?) {
        openZaloDirectChat(userID: userID, name: name, avatarURL: avatarURL)
    }

    func openZaloDirectChat(userID: String, name: String, avatarURL: String?) {
        let clean = userID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, clean.allSatisfy(\.isNumber) else { return }
        let id = "u-" + clean
        let thread = threads.first { $0.id == id } ?? Conversation(
            id: id, href: "", title: name.isEmpty ? clean : name,
            snippet: "", timestampText: "", avatarURL: avatarURL
        )
        if !threads.contains(where: { $0.id == id }) {
            draftThreads.insert(id)
            threads.insert(thread, at: 0)
        }
        selectThread(thread)
    }

    func sendZaloFriendRequest(userID: String) {
        guard let api else { return }
        let clean = userID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        Task {
            let _: BackendMutationResult? = try? await api.client.request(
                "POST",
                path: "/v1/zalo/friends/\(api.client.encodedPathSegment(clean))/send",
                body: Data("{}".utf8)
            )
        }
    }
}
