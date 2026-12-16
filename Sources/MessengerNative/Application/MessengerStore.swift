import AppKit
import os
import Foundation
import Observation
import SwiftUI

public enum AccentTheme: String, CaseIterable, Identifiable, Sendable {
    case messengerBlue = "Messenger Blue"
    case system = "macOS Accent"
    case indigo = "Indigo"
    case emerald = "Emerald"
    case rose = "Rose"
    case graphite = "Graphite"

    public var id: String { rawValue }

    public var color: Color {
        switch self {
        case .messengerBlue: return Color(red: 0.00, green: 0.52, blue: 1.00)
        case .system: return .accentColor
        case .indigo: return .indigo
        case .emerald: return Color(red: 0.08, green: 0.68, blue: 0.45)
        case .rose: return Color(red: 0.92, green: 0.28, blue: 0.48)
        case .graphite: return Color(white: 0.42)
        }
    }
}

public enum BubbleDensity: String, CaseIterable, Identifiable, Sendable {
    case comfortable = "Comfortable"
    case compact = "Compact"

    public var id: String { rawValue }
}

public enum ThreadLoadState: Equatable, Sendable {
    case idle
    case loading(threadID: String)
    case recovering(threadID: String)
    case emptyTimeout(threadID: String)
}

public struct ThreadLoadTimings: Sendable {
    public var initialWait: Duration
    public var nudgeWait: Duration
    public var recoveryWait: Duration
    public var reloadCooldown: TimeInterval

    public static let `default` = ThreadLoadTimings(
        initialWait: .milliseconds(1800),
        nudgeWait: .milliseconds(1000),
        recoveryWait: .milliseconds(6000),
        reloadCooldown: 30
    )

    public init(
        initialWait: Duration,
        nudgeWait: Duration,
        recoveryWait: Duration,
        reloadCooldown: TimeInterval
    ) {
        self.initialWait = initialWait
        self.nudgeWait = nudgeWait
        self.recoveryWait = recoveryWait
        self.reloadCooldown = reloadCooldown
    }
}

@MainActor
@Observable
public final class MessengerStore {
    public let engine: MessengerWebEngine
    private let customBackend: (any MessengerBackend)?
    public var backend: any MessengerBackend { customBackend ?? engine }

    // Backend store & transport status
    public var lightspeedStatus: LightspeedStatus = .unavailable
    public private(set) var connectionStatus: ConnectionStatus = .connecting

    // Auth & connection
    public var authState: AuthState = .loading
    public var isSubmittingAuth: Bool = false
    public var isGrabbingBrowserCookies: Bool = false
    public var browserGrabStatusMessage: String?
    public var browserGrabErrorMessage: String?
    private var authSubmitResetTask: Task<Void, Never>?

    // E2EE Restore
    public var e2eeRestoreAvailable: Bool = false
    public var e2eeRestoreMessage: String = ""
    public var isE2EEPinChallengeActive: Bool = false
    public var showRestoreSheet: Bool = false
    public var isSubmittingRestore: Bool = false
    public var restoreErrorMessage: String?
    private var hasActiveEngineRestoreDialog: Bool = false
    private var restoreSubmitResetTask: Task<Void, Never>?

    // Data
    public var selectedFolder: InboxFolder = .chats
    public var messengerProfile: MessengerProfile?
    public var threads: [ThreadItem] = []
    public private(set) var isLoadingThreads = true
    public private(set) var isLoadingMoreThreads = false
    public private(set) var isSearchingRemote = false
    public var remoteSearchResults: [RemoteSearchResult] = []
    public var newChatSearchResults: [RemoteSearchResult] = []
    public var newChatSearchHasCompleted = false
    public var selectedThreadID: String? {
        didSet {
            if oldValue != selectedThreadID {
                if let oldValue { mergeJobs.removeValue(forKey: oldValue)?.cancel() }
                scrollMode = .followingLatest
                renderedMessageWindowCount = Self.initialRenderWindow
                cancelReply()
                historyRequest = nil
                isLoadingOlderMessages = false
                historyLoadNeedsRetry = false
                historyReachedBeginning = false
            }
        }
    }
    public var activeHeader: ActiveThreadHeader?
    public var messagesByThread: [String: [ChatMessage]] = [:]
    public private(set) var isLoadingOlderMessages = false
    public var draftsByThread: [String: String] = [:]
    public private(set) var replyingToMessage: ChatMessage?
    private var replyRequest: UUID?
    private(set) var preparingReply = false
    private(set) var replyFailed = false
    private(set) var replyFailureStatus: ReplyPreparationStatus?
    @ObservationIgnored private var replyPreparationOperation: @MainActor (String, String, String) async -> ReplyPreparationStatus
    public var replyFailureMessage: String? { replyFailureStatus?.message(using: l10n) }
    public private(set) var isSendingFile = false
    public var fileSendErrorMessage: String?
    private var pendingFileQueue: [(data: Data, filename: String, mimeType: String)] = []
    public var isOtherTyping: Bool = false
    private var pendingThreadSwitchID: String?
    private var pendingThreadSwitchAt: Date?
    public private(set) var threadLoadState: ThreadLoadState = .idle
    @ObservationIgnored private var threadLoadWatchdogTask: Task<Void, Never>?
    @ObservationIgnored private var openThreadTask: Task<Void, Never>?
    @ObservationIgnored private var eventStreamTask: Task<Void, Never>?
    @ObservationIgnored private var threadListLoadingTimeoutTask: Task<Void, Never>?
    @ObservationIgnored private var remoteSearchTimeoutTask: Task<Void, Never>?
    @ObservationIgnored private var lastThreadHardReloadAt: [String: Date] = [:]
    @ObservationIgnored private let threadLoadTimings: ThreadLoadTimings
    @ObservationIgnored var onHardReloadThread: ((String) -> Void)?
    @ObservationIgnored var onForceSync: (() -> Void)?
    private var stream = MessageStream()
    @ObservationIgnored private var mergeJobs: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var messageIndices: [String: [String: Int]] = [:]
    private static let perf = OSSignposter(subsystem: "com.local.messengernative", category: "Chat")
    private var historyRequest: UUID?
    enum ScrollMode { case followingLatest, readingHistory, jumpingToLatest }
    private(set) var scrollMode = ScrollMode.followingLatest
    private(set) var latestRevision = 0
    private var detachedHistory: [String: [ChatMessage]] = [:]
    private var avatars: [String: [String: String]] = [:]
    private(set) var threadRetry = false
    private var threadLoadRequest: UUID?
    private var didExpandThreadList = false
    private var lastThreadLoadAttemptAt = Date.distantPast
    private(set) var historyLoadNeedsRetry = false
    private(set) var historyReachedBeginning = false
    private var isNewChatSearchActive = false
    private static let initialRenderWindow = 80
    private static let renderWindowStep = 60
    public private(set) var renderedMessageWindowCount: Int = initialRenderWindow
    public private(set) var groupingByThread: [String: [MessageGroupInfo]] = [:]
    public private(set) var incomingSendersByThread: [String: Set<String>] = [:]

    // UI state
    public var searchQuery: String = "" { didSet { if !searchQuery.isEmpty { resetPaging() } } }
    public var showUnreadOnly: Bool = false
    public var showQuickSwitcher: Bool = false
    public var showThreadInfo: Bool = false
    public var showNewChatSheet: Bool = false
    public var newChatSearchQuery: String = ""
    public var previewImageURL: String?
    public var inspectingReactionsForMessage: ChatMessage?
    public private(set) var reactionDetails: [MessageReactionDetail] = []
    public private(set) var isLoadingReactionDetails = false
    @ObservationIgnored private var reactionDetailsTask: Task<Void, Never>?
    public var pendingCookieImportRaw: String?
    public var unreadTotalCount: Int = 0
    public var metrics: EngineMetrics = .empty
    public var composerFocusTrigger: Int = 0
    public var searchFocusTrigger: Int = 0

    private enum PrefKey {
        static let accentTheme = "messenger.pref.accentTheme"
        static let bubbleDensity = "messenger.pref.bubbleDensity"
        static let messageFontSize = "messenger.pref.messageFontSize"
        static let bubbleCornerRadius = "messenger.pref.bubbleCornerRadius"
        static let ultraLiteMode = "messenger.pref.ultraLiteMode"
        static let appLanguage = "messenger.pref.appLanguage"
        static let notificationsEnabled = "messenger.pref.notificationsEnabled"
    }

    // Customizable Native Preferences
    public var accentTheme: AccentTheme {
        didSet { UserDefaults.standard.set(accentTheme.rawValue, forKey: PrefKey.accentTheme) }
    }
    public var bubbleDensity: BubbleDensity {
        didSet { UserDefaults.standard.set(bubbleDensity.rawValue, forKey: PrefKey.bubbleDensity) }
    }
    public var messageFontSize: Double {
        didSet { UserDefaults.standard.set(messageFontSize, forKey: PrefKey.messageFontSize) }
    }
    public var bubbleCornerRadius: Double {
        didSet { UserDefaults.standard.set(bubbleCornerRadius, forKey: PrefKey.bubbleCornerRadius) }
    }
    public var ultraLiteMode: Bool {
        didSet {
            UserDefaults.standard.set(ultraLiteMode, forKey: PrefKey.ultraLiteMode)
            engine.setUltraLite(ultraLiteMode)
        }
    }
    public var appLanguage: AppLanguage {
        didSet { UserDefaults.standard.set(appLanguage.rawValue, forKey: PrefKey.appLanguage) }
    }
    public var notificationsEnabled: Bool {
        didSet {
            UserDefaults.standard.set(notificationsEnabled, forKey: PrefKey.notificationsEnabled)
            NotificationManager.shared.isEnabled = notificationsEnabled
        }
    }

    public var l10n: L10n {
        L10n(language: appLanguage)
    }

    public var filteredThreads: [ThreadItem] {
        var base = threads
        if showUnreadOnly {
            base = base.filter(\.isUnread)
        }
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return base }
        return base.filter {
            $0.title.lowercased().contains(q) || $0.snippet.lowercased().contains(q)
        }
    }

    func indexForVisibleMessage(_ id: String) -> Int? {
        guard let tid = selectedThreadID ?? activeHeader?.threadId else { return nil }
        return messageIndices[tid]?[id]
    }

    public var activeMessages: [ChatMessage] {
        guard let tid = selectedThreadID ?? activeHeader?.threadId else { return [] }
        return messagesByThread[tid] ?? []
    }

    public var renderedMessages: [ChatMessage] {
        let all = activeMessages
        guard all.count > renderedMessageWindowCount else { return all }
        return Array(all.suffix(renderedMessageWindowCount))
    }

    public var hasHiddenCachedOlderMessages: Bool {
        activeMessages.count > renderedMessageWindowCount
    }

    public var activeMessageGrouping: [MessageGroupInfo] {
        guard let tid = selectedThreadID ?? activeHeader?.threadId else { return [] }
        if let cached = groupingByThread[tid], cached.count == (messagesByThread[tid]?.count ?? 0) {
            return cached
        }
        return MessageGrouping.compute(for: messagesByThread[tid] ?? [])
    }

    public var renderedMessageGrouping: [MessageGroupInfo] {
        let all = activeMessageGrouping
        let count = min(activeMessages.count, renderedMessageWindowCount)
        guard all.count > count else { return all }
        return Array(all.suffix(count))
    }

    public var activeThread: ThreadItem? {
        guard let tid = selectedThreadID ?? activeHeader?.threadId else { return nil }
        return threads.first(where: { $0.id == tid })
    }

    public var currentDraft: String {
        get {
            guard let tid = selectedThreadID ?? activeHeader?.threadId else { return "" }
            return draftsByThread[tid] ?? ""
        }
        set {
            guard let tid = selectedThreadID ?? activeHeader?.threadId else { return }
            draftsByThread[tid] = newValue
        }
    }

    public init(
        engine: MessengerWebEngine = MessengerWebEngine(),
        backend: (any MessengerBackend)? = nil,
        autoStart: Bool = true,
        threadLoadTimings: ThreadLoadTimings = .default,
        replyPreparation: (@MainActor (String, String, String) async -> ReplyPreparationStatus)? = nil
    ) {
        self.engine = engine
        self.customBackend = backend
        let activeBackend = backend ?? engine
        self.threadLoadTimings = threadLoadTimings
        self.replyPreparationOperation = replyPreparation ?? { [weak activeBackend] messageID, threadID, requestID in
            guard let activeBackend else { return .bridgeError }
            return await activeBackend.replyToMessage(messageID: messageID, threadID: threadID, requestID: requestID)
        }
        self.onHardReloadThread = { [weak activeBackend] href in
            activeBackend?.loadThreadURL(href: href)
        }
        self.onForceSync = { [weak activeBackend] in
            activeBackend?.forceSync()
        }

        let defaults = UserDefaults.standard
        self.accentTheme = defaults.string(forKey: PrefKey.accentTheme).flatMap(AccentTheme.init(rawValue:)) ?? .messengerBlue
        self.bubbleDensity = defaults.string(forKey: PrefKey.bubbleDensity).flatMap(BubbleDensity.init(rawValue:)) ?? .comfortable
        let savedFontSize = defaults.double(forKey: PrefKey.messageFontSize)
        self.messageFontSize = savedFontSize > 0 ? savedFontSize : 14.0
        let savedRadius = defaults.double(forKey: PrefKey.bubbleCornerRadius)
        self.bubbleCornerRadius = savedRadius > 0 ? savedRadius : 18.0
        self.ultraLiteMode = defaults.object(forKey: PrefKey.ultraLiteMode) as? Bool ?? true
        self.appLanguage = defaults.string(forKey: PrefKey.appLanguage).flatMap(AppLanguage.init(rawValue:)) ?? .system
        self.notificationsEnabled = defaults.object(forKey: PrefKey.notificationsEnabled) as? Bool ?? true

        activeBackend.setUltraLite(ultraLiteMode)
        NotificationManager.shared.isEnabled = notificationsEnabled
        NotificationManager.shared.onOpenThread = { [weak self] threadId in
            guard let self else { return }
            if let thread = self.threads.first(where: { $0.id == threadId }) {
                self.selectThread(thread)
            } else {
                self.selectedThreadID = threadId
                self.backend.selectThread(href: "/t/\(threadId)/")
            }
        }

        activeBackend.onCookiesUpdated = { cookies in
            NativeMediaCache.shared.updateCookies(cookies)
        }
        startEventConsumer(on: activeBackend)

        if autoStart {
            NotificationManager.shared.requestAuthorizationIfNeeded()
            activeBackend.start()
        }
    }

    private func startEventConsumer(on activeBackend: any MessengerBackend) {
        eventStreamTask?.cancel()
        eventStreamTask = Task { [weak self] in
            for await event in activeBackend.eventStream {
                guard let self, !Task.isCancelled else { break }
                self.handleTopicEvent(event)
            }
        }
    }

    public func handleTopicEvent(_ event: BackendTopicEvent) {
        switch event.kind {
        case .authStateChanged(let authStatus, let authReason, let authPrompt, let unreadTitleCount):
            handleBridgePayload(BridgePayload(
                event: .authState,
                authStatus: authStatus,
                authReason: authReason,
                authPrompt: authPrompt,
                unreadTitleCount: unreadTitleCount
            ))
        case .threadsUpdated(let threads, let unreadTitleCount):
            handleBridgePayload(BridgePayload(
                event: .threads,
                unreadTitleCount: unreadTitleCount,
                threads: threads
            ))
        case .activeHeaderUpdated(let header):
            handleBridgePayload(BridgePayload(event: .activeHeader, activeHeader: header))
        case .messagesUpserted(let threadID, let messages, let header, let isDelta, let messageSession, let revision, let messageOrder):
            var payload = BridgePayload(
                event: isDelta ? .messageDelta : .messages,
                activeHeader: header,
                threadID: threadID,
                messages: messages
            )
            payload.messageSession = messageSession
            payload.revision = revision
            payload.messageOrder = messageOrder
            handleBridgePayload(payload)
        case .messageAck(let ack):
            applyMessageAck(ack)
        case .typingChanged(_, let isTyping):
            isOtherTyping = isTyping
        case .profileUpdated(let profile):
            handleBridgePayload(BridgePayload(event: .profile, profile: profile))
        case .searchResultsUpdated(let results):
            handleBridgePayload(BridgePayload(event: .searchResults, searchResults: results))
        case .metricsUpdated(let metrics):
            self.metrics = metrics
        case .lightspeedStatusUpdated(let status):
            lightspeedStatus = status
            backend.setLightspeedActive(status.isAvailable && status.messageCount > 0)
        case .connectionStatusChanged(let status):
            connectionStatus = status
        case .fileSendStatusChanged(let status, let error):
            handleBridgePayload(BridgePayload(event: .fileSendState, error: error, fileSendStatus: status))
        case .e2eeRestoreStateChanged(let available, let message):
            e2eeRestoreAvailable = available
            e2eeRestoreMessage = message ?? ""
        }
    }

    public func handleBridgePayload(_ payload: BridgePayload) {
        switch payload.event {
        case .fileSendState:
            switch payload.fileSendStatus {
            case "submitted":
                isSendingFile = false
                fileSendErrorMessage = nil
                drainNextQueuedFile()
            case "failed":
                isSendingFile = false
                fileSendErrorMessage = payload.error ?? "Messenger could not send the attachment."
                drainNextQueuedFile()
            default:
                break
            }

        case .textSendState:
            if payload.fileSendStatus == "failed" {
                let tid = selectedThreadID ?? activeHeader?.threadId ?? "active"
                markLatestOptimisticAsFailed(in: tid)
            }

        case .authState:
            if let available = payload.e2eeRestoreAvailable {
                e2eeRestoreAvailable = available
            }
            if let message = payload.e2eeRestoreMessage {
                e2eeRestoreMessage = message
            } else if payload.e2eeRestoreAvailable == false {
                e2eeRestoreMessage = ""
            }

            let previousAuthState = authState
            let isAlreadyInInbox = previousAuthState == .ready || !threads.isEmpty || activeHeader != nil

            if let prompt = payload.authPrompt, prompt.stage == "e2eePin", isAlreadyInInbox {
                hasActiveEngineRestoreDialog = true
                authState = .ready
                engine.setAuthenticated(true)
                restoreErrorMessage = prompt.errorMessage
                isE2EEPinChallengeActive = true
                showRestoreSheet = false
                finishAuthSubmission()
                if let error = prompt.errorMessage, !error.isEmpty {
                    finishRestoreSubmission()
                }
                if let titleUnread = payload.unreadTitleCount {
                    updateUnreadCount(titleCount: titleUnread)
                }
                return
            }

            let nextAuthState: AuthState
            if let prompt = payload.authPrompt {
                switch prompt.stage {
                case "ready":
                    nextAuthState = .ready
                case "loading":
                    nextAuthState = .loading
                default:
                    nextAuthState = .needsAuth(prompt)
                }
            } else {
                let status = payload.authStatus ?? "loading"
                let reason = payload.authReason ?? ""
                switch status {
                case "ready":
                    nextAuthState = .ready
                case "needsLogin":
                    nextAuthState = .needsAuth(
                        AuthPromptInfo(
                            stage: "loginForm",
                            title: "Sign in to Messenger",
                            message: reason.isEmpty ? "Sign in to Messenger to connect your account." : reason
                        )
                    )
                default:
                    nextAuthState = .loading
                }
            }
            if previousAuthState == .ready && nextAuthState != .ready {
                avatars.removeAll()
                detachedHistory.removeAll()
                resetPaging()
            }
            authState = nextAuthState
            engine.setAuthenticated(nextAuthState == .ready)
            if nextAuthState == .ready && (hasActiveEngineRestoreDialog || isSubmittingRestore) {
                hasActiveEngineRestoreDialog = false
                isE2EEPinChallengeActive = false
                showRestoreSheet = false
                restoreErrorMessage = nil
                finishRestoreSubmission()
            }
            if case .needsAuth(let prompt) = nextAuthState, prompt.stage != "e2eePin" {
                isE2EEPinChallengeActive = false
            }
            if nextAuthState != previousAuthState || payload.authPrompt?.errorMessage != nil {
                finishAuthSubmission()
            }
            if let titleUnread = payload.unreadTitleCount {
                updateUnreadCount(titleCount: titleUnread)
            }

        case .threads:
            if let incoming = payload.threads {
                guard !isLoadingMoreThreads, searchQuery.isEmpty, !isNewChatSearchActive else { return }
                threadListLoadingTimeoutTask?.cancel()
                threadListLoadingTimeoutTask = nil
                isLoadingThreads = false
                if didExpandThreadList && selectedFolder == .chats {
                    let top = incoming.first?.id == threads.first?.id || incoming.contains { $0.id == threads.first?.id }
                    if top { notifyIfNewUnread(oldThreads: threads, newThreads: incoming) }
                    threads = ThreadListReconciler.merge(existing: threads, incoming: incoming, appendNewItems: !top)
                } else {
                    notifyIfNewUnread(oldThreads: threads, newThreads: incoming)
                    threads = incoming
                }
                if selectedThreadID == nil, let active = incoming.first(where: { $0.isActive }) {
                    selectedThreadID = active.id
                }
                updateUnreadCount(titleCount: payload.unreadTitleCount)
            }

        case .activeHeader:
            if let header = payload.activeHeader {
                if !shouldIgnoreStaleHeader(header) {
                    activeHeader = header
                    if selectedThreadID == nil || selectedThreadID != header.threadId {
                        selectedThreadID = header.threadId
                    }
                }
            }

        case .messages, .messageDelta:
            if let route = payload.threadID, let header = payload.activeHeader, header.threadId != route { return }
            var snapshot = payload.messages
            if let tid = payload.threadID, let rows = snapshot {
                switch stream.consume(payload, thread: tid, rows: rows) {
                case .ignore: return
                case .recover: engine.forceSync(); return
                case .apply(let values): snapshot = values
                }
            }
            if let header = payload.activeHeader, !shouldIgnoreStaleHeader(header), header != activeHeader {
                activeHeader = header
            }
            if let incoming = snapshot,
               let tid = payload.threadID ?? payload.activeHeader?.threadId {
                let existing = messagesByThread[tid] ?? []
                mergeJobs.removeValue(forKey: tid)?.cancel()
                if existing == incoming { return }
                if payload.event == .messageDelta, let changed = payload.messages,
                   let index = messageIndices[tid], index.count == existing.count,
                   !changed.isEmpty, changed.count < 8, !existing.contains(where: { $0.isOptimistic }),
                   incoming.allSatisfy({ index[$0.id] != nil }),
                   let groups = groupingByThread[tid], groups.count == existing.count {
                    var updated = existing
                    var simple = true
                    for row in incoming {
                        guard let i = index[row.id], existing[i].id == row.id else { simple = false; break }
                        let old = existing[i]
                        guard old.senderName == row.senderName, old.senderID == row.senderID,
                              old.senderAvatarURL == row.senderAvatarURL, old.isOutgoing == row.isOutgoing,
                              old.sectionTimestamp == row.sectionTimestamp, old.replyTo == row.replyTo,
                              old.text == row.text, old.deliveryStatus == row.deliveryStatus,
                              old.reactions.isEmpty == row.reactions.isEmpty,
                              old.seenByAvatars.isEmpty == row.seenByAvatars.isEmpty else { simple = false; break }
                        if old != row { updated[i] = row }
                    }
                    if simple {
                        if updated != existing { messagesByThread[tid] = updated }
                        return
                    }
                }
                if existing.count >= 100, detachedHistory[tid] == nil, payload.revision != nil {
                    mergeJobs[tid] = Task { [weak self] in
                        let output = await Task.detached(priority: .userInitiated) {
                            let base = existing.filter { !$0.id.hasPrefix("failed_") }
                            let merged = MessageReconciler.mergeMessageWindow(existing: base, incoming: incoming)
                            let rows = MessageReconciler.reconcileMessages(existing: base, incoming: merged)
                                + existing.filter { $0.id.hasPrefix("failed_") }
                            return (rows, MessageGrouping.compute(for: rows))
                        }.value
                        guard let self, !Task.isCancelled else { return }
                        mergeJobs[tid] = nil
                        guard messagesByThread[tid] == existing else {
                            if selectedThreadID == tid { engine.forceSync() }
                            return
                        }
                        setMessages(output.0, for: tid, prepared: output.1)
                    }
                    return
                }
                let interval = Self.perf.beginInterval("Merge")
                defer { Self.perf.endInterval("Merge", interval) }
                let failed = existing.filter { $0.id.hasPrefix("failed_") }
                let nonFailed = existing.filter { !$0.id.hasPrefix("failed_") }
                var confirmed = MessageReconciler.mergeMessageWindow(existing: nonFailed, incoming: incoming)
                if let older = detachedHistory[tid], !Set(older.map(\.id)).isDisjoint(with: confirmed.map(\.id)) {
                    confirmed = MessageReconciler.mergeMessageWindow(existing: older, incoming: confirmed)
                    detachedHistory[tid] = nil
                }
                let reconciled = MessageReconciler.reconcileMessages(existing: nonFailed, incoming: confirmed) + failed
                setMessages(reconciled, for: tid)
            }

        case .searchResults:
            if isNewChatSearchActive {
                newChatSearchResults = payload.searchResults ?? []
                newChatSearchHasCompleted = true
            } else {
                remoteSearchTimeoutTask?.cancel()
                remoteSearchTimeoutTask = nil
                isSearchingRemote = false
                remoteSearchResults = payload.searchResults ?? []
            }

        case .profile:
            if let profile = payload.profile,
               !profile.name.isEmpty || profile.avatarURL != nil || profile.username != nil || profile.nickname != nil {
                messengerProfile = profile
            }

        case .typing:
            isOtherTyping = payload.isTyping ?? false

        case .metrics:
            if let m = payload.metrics {
                metrics = m
            }

        case .lightspeedStatus:
            if let status = payload.lightspeedStatus {
                lightspeedStatus = status
                backend.setLightspeedActive(status.isAvailable && status.messageCount > 0)
            }

        case .connectionStatus:
            if let raw = payload.connectionStatus, let status = ConnectionStatus(rawValue: raw) {
                connectionStatus = status
            }

        case .messageAck:
            if let clientRequestID = payload.clientRequestID,
               let rawStatus = payload.fileSendStatus,
               let status = DeliveryAckStatus(rawValue: rawStatus) {
                applyMessageAck(SendMessageAck(
                    clientRequestID: clientRequestID,
                    threadID: payload.threadID ?? selectedThreadID ?? "",
                    serverMessageID: payload.serverMessageID,
                    status: status
                ))
            }

        }
    }

    private func shouldIgnoreStaleHeader(_ header: ActiveThreadHeader) -> Bool {
        guard let pendingID = pendingThreadSwitchID,
              let pendingAt = pendingThreadSwitchAt else {
            return false
        }
        if header.threadId == pendingID || Date().timeIntervalSince(pendingAt) >= 1.5 {
            pendingThreadSwitchID = nil
            pendingThreadSwitchAt = nil
            return false
        }
        return true
    }

    public static func reconcileMessages(existing: [ChatMessage], incoming: [ChatMessage]) -> [ChatMessage] {
        MessageReconciler.reconcileMessages(existing: existing, incoming: incoming)
    }

    static func mergeMessageWindow(existing: [ChatMessage], incoming: [ChatMessage]) -> [ChatMessage] {
        MessageReconciler.mergeMessageWindow(existing: existing, incoming: incoming)
    }

    private func notifyIfNewUnread(oldThreads: [ThreadItem], newThreads: [ThreadItem]) {
        guard notificationsEnabled, !oldThreads.isEmpty else { return }
        let oldByID = Dictionary(oldThreads.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for thread in newThreads where thread.isUnread && !thread.isMuted {
            let prev = oldByID[thread.id]
            if prev == nil || !prev!.isUnread || prev!.snippet != thread.snippet {
                if thread.id != selectedThreadID || !NSApp.isActive {
                    NotificationManager.shared.notifyIncomingMessage(
                        threadTitle: thread.title,
                        body: thread.snippet,
                        threadId: thread.id
                    )
                }
            }
        }
    }

    private func updateUnreadCount(titleCount: Int?) {
        let listUnread = threads.filter(\.isUnread).count
        let total = max(listUnread, titleCount ?? 0)
        unreadTotalCount = total
        NotificationManager.shared.updateDockBadge(unreadCount: total)
    }

    // MARK: - Native Auth Actions

    private func beginAuthSubmission() {
        isSubmittingAuth = true
        authSubmitResetTask?.cancel()
        authSubmitResetTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(10))
            guard !Task.isCancelled else { return }
            self?.isSubmittingAuth = false
        }
    }

    private func finishAuthSubmission() {
        authSubmitResetTask?.cancel()
        authSubmitResetTask = nil
        isSubmittingAuth = false
    }

    public func submitLogin(email: String, password: String) {
        let trimmedEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedEmail.isEmpty, !password.isEmpty else { return }
        beginAuthSubmission()
        engine.submitLogin(email: trimmedEmail, password: password)
    }

    public func continueSavedAccount() {
        beginAuthSubmission()
        engine.clickContinueAs()
    }

    public func switchAccount() {
        beginAuthSubmission()
        engine.clickSwitchAccount()
    }

    public func submitTwoFactorCode(_ code: String) {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        beginAuthSubmission()
        engine.submitTwoFactorCode(trimmed)
    }

    public func submitE2EEPin(_ pin: String) {
        let trimmed = pin.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        beginAuthSubmission()
        engine.submitE2EEPin(trimmed)
    }

    // MARK: - E2EE Restore Actions

    private func beginRestoreSubmission() {
        isSubmittingRestore = true
        restoreErrorMessage = nil
        restoreSubmitResetTask?.cancel()
        restoreSubmitResetTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(10))
            guard !Task.isCancelled else { return }
            self?.isSubmittingRestore = false
        }
    }

    private func finishRestoreSubmission() {
        restoreSubmitResetTask?.cancel()
        restoreSubmitResetTask = nil
        isSubmittingRestore = false
    }

    public func openRestoreMessagesSheet() {
        restoreErrorMessage = nil
        showRestoreSheet = true
        engine.openE2EERestore()
    }

    public func submitRestoreCode(_ code: String) {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        beginRestoreSubmission()
        engine.submitRestoreCode(trimmed) { [weak self] ok in
            guard let self else { return }
            if !ok {
                self.finishRestoreSubmission()
                self.restoreErrorMessage = "No active Messenger PIN prompt found yet. Click 'Open Prompt in Engine' or wait a moment for the dialog to open."
            }
        }
    }

    public func switchRestoreMethod(_ method: String) {
        restoreErrorMessage = nil
        engine.switchRestoreMethod(method)
    }

    public func returnToMessengerHome() {
        beginAuthSubmission()
        engine.returnToMessengerHome()
    }

    public func useFacebookFirstPartyLogin() {
        beginAuthSubmission()
        engine.startWithFacebookLogin()
    }

    @discardableResult
    public func importSessionCookies(rawInput: String) -> Bool {
        let parsed = MessengerWebEngine.parseSessionCookies(from: rawInput)
        return importParsedSessionCookies(parsed)
    }

    @discardableResult
    public func importSessionCookies(cUser: String, xs: String) -> Bool {
        let parsed = MessengerWebEngine.parseSessionCookies(cUser: cUser, xs: xs)
        return importParsedSessionCookies(parsed)
    }

    private func importParsedSessionCookies(_ parsed: [ParsedCookie]) -> Bool {
        let hasCUser = parsed.contains { $0.name == "c_user" && !$0.value.isEmpty }
        let hasXs = parsed.contains { $0.name == "xs" && !$0.value.isEmpty }
        guard hasCUser, hasXs else { return false }
        beginAuthSubmission()
        engine.importSessionCookies(parsed)
        return true
    }

    @discardableResult
    public func handleIncomingURL(_ url: URL) -> Bool {
        guard let decoded = Self.extractValidatedCookiePayload(from: url) else {
            return false
        }
        return importSessionCookies(rawInput: decoded)
    }

    @discardableResult
    public func stageIncomingURLForConfirmation(_ url: URL) -> Bool {
        guard let decoded = Self.extractValidatedCookiePayload(from: url) else {
            return false
        }
        pendingCookieImportRaw = decoded
        return true
    }

    private static func extractValidatedCookiePayload(from url: URL) -> String? {
        guard url.scheme?.lowercased() == "messengernative",
              url.host?.lowercased() == "import",
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let rawData = components.queryItems?.first(where: { $0.name == "data" })?.value,
              !rawData.isEmpty else {
            return nil
        }

        let decoded = decodeBase64URL(rawData) ?? rawData
        let parsed = MessengerWebEngine.parseSessionCookies(from: decoded)
        let hasCUser = parsed.contains { $0.name == "c_user" && !$0.value.isEmpty }
        let hasXs = parsed.contains { $0.name == "xs" && !$0.value.isEmpty }
        return (hasCUser && hasXs) ? decoded : nil
    }

    public func confirmPendingCookieImport() {
        guard let raw = pendingCookieImportRaw else { return }
        pendingCookieImportRaw = nil
        _ = importSessionCookies(rawInput: raw)
    }

    public func cancelPendingCookieImport() {
        pendingCookieImportRaw = nil
    }

    private static func decodeBase64URL(_ input: String) -> String? {
        var base64 = input
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = base64.count % 4
        if remainder > 0 {
            base64 += String(repeating: "=", count: 4 - remainder)
        }
        guard let data = Data(base64Encoded: base64),
              let decoded = String(data: data, encoding: .utf8) else {
            return nil
        }
        return decoded
    }

    public func runBrowserCookieGrabber(mode: String) {
        guard !isGrabbingBrowserCookies else { return }
        guard mode == "--from-browser" || mode == "--login" else { return }

        guard let scriptURL = Self.locateCookieGrabberScript() else {
            browserGrabErrorMessage = "Cookie helper script (grab_messenger_cookies.py) was not found."
            return
        }

        isGrabbingBrowserCookies = true
        browserGrabErrorMessage = nil
        browserGrabStatusMessage = (mode == "--login")
            ? "Waiting for browser login…"
            : "Reading browser cookies…"

        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) { () -> (Int32, String, String) in
                Self.runCookieGrabberProcess(scriptURL: scriptURL, mode: mode)
            }.value

            guard let self else { return }
            self.isGrabbingBrowserCookies = false
            self.browserGrabStatusMessage = nil

            let (status, stdout, stderr) = result
            if status == 0 {
                if self.importSessionCookies(rawInput: stdout) {
                    self.browserGrabErrorMessage = nil
                } else {
                    self.browserGrabErrorMessage = "Browser cookies did not contain a valid Messenger session (c_user & xs)."
                }
            } else {
                let trimmedErr = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                self.browserGrabErrorMessage = trimmedErr.isEmpty
                    ? "Could not capture Messenger session cookies from browser."
                    : trimmedErr
            }
        }
    }

    private nonisolated static func runCookieGrabberProcess(scriptURL: URL, mode: String) -> (Int32, String, String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["python3", scriptURL.path, mode, "--print-only"]

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        do {
            try process.run()
        } catch {
            return (-1, "", error.localizedDescription)
        }

        final class DataBox: @unchecked Sendable {
            var data = Data()
        }
        let outBox = DataBox()
        let errBox = DataBox()
        let outHandle = stdoutPipe.fileHandleForReading
        let errHandle = stderrPipe.fileHandleForReading
        let group = DispatchGroup()

        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            outBox.data = outHandle.readDataToEndOfFile()
            group.leave()
        }
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            errBox.data = errHandle.readDataToEndOfFile()
            group.leave()
        }

        process.waitUntilExit()
        group.wait()

        let outStr = String(data: outBox.data, encoding: .utf8) ?? ""
        let errStr = String(data: errBox.data, encoding: .utf8) ?? ""
        return (process.terminationStatus, outStr, errStr)
    }

    private static func locateCookieGrabberScript() -> URL? {
        var candidates: [URL] = []
        if let resourceURL = Bundle.main.resourceURL {
            candidates.append(resourceURL.appendingPathComponent("grab_messenger_cookies.py"))
        }
        candidates.append(
            Bundle.main.bundleURL
                .appendingPathComponent("Contents", isDirectory: true)
                .appendingPathComponent("Resources", isDirectory: true)
                .appendingPathComponent("grab_messenger_cookies.py")
        )
        candidates.append(
            URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
                .appendingPathComponent("scripts", isDirectory: true)
                .appendingPathComponent("grab_messenger_cookies.py")
        )
        return candidates.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    // MARK: - User Actions

    public func selectThread(_ thread: ThreadItem) {
        pendingThreadSwitchID = thread.id
        pendingThreadSwitchAt = Date()
        selectedThreadID = thread.id
        replyingToMessage = nil
        isOtherTyping = false
        composerFocusTrigger += 1

        openThreadTask?.cancel()
        openThreadTask = nil
        threadLoadWatchdogTask?.cancel()
        threadLoadWatchdogTask = nil

        if !(messagesByThread[thread.id] ?? []).isEmpty {
            threadLoadState = .idle
            backend.selectThread(href: thread.href)
            return
        }

        beginCompilerOpenThread(id: thread.id, href: thread.href)
    }

    public func retryActiveThreadLoad() {
        guard let tid = selectedThreadID ?? activeHeader?.threadId else { return }
        let href = activeThread?.href
            ?? (activeHeader?.threadId == tid ? activeHeader?.href : nil)
            ?? "/t/\(tid)/"
        openThreadTask?.cancel()
        threadLoadWatchdogTask?.cancel()
        threadLoadWatchdogTask = nil
        beginCompilerOpenThread(id: tid, href: href)
    }

    private func beginCompilerOpenThread(id threadID: String, href: String) {
        threadLoadState = .loading(threadID: threadID)
        let activeBackend = backend
        openThreadTask = Task { [weak self] in
            do {
                let response = try await activeBackend.openThread(
                    threadID: threadID,
                    href: href,
                    timeoutSeconds: 10
                )
                guard let self, !Task.isCancelled, self.selectedThreadID == threadID else { return }
                let snapshot = response.data
                if let header = snapshot.header {
                    self.activeHeader = header
                }
                if !snapshot.messages.isEmpty {
                    let existing = self.messagesByThread[threadID] ?? []
                    let failed = existing.filter { $0.id.hasPrefix("failed_") }
                    let merged = MessageReconciler.reconcileMessages(
                        existing: existing.filter { !$0.id.hasPrefix("failed_") },
                        incoming: snapshot.messages
                    ) + failed
                    self.setMessages(merged, for: threadID)
                }
                self.historyReachedBeginning = snapshot.historyExhausted
                self.threadLoadState = .idle
            } catch BackendError.cancelled {
                return
            } catch {
                guard let self, !Task.isCancelled, self.selectedThreadID == threadID else { return }
                if (self.messagesByThread[threadID] ?? []).isEmpty {
                    self.threadLoadState = .emptyTimeout(threadID: threadID)
                } else {
                    self.threadLoadState = .idle
                }
            }
        }
    }

    private func beginThreadLoadWatchdog(for thread: ThreadItem) {
        let tid = thread.id
        let shouldAutoRecover = thread.isE2EE || thread.snippet.isEmpty || thread.isUnread
        threadLoadState = .loading(threadID: tid)
        threadLoadWatchdogTask = Task { [weak self] in
            guard let self else { return }
            try? await Task.sleep(for: threadLoadTimings.initialWait)
            guard !Task.isCancelled,
                  selectedThreadID == tid,
                  (messagesByThread[tid] ?? []).isEmpty else { return }

            onForceSync?()
            try? await Task.sleep(for: threadLoadTimings.nudgeWait)
            guard !Task.isCancelled,
                  selectedThreadID == tid,
                  (messagesByThread[tid] ?? []).isEmpty else { return }

            // When ReStore is alive, retry SPA navigation once before ever resorting to a full page reload
            if lightspeedStatus.isAvailable {
                engine.selectThread(href: thread.href)
                onForceSync?()
                try? await Task.sleep(for: threadLoadTimings.nudgeWait)
                guard !Task.isCancelled,
                      selectedThreadID == tid,
                      (messagesByThread[tid] ?? []).isEmpty else { return }
            }

            let now = Date()
            let cooldownElapsed = lastThreadHardReloadAt[tid].map {
                now.timeIntervalSince($0) >= threadLoadTimings.reloadCooldown
            } ?? true

            if shouldAutoRecover && cooldownElapsed {
                await runRecoveryWait(for: tid, href: thread.href)
            } else {
                threadLoadState = .emptyTimeout(threadID: tid)
            }
        }
    }

    private func runRecoveryWait(for threadID: String, href: String) async {
        lastThreadHardReloadAt[threadID] = Date()
        threadLoadState = .recovering(threadID: threadID)
        onHardReloadThread?(href)

        let total = threadLoadTimings.recoveryWait
        let firstPoll = total / 3
        let secondPoll = total / 3
        let finalWait = total - firstPoll - secondPoll

        for wait in [firstPoll, secondPoll, finalWait] {
            try? await Task.sleep(for: wait)
            guard !Task.isCancelled,
                  selectedThreadID == threadID,
                  (messagesByThread[threadID] ?? []).isEmpty else { return }
            onForceSync?()
        }

        guard !Task.isCancelled,
              selectedThreadID == threadID,
              (messagesByThread[threadID] ?? []).isEmpty else { return }
        threadLoadState = .emptyTimeout(threadID: threadID)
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
        engine.selectSearchResult(index: result.index)
    }

    public func switchFolder(_ folder: InboxFolder) {
        let changed = selectedFolder != folder
        selectedFolder = folder
        resetPaging()
        didExpandThreadList = false
        pendingThreadSwitchID = nil
        pendingThreadSwitchAt = nil
        threadLoadWatchdogTask?.cancel()
        threadLoadWatchdogTask = nil
        threadLoadState = .idle
        if changed {
            threads = []
            beginThreadListLoading()
        }
        engine.switchFolder(folder)
    }

    private func beginThreadListLoading() {
        threadListLoadingTimeoutTask?.cancel()
        isLoadingThreads = true
        threadListLoadingTimeoutTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(6))
            guard let self, !Task.isCancelled else { return }
            self.isLoadingThreads = false
        }
    }

    private func setMessages(_ messages: [ChatMessage], for threadID: String, prepared: [MessageGroupInfo]? = nil) {
        if !messages.isEmpty && threadID == selectedThreadID {
            threadLoadWatchdogTask?.cancel()
            threadLoadWatchdogTask = nil
            threadLoadState = .idle
        }
        guard messagesByThread[threadID] != messages else { return }
        let interval = Self.perf.beginInterval("Publish")
        defer { Self.perf.endInterval("Publish", interval) }
        var rows = messages
        let groups = prepared ?? MessageGrouping.compute(for: rows)
        var cache = avatars[threadID] ?? [:]
        var start = 0
        for i in rows.indices where !groups[i].sameNext {
            let run = rows[start...i]
            let id = run.compactMap(\.senderID).first
            let url = run.compactMap(\.senderAvatarURL).last ?? id.flatMap { cache[$0] }
            if let id, let url { cache[id] = url }
            if let url, !rows[i].isOutgoing {
                for j in start...i where rows[j].senderAvatarURL == nil { rows[j].senderAvatarURL = url }
            }
            start = i + 1
        }
        avatars[threadID] = cache
        messageIndices[threadID] = Dictionary(rows.enumerated().map { ($0.element.id, $0.offset) },
                                               uniquingKeysWith: { first, _ in first })
        messagesByThread[threadID] = rows
        groupingByThread[threadID] = groups
        var senders = Set<String>()
        for row in rows where !row.isOutgoing && !row.senderName.isEmpty {
            senders.insert(row.senderName)
        }
        incomingSendersByThread[threadID] = senders
    }

    private func markMessageAsFailed(id messageID: String, in threadID: String) {
        guard var list = messagesByThread[threadID],
              let idx = list.firstIndex(where: { $0.id == messageID && $0.isOptimistic }) else { return }
        let old = list[idx]
        list[idx] = ChatMessage(
            id: "failed_\(old.id)",
            domIndex: old.domIndex,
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
            isOptimistic: false
        )
        setMessages(list, for: threadID)
    }

    private func markLatestOptimisticAsFailed(in threadID: String) {
        guard let opt = (messagesByThread[threadID] ?? []).last(where: { $0.isOptimistic }) else { return }
        markMessageAsFailed(id: opt.id, in: threadID)
    }

    public func sendCurrentDraft() {
        let text = currentDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !preparingReply, !replyFailed else { return }
        sendTextMessage(text, clearDraft: true)
    }

    private func sendTextMessage(_ text: String, clearDraft: Bool) {
        let tid = selectedThreadID ?? activeHeader?.threadId ?? "active"
        let existingMessages = messagesByThread[tid] ?? []
        let normalized = MessageReconciler.normalizeMessageText(text)
        let confirmedMatches = existingMessages
            .filter { !$0.isOptimistic && !$0.id.hasPrefix("failed_") }
            .suffix(10)
            .filter { $0.isOutgoing && MessageReconciler.normalizeMessageText($0.text) == normalized }
            .count
        let pendingOptimisticMatches = existingMessages
            .filter { $0.isOptimistic && $0.isOutgoing && MessageReconciler.normalizeMessageText($0.text) == normalized }
            .count
        let baselineCount = confirmedMatches + pendingOptimisticMatches
        let replyPreview: ReplyPreview? = replyingToMessage.map {
            ReplyPreview(senderName: $0.isOutgoing ? "You" : $0.senderName, snippet: $0.text, targetID: $0.id)
        }
        let replyRequestID = replyPreview == nil ? nil : replyRequest?.uuidString
        let optID = "opt_\(UUID().uuidString)"
        let optimistic = ChatMessage(
            id: optID,
            domIndex: existingMessages.count,
            senderName: "You",
            isOutgoing: true,
            text: text,
            timestampText: "Now",
            replyTo: replyPreview,
            deliveryStatus: "Sending",
            isOptimistic: true,
            optimisticCreatedAt: Date(),
            optimisticBaselineCount: baselineCount
        )
        setMessages(existingMessages + [optimistic], for: tid)
        if clearDraft {
            currentDraft = ""
            replyRequest = nil
            replyingToMessage = nil
            replyFailureStatus = nil
        }

        let activeBackend = backend
        Task { [weak self] in
            do {
                let response = try await activeBackend.sendMessage(
                    threadID: tid,
                    text: text,
                    replyToID: replyPreview?.targetID,
                    replyRequestID: replyRequestID,
                    clientRequestID: optID
                )
                guard let self else { return }
                let ack = response.data
                self.applyMessageAck(ack)
                if ack.status == .failed || ack.status == .timeout, let replyRequestID {
                    activeBackend.cancelReply(requestID: replyRequestID)
                }
            } catch {
                guard let self else { return }
                if let replyRequestID { activeBackend.cancelReply(requestID: replyRequestID) }
                self.markMessageAsFailed(id: optID, in: tid)
            }
        }

        Task { [weak self] in
            try? await Task.sleep(for: .seconds(12))
            guard let self, !Task.isCancelled else { return }
            if let current = (self.messagesByThread[tid] ?? []).first(where: { $0.id == optID && $0.isOptimistic }),
               current.deliveryStatus == "Sent" {
                try? await Task.sleep(for: .seconds(8))
                guard !Task.isCancelled else { return }
            }
            self.markMessageAsFailed(id: optID, in: tid)
        }
    }

    private func applyMessageAck(_ ack: SendMessageAck) {
        let tid = ack.threadID.isEmpty ? (selectedThreadID ?? activeHeader?.threadId ?? "active") : ack.threadID
        guard var list = messagesByThread[tid],
              let idx = list.firstIndex(where: { $0.id == ack.clientRequestID && $0.isOptimistic }) else { return }
        switch ack.status {
        case .accepted:
            break
        case .sent:
            let old = list[idx]
            if old.deliveryStatus != "Sent" {
                list[idx] = ChatMessage(
                    id: old.id,
                    domIndex: old.domIndex,
                    senderName: old.senderName,
                    senderID: old.senderID,
                    senderAvatarURL: old.senderAvatarURL,
                    isOutgoing: true,
                    text: old.text,
                    timestampText: old.timestampText,
                    timestampMs: old.timestampMs,
                    offlineThreadingID: old.offlineThreadingID,
                    sectionTimestamp: old.sectionTimestamp,
                    attachments: old.attachments,
                    reactions: old.reactions,
                    replyTo: old.replyTo,
                    deliveryStatus: "Sent",
                    seenByAvatars: old.seenByAvatars,
                    readReceipts: old.readReceipts,
                    dataSource: old.dataSource,
                    isOptimistic: true,
                    optimisticCreatedAt: old.optimisticCreatedAt,
                    optimisticBaselineCount: old.optimisticBaselineCount
                )
                setMessages(list, for: tid)
            }
        case .failed, .timeout:
            markMessageAsFailed(id: ack.clientRequestID, in: tid)
        }
    }

    public func retryFailedMessage(_ message: ChatMessage) {
        if let reply = message.replyTo {
            guard let target = activeMessages.first(where: { $0.id == reply.targetID }),
                  currentDraft.isEmpty, replyingToMessage == nil else { return }
            currentDraft = message.text
            startReply(to: target)
            deleteFailedMessage(message)
            return
        }
        guard replyingToMessage == nil else { return }
        deleteFailedMessage(message)
        sendTextMessage(message.text, clearDraft: false)
    }

    public func deleteFailedMessage(_ message: ChatMessage) {
        let tid = selectedThreadID ?? activeHeader?.threadId ?? "active"
        guard var list = messagesByThread[tid] else { return }
        list.removeAll { $0.id == message.id }
        setMessages(list, for: tid)
    }

    public func toggleMuteActiveThread() {
        guard let tid = selectedThreadID ?? activeHeader?.threadId else { return }
        engine.toggleMuteThread(threadID: tid)
    }

    public func sendQuickReaction() {
        engine.sendQuickReaction()
    }

    public func startCall(video: Bool) {
        engine.startCall(video: video)
    }

    public func sendFile(at url: URL) {
        guard let data = try? Data(contentsOf: url) else { return }
        sendFile(data: data, filename: url.lastPathComponent, mimeType: mimeType(for: url))
    }

    public func sendFile(data: Data, filename: String, mimeType: String) {
        if isSendingFile {
            pendingFileQueue.append((data: data, filename: filename, mimeType: mimeType))
            return
        }
        isSendingFile = true
        fileSendErrorMessage = nil
        engine.sendFile(data: data, filename: filename, mimeType: mimeType) { [weak self] started in
            guard let self, !started else { return }
            isSendingFile = false
            fileSendErrorMessage = "Messenger could not prepare the attachment."
            drainNextQueuedFile()
        }
    }

    private func drainNextQueuedFile() {
        guard !isSendingFile, !pendingFileQueue.isEmpty else { return }
        let next = pendingFileQueue.removeFirst()
        sendFile(data: next.data, filename: next.filename, mimeType: next.mimeType)
    }

    private func mimeType(for url: URL) -> String {
        let ext = url.pathExtension.lowercased()
        switch ext {
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        case "pdf": return "application/pdf"
        default: return "application/octet-stream"
        }
    }

    public func startReply(to message: ChatMessage) {
        guard !message.isOptimistic,
              let threadID = selectedThreadID ?? activeHeader?.threadId else { return }
        let request = UUID()
        replyRequest = request
        replyingToMessage = message
        preparingReply = true
        replyFailed = false
        replyFailureStatus = nil
        composerFocusTrigger += 1
        Task {
            let status = await replyPreparationOperation(message.id, threadID, request.uuidString)
            guard replyRequest == request, (selectedThreadID ?? activeHeader?.threadId) == threadID else { return }
            preparingReply = false
            replyFailed = !status.isPrepared
            replyFailureStatus = replyFailed ? status : nil
        }
    }

    public func cancelReply() {
        let active = replyingToMessage != nil || replyRequest != nil
        let requestID = replyRequest?.uuidString
        replyRequest = nil
        preparingReply = false
        replyFailed = false
        replyFailureStatus = nil
        replyingToMessage = nil
        if active, let requestID { engine.cancelReply(requestID: requestID) }
    }

    public func react(to message: ChatMessage, emoji: String) {
        guard !message.isOptimistic,
              let threadID = selectedThreadID ?? activeHeader?.threadId else { return }
        engine.reactToMessage(messageID: message.id, threadID: threadID, emoji: emoji)
    }

    public func openReactionDetails(for message: ChatMessage) {
        guard !message.reactions.isEmpty,
              let threadID = selectedThreadID ?? activeHeader?.threadId else { return }
        reactionDetailsTask?.cancel()
        inspectingReactionsForMessage = message
        reactionDetails = []
        isLoadingReactionDetails = true

        reactionDetailsTask = Task { [weak self, engine] in
            let details = await engine.fetchReactionDetails(messageID: message.id, threadID: threadID)
            guard let self, !Task.isCancelled, self.inspectingReactionsForMessage?.id == message.id else { return }
            self.reactionDetails = details
            self.isLoadingReactionDetails = false
        }
    }

    public func closeReactionDetails() {
        reactionDetailsTask?.cancel()
        reactionDetailsTask = nil
        inspectingReactionsForMessage = nil
        reactionDetails = []
        isLoadingReactionDetails = false
    }

    func readHistory() {
        if scrollMode == .jumpingToLatest { historyRequest = nil }
        scrollMode = .readingHistory
    }

    func jumpToLatest() {
        guard scrollMode != .jumpingToLatest, let tid = selectedThreadID ?? activeHeader?.threadId else { return }
        let request = UUID()
        historyRequest = request
        scrollMode = .jumpingToLatest
        isLoadingOlderMessages = false
        historyLoadNeedsRetry = false
        historyReachedBeginning = false
        let activeBackend = backend
        Task {
            let page = try? await activeBackend.jumpToLatest(requestID: request, threadID: tid).data
            guard historyRequest == request, tid == (selectedThreadID ?? activeHeader?.threadId) else { return }
            historyRequest = nil
            if let page, !page.isEmpty {
                let existing = messagesByThread[tid] ?? []
                let saved = existing.filter { !$0.isOptimistic && !$0.id.hasPrefix("failed_") }
                let overlap = !Set(saved.map(\.id)).isDisjoint(with: page.map(\.id))
                if !overlap && !saved.isEmpty { detachedHistory[tid] = saved }
                let latest = MessageReconciler.mergeMessageWindow(existing: overlap ? saved : [], incoming: page)
                setMessages(MessageReconciler.reconcileMessages(existing: existing, incoming: latest)
                    + existing.filter { $0.id.hasPrefix("failed_") }, for: tid)
            }
            scrollMode = .followingLatest
            renderedMessageWindowCount = Self.initialRenderWindow
            activeBackend.forceSync()
            latestRevision += 1
        }
    }

    public func loadOlderMessages() {
        let cachedCount = activeMessages.count
        if cachedCount > renderedMessageWindowCount {
            renderedMessageWindowCount = min(cachedCount, renderedMessageWindowCount + Self.renderWindowStep)
            historyLoadNeedsRetry = false
            return
        }
        guard !historyReachedBeginning, !isLoadingOlderMessages else { return }
        readHistory()
        guard historyRequest == nil,
              let threadID = selectedThreadID ?? activeHeader?.threadId,
              let oldestID = activeMessages.first(where: { !$0.isOptimistic && !$0.id.hasPrefix("failed_") })?.id else { return }
        let requestID = UUID()
        historyRequest = requestID
        isLoadingOlderMessages = true
        historyLoadNeedsRetry = false
        historyReachedBeginning = false
        let activeBackend = backend
        Task { [weak self] in
            do {
                let response = try await activeBackend.fetchOlderMessages(requestID: requestID, threadID: threadID, oldestID: oldestID)
                guard let self, historyRequest == requestID else { return }
                let incoming = response.data
                if !incoming.isEmpty {
                    let current = messagesByThread[threadID] ?? []
                    let failed = current.filter { $0.id.hasPrefix("failed_") }
                    let confirmed = current.filter { !$0.id.hasPrefix("failed_") }
                    let computed = await Task.detached(priority: .userInitiated) { () -> ([ChatMessage], [MessageGroupInfo])? in
                        guard let merged = MessageReconciler.mergeOlderMessageWindow(
                            existing: confirmed,
                            incoming: incoming,
                            oldestID: oldestID
                        ) else {
                            return nil
                        }
                        let reconciled = MessageReconciler.reconcileMessages(existing: confirmed, incoming: merged)
                        let groups = MessageGrouping.compute(for: reconciled)
                        return (reconciled, groups)
                    }.value
                    guard historyRequest == requestID else { return }
                    if let computed {
                        let combined = computed.0 + failed
                        let combinedGroups = failed.isEmpty ? computed.1 : MessageGrouping.compute(for: combined)
                        renderedMessageWindowCount = min(combined.count, renderedMessageWindowCount + Self.renderWindowStep)
                        setMessages(combined, for: threadID, prepared: combinedGroups)
                    } else {
                        historyLoadNeedsRetry = true
                    }
                }
                historyRequest = nil
                isLoadingOlderMessages = false
                if let first = activeMessages.first, first.id != oldestID, !first.isOptimistic,
                   activeMessages.contains(where: { $0.id == oldestID }) {
                    historyLoadNeedsRetry = false
                    return
                }
                historyReachedBeginning = !response.hasMore
                historyLoadNeedsRetry = historyLoadNeedsRetry || (incoming.isEmpty && response.hasMore)
            } catch {
                guard let self, historyRequest == requestID else { return }
                historyRequest = nil
                isLoadingOlderMessages = false
                historyLoadNeedsRetry = true
            }
        }
    }

    private func resetPaging() {
        threadLoadRequest = nil
        isLoadingMoreThreads = false
        threadRetry = false
        lastThreadLoadAttemptAt = .distantPast
    }

    public func triggerRemoteSearch() {
        let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        remoteSearchTimeoutTask?.cancel()
        remoteSearchTimeoutTask = nil
        if !trimmed.isEmpty {
            threadLoadRequest = nil
            isLoadingMoreThreads = false
        }
        if trimmed.count >= 2 {
            isSearchingRemote = true
            remoteSearchTimeoutTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(4))
                guard let self, !Task.isCancelled else { return }
                self.isSearchingRemote = false
            }
        } else {
            isSearchingRemote = false
        }
        engine.searchThreads(searchQuery)
    }

    public func loadMoreChatsIfNeeded(offset: CGFloat, maxOffset: CGFloat) {
        guard selectedFolder == .chats,
              searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !isLoadingMoreThreads, !threads.isEmpty, !isNewChatSearchActive,
              maxOffset == 0 || ThreadListReconciler.isNearEnd(offset: offset, maxOffset: maxOffset),
              Date().timeIntervalSince(lastThreadLoadAttemptAt) >= 1.5 else { return }

        lastThreadLoadAttemptAt = Date()
        let requestID = UUID()
        threadLoadRequest = requestID
        let known = threads.map(\.id)
        threadRetry = false
        isLoadingMoreThreads = true
        let activeBackend = backend
        Task { [weak self] in
            let loadedThreads = (try? await activeBackend.loadMoreThreads(requestID: requestID, knownIDs: known).data) ?? []
            guard let self, threadLoadRequest == requestID else { return }
            if !loadedThreads.isEmpty && selectedFolder == .chats {
                let oldCount = threads.count
                threads = ThreadListReconciler.merge(
                    existing: threads,
                    incoming: loadedThreads,
                    appendNewItems: true
                )
                if threads.count > oldCount {
                    didExpandThreadList = true
                    updateUnreadCount(titleCount: unreadTotalCount)
                }
            }
            threadRetry = threads.count <= known.count
            lastThreadLoadAttemptAt = .distantPast
            threadLoadRequest = nil
            isLoadingMoreThreads = false
        }
    }

    public func openNewChat() {
        resetPaging()
        isNewChatSearchActive = true
        newChatSearchQuery = ""
        newChatSearchResults = []
        newChatSearchHasCompleted = false
        showNewChatSheet = true
        engine.searchThreads("")
    }

    public func searchNewChatRecipients(_ query: String) {
        newChatSearchQuery = query
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else {
            newChatSearchResults = []
            newChatSearchHasCompleted = false
            engine.searchThreads("")
            return
        }
        newChatSearchHasCompleted = false
        engine.searchThreads(query)
    }

    public func selectNewChatRecipient(_ result: RemoteSearchResult) {
        engine.selectSearchResult(index: result.index)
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
        engine.searchThreads(searchQuery)
    }
}
