import AppKit
import Foundation

extension ZaloStore {
    var api: ZaloAPI? {
        guard let path = process.socketPath else { return nil }
        return ZaloAPI(path: path, account: account)
    }
    func start() async {
        do {
            try await process.start()
            guard let api else { throw BackendAPIError.notReady }
            var ready = false
            for _ in 0..<100 {
                if (try? await api.client.health().status) == "ready" { ready = true; break }
                try? await Task.sleep(for: .milliseconds(100))
            }
            guard ready else { throw BackendAPIError.notReady }
            if let login = try? await api.restore(), !login.userID.isEmpty {
                await activate(login)
            } else {
                authState = .needsAuth(AuthPromptInfo(stage: "zalo", title: "Sign in to Zalo", message: ""))
            }
        } catch {
            authState = .needsAuth(AuthPromptInfo(stage: "zalo", title: "Zalo unavailable",
                message: "Check the local backend and try again.", errorMessage: error.localizedDescription))
        }
    }
    func activate(_ login: ZaloLogin) async {
        account = login.userID
        if let api { ZaloMediaLoader.shared.register(login.avatarURL, client: api.client) }
        profile = MessagingProfile(name: login.name, avatarURL: login.avatarURL.isEmpty ? nil : login.avatarURL)
        authState = .ready
        recoveryState = .syncing
        generation = UUID()
        await refreshInbox()
        await refreshOutbox()
        startEvents()
    }
    func refreshInbox() async {
        guard let api, let account else { return }
        do {
            let rows = try await api.inbox()
            guard self.account == account else { return }
            let fresh = rows.map(\.conversation)
            let unsent = threads.filter { draft in
                draftThreads.contains(draft.id) && !fresh.contains(where: { $0.id == draft.id })
            }
            threads = fresh + unsent
            groupIDs = Set(rows.filter(\.isGroup).map(\.id))
            pinnedThreadIDs = rows.filter(\.pinned).map(\.id)
            unreadTotalCount = rows.filter(\.unread).count
        } catch { if self.account == account { recoveryState = .offline } }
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
            while !Task.isCancelled {
                guard let self, self.generation == current, let api = self.api else { return }
                if let status = try? await api.connectionStatus() {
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
                    await self.refreshInbox()
                    await self.refreshOutbox()
                    if let id = self.selectedThreadID { await self.loadMessages(id, refresh: true) }
                    last = revision
                }
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
            }
        }
    }
    func selectThread(_ thread: Conversation) {
        if let previous = selectedThreadID { drafts[previous] = currentDraft }
        selectedThreadID = thread.id
        currentDraft = drafts[thread.id] ?? ""
        showThreadInfo = false
        isOtherTyping = false
        threadLoadState = .loading(threadID: thread.id)
        historyLoadNeedsRetry = false
        Task { await loadMessages(thread.id) }
    }
    func loadMessages(_ id: String, refresh: Bool = false) async {
        guard let api, let account else { return }
        do {
            var page = try await api.messages(id)
            if refresh && page.messages.isEmpty { return }
            if page.messages.isEmpty && !refresh && selectedThreadID == id {
                let state = try await api.history(id)
                guard self.account == account, selectedThreadID == id else { return }
                if state == "loaded" { page = try await api.messages(id) }
                else if state == "exhausted" { historyExhausted.insert(id) }
                else { throw ZaloError.loginFailed }
            }
            guard self.account == account else { return }
            let fresh = ZaloMessage.ordered(page.messages)
            if refresh, let existing = messageCache[id], let first = fresh.first {
                let known = Set(fresh.map(\.id))
                messageCache[id] = existing.filter { !known.contains($0.id) && ($0.timestampMs ?? 0) < (first.timestampMs ?? 0) } + fresh
            } else { messageCache[id] = fresh }
            if selectedThreadID == id {
                historyLoadNeedsRetry = false
                historyHasMoreBefore = page.hasMore || (messageCache[id]?.count ?? 0) > fresh.count || !historyExhausted.contains(id)
                hasMoreCachedHistory = historyHasMoreBefore == true
                threadLoadState = .idle
            }
        } catch {
            if selectedThreadID == id && !refresh { threadLoadState = .emptyTimeout(threadID: id); historyLoadNeedsRetry = true }
        }
    }
    func loadOlderPage(for threadID: String) async -> Bool {
        guard selectedThreadID == threadID, !isLoadingOlderMessages, let first = messageCache[threadID]?.first,
              let timestamp = first.timestampMs, let api else { return false }
        isLoadingOlderMessages = true
        defer { isLoadingOlderMessages = false }
        do {
            var page = try await api.messages(threadID, before: timestamp, beforeID: first.id)
            if page.messages.isEmpty && !historyExhausted.contains(threadID) {
                let state = try await api.history(threadID, before: timestamp, beforeID: first.id)
                guard selectedThreadID == threadID else { return false }
                if state == "loaded" { page = try await api.messages(threadID, before: timestamp, beforeID: first.id) }
                else if state == "exhausted" { historyExhausted.insert(threadID) }
                else { historyLoadNeedsRetry = true; return false }
            }
            guard selectedThreadID == threadID else { return false }
            let existing = messageCache[threadID] ?? []
            let known = Set(existing.map(\.id))
            messageCache[threadID] = ZaloMessage.ordered(page.messages).filter { !known.contains($0.id) } + existing
            historyLoadNeedsRetry = false
            historyHasMoreBefore = page.hasMore || !historyExhausted.contains(threadID)
            hasMoreCachedHistory = historyHasMoreBefore == true
            return !page.messages.isEmpty
        } catch { historyLoadNeedsRetry = true; return false }
    }
    func loadOlderMessages() {
        if let id = selectedThreadID { Task { _ = await loadOlderPage(for: id) } }
    }
    func retryActiveThreadLoad() {
        if let id = selectedThreadID { Task { await loadMessages(id) } }
    }
    func indexForVisibleMessage(_ id: String) -> Int? { renderedMessages.firstIndex { $0.id == id } }
    func messageGroupingInfo(for messageID: String) -> MessageGroupInfo {
        MessageGrouping.indexByMessageID(for: renderedMessages)[messageID]
            ?? MessageGroupInfo(position: .single, samePrev: false, sameNext: false, isThreadFinal: true)
    }
    func sendCurrentDraft() {
        guard let id = selectedThreadID, let api, !currentDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !hasUncertainSend(threadID: id) else { return }
        let body = currentDraft
        let replyID = replyingToMessage?.id
        let current = generation
        currentDraft = ""; drafts[id] = nil; replyingToMessage = nil
        Task {
            do {
                let result = try await api.send(body, thread: id, requestID: UUID().uuidString, replyTo: replyID)
                guard generation == current else { return }
                guard result.state == "sent" else { throw ZaloError.uncertain }
                draftThreads.remove(id)
                await loadMessages(id, refresh: true)
                await refreshInbox()
                outgoingSendThreadID = id; outgoingSendRevision += 1
            } catch {
                guard generation == current else { return }
                fileSendErrorMessage = ZaloError.uncertain.localizedDescription
                await refreshOutbox()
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
        Task {
            if let api { try? await api.sync() }
            await refreshInbox()
            if let id = selectedThreadID { await loadMessages(id, refresh: true) }
        }
    }
    func stop() {
        generation = UUID(); eventTask?.cancel(); searchTask?.cancel(); remoteSearchTask?.cancel(); process.stop()
    }
    func signOut() {
        let oldAPI = api
        generation = UUID(); eventTask?.cancel(); searchTask?.cancel(); remoteSearchTask?.cancel()
        ZaloMediaLoader.shared.clear()
        phoneSyncStatus = nil; phoneSyncError = nil; phoneSyncBusy = false
        account = nil; profile = nil; draftThreads = []; threads = []; messageCache = [:]; groupIDs = []
        selectedThreadID = nil; currentDraft = ""; replyingToMessage = nil; drafts = [:]; uncertainSends = []
        historyExhausted = []; historyLoadNeedsRetry = false
        unreadTotalCount = 0; showThreadInfo = false
        authState = .needsAuth(AuthPromptInfo(stage: "zalo", title: "Sign in to Zalo", message: ""))
        logoutTask = Task { if let oldAPI { await oldAPI.logout() } }
    }
    func confirmUncertainSendWasDelivered(_ item: UncertainSend) { resolveSend(item, delivered: true) }
    func resolveUncertainSendAsNotSent(_ item: UncertainSend) { resolveSend(item, delivered: false) }
    private func resolveSend(_ item: UncertainSend, delivered: Bool) {
        guard let api else { return }
        Task {
            do {
                try await api.resolve(item.clientRequestID, delivered: delivered)
                uncertainSends.removeAll { $0.clientRequestID == item.clientRequestID }
                if !delivered, selectedThreadID == item.threadID { currentDraft = item.body }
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
    func switchFolder(_ folder: InboxFolder) { if folder == .chats { selectedFolder = folder } }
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
        case .profile:
            guard threadID.hasPrefix("u-"), let url = URL(string: "https://zalo.me/" + String(threadID.dropFirst(2))) else { return }
            NSWorkspace.shared.open(url)
        default: break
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
        if attachment.kind == "image" { previewImageURL = attachment.url }
        else if let url = URL(string: attachment.url), ZaloMediaLoader.accepts(url) { NSWorkspace.shared.open(url) }
    }
}
