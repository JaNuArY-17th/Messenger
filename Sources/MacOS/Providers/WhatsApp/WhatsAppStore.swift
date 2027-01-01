import AppKit
import Foundation
import Observation
import UniformTypeIdentifiers

@MainActor @Observable
final class WhatsAppStore: MessagingSession {
    static let maxRawMediaBytes = 18 * 1024 * 1024
    static let maxCachedRawMessages = 1500

    @ObservationIgnored let process = BackendProcess(provider: .whatsapp)
    @ObservationIgnored var eventTask: Task<Void, Never>?
    @ObservationIgnored var typingTask: Task<Void, Never>?
    @ObservationIgnored var initialSyncTask: Task<Void, Never>?
    @ObservationIgnored var sessionEpoch: UInt64 = 0
    @ObservationIgnored var inboxRequestID: UInt64 = 0
    @ObservationIgnored var messageRequestIDs: [String: UInt64] = [:]
    @ObservationIgnored var newChatSearchRequestID: UInt64 = 0
    @ObservationIgnored var remoteSearchRequestID: UInt64 = 0
    @ObservationIgnored var openedAttachmentTempURLs: [URL] = []
    @ObservationIgnored private var rawMessageOrder: [String] = []
    @ObservationIgnored var inboxCursor: String?
    @ObservationIgnored var messageBeforeIDs: [String: String] = [:]
    @ObservationIgnored var messageBeforeTimestamps: [String: Int64] = [:]
    @ObservationIgnored var onDemandRequestedAt: [String: Date] = [:]
    @ObservationIgnored var rawThreadsByID: [String: WhatsAppThread] = [:]
    @ObservationIgnored var rawMessagesByID: [String: WhatsAppMessage] = [:]
    @ObservationIgnored var drafts: [String: String] = [:]
    @ObservationIgnored var messageCache: [String: [Message]] = [:]
    @ObservationIgnored var messageGroupingCache: [String: [String: MessageGroupInfo]] = [:]
    @ObservationIgnored var pinnedSet: Set<String> = []

    // Account & Auth state
    var account: String?
    var jid: String?
    var lid: String?
    var phone: String?
    var pushName: String?
    var profile: MessagingProfile?
    var authState: AuthState = .loading
    var authStep: String = "idle"
    var qrCode: String?
    var pairCode: String?
    var authExpiresAt: Int64?
    var historySync: WhatsAppHistorySync?
    var authError: String?
    var isAuthBusy: Bool = false
    var recoveryState: SessionConnectionState = .offline

    var latestRevision: Int = 0
    var showRestoreSheet: Bool = false

    // Inbox state
    var threads: [Conversation] = []
    var labels: [WhatsAppLabel] = []
    var selectedLabelID: String?
    var selectedInboxFilter: WhatsAppInboxFilter = .all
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
        threads.filter {
            (!showUnreadOnly || $0.isUnread) &&
            (searchQuery.isEmpty || $0.title.localizedCaseInsensitiveContains(searchQuery) || $0.snippet.localizedCaseInsensitiveContains(searchQuery))
        }
    }

    // Active conversation state
    var selectedThreadID: String?
    var activeHeader: ActiveThreadHeader?
    var activeThread: Conversation? { threads.first { $0.id == selectedThreadID } }
    var activeWhatsAppThread: WhatsAppThread? { selectedThreadID.flatMap { rawThreadsByID[$0] } }
    var activeThreadIsGroup: Bool { activeWhatsAppThread?.effectiveIsGroup ?? false }
    var activeMessages: [Message] { renderedMessages }
    var renderedMessages: [Message] { selectedThreadID.flatMap { messageCache[$0] } ?? [] }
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
    var canCreatePollInActiveThread: Bool {
        guard let thread = activeWhatsAppThread else { return false }
        return !thread.effectiveIsBroadcast && !thread.effectiveIsNewsletter
    }
    var composerFocusTrigger: Int = 0
    var currentDraft: String = "" {
        didSet {
            if let tid = selectedThreadID { drafts[tid] = currentDraft }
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

    // WhatsApp-unique state
    var sendViewOnce: Bool = false
    var activeEphemeralSeconds: Int = 0
    var defaultEphemeralSeconds: Int = 0
    var communities: [WhatsAppCommunity] = []
    var communitySubgroupsByID: [String: [WhatsAppCommunitySubgroup]] = [:]
    var newsletters: [WhatsAppNewsletter] = []
    var newsletterMessagesByID: [String: [WhatsAppMessage]] = [:]
    var statusUpdates: [WhatsAppStatusUpdate] = []
    var broadcasts: [WhatsAppThread] = []
    var starredMessages: [WhatsAppMessage] = []
    var activeInviteLink: String?
    var activeJoinRequests: [WhatsAppJoinRequest] = []
    var activeGroupSettings: WhatsAppGroupSettings?
    var receiptsByMessageID: [String: [WhatsAppMessageReceipt]] = [:]
    var revealedViewOnceURLByMessageID: [String: String] = [:]
    var unavailableViewOnceMessageIDs: Set<String> = []
    var privacySettings: WhatsAppPrivacySettings = WhatsAppPrivacySettings()
    var blocklist: [String] = []
    var numberLookupResults: [WhatsAppNumberCheckResult] = []
    var linkedDevices: [WhatsAppDevice] = []
    var resolvedIdentityCache: [String: WhatsAppResolvedIdentity] = [:]
    var featureErrorMessage: String?
    var featureNoticeMessage: String?

    // Media & Search state
    var gifCatalog: [RecentGIF] = []
    var gifCatalogErrorMessage: String?
    var isLoadingGifs: Bool = false
    var stickerCatalog: [StickerItem] = []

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

    var api: WhatsAppAPI? {
        process.socketPath.map { WhatsAppAPI(path: $0, account: account) }
    }

    // MARK: - Lifecycle & Auth

    var selfIdentities: Set<String> {
        var ids = Set<String>()
        for candidate in [jid, lid, phone, account] {
            if let value = candidate?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
                ids.insert(value.lowercased())
                let user = WhatsAppFormatting.canonicalUserPart(value)
                if !user.isEmpty { ids.insert(user) }
            }
        }
        return ids
    }

    func start() async {
        authState = .loading
        recoveryState = .reconnecting
        WhatsAppMessageMetaStore.shared.attach(store: self)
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
        initialSyncTask?.cancel()
        initialSyncTask = nil
        WhatsAppMediaLoader.shared.clearSession(socketPath: process.socketPath)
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

    func apply(status: WhatsAppStatus) {
        let wasReady = (authState == .ready)
        let previousAccount = account
        // Polling an unfinished login is not an account reset. Resetting here
        // on every poll clears the QR and invalidates the session epoch.
        if !status.authenticated && (wasReady || previousAccount != nil) {
            resetSessionState(error: status.error)
        }
        authStep = status.authStep
        let expirySeconds = authExpiresAt.map { $0 > 10_000_000_000 ? $0 / 1000 : $0 }
        let keepCurrentQR = status.authStep == "awaiting_qr"
            && (status.qrCode ?? "").isEmpty
            && !(qrCode ?? "").isEmpty
            && (expirySeconds ?? 0) > Int64(Date().timeIntervalSince1970)
        if !keepCurrentQR {
            qrCode = status.qrCode.flatMap { $0.isEmpty ? nil : $0 }
            authExpiresAt = status.expiresAt
        }
        pairCode = status.pairCode
        historySync = status.historySync
        authError = status.error
        latestRevision = Int(status.revision)
        jid = status.jid
        lid = status.lid
        phone = status.phone
        pushName = status.pushName

        if status.authenticated {
            account = status.accountId
            process.setActiveAccountID(status.accountId)
            if let socketPath = process.socketPath {
                WhatsAppMediaLoader.shared.registerSession(socketPath: socketPath, accountID: status.accountId)
            }
            WhatsAppMessageMetaStore.shared.attach(store: self)
            profile = status.profile
            authState = .ready
            recoveryState = status.connected ? .online : .reconnecting
            historyConnectionStatus = status.connected ? "connected" : "connecting"
            startPollingIfNeeded()
            if !wasReady || previousAccount != status.accountId {
                initialSyncTask?.cancel()
                initialSyncTask = Task { [weak self] in
                    guard let self else { return }
                    defer { self.initialSyncTask = nil }
                    await self.refreshLabels()
                    await self.refreshInbox()
                    await self.refreshDefaultDisappearing()
                }
            }
        } else {
            authState = .needsAuth(Self.authPrompt(error: status.error))
            recoveryState = .offline
            historyConnectionStatus = "disconnected"
        }
    }

    func resetSessionState(error: String? = nil) {
        sessionEpoch &+= 1
        messageRequestIDs = [:]
        eventTask?.cancel()
        eventTask = nil
        typingTask?.cancel()
        typingTask = nil
        initialSyncTask?.cancel()
        initialSyncTask = nil
        for tempURL in openedAttachmentTempURLs {
            try? FileManager.default.removeItem(at: tempURL)
        }
        openedAttachmentTempURLs.removeAll()
        account = nil
        jid = nil
        lid = nil
        phone = nil
        pushName = nil
        profile = nil
        threads = []
        labels = []
        selectedLabelID = nil
        selectedInboxFilter = .all
        selectedFolder = .chats
        showUnreadOnly = false
        hasMoreThreads = false
        isLoadingMoreThreads = false
        isLoadingThreads = false
        isThreadActionRunning = false
        threadActionErrorMessage = nil
        unreadTotalCount = 0
        inboxCursor = nil
        messageBeforeIDs = [:]
        messageBeforeTimestamps = [:]
        onDemandRequestedAt = [:]
        rawThreadsByID = [:]
        rawMessagesByID = [:]
        rawMessageOrder = []
        drafts = [:]
        messageCache = [:]
        messageGroupingCache = [:]
        pinnedSet = []
        selectedThreadID = nil
        activeHeader = nil
        incomingSendersByThread = [:]
        inspectingReactionsForMessage = nil
        isLoadingOlderMessages = false
        isLoadingReactionDetails = false
        isOtherTyping = false
        isThreadParticipantsLoading = false
        participantActionErrorMessage = nil
        participantSearchQuery = ""
        participantSearchResults = []
        previewImageURL = nil
        reactionDetails = []
        showThreadInfo = false
        threadLoadState = .idle
        threadParticipants = []
        historyHasMoreBefore = nil
        historyLoadNeedsRetry = false
        hasMoreCachedHistory = false
        historyAvailability = ""
        currentDraft = ""
        editingMessageID = nil
        fileSendErrorMessage = nil
        forwardingMessage = nil
        pastedImages = []
        pendingUnsendMessage = nil
        pollSendErrorMessage = nil
        preparingReply = false
        replyFailed = false
        replyFailureMessage = nil
        replyingToMessage = nil
        uncertainSends = []
        sendViewOnce = false
        activeEphemeralSeconds = 0
        defaultEphemeralSeconds = 0
        communities = []
        communitySubgroupsByID = [:]
        newsletters = []
        newsletterMessagesByID = [:]
        statusUpdates = []
        broadcasts = []
        starredMessages = []
        activeInviteLink = nil
        activeJoinRequests = []
        activeGroupSettings = nil
        receiptsByMessageID = [:]
        revealedViewOnceURLByMessageID = [:]
        unavailableViewOnceMessageIDs = []
        privacySettings = WhatsAppPrivacySettings()
        blocklist = []
        numberLookupResults = []
        linkedDevices = []
        resolvedIdentityCache = [:]
        featureErrorMessage = nil
        featureNoticeMessage = nil
        remoteSearchResults = []
        newChatSearchResults = []
        groupDraftSelections = []
        searchQuery = ""
        newChatSearchQuery = ""
        showNewChatSheet = false
        authStep = "idle"
        qrCode = nil
        pairCode = nil
        authExpiresAt = nil
        historySync = nil
        authError = error
        latestRevision = 0
        authState = .needsAuth(Self.authPrompt(error: error))
        recoveryState = .offline
        historyConnectionStatus = "disconnected"
        process.setActiveAccountID(nil)
        WhatsAppMediaLoader.shared.clearSession(socketPath: process.socketPath)
        WhatsAppMessageMetaStore.shared.clear()
    }

    private static func authPrompt(error: String?) -> AuthPromptInfo {
        AuthPromptInfo(
            stage: "whatsapp",
            title: "Link WhatsApp",
            message: "Scan a QR code or enter an 8-digit code on your phone.",
            errorMessage: error,
            continueAsName: nil,
            requiresCodeInput: false,
            canSwitchAccount: true
        )
    }

    func startQRAuth() async {
        guard let api else { return }
        isAuthBusy = true
        authError = nil
        qrCode = nil
        authExpiresAt = nil
        pairCode = nil
        defer { isAuthBusy = false }
        do {
            let res = try await api.startQRAuth()
            guard !Task.isCancelled else { return }
            qrCode = res.qrCode
            authExpiresAt = res.expiresAt
            authStep = res.status ?? "awaiting_qr"
        } catch {
            guard !Task.isCancelled else { return }
            authStep = "idle"
            authError = error.localizedDescription
        }
    }

    func pollQRAuth() async {
        guard let api else { return }
        do {
            let status = try await api.pollQRAuth()
            guard !Task.isCancelled else { return }
            apply(status: status)
        } catch {
            guard !Task.isCancelled else { return }
            authError = error.localizedDescription
        }
    }

    func startPairPhone(phone rawPhone: String, showPushNotification: Bool = true) async {
        let cleaned = rawPhone.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else {
            authError = WhatsAppError.invalidPhoneNumber.errorDescription
            return
        }
        guard let api else { return }
        isAuthBusy = true
        authError = nil
        qrCode = nil
        defer { isAuthBusy = false }
        do {
            let res = try await api.pairPhone(phone: cleaned, showPushNotification: showPushNotification)
            pairCode = res.pairCode
            authExpiresAt = res.expiresAt
            authStep = res.status ?? "awaiting_pair_code"
        } catch {
            authError = error.localizedDescription
        }
    }

    func cancelAuth() async {
        guard let api else { return }
        do {
            let res = try await api.cancelAuth()
            authStep = res.status
            qrCode = nil
            pairCode = nil
            authExpiresAt = nil
        } catch {
            authError = error.localizedDescription
        }
    }

    func refreshSyncStatus() async {
        guard let api, account != nil else { return }
        if let sync = try? await api.syncStatus() {
            historySync = sync
        }
    }

    static let onDemandCooldownSeconds: TimeInterval = 20

    func requestOlderHistory(threadId: String? = nil, count: Int = 50, automatic: Bool = false) async {
        guard let api, let tid = threadId ?? selectedThreadID else { return }
        if automatic {
            guard historyConnectionStatus == "connected" else { return }
            if let last = onDemandRequestedAt[tid], Date().timeIntervalSince(last) < Self.onDemandCooldownSeconds {
                return
            }
        }
        let oldest = (messageCache[tid] ?? []).first
        let rawOldest = oldest.flatMap { rawMessagesByID[$0.id] }
        let threadAnchor = rawThreadsByID[tid]
        let anchorID = rawOldest?.id ?? oldest?.id ?? threadAnchor?.lastMessageId
        let anchorTS = rawOldest?.timestamp ?? threadAnchor?.lastMessageTimestamp
        let anchorFromMe = rawOldest?.isOutgoing ?? threadAnchor?.lastMessageFromMe ?? false
        if anchorID == nil && !automatic {
            // Backend will fall back to SQLCipher anchor if present.
        }
        onDemandRequestedAt[tid] = Date()
        do {
            try await api.requestOlderHistory(
                threadId: tid,
                oldestMessageId: anchorID,
                oldestMessageTimestamp: anchorTS,
                fromMe: anchorFromMe,
                count: count
            )
            await refreshSyncStatus()
            if !automatic {
                featureNoticeMessage = "Requested older history from your primary phone."
            }
        } catch {
            if !automatic {
                featureErrorMessage = error.localizedDescription
            }
        }
    }

    private func startPollingIfNeeded() {
        guard eventTask == nil else { return }
        let epoch = sessionEpoch
        eventTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3))
                guard let self, !Task.isCancelled, self.sessionEpoch == epoch,
                      let api = self.api, self.account != nil else { continue }
                if self.historySync?.isActive == true {
                    await self.refreshSyncStatus()
                }
                if let rev = try? await api.revision() {
                    if self.recoveryState == .offline || self.recoveryState == .reconnecting {
                        if let status = try? await api.status() {
                            self.recoveryState = status.connected ? .online : .reconnecting
                        }
                    }
                    if Int(rev) != self.latestRevision {
                        let inboxOK = await self.performRefreshInbox(loadMore: false, updateRevision: false)
                        var messagesOK = true
                        if let tid = self.selectedThreadID {
                            messagesOK = await self.performLoadMessages(threadId: tid, reset: true)
                            if self.activeThreadIsGroup && !self.threadParticipants.isEmpty {
                                self.loadThreadParticipants()
                            }
                        }
                        if inboxOK && messagesOK && self.sessionEpoch == epoch && !Task.isCancelled {
                            self.latestRevision = Int(rev)
                        }
                    }
                } else if self.recoveryState == .online {
                    self.recoveryState = .reconnecting
                }
            }
        }
    }

    func signOut() {
        let currentAPI = api
        resetSessionState(error: nil)
        Task { try? await currentAPI?.logout() }
    }

    func forceSync() {
        if recoveryState != .offline {
            recoveryState = .syncing
        }
        Task {
            await refreshSyncStatus()
            await refreshLabels()
            await refreshInbox()
            if let tid = selectedThreadID {
                await loadMessages(threadId: tid, reset: true)
            }
            if let api, let status = try? await api.status() {
                recoveryState = status.connected ? .online : .reconnecting
            } else if recoveryState == .syncing {
                recoveryState = .offline
            }
        }
    }

    func openRestoreMessagesSheet() {}

    // MARK: - Inbox, Filters, Labels

    func selectInboxFilter(_ filter: WhatsAppInboxFilter) {
        selectedInboxFilter = filter
        showUnreadOnly = (filter == .unread)
        Task {
            switch filter {
            case .communities:
                await refreshCommunities()
            case .newsletters:
                await refreshNewsletters()
            case .broadcasts:
                await refreshBroadcasts()
            case .status:
                await refreshStatusUpdates()
            case .starred:
                await refreshStarred()
            case .all, .unread:
                await refreshInbox()
            }
        }
    }

    func selectLabelFilter(_ labelID: String?) {
        selectedLabelID = labelID
        Task { await refreshInbox() }
    }

    func refreshLabels() async {
        guard let api, account != nil else { return }
        if let list = try? await api.labels() {
            labels = list
        }
    }

    func toggleLabel(threadId: String, labelId: String) async {
        guard let api else { return }
        let currentlyLabeled = rawThreadsByID[threadId]?.labelIds?.contains(labelId) ?? false
        do {
            try await api.setLabel(threadId: threadId, labelId: labelId, labeled: !currentlyLabeled)
            await refreshInbox()
        } catch {
            featureErrorMessage = error.localizedDescription
        }
    }

    func refreshInbox(loadMore: Bool = false) async {
        _ = await performRefreshInbox(loadMore: loadMore, updateRevision: true)
    }

    private func performRefreshInbox(loadMore: Bool, updateRevision: Bool) async -> Bool {
        guard let api, account != nil else { return false }
        if loadMore {
            guard hasMoreThreads, !isLoadingMoreThreads else { return false }
            isLoadingMoreThreads = true
        } else {
            isLoadingThreads = true
        }
        let epoch = sessionEpoch
        let accountSnapshot = account
        let filterParam = selectedFolder == .archive ? "archived" : (selectedInboxFilter.backendFilter ?? "all")
        let labelSnapshot = selectedLabelID
        let cursorSnapshot = loadMore ? inboxCursor : nil
        inboxRequestID &+= 1
        let requestID = inboxRequestID
        defer {
            if sessionEpoch == epoch && inboxRequestID == requestID {
                isLoadingThreads = false
                isLoadingMoreThreads = false
            }
        }
        do {
            let page = try await api.inbox(
                filter: filterParam,
                labelId: labelSnapshot,
                limit: 50,
                cursor: cursorSnapshot
            )
            guard !Task.isCancelled,
                  epoch == sessionEpoch,
                  account == accountSnapshot,
                  inboxRequestID == requestID else {
                return false
            }
            if let l = page.labels, !l.isEmpty { labels = l }
            if updateRevision, let rev = page.revision { latestRevision = Int(rev) }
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
            return true
        } catch {
            if epoch == sessionEpoch && inboxRequestID == requestID {
                threadActionErrorMessage = error.localizedDescription
            }
            return false
        }
    }

    func loadMoreNativeThreads() { Task { await refreshInbox(loadMore: true) } }
    func acceptActiveMessageRequest() {}
    func archiveActiveThread() {
        guard let tid = selectedThreadID, let api else { return }
        let nextArchived = !(rawThreadsByID[tid]?.isArchived ?? false)
        Task {
            try? await api.archive(threadId: tid, archived: nextArchived)
            if nextArchived && selectedThreadID == tid {
                selectedThreadID = nil
                activeHeader = nil
            }
            await refreshInbox()
        }
    }
    func hasUncertainSend(threadID: String) -> Bool { false }
    func isKnownDirectThread(_ id: String) -> Bool { rawThreadsByID[id]?.isDirect ?? false }
    func isThreadBlockedLocally(_ id: String) -> Bool {
        guard let target = rawThreadsByID[id]?.resolvedJID else { return false }
        return blocklist.contains(target)
    }

    func performSidebarAction(_ action: SidebarAction, threadID: String) {
        guard let api else { return }
        Task {
            switch action {
            case .read:
                try? await api.markRead(threadId: threadID)
            case .mute(let muted):
                do { try await api.mute(threadId: threadID, muted: muted) }
                catch { threadActionErrorMessage = error.localizedDescription }
            case .archive:
                let nextArchived = !(rawThreadsByID[threadID]?.isArchived ?? false)
                try? await api.archive(threadId: threadID, archived: nextArchived)
                if nextArchived && selectedThreadID == threadID {
                    selectedThreadID = nil
                    activeHeader = nil
                }
            case .delete:
                try? await api.deleteThread(threadId: threadID)
                rawThreadsByID.removeValue(forKey: threadID)
                messageCache.removeValue(forKey: threadID)
                messageGroupingCache.removeValue(forKey: threadID)
                messageBeforeIDs.removeValue(forKey: threadID)
                messageBeforeTimestamps.removeValue(forKey: threadID)
                messageRequestIDs.removeValue(forKey: threadID)
                drafts.removeValue(forKey: threadID)
                pinnedSet.remove(threadID)
                if selectedThreadID == threadID {
                    selectedThreadID = nil
                    activeHeader = nil
                    currentDraft = ""
                    replyingToMessage = nil
                    editingMessageID = nil
                    sendViewOnce = false
                }
            case .block(let blocked):
                let target = rawThreadsByID[threadID]?.resolvedJID ?? threadID
                try? await api.updateBlocklist(jid: target, action: blocked ? "block" : "unblock")
                await refreshBlocklist()
            case .profile:
                if let info = try? await api.profile(threadId: threadID) {
                    activeHeader = ActiveThreadHeader(
                        threadId: info.id,
                        href: "whatsapp://chat/\(info.id)",
                        title: info.resolvedName,
                        avatarURL: info.avatarUrl
                    )
                }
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

    func setUnreadFilter(_ enabled: Bool) {
        showUnreadOnly = enabled
        selectedInboxFilter = enabled ? .unread : .all
    }

    func switchFolder(_ folder: InboxFolder) {
        selectedFolder = folder
        selectedLabelID = nil
        Task { await refreshInbox() }
    }

    // MARK: - Conversation & Messages

    func selectThread(_ thread: Conversation) {
        selectedThreadID = thread.id
        currentDraft = drafts[thread.id] ?? ""
        activeEphemeralSeconds = rawThreadsByID[thread.id]?.ephemeralSeconds ?? 0
        if let raw = rawThreadsByID[thread.id] {
            activeGroupSettings = WhatsAppGroupSettings(
                announce: raw.isAnnounce,
                locked: raw.isLocked,
                joinApproval: raw.isJoinApproval,
                memberAddMode: raw.memberAddMode
            )
        } else {
            activeGroupSettings = nil
        }
        activeInviteLink = nil
        activeJoinRequests = []
        activeHeader = ActiveThreadHeader(threadId: thread.id, href: thread.href, title: thread.title, avatarURL: thread.avatarURL)
        threadLoadState = .loading(threadID: thread.id)
        let epoch = sessionEpoch
        Task {
            await loadMessages(threadId: thread.id, reset: true)
            guard epoch == sessionEpoch, selectedThreadID == thread.id else { return }
            if (historyHasMoreBefore == false || (messageCache[thread.id] ?? []).isEmpty) && (messageCache[thread.id] ?? []).count <= 5 {
                await requestOlderHistory(threadId: thread.id, count: 50, automatic: true)
            }
            if (thread.avatarURL ?? "").isEmpty, let api, let info = try? await api.profile(threadId: thread.id) {
                guard epoch == sessionEpoch else { return }
                if let url = info.avatarUrl, !url.isEmpty {
                    if let existing = rawThreadsByID[thread.id] {
                        let updated = existing.conversation
                        if selectedThreadID == thread.id {
                            activeHeader = ActiveThreadHeader(
                                threadId: updated.id,
                                href: updated.href,
                                title: activeHeader?.title ?? updated.title,
                                avatarURL: url
                            )
                        }
                    } else if selectedThreadID == thread.id {
                        activeHeader = ActiveThreadHeader(
                            threadId: thread.id,
                            href: thread.href,
                            title: activeHeader?.title ?? info.resolvedName,
                            avatarURL: url
                        )
                    }
                    await refreshInbox()
                }
            }
            try? await api?.markRead(threadId: thread.id)
        }
    }

    func updateMessageCache(_ messages: [Message], for threadId: String) {
        let sectioned = WhatsAppMessage.withDaySections(messages)
        messageCache[threadId] = sectioned
        messageGroupingCache[threadId] = MessageGrouping.indexByMessageID(for: sectioned)
    }

    func recordRawMessages(_ messages: [WhatsAppMessage]) {
        for m in messages {
            let isNew = (rawMessagesByID[m.id] == nil)
            rawMessagesByID[m.id] = m
            if isNew {
                rawMessageOrder.append(m.id)
            }
        }
        let excess = rawMessagesByID.count - Self.maxCachedRawMessages
        guard excess > 0 else { return }
        var removed = 0
        var idx = 0
        while removed < excess && idx < rawMessageOrder.count {
            let id = rawMessageOrder[idx]
            idx += 1
            if rawMessagesByID.removeValue(forKey: id) != nil {
                removed += 1
            }
        }
        if idx > 0 {
            rawMessageOrder.removeFirst(idx)
        }
    }

    func applyMessagesPage(_ page: WhatsAppMessagePage, threadId: String, reset: Bool) {
        recordRawMessages(page.messages)
        WhatsAppMessageMetaStore.shared.update(messages: page.messages)
        let mapped = WhatsAppMessage.mapMessages(
            page.messages,
            selfIdentities: selfIdentities,
            revealedURLs: revealedViewOnceURLByMessageID
        )
        let existing = messageCache[threadId] ?? []
        let merged: [Message]
        var resetWithoutOverlap = false
        if reset {
            if existing.isEmpty {
                merged = mapped
            } else {
                let existingIDs = Set(existing.map(\.id))
                let hasOverlap = mapped.contains { existingIDs.contains($0.id) }
                if hasOverlap {
                    merged = MessageReconciler.mergeMessageWindow(existing: existing, incoming: mapped)
                } else {
                    merged = MessageReconciler.reconcileMessages(existing: existing, incoming: mapped)
                    resetWithoutOverlap = true
                }
            }
        } else {
            merged = MessageReconciler.prependOlderPage(mapped, to: existing)
        }
        updateMessageCache(merged, for: threadId)
        if (!reset || messageBeforeIDs[threadId] == nil || resetWithoutOverlap), let oldest = page.messages.first {
            messageBeforeIDs[threadId] = oldest.id
            messageBeforeTimestamps[threadId] = oldest.timestamp
        } else if resetWithoutOverlap, page.messages.isEmpty {
            messageBeforeIDs.removeValue(forKey: threadId)
            messageBeforeTimestamps.removeValue(forKey: threadId)
        }
        guard selectedThreadID == threadId else { return }
        if !reset || historyHasMoreBefore == nil || resetWithoutOverlap {
            let localHasMore = page.hasMore ?? false
            let recentlyRequestedOnDemand = onDemandRequestedAt[threadId].map { Date().timeIntervalSince($0) < Self.onDemandCooldownSeconds } ?? false
            let canFetchFromPhone = historyConnectionStatus == "connected" && !recentlyRequestedOnDemand && merged.count <= 5
            historyHasMoreBefore = (localHasMore || canFetchFromPhone) ? true : false
        }
        threadLoadState = .idle
    }

    func loadMessages(threadId: String, reset: Bool) async {
        _ = await performLoadMessages(threadId: threadId, reset: reset)
    }

    private func performLoadMessages(threadId: String, reset: Bool) async -> Bool {
        guard let api, account != nil else { return false }
        let epoch = sessionEpoch
        let accountSnapshot = account
        let nextReqID = (messageRequestIDs[threadId] ?? 0) &+ 1
        messageRequestIDs[threadId] = nextReqID
        if !reset { isLoadingOlderMessages = true }
        defer {
            if sessionEpoch == epoch && messageRequestIDs[threadId] == nextReqID && selectedThreadID == threadId {
                isLoadingOlderMessages = false
            }
        }
        do {
            // Send only `beforeId` for cursor-based older-message pagination.
            let beforeId = reset ? nil : messageBeforeIDs[threadId]
            let page = try await api.messages(threadId: threadId, limit: 50, beforeId: beforeId, beforeTs: nil)
            guard !Task.isCancelled,
                  epoch == sessionEpoch,
                  account == accountSnapshot,
                  messageRequestIDs[threadId] == nextReqID else {
                return false
            }
            applyMessagesPage(page, threadId: threadId, reset: reset)
            return true
        } catch {
            guard epoch == sessionEpoch,
                  account == accountSnapshot,
                  messageRequestIDs[threadId] == nextReqID,
                  selectedThreadID == threadId else {
                return false
            }
            if (messageCache[threadId] ?? []).isEmpty {
                threadLoadState = .emptyTimeout(threadID: threadId)
            } else {
                threadLoadState = .idle
            }
            return false
        }
    }

    func loadOlderMessages() {
        guard let tid = selectedThreadID, !isLoadingOlderMessages else { return }
        Task { await loadMessages(threadId: tid, reset: false) }
    }

    func loadOlderPage(for threadID: String) async -> Bool {
        await loadMessages(threadId: threadID, reset: false)
        if historyHasMoreBefore == false && historyConnectionStatus == "connected" {
            let beforeCount = (messageCache[threadID] ?? []).count
            await requestOlderHistory(threadId: threadID, count: 50, automatic: true)
            if beforeCount == (messageCache[threadID] ?? []).count && (historySync?.phase == "on_demand") {
                return false
            }
        }
        return historyHasMoreBefore ?? false
    }

    func sharedPage(thread: String, before: SharedCursor) async throws -> SharedPage {
        SharedPage([], more: false, token: nil, restore: false)
    }

    func addThreadParticipant(_ contactID: String) {
        guard let tid = selectedThreadID, let api else { return }
        Task {
            try? await api.updateParticipants(groupId: tid, participants: [contactID], action: "add")
            loadThreadParticipants()
        }
    }

    func closeReactionDetails() { inspectingReactionsForMessage = nil; reactionDetails = [] }
    func indexForVisibleMessage(_ id: String) -> Int? { renderedMessages.firstIndex { $0.id == id } }

    func loadThreadParticipants() {
        guard let tid = selectedThreadID, let api else { return }
        let epoch = sessionEpoch
        let selfIDs = selfIdentities
        isThreadParticipantsLoading = true
        Task {
            defer {
                if sessionEpoch == epoch && selectedThreadID == tid {
                    isThreadParticipantsLoading = false
                }
            }
            let members = (try? await api.members(threadId: tid)) ?? []
            guard sessionEpoch == epoch && selectedThreadID == tid else { return }
            threadParticipants = members.map { $0.participant(selfIdentities: selfIDs) }
        }
    }

    func messageGroupingInfo(for messageID: String) -> MessageGroupInfo {
        if let tid = selectedThreadID {
            if messageGroupingCache[tid] == nil {
                messageGroupingCache[tid] = MessageGrouping.indexByMessageID(for: renderedMessages)
            }
            if let info = messageGroupingCache[tid]?[messageID] {
                return info
            }
        }
        return MessageGroupInfo(
            position: .single,
            samePrev: false,
            sameNext: false,
            isThreadFinal: renderedMessages.last?.id == messageID
        )
    }

    func openReactionDetails(for message: Message) { inspectingReactionsForMessage = message }

    func react(to message: Message, emoji: String) {
        guard let tid = selectedThreadID, let api else { return }
        Task {
            try? await api.react(threadId: tid, messageId: message.id, emoji: emoji)
            await loadMessages(threadId: tid, reset: true)
        }
    }

    func readHistory() {
        guard let tid = selectedThreadID, let api else { return }
        Task { try? await api.markRead(threadId: tid) }
    }

    func markVoiceNotePlayed(threadId: String, messageId: String) async {
        guard let api else { return }
        try? await api.markRead(threadId: threadId, messageIds: [messageId], played: true)
    }

    func refreshProfileAvatar() {
        guard let api, account != nil else { return }
        var jids: [String] = []
        if let jid, !jid.isEmpty { jids.append(jid) }
        if let tid = selectedThreadID, !tid.isEmpty { jids.append(tid) }
        Task {
            try? await api.refreshAvatars(jids: jids)
            await refreshStatus()
            await refreshInbox()
        }
    }

    func removeThreadParticipant(_ contactID: String) {
        guard let tid = selectedThreadID, let api else { return }
        Task {
            try? await api.updateParticipants(groupId: tid, participants: [contactID], action: "remove")
            loadThreadParticipants()
        }
    }

    func renameActiveThread(_ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let tid = selectedThreadID, let api else { return }
        if let existing = activeHeader, existing.threadId == tid {
            activeHeader = ActiveThreadHeader(
                threadId: existing.threadId,
                href: existing.href,
                title: trimmed,
                subtitle: existing.subtitle,
                avatarURL: existing.avatarURL,
                isGroup: existing.isGroup,
                isE2EE: existing.isE2EE,
                customEmoji: existing.customEmoji,
                customEmojiImageURL: existing.customEmojiImageURL,
                theme: existing.theme
            )
        }
        Task {
            try? await api.setGroupTopic(groupId: tid, topic: trimmed)
            await refreshInbox()
        }
    }

    func retryActiveThreadLoad() {
        guard let tid = selectedThreadID else { return }
        Task { await loadMessages(threadId: tid, reset: true) }
    }

    func searchThreadParticipantsToAdd(_ query: String) { participantSearchQuery = query }

    func toggleMuteActiveThread() {
        guard let tid = selectedThreadID else { return }
        performSidebarAction(.mute(!(activeThread?.isMuted ?? false)), threadID: tid)
    }

    func updateThreadParticipantAdmin(_ contactID: String, isAdmin: Bool) {
        guard let tid = selectedThreadID, let api else { return }
        Task {
            try? await api.updateParticipants(groupId: tid, participants: [contactID], action: isAdmin ? "promote" : "demote")
            loadThreadParticipants()
        }
    }

    func updatedPollSelections(for message: Message, toggling option: PollOptionContent) -> [String] {
        guard let rawPoll = rawMessagesByID[message.id]?.poll else {
            return [option.text]
        }
        if !rawPoll.isMultipleChoice {
            return [option.text]
        }
        var current: [String] = []
        let selfIDs = selfIdentities
        for opt in rawPoll.options {
            let voted = rawPoll.optionIsVoted(opt, selfIdentities: selfIDs)
                || (message.poll?.options.first(where: { $0.text == opt.name })?.voted == true)
            if voted && !current.contains(opt.name) {
                current.append(opt.name)
            }
        }
        if let idx = current.firstIndex(of: option.text) {
            current.remove(at: idx)
        } else {
            current.append(option.text)
        }
        return current
    }

    func voteOnPoll(_ message: Message, option: PollOptionContent) {
        guard let tid = selectedThreadID, let api else { return }
        let selected = updatedPollSelections(for: message, toggling: option)
        Task {
            try? await api.votePoll(threadId: tid, messageId: message.id, selectedOptions: selected)
            await loadMessages(threadId: tid, reset: true)
        }
    }

    // MARK: - WhatsApp-Unique Actions

    func toggleStar(threadId: String, messageId: String) async {
        guard let api else { return }
        let next = !(rawMessagesByID[messageId]?.isStarred ?? false)
        do {
            try await api.star(threadId: threadId, messageId: messageId, starred: next)
            await refreshStarred()
            if selectedThreadID == threadId {
                await loadMessages(threadId: threadId, reset: true)
            }
        } catch {
            featureErrorMessage = error.localizedDescription
        }
    }

    func toggleKeepInChat(threadId: String, messageId: String) async {
        guard let api else { return }
        let next = !(rawMessagesByID[messageId]?.isKept ?? false)
        do {
            try await api.keep(threadId: threadId, messageId: messageId, keep: next)
            if selectedThreadID == threadId {
                await loadMessages(threadId: threadId, reset: true)
            }
        } catch {
            featureErrorMessage = error.localizedDescription
        }
    }

    func revealViewOnce(threadId: String, messageId: String) async {
        guard let api else { return }
        do {
            let res = try await api.revealViewOnce(threadId: threadId, messageId: messageId)
            if res.unavailable == true || !res.revealed {
                unavailableViewOnceMessageIDs.insert(messageId)
                WhatsAppMessageMetaStore.shared.markViewOnceUnavailable(messageId: messageId)
                featureErrorMessage = WhatsAppError.viewOnceUnavailable.errorDescription
            } else if let rawURL = res.mediaUrl, !rawURL.isEmpty {
                let normalized = WhatsAppMediaLoader.normalizedURLString(rawURL, threadId: threadId, messageId: messageId)
                revealedViewOnceURLByMessageID[messageId] = normalized
                WhatsAppMessageMetaStore.shared.setRevealedViewOnce(messageId: messageId, url: normalized)
                if let rawMsg = rawMessagesByID[messageId], let cached = messageCache[threadId] {
                    let remapped = cached.map { msg -> Message in
                        guard msg.id == messageId else { return msg }
                        return rawMsg.toMessage(
                            sectionTimestamp: msg.sectionTimestamp,
                            revealedViewOnceURL: normalized,
                            selfIdentities: selfIdentities
                        )
                    }
                    updateMessageCache(remapped, for: threadId)
                }
            }
        } catch {
            unavailableViewOnceMessageIDs.insert(messageId)
            WhatsAppMessageMetaStore.shared.markViewOnceUnavailable(messageId: messageId)
            featureErrorMessage = WhatsAppError.viewOnceUnavailable.errorDescription
        }
    }

    func loadReceipts(threadId: String, messageId: String) async {
        guard let api else { return }
        if let list = try? await api.receipts(threadId: threadId, messageId: messageId) {
            receiptsByMessageID[messageId] = list
        }
    }

    func updateDisappearingTimer(threadId: String, seconds: Int) async {
        guard let api else { return }
        do {
            let res = try await api.setDisappearing(threadId: threadId, seconds: seconds)
            if selectedThreadID == threadId {
                activeEphemeralSeconds = res.seconds
            }
        } catch {
            featureErrorMessage = error.localizedDescription
        }
    }

    func refreshDefaultDisappearing() async {
        guard let api, account != nil else { return }
        if let seconds = try? await api.defaultDisappearing() {
            defaultEphemeralSeconds = seconds
        }
    }

    func updateDefaultDisappearing(seconds: Int) async {
        guard let api else { return }
        do {
            defaultEphemeralSeconds = try await api.setDefaultDisappearing(seconds: seconds)
        } catch {
            featureErrorMessage = error.localizedDescription
        }
    }

    func refreshStarred() async {
        guard let api, account != nil else { return }
        do {
            starredMessages = try await api.starred(limit: 50)
            recordRawMessages(starredMessages)
        } catch {
            featureErrorMessage = error.localizedDescription
        }
    }

    func refreshCommunities() async {
        guard let api, account != nil else { return }
        do {
            communities = try await api.communities()
        } catch {
            featureErrorMessage = error.localizedDescription
        }
    }

    func loadSubgroups(communityId: String) async {
        guard let api else { return }
        if let subs = try? await api.communitySubgroups(communityId: communityId) {
            communitySubgroupsByID[communityId] = subs
        }
    }

    func refreshNewsletters() async {
        guard let api, account != nil else { return }
        do {
            newsletters = try await api.newsletters()
        } catch {
            featureErrorMessage = error.localizedDescription
        }
    }

    func toggleFollowNewsletter(_ newsletter: WhatsAppNewsletter) async {
        guard let api else { return }
        do {
            if newsletter.isFollowing {
                try await api.unfollowNewsletter(id: newsletter.id)
            } else {
                try await api.followNewsletter(id: newsletter.id)
            }
            await refreshNewsletters()
        } catch {
            featureErrorMessage = error.localizedDescription
        }
    }

    func toggleMuteNewsletter(_ newsletter: WhatsAppNewsletter) async {
        guard let api else { return }
        do {
            try await api.muteNewsletter(id: newsletter.id, muted: !(newsletter.muted ?? false))
            await refreshNewsletters()
        } catch {
            featureErrorMessage = error.localizedDescription
        }
    }

    func loadNewsletterMessages(id: String) async {
        guard let api else { return }
        if let list = try? await api.newsletterMessages(id: id) {
            newsletterMessagesByID[id] = list
        }
    }

    func reactNewsletter(newsletterId: String, message: WhatsAppMessage, emoji: String) async {
        guard let api, let serverId = message.serverId else { return }
        do {
            try await api.reactNewsletter(id: newsletterId, messageId: message.id, emoji: emoji, serverId: serverId)
            await loadNewsletterMessages(id: newsletterId)
        } catch {
            featureErrorMessage = error.localizedDescription
        }
    }

    func refreshStatusUpdates() async {
        guard let api, account != nil else { return }
        do {
            statusUpdates = try await api.statusUpdates()
        } catch {
            featureErrorMessage = error.localizedDescription
        }
    }

    func postTextStatus(text: String, backgroundHex: String = "#25D366") async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let api else { return }
        do {
            let posted = try await api.postStatusUpdate(text: trimmed, backgroundHex: backgroundHex)
            statusUpdates.insert(posted, at: 0)
            featureNoticeMessage = "Status posted."
        } catch {
            featureErrorMessage = error.localizedDescription
        }
    }

    func refreshBroadcasts() async {
        guard let api, account != nil else { return }
        do {
            broadcasts = try await api.broadcasts()
        } catch {
            featureErrorMessage = error.localizedDescription
        }
    }

    // Group Admin & Safety Controls

    func loadInviteLink(groupId: String) async {
        guard let api else { return }
        do {
            let res = try await api.inviteLink(groupId: groupId)
            activeInviteLink = res.inviteLink
        } catch {
            featureErrorMessage = error.localizedDescription
        }
    }

    func revokeInviteLink(groupId: String) async {
        guard let api else { return }
        do {
            let res = try await api.revokeInviteLink(groupId: groupId)
            activeInviteLink = res.inviteLink
            featureNoticeMessage = "Invite link reset."
        } catch {
            featureErrorMessage = error.localizedDescription
        }
    }

    func joinGroup(inviteLinkOrCode: String) async {
        let trimmed = inviteLinkOrCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let api else { return }
        do {
            let thread = try await api.joinGroup(inviteLinkOrCode: trimmed)
            rawThreadsByID[thread.id] = thread
            await refreshInbox()
            selectThread(thread.conversation)
        } catch {
            featureErrorMessage = error.localizedDescription
        }
    }

    func loadJoinRequests(groupId: String) async {
        guard let api else { return }
        if let list = try? await api.joinRequests(groupId: groupId) {
            activeJoinRequests = list
        }
    }

    func decideJoinRequest(groupId: String, jid: String, approve: Bool) async {
        guard let api else { return }
        do {
            try await api.decideJoinRequests(groupId: groupId, participants: [jid], action: approve ? "approve" : "reject")
            activeJoinRequests.removeAll { $0.jid == jid }
        } catch {
            featureErrorMessage = error.localizedDescription
        }
    }

    func updateGroupSettings(groupId: String, settings: WhatsAppGroupSettings) async {
        guard let api else { return }
        do {
            try await api.updateGroupSettings(groupId: groupId, settings: settings)
            activeGroupSettings = settings
        } catch {
            featureErrorMessage = error.localizedDescription
        }
    }

    func updateGroupTopic(groupId: String, topic: String) async {
        guard let api else { return }
        do {
            try await api.setGroupTopic(groupId: groupId, topic: topic)
            await refreshInbox()
        } catch {
            featureErrorMessage = error.localizedDescription
        }
    }

    func leaveGroup(groupId: String) async {
        guard let api else { return }
        do {
            try await api.leaveGroup(groupId: groupId)
            if selectedThreadID == groupId { selectedThreadID = nil }
            await refreshInbox()
        } catch {
            featureErrorMessage = error.localizedDescription
        }
    }

    // Privacy, Blocklist, IsOnWhatsApp, Devices, LID

    func refreshPrivacyAndDirectory() async {
        guard let api, account != nil else { return }
        async let p = try? api.privacy()
        async let b = try? api.blocklist()
        async let d = try? api.devices()
        if let privacy = await p { privacySettings = privacy }
        if let blocked = await b { blocklist = blocked }
        if let devs = await d { linkedDevices = devs }
    }

    func refreshBlocklist() async {
        guard let api, account != nil else { return }
        if let blocked = try? await api.blocklist() { blocklist = blocked }
    }

    private func applyPrivacyUpdate(key: String, value: String) async -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        guard let api else { return false }
        let epoch = sessionEpoch
        do {
            let updated = try await api.updatePrivacy(key: key, value: trimmed)
            guard epoch == sessionEpoch else { return false }
            privacySettings = updated
            return true
        } catch {
            if epoch == sessionEpoch {
                featureErrorMessage = error.localizedDescription
            }
            return false
        }
    }

    func savePrivacy(key: String, value: String) async {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        featureNoticeMessage = nil
        featureErrorMessage = nil
        if await applyPrivacyUpdate(key: key, value: trimmed) {
            featureNoticeMessage = "Privacy settings updated."
        }
    }

    func savePrivacy(_ settings: WhatsAppPrivacySettings) async {
        let pairs: [(String, String?, String?)] = [
            ("groupAdd", privacySettings.groupAdd, settings.groupAdd),
            ("lastSeen", privacySettings.lastSeen, settings.lastSeen),
            ("status", privacySettings.status, settings.status),
            ("profile", privacySettings.profile, settings.profile),
            ("readReceipts", privacySettings.readReceipts, settings.readReceipts),
            ("online", privacySettings.online, settings.online),
            ("callAdd", privacySettings.callAdd, settings.callAdd),
            ("messages", privacySettings.messages, settings.messages),
            ("defense", privacySettings.defense, settings.defense),
            ("stickers", privacySettings.stickers, settings.stickers)
        ]
        var pending: [(String, String)] = []
        for (key, oldVal, newVal) in pairs {
            guard let newVal = newVal?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !newVal.isEmpty,
                  newVal != oldVal else { continue }
            pending.append((key, newVal))
        }
        guard !pending.isEmpty else { return }
        featureNoticeMessage = nil
        featureErrorMessage = nil
        var allSucceeded = true
        for (key, value) in pending {
            if !(await applyPrivacyUpdate(key: key, value: value)) {
                allSucceeded = false
                break
            }
        }
        if allSucceeded {
            featureNoticeMessage = "Privacy settings updated."
        }
    }

    func updateBlocklist(jid: String, block: Bool) async {
        let normalized = WhatsAppFormatting.normalizedBlocklistJID(jid)
        guard !normalized.isEmpty, let api else { return }
        do {
            try await api.updateBlocklist(jid: normalized, action: block ? "block" : "unblock")
            await refreshBlocklist()
        } catch {
            featureErrorMessage = error.localizedDescription
        }
    }

    func checkNumbers(_ phones: [String]) async {
        let cleaned = phones.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !cleaned.isEmpty, let api else { return }
        do {
            numberLookupResults = try await api.checkNumbers(cleaned)
        } catch {
            featureErrorMessage = error.localizedDescription
        }
    }

    func resolveIdentity(jid: String) async -> WhatsAppResolvedIdentity? {
        if let cached = resolvedIdentityCache[jid] { return cached }
        guard let api else { return nil }
        if let resolved = try? await api.resolveIdentity(jid: jid) {
            resolvedIdentityCache[jid] = resolved
            return resolved
        }
        return nil
    }

    // MARK: - Composer

    private func scheduleTypingPing() {
        typingTask?.cancel()
        guard let tid = selectedThreadID, let api, !currentDraft.isEmpty else { return }
        typingTask = Task {
            try? await api.typing(threadId: tid, typing: true, media: "text")
        }
    }

    func sendCurrentDraft() {
        let text = currentDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let tid = selectedThreadID else { return }
        if rawThreadsByID[tid]?.effectiveIsBroadcast == true {
            fileSendErrorMessage = WhatsAppError.broadcastSendUnsupported.errorDescription
            return
        }
        guard let api else { return }
        let epoch = sessionEpoch
        let previousDraft = currentDraft
        let replyMessage = replyingToMessage
        let replyId = replyMessage?.id
        let editingId = editingMessageID
        let viewOnce = sendViewOnce
        let ephemeral = activeEphemeralSeconds > 0 ? activeEphemeralSeconds : nil
        currentDraft = ""
        drafts[tid] = nil
        replyingToMessage = nil
        editingMessageID = nil
        sendViewOnce = false
        Task {
            do {
                if let editingId {
                    _ = try await api.editMessage(threadId: tid, messageId: editingId, text: text)
                } else {
                    _ = try await api.sendMessage(
                        threadId: tid,
                        request: WhatsAppAPI.SendRequest(
                            text: text,
                            replyToId: replyId,
                            viewOnce: viewOnce ? true : nil,
                            ephemeralSeconds: ephemeral
                        )
                    )
                }
                guard epoch == sessionEpoch else { return }
                outgoingSendThreadID = tid
                outgoingSendRevision += 1
                await loadMessages(threadId: tid, reset: true)
            } catch {
                guard epoch == sessionEpoch else { return }
                fileSendErrorMessage = error.localizedDescription
                if selectedThreadID == tid {
                    if currentDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        currentDraft = previousDraft
                    }
                    if replyingToMessage == nil, let replyMessage {
                        replyingToMessage = replyMessage
                    }
                    if editingMessageID == nil, let editingId {
                        editingMessageID = editingId
                    }
                    if !sendViewOnce && viewOnce {
                        sendViewOnce = true
                    }
                } else if (drafts[tid] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    drafts[tid] = previousDraft
                }
            }
        }
    }

    func submitPoll(question: String, options: [String]) {
        submitPoll(question: question, options: options, selectableCount: 1)
    }

    func submitPoll(question: String, options: [String], selectableCount: Int) {
        guard let tid = selectedThreadID, let api else { return }
        isPollSending = true
        Task {
            defer { isPollSending = false }
            do {
                _ = try await api.createPoll(threadId: tid, question: question, options: options, selectableCount: selectableCount)
                await loadMessages(threadId: tid, reset: true)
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
        guard let url = URL(string: attachment.url), !attachment.url.isEmpty else {
            featureErrorMessage = "Invalid attachment URL."
            return
        }
        if WhatsAppMediaLoader.accepts(url) {
            guard let target = WhatsAppMediaLoader.extractTarget(from: url), let api else {
                featureErrorMessage = "Unable to open WhatsApp attachment."
                return
            }
            let epoch = sessionEpoch
            Task {
                do {
                    let data = try await api.downloadMedia(threadId: target.threadId, messageId: target.messageId)
                    guard epoch == sessionEpoch else { return }
                    let ext = Self.fileExtension(for: attachment)
                    let tempURL = FileManager.default.temporaryDirectory
                        .appendingPathComponent("wa-media-\(UUID().uuidString)")
                        .appendingPathExtension(ext)
                    try data.write(to: tempURL, options: .atomic)
                    guard epoch == sessionEpoch else {
                        try? FileManager.default.removeItem(at: tempURL)
                        return
                    }
                    openedAttachmentTempURLs.append(tempURL)
                    if !NSWorkspace.shared.open(tempURL) {
                        featureErrorMessage = "Unable to open downloaded attachment."
                    }
                } catch {
                    if epoch == sessionEpoch {
                        featureErrorMessage = error.localizedDescription
                    }
                }
            }
            return
        }
        if url.scheme == "https" || url.scheme == "http" {
            if !NSWorkspace.shared.open(url) {
                featureErrorMessage = "Unable to open attachment URL."
            }
            return
        }
        featureErrorMessage = "Unsupported attachment URL."
    }

    private static func fileExtension(for attachment: MessageAttachment) -> String {
        if let title = attachment.title {
            let ext = (title as NSString).pathExtension
            if !ext.isEmpty { return ext }
        }
        if let mime = attachment.mimeType, let ut = UTType(mimeType: mime), let ext = ut.preferredFilenameExtension {
            return ext
        }
        return "bin"
    }

    static func inferredMIMEType(for url: URL) -> String {
        let ext = url.pathExtension
        guard !ext.isEmpty else { return "application/octet-stream" }
        return UTType(filenameExtension: ext)?.preferredMIMEType ?? "application/octet-stream"
    }

    func removePastedImage(_ id: UUID) {}
    func retryFailedMessage(_ message: Message) {}

    func sendFile(at url: URL) {
        if let attrs = try? url.resourceValues(forKeys: [.fileSizeKey]),
           let size = attrs.fileSize, size > Self.maxRawMediaBytes {
            fileSendErrorMessage = "File exceeds the 18 MB WhatsApp limit."
            return
        }
        guard let data = try? Data(contentsOf: url) else {
            fileSendErrorMessage = "Unable to read selected file."
            return
        }
        if data.count > Self.maxRawMediaBytes {
            fileSendErrorMessage = "File exceeds the 18 MB WhatsApp limit."
            return
        }
        sendFile(data: data, filename: url.lastPathComponent, mimeType: Self.inferredMIMEType(for: url))
    }

    func sendFile(data: Data, filename: String, mimeType: String) {
        guard data.count <= Self.maxRawMediaBytes else {
            fileSendErrorMessage = "File exceeds the 18 MB WhatsApp limit."
            return
        }
        guard let tid = selectedThreadID, let api else { return }
        if rawThreadsByID[tid]?.effectiveIsBroadcast == true {
            fileSendErrorMessage = WhatsAppError.broadcastSendUnsupported.errorDescription
            return
        }
        isSendingFile = true
        let viewOnce = sendViewOnce
        sendViewOnce = false
        let mediaType = mimeType.hasPrefix("image/") ? "image" : (mimeType.hasPrefix("video/") ? "video" : (mimeType.hasPrefix("audio/") ? "audio" : "document"))
        Task {
            defer { isSendingFile = false }
            do {
                _ = try await api.sendMessage(
                    threadId: tid,
                    request: WhatsAppAPI.SendRequest(
                        viewOnce: viewOnce ? true : nil,
                        ephemeralSeconds: activeEphemeralSeconds > 0 ? activeEphemeralSeconds : nil,
                        mediaType: mediaType,
                        mediaBase64: data.base64EncodedString(),
                        mimeType: mimeType,
                        fileName: filename
                    )
                )
                await loadMessages(threadId: tid, reset: true)
            } catch {
                fileSendErrorMessage = error.localizedDescription
            }
        }
    }

    func sendQuickReaction() {
        guard let tid = selectedThreadID else { return }
        if rawThreadsByID[tid]?.effectiveIsBroadcast == true {
            fileSendErrorMessage = WhatsAppError.broadcastSendUnsupported.errorDescription
            return
        }
        guard let api else { return }
        let replyId = replyingToMessage?.id
        let ephemeral = activeEphemeralSeconds > 0 ? activeEphemeralSeconds : nil
        Task {
            do {
                _ = try await api.sendMessage(
                    threadId: tid,
                    request: WhatsAppAPI.SendRequest(
                        text: "👍",
                        replyToId: replyId,
                        ephemeralSeconds: ephemeral
                    )
                )
                outgoingSendThreadID = tid
                outgoingSendRevision += 1
                await loadMessages(threadId: tid, reset: true)
            } catch {
                fileSendErrorMessage = error.localizedDescription
            }
        }
    }

    func startEditingMessage(_ message: Message) { editingMessageID = message.id; currentDraft = message.text }
    func startReply(to message: Message) { replyingToMessage = message }

    func unsendMessage(_ message: Message) {
        guard let tid = selectedThreadID, let api else { return }
        Task {
            try? await api.deleteMessage(threadId: tid, messageId: message.id, forEveryone: true)
            await loadMessages(threadId: tid, reset: true)
        }
    }

    func savedDraftText(for threadID: String) -> String? { DraftPreviewFormatter.normalize(drafts[threadID]) }

    // MARK: - Media & Search

    func fetchStickerPack(_ id: String) async throws -> [PackSticker] { [] }
    func fetchStickerPacks() async throws -> [StickerPack] { [] }
    func isGiphyEnabled() async -> Bool { false }
    func loadGifCatalog(force: Bool) {}
    func loadStickerCatalog(force: Bool) {}
    func searchGiphy(_ query: String) async throws -> [RemoteGIF] { throw WhatsAppError.unsupported }
    func searchPackStickers(_ query: String) async throws -> StickerSearchResult { StickerSearchResult(items: [], partial: false) }
    func sendGif(_ item: RecentGIF) {}
    func sendGiphy(_ item: RemoteGIF) {}
    func sendPackSticker(_ item: PackSticker) {}
    func sendSticker(_ item: StickerItem) {}

    func clearGroupDraftSelections() { groupDraftSelections = [] }
    func closeNewChat() { showNewChatSheet = false }

    func createGroupFromDraft() {
        let members = groupDraftSelections.compactMap(\.nativeUserID)
        let title = newChatSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, !members.isEmpty, let api else { return }
        isCreatingGroup = true
        Task {
            defer { isCreatingGroup = false }
            do {
                let thread = try await api.createGroup(name: title, participants: members)
                rawThreadsByID[thread.id] = thread
                groupDraftSelections = []
                showNewChatSheet = false
                await refreshInbox()
                selectThread(thread.conversation)
            } catch {
                groupCreateErrorMessage = error.localizedDescription
            }
        }
    }

    func finishNewChatSheetDismissal() {}
    func isGroupSelected(_ result: RemoteSearchResult) -> Bool { groupDraftSelections.contains(result) }
    func openNewChat() { showNewChatSheet = true }

    func searchNewChatRecipients(_ query: String) {
        newChatSearchQuery = query
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        newChatSearchRequestID &+= 1
        let requestID = newChatSearchRequestID
        guard let api, !trimmed.isEmpty else {
            newChatSearchResults = []
            newChatSearchHasCompleted = false
            return
        }
        let epoch = sessionEpoch
        Task {
            if let res = try? await api.search(query: trimmed) {
                guard !Task.isCancelled,
                      epoch == sessionEpoch,
                      requestID == newChatSearchRequestID else {
                    return
                }
                for t in res.threads ?? [] { rawThreadsByID[t.id] = t }
                newChatSearchResults = (res.threads ?? []).enumerated().map { idx, t in
                    RemoteSearchResult(index: idx, title: t.resolvedTitle, avatarURL: t.avatarUrl, nativeThreadID: t.id, nativeUserID: t.isDirect ? t.resolvedJID : nil)
                }
                newChatSearchHasCompleted = true
            }
        }
    }

    func openDirectChat(userID: String, name: String, avatarURL: String?) {
        let cleanID = userID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanID.isEmpty else { return }
        if let existing = threads.first(where: { $0.id == cleanID }) {
            selectThread(existing)
            return
        }
        for raw in rawThreadsByID.values where raw.isDirect {
            if raw.id == cleanID || raw.resolvedJID == cleanID || raw.lid == cleanID {
                selectThread(raw.conversation)
                return
            }
        }
        let thread = Conversation(
            id: cleanID,
            href: "whatsapp://chat/\(cleanID)",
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
                href: "whatsapp://chat/\(tid)",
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
            RemoteSearchResult(index: idx, title: t.resolvedTitle, avatarURL: t.avatarUrl, nativeThreadID: t.id, nativeUserID: t.isDirect ? t.resolvedJID : nil)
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
        remoteSearchRequestID &+= 1
        let requestID = remoteSearchRequestID
        guard let api, !q.isEmpty else {
            remoteSearchResults = []
            isSearchingRemote = false
            return
        }
        let epoch = sessionEpoch
        isSearchingRemote = true
        Task {
            defer {
                if epoch == sessionEpoch && requestID == remoteSearchRequestID {
                    isSearchingRemote = false
                }
            }
            if let res = try? await api.search(query: q) {
                guard !Task.isCancelled,
                      epoch == sessionEpoch,
                      requestID == remoteSearchRequestID else {
                    return
                }
                for t in res.threads ?? [] { rawThreadsByID[t.id] = t }
                remoteSearchResults = (res.threads ?? []).enumerated().map { idx, t in
                    RemoteSearchResult(index: idx, title: t.resolvedTitle, avatarURL: t.avatarUrl, nativeThreadID: t.id, nativeUserID: t.isDirect ? t.resolvedJID : nil)
                }
            }
        }
    }
}
