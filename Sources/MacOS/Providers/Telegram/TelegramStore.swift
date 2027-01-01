import AppKit
import Foundation
import Observation

struct TelegramTopicKey: Hashable, Sendable {
    let threadId: String
    let topicId: Int?
}

struct TelegramMessageKey: Hashable, Sendable {
    let threadId: String
    let messageId: String
}

@MainActor @Observable
final class TelegramStore: MessagingSession {
    @ObservationIgnored let process = BackendProcess(provider: .telegram)
    @ObservationIgnored var eventTask: Task<Void, Never>?
    @ObservationIgnored var typingTask: Task<Void, Never>?
    @ObservationIgnored var refreshTask: Task<Void, Never>?
    @ObservationIgnored var lastTypingSentAt: [TelegramTopicKey: Date] = [:]
    @ObservationIgnored var isApplyingDraftProgrammatically = false
    @ObservationIgnored var selectionGeneration: UInt64 = 0
    @ObservationIgnored var inboxCursor: String?
    @ObservationIgnored var messageBeforeIDs: [TelegramTopicKey: String] = [:]
    @ObservationIgnored var rawThreadsByID: [String: TelegramThread] = [:]
    @ObservationIgnored var rawMessagesByKey: [TelegramMessageKey: TelegramMessage] = [:]
    @ObservationIgnored var drafts: [TelegramTopicKey: String] = [:]
    @ObservationIgnored var messageCache: [TelegramTopicKey: [Message]] = [:]
    @ObservationIgnored var pinnedSet: Set<String> = []

    var account: String?
    var profile: MessagingProfile?
    var authState: AuthState = .loading
    var authStep: String = "idle"
    var hasApiCredentials: Bool = false
    var qrURL: String?
    var qrExpiresAt: Int64?
    var authError: String?
    var isAuthBusy: Bool = false
    var isPremium: Bool = false
    var recoveryState: SessionConnectionState = .offline

    var latestRevision: Int = 0
    var showRestoreSheet: Bool = false

    // Inbox state
    var threads: [Conversation] = []
    var folders: [TelegramFolder] = []
    var selectedFolderID: Int?
    var selectedFolder: InboxFolder = .chats
    var showUnreadOnly: Bool = false
    var hasMoreThreads: Bool = false
    var isLoadingMoreThreads: Bool = false
    var isLoadingThreads: Bool = false
    var isThreadActionRunning: Bool = false
    var threadActionErrorMessage: String?
    var unreadTotalCount: Int = 0
    var pinnedThreadIDs: [String] { threads.map(\.id).filter { pinnedSet.contains($0) } }

    var filteredThreads: [Conversation] {
        threads.filter { conv in
            let matchesFolder: Bool
            if selectedFolder == .archive {
                matchesFolder = rawThreadsByID[conv.id]?.isArchived == true
            } else {
                matchesFolder = rawThreadsByID[conv.id]?.isArchived != true
            }
            return matchesFolder &&
                (!showUnreadOnly || conv.isUnread) &&
                (searchQuery.isEmpty || conv.title.localizedCaseInsensitiveContains(searchQuery) || conv.snippet.localizedCaseInsensitiveContains(searchQuery))
        }
    }

    // Active conversation state
    var selectedThreadID: String?
    var activeHeader: ActiveThreadHeader?
    var activeThread: Conversation? { threads.first { $0.id == selectedThreadID } }
    var activeTelegramThread: TelegramThread? { selectedThreadID.flatMap { rawThreadsByID[$0] } }
    var activeThreadIsGroup: Bool { activeTelegramThread?.isGroup ?? false }
    var activeMessages: [Message] { renderedMessages }
    var activeTopicKey: TelegramTopicKey? {
        selectedThreadID.map { TelegramTopicKey(threadId: $0, topicId: selectedTopicID) }
    }
    var renderedMessages: [Message] {
        activeTopicKey.flatMap { messageCache[$0] } ?? []
    }
    var hasHiddenCachedOlderMessages: Bool { false }
    var hasMoreCachedHistory: Bool = false
    var historyAvailability: String = ""
    var historyConnectionStatus: String = "disconnected"
    var historyHasMoreBefore: Bool?
    var historyLoadNeedsRetry: Bool = false
    var historyReachedBeginning: Bool { historyHasMoreBefore == false }
    var incomingSendersByThread: [String: Set<String>] = [:]
    var inspectingReactionsForMessage: Message?
    var isLoadingOlderMessages: Bool = false
    var isLoadingReactionDetails: Bool = false
    var isOtherTyping: Bool = false
    var isThreadParticipantsLoading: Bool = false
    var participantActionErrorMessage: String?
    var participantSearchQuery: String = ""
    var participantSearchResults: [RemoteSearchResult] = []
    var previewImageURL: String?
    var reactionDetails: [MessageReactionDetail] = []
    var showThreadInfo: Bool = false
    var threadLoadState: ThreadLoadState = .idle
    var threadParticipants: [ThreadParticipant] = []

    // Composer state
    var canCreatePollInActiveThread: Bool { activeTelegramThread?.isGroup == true || activeTelegramThread?.isChannel == true }
    var composerFocusTrigger: Int = 0
    var currentDraft: String = "" {
        didSet {
            guard !isApplyingDraftProgrammatically else { return }
            if let key = activeTopicKey { drafts[key] = currentDraft }
            scheduleTypingPing()
        }
    }
    var editingMessageID: String?
    var fileSendErrorMessage: String?
    var forwardingMessage: Message?
    var pastedImages: [PastedChatImage] = []
    var hasSendablePastedImages: Bool { false }
    var isPollSending: Bool = false
    var isSendingFile: Bool = false
    var isSendingPastedImages: Bool = false
    var isSendingPickerMedia: Bool = false
    var outgoingSendRevision: Int = 0
    var outgoingSendThreadID: String?
    var pendingUnsendMessage: Message?
    var pollSendErrorMessage: String?
    var preparingReply: Bool = false
    var replyFailed: Bool = false
    var replyFailureMessage: String?
    var replyingToMessage: Message?
    var uncertainSends: [UncertainSend] = []

    // Telegram-exclusive state
    var topics: [TelegramTopic] = []
    var selectedTopicID: Int?
    var scheduledMessages: [TelegramScheduledMessage] = []
    var botCommands: [TelegramBotCommand] = []
    var activeTTLSeconds: Int = 0
    var sendSilent: Bool = false
    var sendWithSpoiler: Bool = false
    var scheduledSendDate: Date?
    var revealedSpoilerMessageIDs: Set<String> = []
    var savedMessagesThread: TelegramThread?

    // Media & Search state
    var gifCatalog: [RecentGIF] = []
    var gifCatalogErrorMessage: String?
    var isLoadingGifs: Bool = false
    var stickerCatalog: [StickerItem] = []
    var stickerPacks: [TelegramStickerPack] = []

    var groupCreateErrorMessage: String?
    var groupDraftSelections: [RemoteSearchResult] = []
    var isCreatingGroup: Bool = false
    var isSearchingRemote: Bool = false
    var newChatGroupMode: Bool = false
    var newChatSearchHasCompleted: Bool = false
    var newChatSearchQuery: String = ""
    var newChatSearchResults: [RemoteSearchResult] = []
    var remoteSearchResults: [RemoteSearchResult] = []
    var searchFocusTrigger: Int = 0
    var searchQuery: String = ""
    var showNewChatSheet: Bool = false

    var api: TelegramAPI? {
        process.socketPath.map { TelegramAPI(path: $0, account: account) }
    }

    // MARK: - Lifecycle & Auth

    func start() async {
        authState = .loading
        recoveryState = .reconnecting
        do {
            try await process.start()
            guard let api else { throw BackendAPIError.notReady }
            var ready = false
            for _ in 0..<100 {
                if Task.isCancelled { return }
                if (try? await api.health().status) == "ready" { ready = true; break }
                try? await Task.sleep(for: .milliseconds(100))
            }
            guard ready else { throw BackendAPIError.notReady }
            await refreshStatus()
        } catch {
            authError = error.localizedDescription
            recoveryState = .offline
            authState = .needsAuth(Self.authPrompt(error: error.localizedDescription))
        }
    }

    func stop() {
        eventTask?.cancel()
        eventTask = nil
        typingTask?.cancel()
        typingTask = nil
        refreshTask?.cancel()
        refreshTask = nil
        process.stop()
        recoveryState = .offline
        historyConnectionStatus = "disconnected"
    }

    func refreshStatus() async {
        guard let api else { return }
        do {
            let status = try await api.status()
            apply(status: status)
        } catch {
            authError = error.localizedDescription
            authState = .needsAuth(Self.authPrompt(error: error.localizedDescription))
            recoveryState = .offline
        }
    }

    func apply(status: TelegramStatus) {
        hasApiCredentials = status.hasApiCredentials
        authStep = status.authStep
        qrURL = status.qrUrl
        qrExpiresAt = status.qrExpiresAt
        isPremium = status.isPremium ?? false
        authError = status.error
        latestRevision = Int(status.revision)

        if status.authenticated {
            account = status.accountId
            process.setActiveAccountID(status.accountId)
            if let socketPath = process.socketPath {
                TelegramMediaLoader.shared.registerSession(socketPath: socketPath, accountID: status.accountId)
            }
            profile = status.profile
            authState = .ready
            recoveryState = status.connected ? .online : .reconnecting
            historyConnectionStatus = status.connected ? "connected" : "connecting"
            startPollingIfNeeded()
            refreshTask?.cancel()
            refreshTask = Task { [weak self] in
                guard let self else { return }
                await self.refreshFolders()
                await self.refreshInbox()
            }
        } else {
            let err = status.error
            let creds = status.hasApiCredentials
            let step = status.authStep
            let qr = status.qrUrl
            let qrExp = status.qrExpiresAt
            resetAccountState()
            hasApiCredentials = creds
            authStep = step
            qrURL = qr
            qrExpiresAt = qrExp
            authError = err
            authState = .needsAuth(Self.authPrompt(error: err))
        }
    }

    func resetAccountState() {
        eventTask?.cancel()
        eventTask = nil
        typingTask?.cancel()
        typingTask = nil
        refreshTask?.cancel()
        refreshTask = nil
        selectionGeneration &+= 1
        lastTypingSentAt = [:]

        account = nil
        process.setActiveAccountID(nil)
        TelegramMediaLoader.shared.clearSession(socketPath: process.socketPath)
        profile = nil
        isPremium = false
        authStep = "idle"
        qrURL = nil
        qrExpiresAt = nil
        authError = nil
        recoveryState = .offline
        historyConnectionStatus = "disconnected"

        threads = []
        folders = []
        selectedFolderID = nil
        selectedFolder = .chats
        showUnreadOnly = false
        hasMoreThreads = false
        isLoadingMoreThreads = false
        isLoadingThreads = false
        inboxCursor = nil
        pinnedSet = []
        unreadTotalCount = 0
        rawThreadsByID = [:]
        rawMessagesByKey = [:]
        messageCache = [:]
        messageBeforeIDs = [:]
        drafts = [:]

        selectedThreadID = nil
        selectedTopicID = nil
        activeHeader = nil
        topics = []
        scheduledMessages = []
        botCommands = []
        activeTTLSeconds = 0
        sendSilent = false
        sendWithSpoiler = false
        scheduledSendDate = nil
        revealedSpoilerMessageIDs = []
        savedMessagesThread = nil
        stickerPacks = []
        stickerCatalog = []
        threadParticipants = []
        setDraftProgrammatically("")
        replyingToMessage = nil
        editingMessageID = nil
        replyFailed = false
        replyFailureMessage = nil
        fileSendErrorMessage = nil
        pollSendErrorMessage = nil
        forwardingMessage = nil
        pendingUnsendMessage = nil
        inspectingReactionsForMessage = nil
        reactionDetails = []
        remoteSearchResults = []
        newChatSearchResults = []
        groupDraftSelections = []
        searchQuery = ""
    }

    private func setDraftProgrammatically(_ text: String) {
        isApplyingDraftProgrammatically = true
        currentDraft = text
        isApplyingDraftProgrammatically = false
    }

    private static func authPrompt(error: String?) -> AuthPromptInfo {
        AuthPromptInfo(
            stage: "telegram",
            title: "Sign in to Telegram",
            message: "Connect with your phone number or QR code.",
            errorMessage: error,
            continueAsName: nil,
            requiresCodeInput: false,
            canSwitchAccount: true
        )
    }

    func configureCredentials(apiId: Int, apiHash: String) async {
        guard let api else { return }
        isAuthBusy = true
        defer { isAuthBusy = false }
        do {
            let status = try await api.configureCredentials(apiId: apiId, apiHash: apiHash)
            apply(status: status)
        } catch {
            authError = error.localizedDescription
        }
    }

    func startPhoneAuth(phone: String, apiId: Int? = nil, apiHash: String? = nil) async {
        guard let api else { return }
        isAuthBusy = true
        authError = nil
        defer { isAuthBusy = false }
        do {
            let status = try await api.startPhoneAuth(phone: phone, apiId: apiId, apiHash: apiHash)
            apply(status: status)
        } catch {
            authError = error.localizedDescription
        }
    }

    func submitCode(_ code: String) async {
        guard let api else { return }
        isAuthBusy = true
        authError = nil
        defer { isAuthBusy = false }
        do {
            let status = try await api.submitCode(code)
            apply(status: status)
        } catch {
            authError = error.localizedDescription
        }
    }

    func submitPassword(_ password: String) async {
        guard let api else { return }
        isAuthBusy = true
        authError = nil
        defer { isAuthBusy = false }
        do {
            let status = try await api.submitPassword(password)
            apply(status: status)
        } catch {
            authError = error.localizedDescription
        }
    }

    func startQRAuth() async {
        guard let api else { return }
        isAuthBusy = true
        authError = nil
        defer { isAuthBusy = false }
        do {
            let qr = try await api.startQRAuth()
            qrURL = qr.qrUrl
            qrExpiresAt = qr.expiresAt
            authStep = "awaiting_qr"
        } catch {
            authError = Self.formattedError(error)
        }
    }

    @discardableResult
    func pollQRAuth() async -> Bool {
        guard let api else { return false }
        do {
            let status = try await api.pollQRAuth()
            apply(status: status)
            return true
        } catch {
            authError = Self.formattedError(error)
            return false
        }
    }

    static func formattedError(_ error: Error) -> String {
        if case BackendTransportError.httpFailure(429, let message) = error {
            return message.isEmpty
                ? "Telegram rate limit reached. Please wait a moment and try again."
                : "Rate limited by Telegram: \(message)"
        }
        return error.localizedDescription
    }

    func cancelAuth() async {
        guard let api else { return }
        do {
            let status = try await api.cancelAuth()
            apply(status: status)
        } catch {
            authError = error.localizedDescription
        }
    }

    private func startPollingIfNeeded() {
        guard eventTask == nil else { return }
        eventTask = Task { [weak self] in
            var backoffSeconds: Double = 3
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(backoffSeconds))
                guard !Task.isCancelled, let self, self.account != nil else { continue }
                if !self.process.isRunning {
                    self.recoveryState = .reconnecting
                    do {
                        try await self.process.start()
                        if let restartedAPI = self.api {
                            for _ in 0..<50 {
                                if Task.isCancelled { break }
                                if (try? await restartedAPI.health().status) == "ready" { break }
                                try? await Task.sleep(for: .milliseconds(100))
                            }
                        }
                    } catch {
                        backoffSeconds = min(backoffSeconds * 2, 30)
                        continue
                    }
                }
                guard let api = self.api else { continue }
                do {
                    let rev = try await api.revision()
                    backoffSeconds = 3
                    if self.recoveryState != .online { self.recoveryState = .online }
                    if Int(rev) != self.latestRevision {
                        self.latestRevision = Int(rev)
                        await self.refreshInbox()
                        if let tid = self.selectedThreadID {
                            await self.loadMessages(threadId: tid, topicId: self.selectedTopicID, reset: false, mergeLatest: true)
                        }
                    }
                } catch BackendTransportError.httpFailure(401, _) {
                    self.resetAccountState()
                    self.authState = .needsAuth(Self.authPrompt(error: "Session expired. Please sign in again."))
                    break
                } catch BackendTransportError.httpFailure(429, _) {
                    backoffSeconds = min(max(backoffSeconds * 2, 15), 60)
                    self.recoveryState = .reconnecting
                } catch {
                    backoffSeconds = min(backoffSeconds * 2, 30)
                    self.recoveryState = .reconnecting
                }
            }
        }
    }

    func signOut() {
        let currentAPI = api
        resetAccountState()
        authState = .needsAuth(Self.authPrompt(error: nil))
        Task { try? await currentAPI?.logout() }
    }

    func forceSync() {
        Task {
            await refreshFolders()
            await refreshInbox()
            if let tid = selectedThreadID {
                await loadMessages(threadId: tid, topicId: selectedTopicID, reset: true)
            }
        }
    }

    func openRestoreMessagesSheet() {}

    // MARK: - Inbox & Folders

    func refreshFolders() async {
        guard let api, account != nil else { return }
        if let list = try? await api.folders() {
            folders = list
        }
    }

    func selectFolderFilter(_ folderID: Int?) {
        selectedFolderID = folderID
        Task { await refreshInbox() }
    }

    func openSavedMessages() {
        guard let api, account != nil else { return }
        Task {
            if let saved = try? await api.savedMessages() {
                savedMessagesThread = saved
                rawThreadsByID[saved.id] = saved
                selectThread(saved.conversation)
            }
        }
    }

    func refreshInbox(loadMore: Bool = false) async {
        guard let api, account != nil else { return }
        if loadMore {
            guard hasMoreThreads, !isLoadingMoreThreads else { return }
            isLoadingMoreThreads = true
        } else {
            isLoadingThreads = true
        }
        defer {
            isLoadingThreads = false
            isLoadingMoreThreads = false
        }
        do {
            let page = try await api.inbox(folderId: selectedFolderID, limit: 50, cursor: loadMore ? inboxCursor : nil)
            if let f = page.folders, !f.isEmpty { folders = f }
            if let rev = page.revision { latestRevision = Int(rev) }
            inboxCursor = page.nextCursor
            hasMoreThreads = page.hasMore ?? false

            for item in page.threads {
                rawThreadsByID[item.id] = item
                if item.isPinned == true {
                    pinnedSet.insert(item.id)
                } else {
                    pinnedSet.remove(item.id)
                }
            }
            let mapped = page.threads.map(\.conversation)
            if loadMore {
                let existingIDs = Set(threads.map(\.id))
                threads.append(contentsOf: mapped.filter { !existingIDs.contains($0.id) })
            } else {
                threads = mapped
            }
            unreadTotalCount = rawThreadsByID.values.reduce(0) { $0 + ($1.unreadCount ?? 0) }
        } catch {
            threadActionErrorMessage = error.localizedDescription
        }
    }

    func loadMoreNativeThreads() { Task { await refreshInbox(loadMore: true) } }
    func acceptActiveMessageRequest() {}
    func archiveActiveThread() {
        guard let tid = selectedThreadID, let api else { return }
        Task {
            try? await api.archive(threadId: tid, archived: true)
            await refreshInbox()
        }
    }
    func hasUncertainSend(threadID: String) -> Bool { false }
    func isKnownDirectThread(_ id: String) -> Bool { rawThreadsByID[id]?.type == "dm" }
    func isThreadBlockedLocally(_ id: String) -> Bool { false }
    func performSidebarAction(_ action: SidebarAction, threadID: String) {
        guard let api else { return }
        let topic = (threadID == selectedThreadID) ? selectedTopicID : nil
        Task {
            switch action {
            case .read: try? await api.markRead(threadId: threadID, topicId: topic)
            case .mute(let muted):
                do { try await api.mute(threadId: threadID, muted: muted) }
                catch { threadActionErrorMessage = error.localizedDescription }
            case .archive: try? await api.archive(threadId: threadID, archived: true)
            case .delete, .block, .profile: break
            }
            await refreshInbox()
        }
    }
    func setThreadsPinned(_ ids: [String], pinned: Bool) {
        guard let api else { return }
        Task {
            for id in ids { try? await api.pinThread(threadId: id, pinned: pinned) }
            await refreshInbox()
        }
    }
    func setUnreadFilter(_ enabled: Bool) { showUnreadOnly = enabled }
    func switchFolder(_ folder: InboxFolder) {
        selectedFolder = folder
        selectedFolderID = nil
        Task { await refreshInbox() }
    }

    // MARK: - Conversation & Telegram-Exclusive Data

    func selectThread(_ thread: Conversation) {
        selectionGeneration &+= 1
        let gen = selectionGeneration
        selectedThreadID = thread.id
        selectedTopicID = nil
        setDraftProgrammatically(drafts[TelegramTopicKey(threadId: thread.id, topicId: nil)] ?? "")
        activeTTLSeconds = rawThreadsByID[thread.id]?.autoDeleteSeconds ?? 0
        activeHeader = ActiveThreadHeader(threadId: thread.id, href: thread.href, title: thread.title, avatarURL: thread.avatarURL)
        threadLoadState = .loading(threadID: thread.id)
        Task {
            await loadMessages(threadId: thread.id, topicId: nil, reset: true, generation: gen)
            await loadThreadExtras(threadId: thread.id, generation: gen)
            guard self.selectionGeneration == gen else { return }
            try? await api?.markRead(threadId: thread.id, topicId: nil)
        }
    }

    func selectTopic(_ topicID: Int?) {
        selectionGeneration &+= 1
        let gen = selectionGeneration
        selectedTopicID = topicID
        guard let tid = selectedThreadID else { return }
        setDraftProgrammatically(drafts[TelegramTopicKey(threadId: tid, topicId: topicID)] ?? "")
        Task { await loadMessages(threadId: tid, topicId: topicID, reset: true, generation: gen) }
    }

    func createTopic(title: String, iconEmoji: String? = nil) async {
        guard let tid = selectedThreadID, let api else { return }
        if let topic = try? await api.createTopic(threadId: tid, title: title, iconEmoji: iconEmoji) {
            topics.append(topic)
            selectTopic(topic.id)
        }
    }

    func toggleTopicClosed(_ topic: TelegramTopic) async {
        guard let tid = selectedThreadID, let api else { return }
        let next = !(topic.isClosed ?? false)
        try? await api.closeTopic(threadId: tid, topicId: topic.id, closed: next)
        if let refreshed = try? await api.topics(threadId: tid) { topics = refreshed }
    }

    func updateTTL(seconds: Int) async {
        guard let tid = selectedThreadID, let api else { return }
        if let res = try? await api.setTTL(threadId: tid, seconds: seconds) {
            activeTTLSeconds = res.seconds
        }
    }

    func deleteScheduled(_ msg: TelegramScheduledMessage) async {
        guard let tid = selectedThreadID, let api else { return }
        try? await api.deleteScheduledMessage(threadId: tid, messageId: msg.id)
        scheduledMessages.removeAll { $0.id == msg.id }
    }

    func sendScheduledNow(_ msg: TelegramScheduledMessage) async {
        guard let tid = selectedThreadID, let api else { return }
        try? await api.sendScheduledNow(threadId: tid, messageId: msg.id)
        scheduledMessages.removeAll { $0.id == msg.id }
        await loadMessages(threadId: tid, topicId: selectedTopicID, reset: true)
    }

    func revealSpoiler(messageID: String) {
        revealedSpoilerMessageIDs.insert(messageID)
    }

    private func loadThreadExtras(threadId: String, generation: UInt64? = nil) async {
        guard let api else { return }
        let fetchedTopics: [TelegramTopic]
        if rawThreadsByID[threadId]?.isForum == true {
            fetchedTopics = (try? await api.topics(threadId: threadId)) ?? []
        } else {
            fetchedTopics = []
        }
        let fetchedScheduled = (try? await api.scheduledMessages(threadId: threadId)) ?? []
        let fetchedCommands = (try? await api.botCommands(threadId: threadId)) ?? []
        guard selectedThreadID == threadId, generation == nil || selectionGeneration == generation else { return }
        topics = fetchedTopics
        scheduledMessages = fetchedScheduled
        botCommands = fetchedCommands
    }

    func loadMessages(threadId: String, topicId: Int?, reset: Bool, mergeLatest: Bool = false, generation: UInt64? = nil) async {
        guard let api else { return }
        let key = TelegramTopicKey(threadId: threadId, topicId: topicId)
        if !reset && !mergeLatest { isLoadingOlderMessages = true }
        defer { if !reset && !mergeLatest { isLoadingOlderMessages = false } }
        do {
            let before = (reset || mergeLatest) ? nil : messageBeforeIDs[key]
            let page = try await api.messages(threadId: threadId, topicId: topicId, limit: 50, beforeId: before)
            for m in page.messages {
                rawMessagesByKey[TelegramMessageKey(threadId: threadId, messageId: m.id)] = m
            }
            let mapped = page.messages.map(\.message)
            if reset {
                messageCache[key] = mapped
                messageBeforeIDs[key] = page.nextBeforeId
                historyHasMoreBefore = page.hasMore ?? false
            } else if mergeLatest {
                var existing = messageCache[key] ?? []
                let existingIndex = Dictionary(existing.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { a, _ in a })
                for item in mapped {
                    if let idx = existingIndex[item.id] {
                        existing[idx] = item
                    } else {
                        existing.append(item)
                    }
                }
                existing.sort { ($0.timestampMs ?? 0) < ($1.timestampMs ?? 0) }
                messageCache[key] = existing
                if messageBeforeIDs[key] == nil {
                    messageBeforeIDs[key] = page.nextBeforeId
                }
            } else {
                var existing = messageCache[key] ?? []
                let ids = Set(existing.map(\.id))
                existing.insert(contentsOf: mapped.filter { !ids.contains($0.id) }, at: 0)
                messageCache[key] = existing
                messageBeforeIDs[key] = page.nextBeforeId
                historyHasMoreBefore = page.hasMore ?? false
            }
            if selectedThreadID == threadId, selectedTopicID == topicId, generation == nil || selectionGeneration == generation {
                threadLoadState = .idle
            }
        } catch {
            if selectedThreadID == threadId, selectedTopicID == topicId, generation == nil || selectionGeneration == generation {
                threadLoadState = .emptyTimeout(threadID: threadId)
            }
        }
    }

    func loadOlderMessages() {
        guard let tid = selectedThreadID, !isLoadingOlderMessages else { return }
        Task { await loadMessages(threadId: tid, topicId: selectedTopicID, reset: false) }
    }

    func loadOlderPage(for threadID: String) async -> Bool {
        let topic = (threadID == selectedThreadID) ? selectedTopicID : nil
        await loadMessages(threadId: threadID, topicId: topic, reset: false)
        return historyHasMoreBefore ?? false
    }

    func sharedPage(thread: String, before: SharedCursor) async throws -> SharedPage {
        SharedPage([], more: false, token: nil, restore: false)
    }

    func addThreadParticipant(_ contactID: String) {}
    func closeReactionDetails() { inspectingReactionsForMessage = nil; reactionDetails = [] }
    func indexForVisibleMessage(_ id: String) -> Int? { renderedMessages.firstIndex { $0.id == id } }
    func loadThreadParticipants() {
        guard let tid = selectedThreadID, let api else { return }
        isThreadParticipantsLoading = true
        Task {
            defer { isThreadParticipantsLoading = false }
            threadParticipants = ((try? await api.members(threadId: tid)) ?? []).map(\.participant)
        }
    }
    func messageGroupingInfo(for messageID: String) -> MessageGroupInfo {
        MessageGroupInfo(position: .single, samePrev: false, sameNext: false, isThreadFinal: renderedMessages.last?.id == messageID)
    }
    func openReactionDetails(for message: Message) { inspectingReactionsForMessage = message }
    func react(to message: Message, emoji: String) {
        guard let tid = selectedThreadID, let api else { return }
        Task {
            try? await api.react(threadId: tid, messageId: message.id, emoji: emoji)
            await loadMessages(threadId: tid, topicId: selectedTopicID, reset: true)
        }
    }
    func readHistory() {
        guard let tid = selectedThreadID, let api else { return }
        Task { try? await api.markRead(threadId: tid, topicId: selectedTopicID) }
    }
    func refreshProfileAvatar() {
        Task {
            await refreshStatus()
            await refreshInbox()
        }
    }
    func removeThreadParticipant(_ contactID: String) {}
    func renameActiveThread(_ name: String) {}
    func retryActiveThreadLoad() {
        guard let tid = selectedThreadID else { return }
        Task { await loadMessages(threadId: tid, topicId: selectedTopicID, reset: true) }
    }
    func searchThreadParticipantsToAdd(_ query: String) { participantSearchQuery = query }
    func toggleMuteActiveThread() {
        guard let tid = selectedThreadID else { return }
        performSidebarAction(.mute(!(activeThread?.isMuted ?? false)), threadID: tid)
    }
    func updateThreadParticipantAdmin(_ contactID: String, isAdmin: Bool) {}

    func voteOnPoll(_ message: Message, option: PollOptionContent) {
        guard let tid = selectedThreadID, let api else { return }
        let index = Int(option.optionID)
        let topic = selectedTopicID
        Task {
            do {
                _ = try await api.votePoll(threadId: tid, messageId: message.id, optionIndices: [index])
                await loadMessages(threadId: tid, topicId: topic, reset: false, mergeLatest: true)
            } catch {
                pollSendErrorMessage = error.localizedDescription
            }
        }
    }

    // MARK: - Composer

    private func scheduleTypingPing() {
        typingTask?.cancel()
        guard let tid = selectedThreadID, let api, !currentDraft.isEmpty else { return }
        let key = TelegramTopicKey(threadId: tid, topicId: selectedTopicID)
        if let last = lastTypingSentAt[key], Date().timeIntervalSince(last) < 3.5 {
            return
        }
        let topic = selectedTopicID
        typingTask = Task {
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            lastTypingSentAt[key] = Date()
            try? await api.typing(threadId: tid, action: "typing", topicId: topic)
        }
    }

    func sendCurrentDraft() {
        let text = currentDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let tid = selectedThreadID, let api else { return }
        let savedReply = replyingToMessage
        let savedEdit = editingMessageID
        let savedSchedule = scheduledSendDate
        let topic = selectedTopicID
        let silent = sendSilent
        let spoiler = sendWithSpoiler
        let scheduleEpoch = savedSchedule.map { Int64($0.timeIntervalSince1970) }
        let topicKey = TelegramTopicKey(threadId: tid, topicId: topic)
        replyFailed = false
        replyFailureMessage = nil
        setDraftProgrammatically("")
        drafts[topicKey] = nil
        replyingToMessage = nil
        editingMessageID = nil
        scheduledSendDate = nil
        Task {
            do {
                if let editingId = savedEdit {
                    _ = try await api.editMessage(threadId: tid, messageId: editingId, text: text, spoiler: spoiler ? true : nil)
                } else {
                    _ = try await api.sendMessage(
                        threadId: tid,
                        text: text,
                        replyToId: savedReply?.id,
                        topicId: topic,
                        silent: silent,
                        spoiler: spoiler,
                        scheduleDate: scheduleEpoch
                    )
                }
                outgoingSendThreadID = tid
                outgoingSendRevision += 1
                await loadMessages(threadId: tid, topicId: topic, reset: false, mergeLatest: true)
                if scheduleEpoch != nil {
                    let fetched = (try? await api.scheduledMessages(threadId: tid)) ?? []
                    if selectedThreadID == tid { scheduledMessages = fetched }
                }
            } catch {
                // Restore draft & metadata so the user does not lose their message on failure.
                if activeTopicKey == topicKey, currentDraft.isEmpty {
                    setDraftProgrammatically(text)
                    drafts[topicKey] = text
                    replyingToMessage = savedReply
                    editingMessageID = savedEdit
                    scheduledSendDate = savedSchedule
                } else {
                    drafts[topicKey] = text
                }
                replyFailed = true
                replyFailureMessage = Self.formattedError(error)
            }
        }
    }

    func submitPoll(question: String, options: [String]) {
        guard let tid = selectedThreadID, let api else { return }
        isPollSending = true
        Task {
            defer { isPollSending = false }
            do {
                _ = try await api.createPoll(threadId: tid, question: question, options: options)
                await loadMessages(threadId: tid, topicId: selectedTopicID, reset: true)
            } catch {
                pollSendErrorMessage = error.localizedDescription
            }
        }
    }

    func addPastedImages(_ images: [PastedChatImage]) {}
    func cancelEditing() { editingMessageID = nil; currentDraft = "" }
    func cancelReply() { replyingToMessage = nil }
    func confirmUncertainSendWasDelivered(_ item: UncertainSend) {}
    func deleteFailedMessage(_ message: Message) {}
    func forwardMessage(_ messageID: String, to threadID: String, requestID: String) async -> String {
        guard let from = selectedThreadID, let api else { return "failed" }
        do {
            try await api.forward(toThreadId: threadID, fromThreadId: from, messageIds: [messageID])
            return "sent"
        } catch {
            return "failed"
        }
    }
    func forwardTargets(for messageID: String, query: String) async throws -> [ForwardTarget] {
        filteredThreads.map { ForwardTarget(threadID: $0.id, title: $0.title, snippet: $0.snippet, avatarURL: $0.avatarURL) }
    }
    func jumpToLatest() {}
    func openAttachment(_ attachment: MessageAttachment) {
        if let url = URL(string: attachment.url), url.scheme == "https" || url.scheme == "http" {
            NSWorkspace.shared.open(url)
        }
    }
    func removePastedImage(_ id: UUID) {}
    func retryFailedMessage(_ message: Message) {}
    func sendFile(at url: URL) { fileSendErrorMessage = "Direct file upload is not yet wired for Telegram." }
    func sendFile(data: Data, filename: String, mimeType: String) { fileSendErrorMessage = "Direct file upload is not yet wired for Telegram." }
    func sendQuickReaction() {
        guard let tid = selectedThreadID, let api else { return }
        let topic = selectedTopicID
        Task {
            do {
                _ = try await api.sendMessage(threadId: tid, text: "👍", topicId: topic)
                outgoingSendThreadID = tid
                outgoingSendRevision += 1
                await loadMessages(threadId: tid, topicId: topic, reset: false, mergeLatest: true)
            } catch {
                replyFailed = true
                replyFailureMessage = error.localizedDescription
            }
        }
    }
    func startEditingMessage(_ message: Message) { editingMessageID = message.id; setDraftProgrammatically(message.text) }
    func startReply(to message: Message) { replyingToMessage = message }
    func unsendMessage(_ message: Message) {
        guard let tid = selectedThreadID, let api else { return }
        Task {
            try? await api.deleteMessage(threadId: tid, messageId: message.id, revoke: true)
            await loadMessages(threadId: tid, topicId: selectedTopicID, reset: true)
        }
    }
    func savedDraftText(for threadID: String) -> String? {
        DraftPreviewFormatter.normalize(drafts[TelegramTopicKey(threadId: threadID, topicId: nil)])
    }

    // MARK: - Media & Search

    func fetchStickerPack(_ id: String) async throws -> [PackSticker] { [] }
    func fetchStickerPacks() async throws -> [StickerPack] {
        guard let api else { return [] }
        let packs = try await api.stickers()
        stickerPacks = packs
        return packs.map { StickerPack(id: $0.id, name: $0.title, iconURL: $0.stickers.first?.url) }
    }
    func isGiphyEnabled() async -> Bool { false }
    func loadGifCatalog(force: Bool) {}
    func loadStickerCatalog(force: Bool) {
        guard let api else { return }
        Task { stickerPacks = (try? await api.stickers()) ?? [] }
    }
    func searchGiphy(_ query: String) async throws -> [RemoteGIF] { throw TelegramError.unsupported }
    func searchPackStickers(_ query: String) async throws -> StickerSearchResult { StickerSearchResult(items: [], partial: false) }
    func sendGif(_ item: RecentGIF) {}
    func sendGiphy(_ item: RemoteGIF) {}
    func sendPackSticker(_ item: PackSticker) {}
    func sendSticker(_ item: StickerItem) {}

    func clearGroupDraftSelections() { groupDraftSelections = [] }
    func closeNewChat() { showNewChatSheet = false }
    func createGroupFromDraft() {}
    func finishNewChatSheetDismissal() {}
    func isGroupSelected(_ result: RemoteSearchResult) -> Bool { groupDraftSelections.contains(result) }
    func openNewChat() { showNewChatSheet = true }
    func searchNewChatRecipients(_ query: String) {
        newChatSearchQuery = query
        guard let api, !query.trimmingCharacters(in: .whitespaces).isEmpty else {
            newChatSearchResults = []
            return
        }
        Task {
            if let res = try? await api.search(query: query) {
                newChatSearchResults = (res.threads ?? []).enumerated().map { idx, t in
                    RemoteSearchResult(index: idx, title: t.title, avatarURL: TelegramMediaLoader.normalizedURLString(t.avatarUrl), nativeThreadID: t.id, nativeUserID: t.type == "dm" ? t.id : nil)
                }
                newChatSearchHasCompleted = true
            }
        }
    }
    func openDirectChat(userID: String, name: String, avatarURL: String?) {
        let cleanID = userID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanID.isEmpty else { return }
        if let existing = threads.first(where: { $0.id == cleanID }) ?? rawThreadsByID[cleanID]?.conversation {
            selectThread(existing)
            return
        }
        let thread = Conversation(
            id: cleanID,
            href: "telegram://chat/\(cleanID)",
            title: name.isEmpty ? cleanID : name,
            snippet: "",
            timestampText: "",
            avatarURL: avatarURL
        )
        threads.insert(thread, at: 0)
        selectThread(thread)
    }

    func selectNewChatRecipient(_ result: RemoteSearchResult) {
        if let tid = result.nativeThreadID, let thread = rawThreadsByID[tid] { selectThread(thread.conversation) }
        showNewChatSheet = false
    }
    func selectRemoteSearchResult(_ result: RemoteSearchResult) {
        if let tid = result.nativeThreadID, let thread = rawThreadsByID[tid] {
            selectThread(thread.conversation)
            return
        }
        if let tid = result.nativeThreadID, !tid.isEmpty {
            let fallback = threads.first(where: { $0.id == tid }) ?? Conversation(
                id: tid,
                href: "telegram://chat/\(tid)",
                title: result.title.isEmpty ? tid : result.title,
                snippet: "",
                timestampText: "",
                avatarURL: result.avatarURL
            )
            selectThread(fallback)
            return
        }
        if let uid = result.nativeUserID, !uid.isEmpty {
            openDirectChat(userID: uid, name: result.title, avatarURL: result.avatarURL)
        }
    }
    func quickSwitchSearch(_ query: String) async -> [RemoteSearchResult] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, let api else { return [] }
        guard let res = try? await api.search(query: q) else { return [] }
        for t in res.threads ?? [] { rawThreadsByID[t.id] = t }
        return (res.threads ?? []).enumerated().map { idx, t in
            RemoteSearchResult(index: idx, title: t.title, avatarURL: TelegramMediaLoader.normalizedURLString(t.avatarUrl), nativeThreadID: t.id, nativeUserID: t.type == "dm" ? t.id : nil)
        }
    }
    func toggleNewChatGroupSelection(_ result: RemoteSearchResult) {
        if let idx = groupDraftSelections.firstIndex(of: result) {
            groupDraftSelections.remove(at: idx)
        } else {
            groupDraftSelections.append(result)
        }
    }
    func triggerRemoteSearch() {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let api, !q.isEmpty else {
            remoteSearchResults = []
            return
        }
        isSearchingRemote = true
        Task {
            defer { isSearchingRemote = false }
            if let res = try? await api.search(query: q) {
                for t in res.threads ?? [] { rawThreadsByID[t.id] = t }
                remoteSearchResults = (res.threads ?? []).enumerated().map { idx, t in
                    RemoteSearchResult(index: idx, title: t.title, avatarURL: TelegramMediaLoader.normalizedURLString(t.avatarUrl), nativeThreadID: t.id, nativeUserID: t.type == "dm" ? t.id : nil)
                }
            }
        }
    }
}
