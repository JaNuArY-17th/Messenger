import AppKit
import Foundation
import OSLog
import SwiftUI

extension MessengerStore {
    public func startSession() async {
        await runStartup {
            await self.restoreNativeSession()
        }
    }

    func runStartup(operation: @escaping @MainActor () async throws -> Void) async {
        if let startupTask {
            await startupTask.value
            return
        }
        guard authState != .ready else { return }
        authState = .loading
        await sessionService.runStartup { [weak self] in
            do {
                try await operation()
            } catch {
                self?.authState = .needsAuth(AuthPromptInfo(
                    stage: "startupError",
                    title: "Messenger backend unavailable",
                    message: "Check your login keychain and try again.",
                    errorMessage: error.localizedDescription
                ))
            }
        }
    }

    func restoreNativeSession(
        socketPath existingPath: String? = nil,
        loadSession: @escaping @Sendable () throws -> StoredSessionCredentials? = { try SessionCredentialStore.loadChecked() }
    ) async {
        do {
            let storedSession = try await Task.detached(priority: .userInitiated) {
                try loadSession()
            }.value
            guard let session = storedSession, !session.cookies.isEmpty else {
                authState = .needsAuth(AuthPromptInfo(stage: "nativeLogin", title: "Sign in to Messenger", message: ""))
                return
            }
            if existingPath == nil { try await BackendProcess.shared.start() }
            guard let socketPath = existingPath ?? BackendProcess.shared.socketPath else { throw BackendError.helperMissing }
            let api = BackendAPIClient(socketPath: socketPath)
            var ready = await waitForBackendReady(api)
            if !ready {
                try await BackendProcess.shared.restart()
                ready = await waitForBackendReady(api)
            }
            guard ready else { throw BackendAPIError.notReady }
            let login: BackendLoginResult
            do {
                login = try await api.login(cookies: session.cookies, platform: session.platform, nativeSession: session.nativeSession)
            } catch BackendTransportError.httpFailure(401, let firstMessage) {
                Self.logger.warning("Session restore got HTTP 401 (\(firstMessage, privacy: .public)); retrying once after 2s")
                try await Task.sleep(for: .seconds(2))
                do {
                    login = try await api.login(cookies: session.cookies, platform: session.platform, nativeSession: session.nativeSession)
                } catch BackendTransportError.httpFailure(401, let message) {
                    Self.logger.error("Session restore rejected with HTTP 401 after retry: \(message, privacy: .public)")
                    nativeEventTask?.cancel()
                    nativeEventTask = nil
                    sessionPersistenceTask?.cancel()
                    sessionPersistenceTask = nil
                    authState = .needsAuth(AuthPromptInfo(stage: "nativeLogin", title: "Sign in to Messenger", message: "Please sign in again."))
                    return
                } catch BackendTransportError.httpFailure(403, let message) {
                    Self.logger.error("Session restore requires account verification (HTTP 403): \(message, privacy: .public)")
                    authState = .needsAuth(AuthPromptInfo(stage: "startupError", title: "Account verification required", message: "Verify your Messenger account in a browser, then retry.", errorMessage: message))
                    return
                }
            } catch BackendTransportError.httpFailure(403, let message) {
                Self.logger.error("Session restore requires account verification (HTTP 403): \(message, privacy: .public)")
                authState = .needsAuth(AuthPromptInfo(stage: "startupError", title: "Account verification required", message: "Verify your Messenger account in a browser, then retry.", errorMessage: message))
                return
            }
            let accountID = String(login.userID)
            let sessionAPI = api.scoped(to: accountID)
            BackendProcess.shared.setActiveAccountID(accountID)
            let initialEventCursor = try await sessionAPI.currentEventCursor()
            let threadPage = try await sessionAPI.threadPage()
            activateNativeSession(login: login, page: threadPage, socketPath: socketPath, eventCursor: initialEventCursor)
        } catch {
            authState = .needsAuth(AuthPromptInfo(stage: "startupError", title: "Unable to restore session", message: "Check your connection and Keychain, then retry.", errorMessage: error.localizedDescription))
            // Keep credentials available for transient network failures. The native
            // sign-in view remains available if the stored session has expired.
        }
    }

    func activateNativeSession(login: BackendLoginResult, page: BackendThreadPage, socketPath: String, eventCursor: Int64) {
        activateNativeSession(name: login.name, username: login.username, avatarURL: login.avatarURL, accountID: String(login.userID), page: page, socketPath: socketPath, eventCursor: eventCursor)
    }

    func activateNativeSession(name: String, username: String, avatarURL: String? = nil, accountID: String, page: BackendThreadPage, socketPath: String, eventCursor: Int64) {
        if sessionService.activatedAccountID != accountID {
            NativeMediaCache.shared.clear()
            activeThreadLoadTask?.cancel()
            activeThreadLoadTask = nil
            activeThreadSelectionGeneration &+= 1
            nativeEventTask?.cancel()
            nativeEventTask = nil
            for task in pastedBatchTasks.values { task.cancel() }
            pastedBatchTasks.removeAll()
            pendingFileQueue.removeAll()
            pastedImagesByDraft.removeAll()
            replyingToMessage = nil
            selectedThreadID = nil
            activeHeader = nil
            conversationService.themeByThread = [:]
            messagesByThread = [:]
            messageTimestampsByThread = [:]
            groupingByMessageIDByThread = [:]
            groupingGenerationByThread = [:]
            groupingRevisionByThread = [:]
            initialHistoryFetchedThreads.removeAll()
            incomingSendersByThread = [:]
            reactionDetailsByMessageID = [:]
            remoteSearchResults = []
            newChatSearchResults = []
            draftsByThread = [:]
            draftRevisionByKey = [:]
            for task in draftSaveTasks.values { task.cancel() }
            draftSaveTasks.removeAll()
            composerService.dirtyDraftKeys.removeAll()
            draftBeforeEditing = nil
            editingMessageID = nil
        }
        sessionService.activatedAccountID = accountID
        BackendProcess.shared.setActiveAccountID(accountID)
        outgoingTyping.reset()
        encryptedHistoryStatus = nil
        restoreErrorMessage = nil
        messengerProfile = MessagingProfile(name: name, avatarURL: avatarURL?.isEmpty == false ? avatarURL : nil, username: username)
        nativeBackendSocketPath = socketPath
        threadPageCursor = page.nextCursor
        threadPageFolder = selectedFolder
        hasMoreThreads = page.hasMore
        isLoadingMoreThreads = false
        threadIsGroupByID = [:]
        for row in page.threads {
            if let isGroup = row.isGroup {
                threadIsGroupByID[row.id] = isGroup
            }
        }
        self.threads = page.threads.map { ThreadPageMerger.mapThread($0) }
        cacheUnifiedInboxIfNeeded()
        threadGeneration &+= 1
        authState = .ready
        updateUnreadCount(titleCount: page.unreadCount)
        unreadMessageCount = page.unreadMessageCount
        if !pinnedThreadIDs.isEmpty {
            Task { [weak self] in
                guard BackendProcess.shared.activeAccountID == accountID else { return }
                try? await self?.loadNativeThreads(socketPath: socketPath)
            }
        }
        loadEncryptedHistoryStatus(socketPath: socketPath, accountID: accountID)
        startNetworkRecovery(accountID: accountID, socketPath: socketPath)
        startNativeEventStream(socketPath: socketPath, after: eventCursor)
        profileRefreshTask?.cancel()
        profileRefreshTask = Task { [weak self] in
            for delay in [0, 2, 5, 15, 60] {
                if delay > 0 {
                    do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                }
                guard !Task.isCancelled, let self,
                      BackendProcess.shared.activeAccountID == accountID else { return }
                do {
                    let profile = try await BackendAPIClient(socketPath: socketPath).scoped(to: accountID).profile()
                    guard !Task.isCancelled, profile.accountID == accountID,
                          BackendProcess.shared.activeAccountID == accountID else { return }
                    if !profile.avatarURL.isEmpty {
                        self.messengerProfile = MessagingProfile(
                            name: self.messengerProfile?.name ?? profile.name,
                            avatarURL: profile.avatarURL,
                            username: self.messengerProfile?.username,
                            nickname: self.messengerProfile?.nickname)
                        return
                    }
                } catch { continue }
            }
        }
        sessionPersistenceTask?.cancel()
        sessionPersistenceTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                guard !Task.isCancelled, let self, self.nativeBackendSocketPath == socketPath else { return }
                do {
                    let credentials = try await BackendAPIClient(socketPath: socketPath)
                        .scoped(to: accountID)
                        .sessionCredentials()
                    guard String(credentials.userID) == accountID,
                          self.nativeBackendSocketPath == socketPath,
                          BackendProcess.shared.activeAccountID == accountID else { continue }
                    guard AuthService.hasRequiredSessionCookies(credentials.cookies),
                          credentials.cookies["c_user"] == accountID else {
                        let names = credentials.cookies.keys.sorted().joined(separator: ",")
                        Self.logger.warning("Refusing to overwrite Keychain with incomplete cookies (names=\(names, privacy: .public))")
                        continue
                    }
                    let savedSession = SessionCredentialStore.load()
                    let nativeSession = credentials.nativeSession ?? savedSession?.nativeSession
                    if savedSession?.cookies == credentials.cookies,
                       savedSession?.platform == credentials.platform,
                       savedSession?.accountID == String(credentials.userID) {
                        continue
                    }
                    try SessionCredentialStore.save(
                        credentials.cookies,
                        platform: credentials.platform,
                        nativeSession: nativeSession,
                        accountID: String(credentials.userID)
                    )
                    let names = credentials.cookies.keys.sorted().joined(separator: ",")
                    Self.logger.info("Updated Keychain session cookies (names=\(names, privacy: .public))")
                } catch {
                    // Retain the previous Keychain session through transient disconnections.
                    Self.logger.debug("Skipped Keychain session refresh: \(error.localizedDescription, privacy: .public)")
                }
            }
        }
    }

    func refreshProfileAvatar() {
        guard let account = BackendProcess.shared.activeAccountID, let path = nativeBackendSocketPath else { return }
        if let lastAvatarRefresh, Date().timeIntervalSince(lastAvatarRefresh) < 60 { return }
        lastAvatarRefresh = Date()
        Task { [weak self] in
            guard let self else { return }
            do {
                let profile = try await BackendAPIClient(socketPath: path).scoped(to: account).profile(refresh: true)
                guard BackendProcess.shared.activeAccountID == account, profile.accountID == account,
                      !profile.avatarURL.isEmpty, let old = messengerProfile else { return }
                messengerProfile = MessagingProfile(name: old.name, avatarURL: profile.avatarURL,
                                                   username: old.username, nickname: old.nickname)
            } catch { }
        }
    }

    func startNativeEventStream(socketPath: String, after cursor: Int64) {
        nativeEventTask?.cancel()
        nativeEventCursor = max(cursor, 0)
        nativeEventTask = Task { [weak self] in
            await self?.reloadUncertainSends(socketPath: socketPath)
            await self?.consumeNativeEvents(socketPath: socketPath)
        }
    }

    func refreshNativeTypingIndicator(threadID: String, socketPath: String) async throws {
        let status = try await BackendAPIClient(socketPath: socketPath).typingIndicator(threadID: threadID)
        guard !Task.isCancelled, selectedThreadID == threadID, nativeBackendSocketPath == socketPath else { return }
        isOtherTyping = status.isTyping
        typingSenders = status.isTyping ? (status.senders ?? []) : []
        if status.isTyping {
            startNativeTypingPoll(threadID: threadID, socketPath: socketPath)
        } else {
            typingPollTask?.cancel()
            typingPollTask = nil
        }
    }

    func startNativeTypingPoll(threadID: String, socketPath: String) {
        guard typingPollTask == nil else { return }
        typingPollTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .seconds(2))
                } catch {
                    return
                }
                guard let self,
                      self.selectedThreadID == threadID,
                      self.nativeBackendSocketPath == socketPath else {
                    return
                }
                do {
                    try await self.refreshNativeTypingIndicator(threadID: threadID, socketPath: socketPath)
                } catch {
                    // Retry while this conversation remains selected; expiry clears stale state.
                }
                if !self.isOtherTyping {
                    self.typingPollTask = nil
                    return
                }
            }
        }
    }

    func reloadUncertainSends(socketPath: String) async {
        do {
            let items = try await BackendAPIClient(socketPath: socketPath).uncertainSends()
            guard nativeBackendSocketPath == socketPath else { return }
            uncertainSends = items
        } catch {
            // Keep the local cached UI available if outbox recovery is temporarily unavailable.
        }
    }

    func confirmUncertainSendWasDelivered(_ item: UncertainSend) {
        guard let socketPath = nativeBackendSocketPath else { return }
        Task { [weak self] in
            guard let self else { return }
            do {
                try await BackendAPIClient(socketPath: socketPath).confirmSendWasDelivered(item.clientRequestID)
                guard self.nativeBackendSocketPath == socketPath else { return }
                self.uncertainSends.removeAll { $0.clientRequestID == item.clientRequestID }
                let key = self.draftKey(accountID: BackendProcess.shared.activeAccountID, threadID: item.threadID)
                self.pastedImagesByDraft[key]?.removeAll {
                    $0.requestID.uuidString == item.clientRequestID && $0.state == .uncertain
                }
            } catch {
                self.fileSendErrorMessage = error.localizedDescription
            }
        }
    }

    func hasUncertainSend(threadID: String) -> Bool {
        uncertainSends.contains { $0.threadID == threadID }
    }

    func consumeNativeEvents(socketPath: String) async {
        let api = BackendAPIClient(socketPath: socketPath)
        var retryBackoff = RetryBackoff()
        while !Task.isCancelled, nativeBackendSocketPath == socketPath {
            do {
                let batch = try await api.events(after: nativeEventCursor)
                guard !Task.isCancelled, nativeBackendSocketPath == socketPath else { return }
                if let connectionStatus = batch.connectionStatus {
                    historyConnectionStatus = connectionStatus
                    observeBackendConnection(connectionStatus)
                }
                if batch.resetRequired {
                    try await loadNativeThreads(socketPath: socketPath)
                    if let selectedThreadID {
                        try await loadNativeMessages(threadID: selectedThreadID, socketPath: socketPath)
                        try await refreshNativeTypingIndicator(threadID: selectedThreadID, socketPath: socketPath)
                    }
                } else {
                    var changedThreadIDs = Set<String>()
                    var typingThreadIDs = Set<String>()
                    for event in batch.events {
                        if event.threadID.hasPrefix("typing:") {
                            typingThreadIDs.insert(String(event.threadID.dropFirst("typing:".count)))
                        } else {
                            changedThreadIDs.insert(event.threadID)
                        }
                    }
                    if !changedThreadIDs.isEmpty {
                        try await loadNativeThreads(socketPath: socketPath)
                        if let selectedThreadID, changedThreadIDs.contains(selectedThreadID) {
                            try await loadNativeMessages(threadID: selectedThreadID, socketPath: socketPath)
                            try await refreshNativeTypingIndicator(threadID: selectedThreadID, socketPath: socketPath)
                        } else if let selectedThreadID, typingThreadIDs.contains(selectedThreadID) {
                            try await refreshNativeTypingIndicator(threadID: selectedThreadID, socketPath: socketPath)
                        }
                    } else if let selectedThreadID, typingThreadIDs.contains(selectedThreadID) {
                        try await refreshNativeTypingIndicator(threadID: selectedThreadID, socketPath: socketPath)
                    }
                }
                guard !Task.isCancelled, nativeBackendSocketPath == socketPath else { return }
                nativeEventCursor = committedEventCursor(previous: nativeEventCursor, received: batch.cursor, reset: batch.resetRequired)
                retryBackoff.reset()
            } catch is CancellationError {
                return
            } catch {
                var helperReady = false
                for attempt in 0..<3 {
                    if (try? await api.health().status) == "ready" {
                        helperReady = true
                        break
                    }
                    if attempt < 2 {
                        try? await Task.sleep(for: .milliseconds(400))
                    }
                }
                if !helperReady {
                    Self.logger.error("Backend health check failed 3 times after event stream error (\(error.localizedDescription, privacy: .public)); restarting helper")
                    do {
                        try await BackendProcess.shared.restart()
                        if BackendProcess.shared.socketPath == socketPath {
                            await restoreNativeSession(socketPath: socketPath)
                        }
                    } catch {
                        // Keep the cached conversation visible and retry the local API.
                    }
                }
                try? await Task.sleep(for: .seconds(retryBackoff.nextDelay()))
            }
        }
    }

    // MARK: - Session teardown

    func backendHealthSummary() async -> String {
        guard let socketPath = nativeBackendSocketPath else {
            return "Helper is not connected"
        }
        do {
            let health = try await BackendAPIClient(socketPath: socketPath).health()
            return "API \(health.status) · Messenger \(health.connectionStatus) · v\(health.protocolVersion)"
        } catch {
            return "Backend unavailable"
        }
    }

    public func promptReauthentication() {
        stopNetworkRecovery()
        nativeEventTask?.cancel()
        nativeEventTask = nil
        sessionPersistenceTask?.cancel()
        sessionPersistenceTask = nil
        authState = .needsAuth(AuthPromptInfo(
            stage: "nativeLogin",
            title: "Sign in to Messenger",
            message: "Your Messenger session needs to be refreshed."
        ))
    }

    public func signOut() {
        stopNetworkRecovery()
        authTask?.cancel()
        authTask = nil
        authSubmitResetTask?.cancel()
        authSubmitResetTask = nil
        activeThreadLoadTask?.cancel()
        activeThreadLoadTask = nil
        activeThreadSelectionGeneration &+= 1
        historyStatusTask?.cancel()
        historyStatusTask = nil
        historyStatusLoadTask?.cancel()
        historyStatusLoadTask = nil
        typingPollTask?.cancel()
        typingPollTask = nil
        isGrabbingBrowserCookies = false
        browserGrabStatusMessage = nil
        browserGrabErrorMessage = nil
        nativeEventTask?.cancel()
        nativeEventTask = nil
        nativeEventCursor = 0
        sessionPersistenceTask?.cancel()
        sessionPersistenceTask = nil
        for task in draftSaveTasks.values { task.cancel() }
        draftSaveTasks.removeAll()
        composerService.dirtyDraftKeys.removeAll()
        draftRevisionByKey.removeAll()
        draftsByThread.removeAll()
        let socketPath = nativeBackendSocketPath
        let activeAccountID = BackendProcess.shared.activeAccountID
        let logoutAPI = socketPath.map { path in
            if let activeAccountID, !activeAccountID.isEmpty {
                return BackendAPIClient(socketPath: path).scoped(to: activeAccountID)
            }
            return BackendAPIClient(socketPath: path)
        }
        historyStatusLoadTask?.cancel()
        historyStatusLoadTask = nil
        historyStatusTask?.cancel()
        historyStatusTask = nil
        encryptedHistoryStatus = nil
        restoreErrorMessage = nil
        showRestoreSheet = false
        isSubmittingRestore = false
        SessionCredentialStore.delete()
        nativeBackendSocketPath = nil
        sessionService.activatedAccountID = nil
        BackendProcess.shared.setActiveAccountID(nil)
        NativeMediaCache.shared.clear()
        profileRefreshTask?.cancel()
        profileRefreshTask = nil
        lastAvatarRefresh = nil
        messengerProfile = nil
        uncertainSends = []
        pendingFileQueue.removeAll()
        for task in pastedBatchTasks.values { task.cancel() }
        pastedBatchTasks.removeAll()
        pastedImagesByDraft.removeAll()
        isSendingFile = false
        fileSendErrorMessage = nil
        stickerCatalog = []
        gifCatalog = []
        isLoadingStickers = false
        isLoadingGifs = false
        stickerCatalogErrorMessage = nil
        gifCatalogErrorMessage = nil
        isSendingPickerMedia = false
        stickerCatalogRequest = nil
        gifCatalogRequest = nil
        replyingToMessage = nil
        editingMessageID = nil
        draftBeforeEditing = nil
        suppressDraftTypingDispatch = false
        inspectingReactionsForMessage = nil
        reactionDetails = []
        isLoadingReactionDetails = false
        threadLoadState = .idle
        isOtherTyping = false
        typingSenders = []
        outgoingTyping.reset()
        isLoadingThreads = false
        isSearchingRemote = false
        threads = []
        inboxService.unifiedInboxThreads = []
        inboxService.unifiedInboxAccountID = nil
        threadIsGroupByID = [:]
        incomingSendersByThread = [:]
        reactionDetailsByMessageID = [:]
        threadGeneration &+= 1
        selectedThreadID = nil
        activeHeader = nil
        conversationService.themeByThread = [:]
        messagesByThread = [:]
        messageTimestampsByThread = [:]
        groupingByMessageIDByThread = [:]
        groupingGenerationByThread = [:]
        groupingRevisionByThread = [:]
        initialHistoryFetchedThreads.removeAll()
        remoteSearchResults = []
        newChatSearchResults = []
        authState = .needsAuth(AuthPromptInfo(stage: "nativeLogin", title: "Sign in to Messenger", message: "Connect your Messenger account to load conversations."))
        updateUnreadCount(titleCount: 0)
        unreadMessageCount = nil
        if let logoutAPI {
            Task { try? await logoutAPI.logout() }
        }
    }
}
