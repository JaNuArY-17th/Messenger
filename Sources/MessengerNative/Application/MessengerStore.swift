import AppKit
import Foundation
import Observation
import OSLog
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

struct PendingFileSend: Sendable {
    enum Source: Sendable {
        case file(URL)
        case data(Data, filename: String, mimeType: String)
    }

    let source: Source
    let threadID: String
}

private final class MessageTimestampIndex {
    var values: [String: Int64] = [:]
}

@MainActor
private final class MessageGroupingCache {
    private var values: [String: MessageGroupInfo] = [:]

    func info(for messageID: String) -> MessageGroupInfo? {
        values[messageID]
    }

    func replace(with newValues: [String: MessageGroupInfo]) {
        values = newValues
    }

    func merge(_ updates: [String: MessageGroupInfo]) {
        for (messageID, info) in updates {
            values[messageID] = info
        }
    }
}

@MainActor
@Observable
public final class MessengerStore {
    private static let logger = Logger(subsystem: "com.local.messengernative", category: "SecureHistory")
    private var nativeBackendSocketPath: String?
    private var nativeEventTask: Task<Void, Never>?
    private var nativeEventCursor: Int64 = 0
    private var historyStatusTask: Task<Void, Never>?
    private var historyStatusLoadTask: Task<Void, Never>?
    private var typingPollTask: Task<Void, Never>?
    private var outgoingTyping = OutgoingTypingCoordinator()
    private var typingSendChain: Task<Void, Never>?
    private var activeThreadLoadTask: Task<Void, Never>?
    private var activeThreadSelectionGeneration: UInt64 = 0
    private var draftSaveTasks: [String: Task<Void, Never>] = [:]
    private var draftRevisionByKey: [String: UInt64] = [:]

    // Auth & connection
    public var authState: AuthState = .loading
    private var startupTask: Task<Void, Never>?
    public var isSubmittingAuth: Bool = false
    public var isGrabbingBrowserCookies: Bool = false
    public var browserGrabStatusMessage: String?
    public var browserGrabErrorMessage: String?
    private var authTask: Task<Void, Never>?
    private var profileRefreshTask: Task<Void, Never>?
    private var lastAvatarRefresh: Date?
    private var sessionPersistenceTask: Task<Void, Never>?
    private var authSubmitResetTask: Task<Void, Never>?

    // E2EE Restore
    public var isE2EEPinChallengeDismissed: Bool = false
    public var isE2EEPinChallengeActive: Bool {
        !isE2EEPinChallengeDismissed && encryptedHistoryStatus?.state == "pin_required"
    }
    public var showRestoreSheet: Bool = false
    public var isSubmittingRestore: Bool = false
    public var restoreErrorMessage: String?
    var encryptedHistoryStatus: BackendHistoryStatus?

    // Data
    public var selectedFolder: InboxFolder = .chats
    public var messengerProfile: MessengerProfile?
    public var threads: [ThreadItem] = []
    private var threadGeneration: UInt64 = 0
    private var threadPageCursor: BackendThreadPageCursor?
    private var threadPageFolder: InboxFolder?
    private(set) var hasMoreThreads = false
    private(set) var isLoadingMoreThreads = false
    private(set) var uncertainSends: [BackendUncertainSend] = []
    public var remoteSearchResults: [RemoteSearchResult] = []
    public var newChatSearchResults: [RemoteSearchResult] = []
    public var newChatSearchHasCompleted = false
    public var selectedThreadID: String? {
        didSet {
            if oldValue != selectedThreadID {
                typingPollTask?.cancel()
                typingPollTask = nil
                isOtherTyping = false
                if let previousThreadID = oldValue,
                   let action = outgoingTyping.forcedStop() {
                    dispatchOutgoingTypingAction(action, threadID: previousThreadID)
                }
                // Editing context belongs to the previous thread: drop it and
                // restore the draft that was there before the edit prefill.
                if editingMessageID != nil {
                    editingMessageID = nil
                }
                restoreDraftBeforeEditing()
                historyRequest = nil
                isLoadingOlderMessages = false
                historyLoadNeedsRetry = false
                hasMoreCachedHistory = false
                historyHasMoreBefore = nil
                historyAvailability = "unknown"
                historyConnectionStatus = "disconnected"
                // Member list belongs to the previous thread.
                threadParticipants = []
                participantSearchResults = []
                participantSearchQuery = ""
            }
        }
    }
    public var activeHeader: ActiveThreadHeader?
    public var messagesByThread: [String: [ChatMessage]] = [:]
    private var messageTimestampsByThread: [String: MessageTimestampIndex] = [:]
    public private(set) var isLoadingOlderMessages = false
    private(set) var hasMoreCachedHistory = false
    private(set) var historyHasMoreBefore: Bool?
    private(set) var historyAvailability = "unknown"
    private(set) var historyConnectionStatus = "disconnected"
    public var draftsByThread: [String: String] = [:]
    public var replyingToMessage: ChatMessage?
    public var editingMessageID: String? = nil
    /// Draft text (and its thread) that was in the composer before edit prefill,
    /// so cancel/success/thread-switch can restore it instead of losing it.
    private var draftBeforeEditing: (threadID: String, text: String)?
    /// Set while drafts are written programmatically (edit prefill/restore) so
    /// the outgoing-typing indicator is not fired as if the user typed it.
    private var suppressDraftTypingDispatch = false
    public var preparingReply: Bool = false
    public var replyFailed: Bool = false
    public var replyFailureMessage: String?
    public private(set) var isSendingFile = false
    public var fileSendErrorMessage: String?
    public private(set) var stickerCatalog: [BackendStickerItem] = []
    public private(set) var gifCatalog: [BackendGifItem] = []
    public private(set) var isLoadingStickers = false
    public private(set) var isLoadingGifs = false
    public var stickerCatalogErrorMessage: String?
    public var gifCatalogErrorMessage: String?
    public private(set) var isSendingPickerMedia = false
    private var stickerCatalogRequest: UUID?
    private var gifCatalogRequest: UUID?
    private var pendingFileQueue: [PendingFileSend] = []
    public var isOtherTyping: Bool = false
    private var pendingThreadSwitchID: String?
    private var pendingThreadSwitchAt: Date?
    private var historyRequest: UUID?
    private(set) var historyLoadNeedsRetry = false
    public var isLoadingThreads: Bool = false
    public var isSearchingRemote: Bool = false
    public var threadBackfillBatchCount: Int = -1
    public var threadBackfillDelayMs: Int = 2000
    public private(set) var threadBackfillStatus: String = "idle"
    public private(set) var threadBackfillPagesLoaded: Int = 0
    public var threadLoadState: ThreadLoadState = .idle
    public var latestRevision: Int = 0
    public var incomingSendersByThread: [String: Set<String>] = [:]
    public var inspectingReactionsForMessage: ChatMessage?
    public var reactionDetails: [MessageReactionDetail] = []
    public var isLoadingReactionDetails: Bool = false
    private var reactionDetailsByMessageID: [String: [MessageReactionDetail]] = [:]
    private var threadIsGroupByID: [String: Bool] = [:]
    private var isNewChatSearchActive = false
    private var groupingByMessageIDByThread: [String: MessageGroupingCache] = [:]
    private var groupingGenerationByThread: [String: UInt64] = [:]
    private var groupingRevisionByThread: [String: UInt64] = [:]
    private var initialHistoryFetchedThreads: Set<String> = []

    // UI state
    public var searchQuery: String = ""
    public var showUnreadOnly: Bool = false
    public var showQuickSwitcher: Bool = false
    public var showThreadInfo: Bool = false
    public var showNewChatSheet: Bool = false
    public var newChatSearchQuery: String = ""
    public var previewImageURL: String?
    public var unreadTotalCount: Int = 0
    public var composerFocusTrigger: Int = 0
    public var searchFocusTrigger: Int = 0

    private enum PrefKey {
        static let accentTheme = "messenger.pref.accentTheme"
        static let bubbleDensity = "messenger.pref.bubbleDensity"
        static let messageFontSize = "messenger.pref.messageFontSize"
        static let bubbleCornerRadius = "messenger.pref.bubbleCornerRadius"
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

    public var activeMessages: [ChatMessage] {
        guard let tid = selectedThreadID ?? activeHeader?.threadId else { return [] }
        return messagesByThread[tid] ?? []
    }

    public var renderedMessages: [ChatMessage] {
        activeMessages
    }

    public var renderedMessageGrouping: [MessageGroupInfo] {
        renderedMessages.map { messageGroupingInfo(for: $0.id) }
    }

    public var historyReachedBeginning: Bool {
        !hasMoreCachedHistory && historyHasMoreBefore == false
    }

    public var hasHiddenCachedOlderMessages: Bool {
        hasMoreCachedHistory
    }

    func indexForVisibleMessage(_ id: String) -> Int? {
        activeMessages.firstIndex(where: { $0.id == id })
    }

    public func messageGroupingInfo(for messageID: String) -> MessageGroupInfo {
        guard let tid = selectedThreadID ?? activeHeader?.threadId else {
            return MessageGroupInfo(position: .single, samePrev: false, sameNext: false, isThreadFinal: false)
        }
        // Reading the revision makes SwiftUI observe in-place changes to the reference cache.
        _ = groupingRevisionByThread[tid]
        return groupingByMessageIDByThread[tid]?.info(for: messageID)
            ?? MessageGroupInfo(position: .single, samePrev: false, sameNext: false, isThreadFinal: false)
    }

    var activeThreadIsEncrypted: Bool {
        let id = selectedThreadID ?? activeHeader?.threadId
        let header = activeHeader?.threadId == id ? activeHeader : nil
        let thread = activeThread
        return header?.isE2EE == true || header?.href.contains("/e2ee/") == true
            || thread?.isE2EE == true || thread?.href.contains("/e2ee/") == true
    }

    var e2eeRestoreAvailable: Bool {
        historyAvailability == "restore_required" || encryptedHistoryStatus?.state == "pin_required"
    }

    public var activeThread: ThreadItem? {
        guard let tid = selectedThreadID ?? activeHeader?.threadId else { return nil }
        return threads.first(where: { $0.id == tid })
    }

    public var currentDraft: String {
        get {
            guard let tid = selectedThreadID ?? activeHeader?.threadId else { return "" }
            return draftsByThread[draftKey(accountID: BackendProcess.shared.activeAccountID, threadID: tid)] ?? ""
        }
        set {
            guard let tid = selectedThreadID ?? activeHeader?.threadId else { return }
            let accountID = BackendProcess.shared.activeAccountID
            let key = draftKey(accountID: accountID, threadID: tid)
            guard draftsByThread[key] != newValue else { return }
            draftsByThread[key] = newValue
            scheduleDraftSave(accountID: accountID, threadID: tid, key: key, body: newValue)
            let isComposing = !newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            if !suppressDraftTypingDispatch,
               let action = outgoingTyping.draftChanged(isTyping: isComposing) {
                dispatchOutgoingTypingAction(action, threadID: tid)
            }
        }
    }

    private func draftKey(accountID: String?, threadID: String) -> String {
        "\(accountID ?? "unscoped"):\(threadID)"
    }

    private func loadDraft(accountID: String, threadID: String, socketPath: String) {
        let key = draftKey(accountID: accountID, threadID: threadID)
        let revision = draftRevisionByKey[key, default: 0]
        Task { [weak self] in
            do {
                let draft = try await BackendAPIClient(socketPath: socketPath, accountID: accountID).draft(threadID: threadID)
                guard let self,
                      self.nativeBackendSocketPath == socketPath,
                      BackendProcess.shared.activeAccountID == accountID,
                      self.selectedThreadID == threadID,
                      self.draftRevisionByKey[key, default: 0] == revision else { return }
                self.draftsByThread[key] = draft.body
            } catch {
                // Draft restoration is opportunistic; typing and sending should stay responsive.
            }
        }
    }

    private func scheduleDraftSave(accountID: String?, threadID: String, key: String, body: String) {
        guard let accountID, let socketPath = nativeBackendSocketPath,
              BackendProcess.shared.activeAccountID == accountID else { return }
        let revision = draftRevisionByKey[key, default: 0] &+ 1
        draftRevisionByKey[key] = revision
        let previousSave = draftSaveTasks[key]
        draftSaveTasks[key]?.cancel()
        draftSaveTasks[key] = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(350))
                try Task.checkCancellation()
                await previousSave?.value
                try Task.checkCancellation()
                try await BackendAPIClient(socketPath: socketPath, accountID: accountID).saveDraft(threadID: threadID, body: body)
            } catch {
                return
            }
            guard let self, self.draftRevisionByKey[key] == revision else { return }
            self.draftSaveTasks[key] = nil
        }
    }

    // Outgoing typing indicators are best-effort: failures are swallowed and
    // never surface as composer errors. Requests are serialized per store so a
    // rapid stop/start sequence cannot be reordered by the transport.
    private func dispatchOutgoingTypingAction(_ action: OutgoingTypingAction, threadID: String) {
        guard let socketPath = nativeBackendSocketPath,
              let accountID = BackendProcess.shared.activeAccountID else { return }
        let previous = typingSendChain
        typingSendChain = Task { [weak self] in
            _ = await previous?.value
            guard let self,
                  self.nativeBackendSocketPath == socketPath,
                  BackendProcess.shared.activeAccountID == accountID else { return }
            _ = try? await BackendAPIClient(socketPath: socketPath, accountID: accountID)
                .sendTyping(threadID: threadID, typing: action == .start)
        }
    }

    public init() {
        let defaults = UserDefaults.standard
        self.accentTheme = defaults.string(forKey: PrefKey.accentTheme).flatMap(AccentTheme.init(rawValue:)) ?? .messengerBlue
        self.bubbleDensity = defaults.string(forKey: PrefKey.bubbleDensity).flatMap(BubbleDensity.init(rawValue:)) ?? .comfortable
        let savedFontSize = defaults.double(forKey: PrefKey.messageFontSize)
        self.messageFontSize = savedFontSize > 0 ? savedFontSize : 14.0
        let savedRadius = defaults.double(forKey: PrefKey.bubbleCornerRadius)
        self.bubbleCornerRadius = savedRadius > 0 ? savedRadius : 18.0
        self.appLanguage = defaults.string(forKey: PrefKey.appLanguage).flatMap(AppLanguage.init(rawValue:)) ?? .system
        self.notificationsEnabled = defaults.object(forKey: PrefKey.notificationsEnabled) as? Bool ?? true

        NotificationManager.shared.isEnabled = notificationsEnabled
        NotificationManager.shared.onOpenThread = { [weak self] threadId in
            guard let self else { return }
            if let thread = self.threads.first(where: { $0.id == threadId }) {
                self.selectThread(thread)
            } else {
                self.selectThreadByID(threadId)
            }
        }

        NotificationManager.shared.requestAuthorizationIfNeeded()
    }

    public static func reconcileMessages(existing: [ChatMessage], incoming: [ChatMessage]) -> [ChatMessage] {
        MessageReconciler.reconcileMessages(existing: existing, incoming: incoming)
    }

    static func mergeMessageWindow(existing: [ChatMessage], incoming: [ChatMessage]) -> [ChatMessage] {
        MessageReconciler.mergeMessageWindow(existing: existing, incoming: incoming)
    }

    private func notifyNewUnread(_ candidates: [ThreadItem]) {
        guard notificationsEnabled else { return }
        for thread in candidates {
            if thread.id != selectedThreadID || !NSApp.isActive {
                NotificationManager.shared.notifyIncomingMessage(
                    threadTitle: thread.title,
                    body: thread.snippet,
                    threadId: thread.id
                )
            }
        }
    }

    private func updateUnreadCount(titleCount: Int?) {
        let total = titleCount ?? threads.lazy.filter(\.isUnread).count
        unreadTotalCount = total
        NotificationManager.shared.updateDockBadge(unreadCount: total)
    }

    // MARK: - Native Auth Actions

    private func beginAuthSubmission() {
        isSubmittingAuth = true
        authSubmitResetTask?.cancel()
        authSubmitResetTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(120))
            guard !Task.isCancelled else { return }
            self?.isSubmittingAuth = false
        }
    }

    private func finishAuthSubmission() {
        authSubmitResetTask?.cancel()
        authSubmitResetTask = nil
        isSubmittingAuth = false
    }

    private func waitForBackendReady(_ api: BackendAPIClient) async -> Bool {
        for _ in 0..<100 {
            if (try? await api.health().status) == "ready" { return true }
            do {
                try await Task.sleep(for: .milliseconds(100))
            } catch {
                return false
            }
        }
        return false
    }

    public func importSessionCookies(cUser: String, xs: String, datr: String = "") -> Bool {
        let trimmedCUser = cUser.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedXs = xs.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedDatr = datr.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedCUser.isEmpty, !trimmedXs.isEmpty, !trimmedDatr.isEmpty else {
            return false
        }
        submitSessionCookies([
            "c_user": trimmedCUser,
            "xs": trimmedXs,
            "datr": trimmedDatr
        ])
        return true
    }

    @discardableResult
    public func importSessionCookies(rawInput: String) -> Bool {
        let parsed = Self.parseSessionCookies(from: rawInput)
        guard Self.hasRequiredSessionCookies(parsed) else {
            return false
        }
        submitSessionCookies(parsed)
        return true
    }

    static func hasRequiredSessionCookies(_ cookies: [String: String]) -> Bool {
        let required = ["c_user", "xs", "datr"]
        return required.allSatisfy { !(cookies[$0]?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) }
    }

    static func isASCIIDigit(_ character: Character) -> Bool {
        let scalars = character.unicodeScalars
        guard scalars.count == 1, let scalar = scalars.first else { return false }
        return (48...57).contains(scalar.value)
    }

    static func isSixDigitRestorePIN(_ value: String) -> Bool {
        value.count == 6 && value.allSatisfy(isASCIIDigit)
    }

    static func historyRestoreFailureMessage(state: String, error: String?) -> String {
        let detail = error?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        switch state {
        case "backup_load_failed":
            return detail == "timed_out"
                ? "Loading your encrypted backup timed out. Check your connection and try again."
                : "Could not load your encrypted backup from Messenger. Try again in a moment."
        case "device_registration_failed":
            if detail == "timed_out" {
                return "Messenger accepted the PIN, but registering this device for end-to-end encryption timed out. Try again."
            }
            if !detail.isEmpty {
                return "Messenger accepted the PIN, but E2EE device setup failed (\(detail))."
            }
            return "Messenger accepted the PIN, but could not register this device for end-to-end encryption. Try again."
        case "key_derivation_failed", "device_prepare_failed":
            return "Could not prepare encrypted history keys on this device. Try again."
        case "enrollment_failed":
            if detail.isEmpty {
                return "Messenger accepted the PIN but could not register this device for encrypted history. Try again later."
            }
            return "Messenger accepted the PIN but could not register this device (\(detail)). Try again later."
        default:
            if detail == "timed_out" {
                return "PIN verification timed out before Messenger responded. Check your connection and try again."
            }
            return detail.isEmpty
                ? "Messenger did not complete encrypted history restore. Your PIN was not confirmed; check your connection and try again."
                : detail
        }
    }

    static func parseSessionCookies(from rawInput: String) -> [String: String] {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [:] }

        var cookies: [String: String] = [:]
        if let data = trimmed.data(using: .utf8) {
            if let array = try? JSONDecoder().decode([[String: String]].self, from: data) {
                for item in array {
                    guard let name = item["name"]?.trimmingCharacters(in: .whitespacesAndNewlines),
                          let value = item["value"]?.trimmingCharacters(in: .whitespacesAndNewlines),
                          !name.isEmpty, !value.isEmpty else { continue }
                    cookies[name] = value
                }
                if !cookies.isEmpty { return cookies }
            }
            if let dict = try? JSONDecoder().decode([String: String].self, from: data) {
                for (name, value) in dict {
                    let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    let cleanValue = value.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !cleanName.isEmpty && !cleanValue.isEmpty {
                        cookies[cleanName] = cleanValue
                    }
                }
                if !cookies.isEmpty { return cookies }
            }
        }

        let normalized = trimmed
            .replacingOccurrences(of: "\r\n", with: ";")
            .replacingOccurrences(of: "\n", with: ";")
        for segment in normalized.split(separator: ";") {
            let part = segment.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !part.isEmpty, let eqIndex = part.firstIndex(of: "=") else { continue }
            var name = String(part[..<eqIndex]).trimmingCharacters(in: .whitespacesAndNewlines)
            if name.lowercased().hasPrefix("cookie:") {
                name = String(name.dropFirst("cookie:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            let value = String(part[part.index(after: eqIndex)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty && !value.isEmpty {
                cookies[name] = value
            }
        }
        return cookies
    }

    var nativeLoginStep: NativeLoginStep?
    var nativeLoginBusy = false
    var nativeLoginError: String?
    private var nativeLoginGeneration = UUID()

    func cancelNativeSignIn() {
        nativeLoginGeneration = UUID()
        nativeLoginStep = nil
        nativeLoginBusy = false
        nativeLoginError = nil
        if let path = BackendProcess.shared.socketPath {
            Task { try? await BackendAPIClient(socketPath: path).cancelNativeLogin() }
        }
    }

    func backNativeSignIn() {
        guard !nativeLoginBusy, let path = BackendProcess.shared.socketPath else { return }
        let generation = nativeLoginGeneration
        nativeLoginBusy = true
        Task {
            defer { if generation == nativeLoginGeneration { nativeLoginBusy = false } }
            do {
                let result = try await BackendAPIClient(socketPath: path).stepBackNativeLogin()
                if generation == nativeLoginGeneration { nativeLoginStep = result.step }
            } catch {
                if generation == nativeLoginGeneration { nativeLoginError = error.localizedDescription }
            }
        }
    }

    func submitNativeSignIn(_ input: [String: String]) {
        guard !nativeLoginBusy else { return }
        let generation = nativeLoginGeneration
        nativeLoginBusy = true
        nativeLoginError = nil
        Task {
            defer { if generation == nativeLoginGeneration { nativeLoginBusy = false } }
            do {
                let (api, process, path) = try await ensureBackendReadyForAuth()
                let response = try await api.nativeLogin(userInput: input)
                guard generation == nativeLoginGeneration else { return }
                if response.state == "connected", let cookies = response.cookies,
                   let userID = response.userID, let platform = response.platform {
                    let account = String(userID)
                    try SessionCredentialStore.save(cookies, platform: platform, nativeSession: response.nativeSession, accountID: account)
                    process.setActiveAccountID(account)
                    let scoped = api.scoped(to: account)
                    let cursor = try await scoped.currentEventCursor()
                    let page = try await scoped.threadPage()
                    guard generation == nativeLoginGeneration else { return }
                    nativeLoginStep = nil
                    activateNativeSession(name: response.name ?? "", username: response.username ?? "", avatarURL: response.avatarURL, accountID: account, page: page, socketPath: path, eventCursor: cursor)
                } else if let step = response.step {
                    nativeLoginStep = step
                    if response.state == "waiting" || step.type == "display_and_wait" {
                        try? await Task.sleep(for: .seconds(1))
                        if generation == nativeLoginGeneration {
                            nativeLoginBusy = false
                            submitNativeSignIn([:])
                        }
                    }
                } else { nativeLoginError = "Sign-in could not continue." }
            } catch {
                if generation == nativeLoginGeneration { nativeLoginError = error.localizedDescription }
            }
        }
    }

    public func submitSessionCookies(_ cookies: [String: String]) {
        guard Self.hasRequiredSessionCookies(cookies) else {
            browserGrabErrorMessage = "Messenger session requires c_user, xs, and datr cookies."
            return
        }
        authTask?.cancel()
        browserGrabErrorMessage = nil
        beginAuthSubmission()
        authTask = Task { [weak self] in
            guard let self else { return }
            do {
                let (api, process, socketPath) = try await ensureBackendReadyForAuth()
                let login = try await api.login(cookies: cookies, platform: "messenger", nativeSession: nil)
                guard !Task.isCancelled else { return }
                let accountID = String(login.userID)
                try SessionCredentialStore.save(
                    cookies,
                    platform: "messenger",
                    nativeSession: nil,
                    accountID: accountID
                )
                let sessionAPI = api.scoped(to: accountID)
                process.setActiveAccountID(accountID)
                let initialEventCursor = try await sessionAPI.currentEventCursor()
                let threadPage = try await sessionAPI.threadPage()
                self.activateNativeSession(login: login, page: threadPage, socketPath: socketPath, eventCursor: initialEventCursor)
            } catch {
                guard !Task.isCancelled else { return }
                self.authState = .needsAuth(AuthPromptInfo(
                    stage: "error",
                    title: "Sign-in failed",
                    message: "Could not start a Messenger session with those cookies.",
                    errorMessage: error.localizedDescription
                ))
            }
            self.finishAuthSubmission()
        }
    }

    public func runBrowserCookieGrabber(mode: String) {
        guard !isGrabbingBrowserCookies, !isSubmittingAuth else { return }
        guard mode == "--from-browser" || mode == "--login" else { return }

        guard let helperURL = Self.locateBackendHelper() else {
            browserGrabErrorMessage = "The bundled Messenger backend helper was not found."
            return
        }

        isGrabbingBrowserCookies = true
        browserGrabErrorMessage = nil
        browserGrabStatusMessage = (mode == "--login")
            ? "Waiting for browser login…"
            : "Reading browser cookies…"

        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) { () -> (Int32, String, String) in
                Self.runCookieGrabberProcess(helperURL: helperURL, mode: mode)
            }.value

            guard let self else { return }
            self.isGrabbingBrowserCookies = false
            self.browserGrabStatusMessage = nil

            let (status, stdout, stderr) = result
            if status == 0 {
                if self.importSessionCookies(rawInput: stdout) {
                    self.browserGrabErrorMessage = nil
                } else {
                    self.browserGrabErrorMessage = "Browser cookies did not contain a valid Messenger session (c_user, xs, datr)."
                }
            } else {
                let trimmedErr = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                self.browserGrabErrorMessage = trimmedErr.isEmpty
                    ? "Could not capture Messenger session cookies from browser."
                    : trimmedErr
            }
        }
    }

    private nonisolated static func runCookieGrabberProcess(helperURL: URL, mode: String) -> (Int32, String, String) {
        let process = Process()
        process.executableURL = helperURL
        process.arguments = ["cookie-import", mode]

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

    private static func locateBackendHelper() -> URL? {
        var candidates: [URL] = []
        candidates.append(
            Bundle.main.bundleURL
                .appendingPathComponent("Contents", isDirectory: true)
                .appendingPathComponent("Helpers", isDirectory: true)
                .appendingPathComponent("MessengerBackend")
        )
        candidates.append(
            URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
                .appendingPathComponent("build", isDirectory: true)
                .appendingPathComponent("Messenger.app", isDirectory: true)
                .appendingPathComponent("Contents/Helpers/MessengerBackend")
        )
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    private func ensureBackendReadyForAuth() async throws -> (BackendAPIClient, BackendProcess, String) {
        let process = BackendProcess.shared
        try await process.start()
        guard let socketPath = process.socketPath else { throw BackendError.helperMissing }
        let api = BackendAPIClient(socketPath: socketPath)
        var ready = await waitForBackendReady(api)
        if !ready {
            try await process.restart()
            ready = await waitForBackendReady(api)
        }
        guard ready else { throw BackendAPIError.notReady }
        return (api, process, socketPath)
    }

    // MARK: - E2EE Restore Actions

    public func openRestoreMessagesSheet() {
        restoreErrorMessage = nil
        guard let socketPath = nativeBackendSocketPath else {
            restoreErrorMessage = "Sign in to Messenger before restoring encrypted history."
            showRestoreSheet = true
            return
        }
        Task { [weak self] in
            guard let self else { return }
            do {
                let status = try await BackendAPIClient(socketPath: socketPath).historyStatus()
                self.encryptedHistoryStatus = status
                self.showRestoreSheet = true
                if status.enrolled && status.backfillState != "complete" {
                    self.refreshEncryptedHistoryStatus(socketPath: socketPath)
                }
            } catch {
                self.restoreErrorMessage = error.localizedDescription
                self.showRestoreSheet = true
            }
        }
    }

    public func submitRestoreCode(_ code: String) {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard let socketPath = nativeBackendSocketPath else {
            restoreErrorMessage = "The local Messenger backend is not connected."
            return
        }
        let normalizedCode = trimmed.uppercased()
        let isPIN = Self.isSixDigitRestorePIN(normalizedCode)
        guard isPIN || normalizedCode.count == 40 else {
            restoreErrorMessage = "Enter a six-digit PIN or a 40-character recovery code."
            return
        }
        isSubmittingRestore = true
        restoreErrorMessage = nil
        Task { [weak self] in
            guard let self else { return }
            defer { self.isSubmittingRestore = false }
            do {
                let result = try await BackendAPIClient(socketPath: socketPath).restoreHistory(
                    pin: isPIN ? normalizedCode : nil,
                    recoveryCode: isPIN ? nil : normalizedCode
                )
                if result.state == "invalid_pin" {
                    if let attempts = result.attemptsRemaining {
                        self.restoreErrorMessage = "Messenger could not verify that PIN. \(attempts) attempts remain."
                    } else {
                        self.restoreErrorMessage = "Messenger could not verify that PIN."
                    }
                    return
                }
                guard result.enrolled == true else {
                    self.restoreErrorMessage = Self.historyRestoreFailureMessage(
                        state: result.state,
                        error: result.error
                    )
                    return
                }
                let backfill = result.backfillState ?? "pending"
                self.restoreErrorMessage = nil
                self.encryptedHistoryStatus = BackendHistoryStatus(
                    available: true,
                    enrolled: true,
                    backfillState: backfill,
                    state: result.state
                )
                self.initialHistoryFetchedThreads.removeAll()
                if backfill != "complete" {
                    self.refreshEncryptedHistoryStatus(socketPath: socketPath)
                }
                if let activeThreadID = self.selectedThreadID {
                    try? await self.loadNativeMessages(threadID: activeThreadID, socketPath: socketPath)
                }
            } catch {
                self.restoreErrorMessage = error.localizedDescription
            }
        }
    }

    public func switchRestoreMethod(_ method: String) {
        _ = method
        restoreErrorMessage = nil
    }

    public func dismissE2EEPinChallenge() {
        isE2EEPinChallengeDismissed = true
        if let account = BackendProcess.shared.activeAccountID {
            UserDefaults.standard.set(true, forKey: "historyDeferred." + account)
        }
        restoreErrorMessage = nil
    }

    private func loadEncryptedHistoryStatus(socketPath: String, accountID: String) {
        historyStatusLoadTask?.cancel()
        historyStatusLoadTask = Task { [weak self] in
            guard let self else { return }
            let api = BackendAPIClient(socketPath: socketPath).scoped(to: accountID)
            for _ in 0..<30 {
                guard !Task.isCancelled,
                      self.nativeBackendSocketPath == socketPath,
                      BackendProcess.shared.activeAccountID == accountID else { return }
                do {
                    let status = try await api.historyStatus()
                    guard self.nativeBackendSocketPath == socketPath,
                          BackendProcess.shared.activeAccountID == accountID else { return }
                    self.encryptedHistoryStatus = status
                    Self.logger.info("Secure history status: \(status.state, privacy: .public), available=\(status.available), enrolled=\(status.enrolled)")
                    if status.enrolled && status.backfillState != "complete" {
                        self.refreshEncryptedHistoryStatus(socketPath: socketPath)
                    }
                    return
                } catch {
                    // The Messenger session can become ready after the inbox has loaded.
                }
                try? await Task.sleep(for: .seconds(2))
            }
            Self.logger.error("Could not load secure history status after waiting for the Messenger connection")
        }
    }

    private func refreshEncryptedHistoryStatus(socketPath: String) {
        historyStatusTask?.cancel()
        historyStatusTask = Task { [weak self] in
            guard let self else { return }
            let api = BackendAPIClient(socketPath: socketPath)
            for _ in 0..<120 {
                if Task.isCancelled { return }
                do {
                    let status = try await api.historyStatus()
                    self.encryptedHistoryStatus = status
                    if status.backfillState == "complete" {
                        self.restoreErrorMessage = nil
                        return
                    }
                    if status.backfillState == "failed" {
                        self.restoreErrorMessage = "Some encrypted history could not be synchronized. Retry sync from Settings."
                        return
                    }
                } catch {
                    self.restoreErrorMessage = error.localizedDescription
                    return
                }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    /// Coalesce window tasks and retries into one startup operation.
    public func startSession() async {
        await runStartup {
            try await BackendProcess.shared.start()
            guard let path = BackendProcess.shared.socketPath else { throw BackendError.helperMissing }
            await self.restoreNativeSession(socketPath: path)
        }
    }

    func runStartup(operation: @escaping @MainActor () async throws -> Void) async {
        if let startupTask {
            await startupTask.value
            return
        }
        guard authState != .ready else { return }
        authState = .loading
        let task = Task { @MainActor in
            do {
                try await operation()
            } catch {
                authState = .needsAuth(AuthPromptInfo(
                    stage: "startupError",
                    title: "Messenger backend unavailable",
                    message: "Check your login keychain and try again.",
                    errorMessage: error.localizedDescription
                ))
            }
        }
        startupTask = task
        await task.value
        startupTask = nil
    }

    public func restoreNativeSession(socketPath: String) async {
        do {
            let api = BackendAPIClient(socketPath: socketPath)
            var ready = await waitForBackendReady(api)
            if !ready {
                try await BackendProcess.shared.restart()
                ready = await waitForBackendReady(api)
            }
            guard ready else { throw BackendAPIError.notReady }
            let storedSession = try await Task.detached(priority: .userInitiated) {
                try SessionCredentialStore.loadChecked()
            }.value
            guard let session = storedSession, !session.cookies.isEmpty else {
                authState = .needsAuth(AuthPromptInfo(stage: "nativeLogin", title: "Sign in to Messenger", message: ""))
                return
            }
            let login: BackendLoginResult
            do {
                login = try await api.login(cookies: session.cookies, platform: session.platform, nativeSession: session.nativeSession)
            } catch BackendTransportError.httpFailure(401, _) {
                authState = .needsAuth(AuthPromptInfo(stage: "nativeLogin", title: "Sign in to Messenger", message: "Please sign in again."))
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

    private func activateNativeSession(login: BackendLoginResult, page: BackendThreadPage, socketPath: String, eventCursor: Int64) {
        activateNativeSession(name: login.name, username: login.username, avatarURL: login.avatarURL, accountID: String(login.userID), page: page, socketPath: socketPath, eventCursor: eventCursor)
    }

    private func activateNativeSession(name: String, username: String, avatarURL: String? = nil, accountID: String, page: BackendThreadPage, socketPath: String, eventCursor: Int64) {
        if BackendProcess.shared.activeAccountID != accountID {
            NativeMediaCache.shared.clear()
        }
        BackendProcess.shared.setActiveAccountID(accountID)
        outgoingTyping.reset()
        encryptedHistoryStatus = nil
        isE2EEPinChallengeDismissed = UserDefaults.standard.bool(forKey: "historyDeferred." + accountID)
        restoreErrorMessage = nil
        messengerProfile = MessengerProfile(name: name, avatarURL: avatarURL?.isEmpty == false ? avatarURL : nil, username: username)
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
        threadGeneration &+= 1
        authState = .ready
        updateUnreadCount(titleCount: page.unreadCount)
        loadEncryptedHistoryStatus(socketPath: socketPath, accountID: accountID)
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
                        self.messengerProfile = MessengerProfile(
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
                    let savedSession = SessionCredentialStore.load()
                    let nativeSession = credentials.nativeSession ?? savedSession?.nativeSession
                    try SessionCredentialStore.save(
                        credentials.cookies,
                        platform: credentials.platform,
                        nativeSession: nativeSession,
                        accountID: String(credentials.userID)
                    )
                } catch {
                    // Retain the previous Keychain session through transient disconnections.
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
                messengerProfile = MessengerProfile(name: old.name, avatarURL: profile.avatarURL,
                                                   username: old.username, nickname: old.nickname)
            } catch { }
        }
    }

    private func startNativeEventStream(socketPath: String, after cursor: Int64) {
        nativeEventTask?.cancel()
        nativeEventCursor = max(cursor, 0)
        nativeEventTask = Task { [weak self] in
            await self?.reloadUncertainSends(socketPath: socketPath)
            await self?.consumeNativeEvents(socketPath: socketPath)
        }
    }

    private func refreshNativeTypingIndicator(threadID: String, socketPath: String) async throws {
        let status = try await BackendAPIClient(socketPath: socketPath).typingIndicator(threadID: threadID)
        guard selectedThreadID == threadID, nativeBackendSocketPath == socketPath else { return }
        isOtherTyping = status.isTyping
        if status.isTyping {
            startNativeTypingPoll(threadID: threadID, socketPath: socketPath)
        } else {
            typingPollTask?.cancel()
            typingPollTask = nil
        }
    }

    private func startNativeTypingPoll(threadID: String, socketPath: String) {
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

    private func reloadUncertainSends(socketPath: String) async {
        do {
            let items = try await BackendAPIClient(socketPath: socketPath).uncertainSends()
            guard nativeBackendSocketPath == socketPath else { return }
            uncertainSends = items
        } catch {
            // Keep the local cached UI available if outbox recovery is temporarily unavailable.
        }
    }

    func confirmUncertainSendWasDelivered(_ item: BackendUncertainSend) {
        guard let socketPath = nativeBackendSocketPath else { return }
        Task { [weak self] in
            guard let self else { return }
            do {
                try await BackendAPIClient(socketPath: socketPath).confirmSendWasDelivered(item.clientRequestID)
                guard self.nativeBackendSocketPath == socketPath else { return }
                self.uncertainSends.removeAll { $0.clientRequestID == item.clientRequestID }
            } catch {
                self.fileSendErrorMessage = error.localizedDescription
            }
        }
    }

    func hasUncertainSend(threadID: String) -> Bool {
        uncertainSends.contains { $0.threadID == threadID }
    }

    private func consumeNativeEvents(socketPath: String) async {
        let api = BackendAPIClient(socketPath: socketPath)
        var retryBackoff = RetryBackoff()
        while !Task.isCancelled, nativeBackendSocketPath == socketPath {
            do {
                let batch = try await api.events(after: nativeEventCursor)
                guard !Task.isCancelled, nativeBackendSocketPath == socketPath else { return }
                retryBackoff.reset()
                nativeEventCursor = max(nativeEventCursor, batch.cursor)
                if let connectionStatus = batch.connectionStatus {
                    historyConnectionStatus = connectionStatus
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
                        }
                    } else if let selectedThreadID, typingThreadIDs.contains(selectedThreadID) {
                        try await refreshNativeTypingIndicator(threadID: selectedThreadID, socketPath: socketPath)
                    }
                }
            } catch is CancellationError {
                return
            } catch {
                let helperReady = (try? await api.health().status) == "ready"
                if !helperReady {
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

    // MARK: - User Actions

    public func selectThread(_ thread: ThreadItem) {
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
        composerFocusTrigger += 1
        if let socketPath = nativeBackendSocketPath {
            activeHeader = ActiveThreadHeader(
                threadId: thread.id,
                href: thread.href,
                title: thread.title,
                avatarURL: thread.avatarURL,
                isGroup: threadIsGroupByID[thread.id],
                isE2EE: thread.isE2EE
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
                try? await api.markThreadRead(threadID: thread.id)
                guard !Task.isCancelled, self.activeThreadSelectionGeneration == selectionGen else { return }
                try? await self.loadNativeThreads(socketPath: socketPath)
            }
            return
        }
        fileSendErrorMessage = "The local Messenger backend is not connected."
    }

    private func selectThreadByID(_ threadID: String) {
        guard let socketPath = nativeBackendSocketPath else { return }
        activeThreadLoadTask?.cancel()
        activeThreadSelectionGeneration &+= 1
        let selectionGen = activeThreadSelectionGeneration
        if selectedThreadID != threadID {
            NativeResponsivenessMetrics.shared.beginConversationSelection(threadID: threadID)
        }
        selectedThreadID = threadID
        activeHeader = ActiveThreadHeader(threadId: threadID, href: "/t/\(threadID)/", title: "Messenger")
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
            } catch is CancellationError {
                return
            } catch {
                if self.activeThreadSelectionGeneration == selectionGen {
                    self.fileSendErrorMessage = error.localizedDescription
                }
            }
        }
    }

    nonisolated static func confirmText(_ messages: [ChatMessage], optimisticID: String, serverID: String) -> [ChatMessage] {
        let alreadySynced = messages.contains { $0.id == serverID }
        return messages.compactMap { message in
            guard message.id == optimisticID || message.id == "uncertain_" + optimisticID else { return message }
            guard !alreadySynced else { return nil }
            return ChatMessage(id: serverID, senderName: message.senderName, isOutgoing: true,
                               text: message.text, timestampText: message.timestampText,
                               replyTo: message.replyTo, deliveryStatus: "sent")
        }
    }

    nonisolated static func mergeLatestPage(_ fetched: [ChatMessage], with existing: [ChatMessage]) -> [ChatMessage] {
        guard !existing.isEmpty else { return fetched }
        guard !fetched.isEmpty else {
            return MessageReconciler.reconcileMessages(existing: existing, incoming: [])
        }
        let fetchedIDs = Set(fetched.map(\.id))
        let oldestFetchedTimestamp = fetched.first?.timestampMs ?? Int64.max
        var preservedOlder: [ChatMessage] = []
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

    private func loadNativeMessages(threadID: String, socketPath: String, before: Int64? = nil, beforeMessageID: String? = nil) async throws {
        if before == nil, (messagesByThread[threadID] ?? []).isEmpty {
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
                beforeMessageID: beforeMessageID
            )
            guard selectedThreadID == threadID else { return }
            if before == nil,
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
                let fetched: [ChatMessage] = ordered.enumerated().map { idx, row in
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
                    return ChatMessage(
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
                        poll: row.poll
                    )
                }
                // Cursor order is already authoritative. Keep mapping and the O(n)
                // overlap filter off MainActor so a large history cannot stall SwiftUI.
                let combined = before == nil
                    ? Self.mergeLatestPage(fetched, with: existing)
                    : MessageReconciler.prependOlderPage(fetched, to: existing)
                return (fetched, combined, detailsMap)
            }.value
            guard selectedThreadID == threadID, nativeBackendSocketPath == socketPath else { return }
            // A send may have settled while the detached page mapper was running.
            let current = messagesByThread[threadID] ?? []
            let combined = groupingGenerationByThread[threadID] == initialGeneration ? mergedPage : (before == nil
                ? Self.mergeLatestPage(fetched, with: current)
                : MessageReconciler.prependOlderPage(fetched, to: current))
            for (messageID, details) in reactionDetailsMap {
                reactionDetailsByMessageID[messageID] = details
            }
        let senders = Set(fetched.filter { !$0.isOutgoing && !$0.senderName.isEmpty }.map(\.senderName))
        if !senders.isEmpty {
            incomingSendersByThread[threadID, default: []].formUnion(senders)
        }
        hasMoreCachedHistory = page.hasMoreCached
        historyHasMoreBefore = page.hasMoreBefore
        if before == nil, activeHeader?.threadId == threadID, activeHeader?.theme != page.theme {
            activeHeader?.theme = page.theme
        }
        historyAvailability = page.historyState
        historyConnectionStatus = page.connectionStatus
        let timestampIndex = messageTimestampsByThread[threadID] ?? MessageTimestampIndex()
        for row in page.messages { timestampIndex.values[row.id] = row.timestamp }
        messageTimestampsByThread[threadID] = timestampIndex
        if before != nil,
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

    private func loadNativeThreads(socketPath: String) async throws {
        let folder = selectedFolder
        if threads.isEmpty {
            isLoadingThreads = true
        }
        defer { isLoadingThreads = false }
        let page = try await BackendAPIClient(socketPath: socketPath).threadPage(folder: folder)
        guard selectedFolder == folder, nativeBackendSocketPath == socketPath else { return }
        var existing: [ThreadItem] = []
        var generation: UInt64 = 0
        var merge: ThreadPageMergeResult?
        for _ in 0..<3 {
            generation = threadGeneration
            let existingSnapshot = threads
            existing = existingSnapshot
            let retainExistingPages = threadPageFolder == folder
            let candidate = await Task.detached(priority: .userInitiated) {
                ThreadPageMerger.replacingFirstPage(page.threads, in: existingSnapshot, retainExistingPages: retainExistingPages)
            }.value
            guard selectedFolder == folder, nativeBackendSocketPath == socketPath else { return }
            if threadGeneration == generation {
                merge = candidate
                break
            }
        }
        guard threadGeneration == generation, let merge else { return }
        if !existing.isEmpty { notifyNewUnread(merge.unreadNotificationCandidates) }
        for row in page.threads {
            if let isGroup = row.isGroup {
                threadIsGroupByID[row.id] = isGroup
            }
        }
        threads = merge.threads
        threadGeneration &+= 1
        threadPageFolder = folder
        threadPageCursor = page.nextCursor
        hasMoreThreads = page.hasMore
        updateUnreadCount(titleCount: page.unreadCount)
        syncActiveHeaderFromThreads()
    }

    private func syncActiveHeaderFromThreads() {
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
        let generation = threadGeneration
        isLoadingMoreThreads = true
        Task { [weak self] in
            guard let self else { return }
            defer { self.isLoadingMoreThreads = false }
            do {
                let page = try await BackendAPIClient(socketPath: socketPath).threadPage(folder: folder, cursor: cursor)
                guard self.nativeBackendSocketPath == socketPath,
                      self.selectedFolder == folder,
                      self.threadGeneration == generation else { return }
                let existing = self.threads
                let appended = await Task.detached(priority: .userInitiated) {
                    ThreadPageMerger.appending(page.threads, to: existing)
                }.value
                guard self.nativeBackendSocketPath == socketPath,
                      self.selectedFolder == folder,
                      self.threadGeneration == generation else { return }
                for row in page.threads {
                    if let isGroup = row.isGroup {
                        self.threadIsGroupByID[row.id] = isGroup
                    }
                }
                self.threads.append(contentsOf: appended)
                self.threadGeneration &+= 1
                self.threadPageCursor = page.nextCursor
                self.hasMoreThreads = page.hasMore
                self.updateUnreadCount(titleCount: page.unreadCount)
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
        if let threadID = result.nativeThreadID,
           let thread = threads.first(where: { $0.id == threadID }) {
            selectThread(thread)
            return
        }
        fileSendErrorMessage = "This search result cannot be opened because it has no native thread identifier."
    }

    public func switchFolder(_ folder: InboxFolder) {
        selectedFolder = folder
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

    private func setMessages(_ messages: [ChatMessage], for threadID: String) {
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

    private func markMessageAsFailed(id messageID: String, in threadID: String) {
        guard var list = messagesByThread[threadID],
              let idx = list.firstIndex(where: { $0.id == messageID && $0.isOptimistic }) else { return }
        let old = list[idx]
        list[idx] = ChatMessage(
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
            isOptimistic: false
        )
        setMessages(list, for: threadID)
    }

    private func markMessageAsUncertain(id messageID: String, in threadID: String) {
        guard var list = messagesByThread[threadID],
              let idx = list.firstIndex(where: { $0.id == messageID && $0.isOptimistic }) else { return }
        let old = list[idx]
        list[idx] = ChatMessage(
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
        guard !text.isEmpty else { return }
        if let editingID = editingMessageID,
           let tid = selectedThreadID ?? activeHeader?.threadId,
           let socketPath = nativeBackendSocketPath {
            editingMessageID = nil
            currentDraft = ""
            Task { [weak self] in
                do {
                    let api = BackendAPIClient(socketPath: socketPath)
                    try await api.editMessage(threadID: tid, messageID: editingID, text: text)
                    await MainActor.run {
                        // The edit was applied: bring back whatever draft the
                        // user had before entering edit mode (instead of blank).
                        self?.restoreDraftBeforeEditing()
                        guard var list = self?.messagesByThread[tid] else { return }
                        if let idx = list.firstIndex(where: { $0.id == editingID }) {
                            list[idx] = ChatMessage(
                                id: list[idx].id, senderName: list[idx].senderName,
                                senderID: list[idx].senderID, senderAvatarURL: list[idx].senderAvatarURL,
                                isOutgoing: list[idx].isOutgoing, text: text,
                                timestampText: list[idx].timestampText, timestampMs: list[idx].timestampMs,
                                offlineThreadingID: list[idx].offlineThreadingID, sectionTimestamp: list[idx].sectionTimestamp,
                                attachments: list[idx].attachments, reactions: list[idx].reactions,
                                replyTo: list[idx].replyTo, deliveryStatus: list[idx].deliveryStatus,
                                seenByAvatars: list[idx].seenByAvatars, readReceipts: list[idx].readReceipts,
                                dataSource: list[idx].dataSource, isOptimistic: false, isEdited: true,
                            poll: list[idx].poll)
                            self?.setMessages(list, for: tid)
                        }
                    }
                } catch {
                    await MainActor.run {
                        guard let self else { return }
                        self.fileSendErrorMessage = error.localizedDescription
                        // Keep the user's text on transient failure (backend
                        // may report failed or uncertain): re-enter edit mode
                        // only if we are still on the same thread and the
                        // composer draft is still empty.
                        if self.editingMessageID == nil,
                           (self.selectedThreadID ?? self.activeHeader?.threadId) == tid,
                           (self.draftsByThread[self.draftKey(accountID: BackendProcess.shared.activeAccountID, threadID: tid)] ?? "").isEmpty {
                            self.editingMessageID = editingID
                            self.suppressDraftTypingDispatch = true
                            self.currentDraft = text
                            self.suppressDraftTypingDispatch = false
                        }
                    }
                }
            }
            return
        }
        editingMessageID = nil
        sendTextMessage(text, clearDraft: true)
    }

    private func sendTextMessage(_ text: String, clearDraft: Bool, retryReply: ReplyPreview? = nil) {
        let tid = selectedThreadID ?? activeHeader?.threadId ?? "active"
        let existingMessages = messagesByThread[tid] ?? []
        let replyPreview: ReplyPreview? = clearDraft ? replyingToMessage.map {
            ReplyPreview(senderName: $0.isOutgoing ? "You" : $0.senderName, snippet: $0.text, targetID: $0.id)
        } : retryReply
        let replyToMessageID = replyPreview?.targetID
        let requestID = UUID().uuidString
        let optID = "opt_text_" + requestID
        let optimistic = ChatMessage(
            id: optID,
            senderName: "You",
            isOutgoing: true,
            text: text,
            timestampText: "Now",
            replyTo: replyPreview,
            deliveryStatus: "Sending",
            isOptimistic: true,
            optimisticCreatedAt: Date()
        )
        NativeResponsivenessMetrics.shared.beginOptimisticSend(messageID: optID)
        setMessages(existingMessages + [optimistic], for: tid)
        if clearDraft {
            currentDraft = ""
            replyingToMessage = nil
        }

        if let socketPath = nativeBackendSocketPath {
            let accountID = BackendProcess.shared.activeAccountID
            Task { [weak self] in
                guard let self, BackendProcess.shared.activeAccountID == accountID else { return }
                let deadline = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(35)) } catch { return }
                    self?.markMessageAsUncertain(id: optID, in: tid)
                }
                defer { deadline.cancel() }
                do {
                    let result = try await BackendAPIClient(socketPath: socketPath).sendText(
                        threadID: tid,
                        clientRequestID: requestID,
                        body: text,
                        replyToMessageID: replyToMessageID
                    )
                    guard BackendProcess.shared.activeAccountID == accountID else { return }
                    guard result.clientRequestID == requestID else {
                        self.markMessageAsUncertain(id: optID, in: tid)
                        return
                    }
                    if result.state == "failed" {
                        self.markMessageAsFailed(id: optID, in: tid)
                        return
                    }
                    guard result.state == "sent", let id = result.messageID, !id.isEmpty else {
                        self.markMessageAsUncertain(id: optID, in: tid)
                        await self.reloadUncertainSends(socketPath: socketPath)
                        return
                    }
                    if let current = self.messagesByThread[tid] {
                        self.setMessages(Self.confirmText(current, optimisticID: optID, serverID: id), for: tid)
                    }
                    if self.selectedThreadID == tid {
                        try? await self.loadNativeMessages(threadID: tid, socketPath: socketPath)
                    }
                } catch {
                    self.markMessageAsUncertain(id: optID, in: tid)
                    await self.reloadUncertainSends(socketPath: socketPath)
                }
            }
            return
        }

        markMessageAsFailed(id: optID, in: tid)
        fileSendErrorMessage = "The local Messenger backend is not connected."
    }

    public func retryFailedMessage(_ message: ChatMessage) {
        deleteFailedMessage(message)
        sendTextMessage(message.text, clearDraft: false, retryReply: message.replyTo)
    }

    public func deleteFailedMessage(_ message: ChatMessage) {
        let tid = selectedThreadID ?? activeHeader?.threadId ?? "active"
        guard var list = messagesByThread[tid] else { return }
        list.removeAll { $0.id == message.id }
        setMessages(list, for: tid)
    }

    public func startEditingMessage(_ message: ChatMessage) {
        // Pre-fill the composer with the message text for editing.
        guard let tid = selectedThreadID ?? activeHeader?.threadId else { return }
        draftBeforeEditing = (threadID: tid, text: currentDraft)
        editingMessageID = message.id
        suppressDraftTypingDispatch = true
        currentDraft = message.text
        suppressDraftTypingDispatch = false
    }

    public func cancelEditing() {
        editingMessageID = nil
        restoreDraftBeforeEditing()
    }

    /// Writes the pre-edit draft back into its thread's store (directly, since
    /// the composer may already be showing another thread) and persists it.
    private func restoreDraftBeforeEditing() {
        guard let saved = draftBeforeEditing else { return }
        draftBeforeEditing = nil
        let accountID = BackendProcess.shared.activeAccountID
        let key = draftKey(accountID: accountID, threadID: saved.threadID)
        guard draftsByThread[key] != saved.text else { return }
        draftsByThread[key] = saved.text
        scheduleDraftSave(accountID: accountID, threadID: saved.threadID, key: key, body: saved.text)
    }

    public func unsendMessage(_ message: ChatMessage) {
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

    // MARK: - Group participants (locally synced member list)

    public private(set) var threadParticipants: [ThreadParticipant] = []
    public private(set) var participantSearchResults: [RemoteSearchResult] = []
    public var participantSearchQuery = ""
    public private(set) var isThreadParticipantsLoading = false
    public var participantActionErrorMessage: String?

    /// Loads the member list from the local sync store. Best-effort: errors are
    /// not surfaced here (the list is informational); mutations report errors
    /// through `participantActionErrorMessage`.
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
                            return ThreadParticipant(contactID: participant.contactID, name: participant.name, nickname: participant.nickname, avatarURL: participant.avatarURL, isAdmin: isAdmin, isSelf: participant.isSelf)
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

    public var threadActionErrorMessage: String?
    public private(set) var isThreadActionRunning = false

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

    public var isPollSending = false
    public var pollSendErrorMessage: String?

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

    public func voteOnPoll(_ message: ChatMessage, option: PollOptionContent) {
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
                                                         voteCount: opt.voteCount + (opt.voted ? -1 : 1), voted: true)
                            }
                            return PollOptionContent(optionID: opt.optionID, text: opt.text,
                                                     voteCount: max(0, opt.voteCount - (opt.voted ? 1 : 0)), voted: false)
                        }
                        list[idx] = ChatMessage(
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
                            poll: PollContent(pollID: existing.pollID, question: existing.question, options: updatedOptions))
                        self?.setMessages(list, for: tid)
                    }
                }
            } catch {
                await MainActor.run { self?.pollSendErrorMessage = error.localizedDescription }
            }
        }
    }

    public func toggleMuteActiveThread() {
        guard let tid = selectedThreadID ?? activeHeader?.threadId else { return }
        if let socketPath = nativeBackendSocketPath,
           let thread = threads.first(where: { $0.id == tid }) {
            Task { [weak self] in
                do {
                    let api = BackendAPIClient(socketPath: socketPath)
                    try await api.setMuted(threadID: tid, muted: !thread.isMuted)
                    try await self?.loadNativeThreads(socketPath: socketPath)
                } catch {
                    self?.fileSendErrorMessage = error.localizedDescription
                }
            }
            return
        }
        fileSendErrorMessage = "The local Messenger backend is not connected."
    }

    public func sendQuickReaction() {
        guard let threadID = selectedThreadID ?? activeHeader?.threadId else { return }
        if let socketPath = nativeBackendSocketPath {
            Task { [weak self] in
                do {
                    let api = BackendAPIClient(socketPath: socketPath)
                    try await api.quickReact(threadID: threadID)
                    try await self?.loadNativeMessages(threadID: threadID, socketPath: socketPath)
                } catch {
                    self?.fileSendErrorMessage = error.localizedDescription
                }
            }
            return
        }
        fileSendErrorMessage = "The local Messenger backend is not connected."
    }

    public func forceSync() {
        guard let socketPath = nativeBackendSocketPath else {
            fileSendErrorMessage = "The local Messenger backend is not connected."
            return
        }
        Task { [weak self] in
            do {
                try await BackendAPIClient(socketPath: socketPath).forceSync()
                self?.refreshThreadBackfillSettings()
                try await self?.loadNativeThreads(socketPath: socketPath)
                if let threadID = self?.selectedThreadID ?? self?.activeHeader?.threadId {
                    try await self?.loadNativeMessages(threadID: threadID, socketPath: socketPath)
                }
            } catch {
                self?.fileSendErrorMessage = error.localizedDescription
            }
        }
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

    public func signOut() {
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
        isE2EEPinChallengeDismissed = false
        encryptedHistoryStatus = nil
        restoreErrorMessage = nil
        showRestoreSheet = false
        isSubmittingRestore = false
        SessionCredentialStore.delete()
        nativeBackendSocketPath = nil
        BackendProcess.shared.setActiveAccountID(nil)
        NativeMediaCache.shared.clear()
        profileRefreshTask?.cancel()
        profileRefreshTask = nil
        lastAvatarRefresh = nil
        messengerProfile = nil
        uncertainSends = []
        pendingFileQueue.removeAll()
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
        outgoingTyping.reset()
        isLoadingThreads = false
        isSearchingRemote = false
        threads = []
        threadIsGroupByID = [:]
        incomingSendersByThread = [:]
        reactionDetailsByMessageID = [:]
        threadGeneration &+= 1
        selectedThreadID = nil
        activeHeader = nil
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
        if let logoutAPI {
            Task { try? await logoutAPI.logout() }
        }
    }

    public func sendFile(at url: URL) {
        guard nativeBackendSocketPath != nil else {
            fileSendErrorMessage = "The local Messenger backend is not connected."
            return
        }
        guard let threadID = selectedThreadID ?? activeHeader?.threadId else {
            fileSendErrorMessage = "Open a conversation before sending a file."
            return
        }
        if isSendingFile {
            pendingFileQueue.append(PendingFileSend(source: .file(url), threadID: threadID))
        } else {
            sendNativeFile(from: url, threadID: threadID)
        }
    }

    // MARK: - Sticker and GIF picker catalogs
    //
    func fetchStickerPacks() async throws -> [BackendStickerPack] {
        guard let path = nativeBackendSocketPath else { throw CancellationError() }
        let result = try await BackendAPIClient(socketPath: path).stickerPacks()
        guard nativeBackendSocketPath == path else { throw CancellationError() }
        return result
    }

    func fetchStickerPack(_ id: String) async throws -> [BackendPackSticker] {
        guard let path = nativeBackendSocketPath else { throw CancellationError() }
        let result = try await BackendAPIClient(socketPath: path).stickerPack(id)
        guard nativeBackendSocketPath == path else { throw CancellationError() }
        return result
    }

    func searchPackStickers(_ query: String) async throws -> BackendStickerSearch {
        guard let path = nativeBackendSocketPath else { throw CancellationError() }
        let result = try await BackendAPIClient(socketPath: path).searchStickers(query)
        guard nativeBackendSocketPath == path else { throw CancellationError() }
        return result
    }

    func isGiphyEnabled() async -> Bool {
        guard let path = nativeBackendSocketPath else { return false }
        let enabled = (try? await BackendAPIClient(socketPath: path).giphyEnabled()) ?? false
        return nativeBackendSocketPath == path && enabled
    }

    func searchGiphy(_ query: String) async throws -> [BackendGiphyGIF] {
        guard let path = nativeBackendSocketPath else { throw CancellationError() }
        let result = try await BackendAPIClient(socketPath: path).searchGiphy(query)
        guard nativeBackendSocketPath == path else { throw CancellationError() }
        return result
    }

    public func loadStickerCatalog(force: Bool = false) {
        guard let socketPath = nativeBackendSocketPath else { return }
        if !force, !stickerCatalog.isEmpty || isLoadingStickers { return }
        let request = UUID()
        stickerCatalogRequest = request
        isLoadingStickers = true
        stickerCatalogErrorMessage = nil
        Task { [weak self] in
            do {
                let items = try await BackendAPIClient(socketPath: socketPath).stickers()
                guard let self, self.stickerCatalogRequest == request, self.nativeBackendSocketPath == socketPath else { return }
                self.stickerCatalog = items
                self.isLoadingStickers = false
            } catch {
                guard let self, self.stickerCatalogRequest == request, self.nativeBackendSocketPath == socketPath else { return }
                self.isLoadingStickers = false
                self.stickerCatalogErrorMessage = error.localizedDescription
            }
        }
    }

    public func loadGifCatalog(force: Bool = false) {
        guard let socketPath = nativeBackendSocketPath else { return }
        if !force, !gifCatalog.isEmpty || isLoadingGifs { return }
        let request = UUID()
        gifCatalogRequest = request
        isLoadingGifs = true
        gifCatalogErrorMessage = nil
        Task { [weak self] in
            do {
                let items = try await BackendAPIClient(socketPath: socketPath).gifs()
                guard let self, self.gifCatalogRequest == request, self.nativeBackendSocketPath == socketPath else { return }
                self.gifCatalog = items
                self.isLoadingGifs = false
            } catch {
                guard let self, self.gifCatalogRequest == request, self.nativeBackendSocketPath == socketPath else { return }
                self.isLoadingGifs = false
                self.gifCatalogErrorMessage = error.localizedDescription
            }
        }
    }

    public func sendSticker(_ item: BackendStickerItem) {
        guard let threadID = selectedThreadID ?? activeHeader?.threadId else {
            fileSendErrorMessage = "Open a conversation before sending a sticker."
            return
        }
        let attachment = MessageAttachment(
            id: item.attachmentID,
            kind: "sticker",
            url: "messengernative-media://media/\(item.attachmentID)",
            aspectRatio: item.aspectRatio,
            title: "Sticker",
            mimeType: item.mimeType ?? "image/webp"
        )
        sendPickerMedia(threadID: threadID, optimisticAttachment: attachment, reloadCatalogAfterSend: true) { api, requestID in
            try await api.sendSticker(threadID: threadID, clientRequestID: requestID, stickerID: item.stickerID)
        }
    }

    func sendPackSticker(_ item: BackendPackSticker) {
        guard let threadID = selectedThreadID ?? activeHeader?.threadId else {
            fileSendErrorMessage = "Open a conversation before sending a sticker."
            return
        }
        let attachment = MessageAttachment(
            id: item.stickerID,
            kind: "sticker",
            url: item.url,
            aspectRatio: item.aspectRatio,
            title: item.label,
            mimeType: "image/webp"
        )
        sendPickerMedia(threadID: threadID, optimisticAttachment: attachment, reloadCatalogAfterSend: true) { api, requestID in
            try await api.sendSticker(threadID: threadID, clientRequestID: requestID, stickerID: item.stickerID, packID: item.packID)
        }
    }

    public func sendGif(_ item: BackendGifItem) {
        guard let threadID = selectedThreadID ?? activeHeader?.threadId else {
            fileSendErrorMessage = "Open a conversation before sending a GIF."
            return
        }
        let attachment = MessageAttachment(
            id: item.attachmentID,
            kind: "image",
            url: "messengernative-media://media/\(item.attachmentID)",
            aspectRatio: item.aspectRatio,
            title: item.filename ?? "GIF",
            mimeType: "image/gif"
        )
        sendPickerMedia(threadID: threadID, optimisticAttachment: attachment, reloadCatalogAfterSend: false) { api, requestID in
            try await api.sendGif(threadID: threadID, clientRequestID: requestID, attachmentID: item.attachmentID)
        }
    }

    func sendGiphy(_ item: BackendGiphyGIF) {
        guard let threadID = selectedThreadID ?? activeHeader?.threadId else {
            fileSendErrorMessage = "Open a conversation before sending a GIF."
            return
        }
        let attachment = MessageAttachment(
            id: "giphy:\(item.id)",
            kind: "image",
            url: item.previewURL,
            aspectRatio: item.aspectRatio,
            title: item.title,
            mimeType: "image/gif"
        )
        sendPickerMedia(threadID: threadID, optimisticAttachment: attachment, reloadCatalogAfterSend: false) { api, requestID in
            try await api.sendGif(threadID: threadID, clientRequestID: requestID, attachmentID: "giphy:\(item.id)")
        }
    }

    private func sendPickerMedia(
        threadID: String,
        optimisticAttachment: MessageAttachment,
        reloadCatalogAfterSend: Bool,
        perform: @escaping (BackendAPIClient, String) async throws -> BackendSendResult
    ) {
        guard nativeBackendSocketPath != nil else {
            fileSendErrorMessage = "The local Messenger backend is not connected."
            return
        }
        guard let threadIDForTask = selectedThreadID ?? activeHeader?.threadId, threadIDForTask == threadID else {
            fileSendErrorMessage = "Open a conversation before sending."
            return
        }
        guard !isSendingFile, !isSendingPickerMedia else { return }
        let socketPath = nativeBackendSocketPath!
        isSendingPickerMedia = true
        fileSendErrorMessage = nil
        let requestID = UUID().uuidString
        let optimisticID = "opt_picker_\(requestID)"
        var current = messagesByThread[threadID] ?? []
        current.append(ChatMessage(
            id: optimisticID,
            senderName: "You",
            isOutgoing: true,
            text: "",
            timestampMs: Int64(Date().timeIntervalSince1970 * 1000),
            attachments: [optimisticAttachment],
            deliveryStatus: "sending",
            isOptimistic: true
        ))
        setMessages(current, for: threadID)
        latestRevision &+= 1
        Task { [weak self] in
            do {
                let result = try await perform(BackendAPIClient(socketPath: socketPath), requestID)
                guard result.state == "sent" else { throw BackendAPIError.fileSendUncertain }
                guard let self else { return }
                if var messages = self.messagesByThread[threadID] {
                    let beforeCount = messages.count
                    messages.removeAll { $0.id == optimisticID }
                    if messages.count != beforeCount {
                        self.setMessages(messages, for: threadID)
                    }
                }
                try await self.loadNativeMessages(threadID: threadID, socketPath: socketPath)
                if reloadCatalogAfterSend {
                    self.loadStickerCatalog(force: true)
                }
                self.fileSendErrorMessage = nil
            } catch {
                guard let self else { return }
                if var messages = self.messagesByThread[threadID] {
                    let beforeCount = messages.count
                    messages.removeAll { $0.id == optimisticID }
                    if messages.count != beforeCount {
                        self.setMessages(messages, for: threadID)
                    }
                }
                self.fileSendErrorMessage = error.localizedDescription
                await self.reloadUncertainSends(socketPath: socketPath)
            }
            self?.isSendingPickerMedia = false
        }
    }

    public func openAttachment(_ attachment: MessageAttachment) {
        guard attachment.url.hasPrefix("messengernative-media://"),
              let socketPath = nativeBackendSocketPath,
              let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first else {
            if let url = URL(string: attachment.url) { NSWorkspace.shared.open(url) }
            return
        }
        Task { [weak self] in
            do {
                let data = try await BackendAPIClient(socketPath: socketPath).media(attachmentID: attachment.id)
                let directory = downloads.appendingPathComponent("MessengerNative", isDirectory: true)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let safeName = URL(fileURLWithPath: attachment.title ?? "attachment").lastPathComponent
                let fileURL = directory.appendingPathComponent("\(UUID().uuidString)-\(safeName)")
                try await Task.detached(priority: .userInitiated) { try data.write(to: fileURL, options: .atomic) }.value
                NSWorkspace.shared.open(fileURL)
            } catch {
                self?.fileSendErrorMessage = error.localizedDescription
            }
        }
    }

    public func sendFile(data: Data, filename: String, mimeType: String) {
        guard let threadID = selectedThreadID ?? activeHeader?.threadId else {
            fileSendErrorMessage = "Open a conversation before sending a file."
            return
        }
        if isSendingFile {
            pendingFileQueue.append(PendingFileSend(
                source: .data(data, filename: filename, mimeType: mimeType),
                threadID: threadID
            ))
            return
        }
        sendNativeFile(data: data, filename: filename, mimeType: mimeType, threadID: threadID)
    }

    private func sendNativeFile(data: Data, filename: String, mimeType: String, threadID: String) {
        isSendingFile = true
        fileSendErrorMessage = nil
        if let socketPath = nativeBackendSocketPath,
           let stagingDirectory = BackendProcess.shared.stagingDirectory {
            let stagedURL = stagingDirectory.appendingPathComponent("\(UUID().uuidString).\(URL(fileURLWithPath: filename).pathExtension)")
            Task { [weak self] in
                do {
                    try await Task.detached(priority: .userInitiated) { try data.write(to: stagedURL, options: .atomic) }.value
                    await self?.sendStagedNativeFile(stagedURL, originalFilename: filename, mimeType: mimeType, threadID: threadID, socketPath: socketPath)
                } catch {
                    try? FileManager.default.removeItem(at: stagedURL)
                    guard let self else { return }
                    self.isSendingFile = false
                    self.fileSendErrorMessage = error.localizedDescription
                    self.drainNextQueuedFile()
                }
            }
            return
        }
        isSendingFile = false
        fileSendErrorMessage = "The local Messenger backend is not connected."
        drainNextQueuedFile()
    }

    private func sendNativeFile(from url: URL, threadID: String) {
        guard let socketPath = nativeBackendSocketPath,
              let stagingDirectory = BackendProcess.shared.stagingDirectory else { return }
        let filename = url.lastPathComponent
        let fileMimeType = mimeType(for: url)
        isSendingFile = true
        fileSendErrorMessage = nil
        Task { [weak self] in
            await self?.sendNativeFileRequest(
                sourceURL: url,
                originalFilename: filename,
                mimeType: fileMimeType,
                threadID: threadID,
                socketPath: socketPath,
                stagingDirectory: stagingDirectory
            )
        }
    }

    private func sendStagedNativeFile(_ url: URL, originalFilename: String, mimeType: String, threadID: String, socketPath: String) async {
        guard let stagingDirectory = BackendProcess.shared.stagingDirectory else {
            try? FileManager.default.removeItem(at: url)
            isSendingFile = false
            drainNextQueuedFile()
            return
        }
        await sendNativeFileRequest(
            sourceURL: url,
            originalFilename: originalFilename,
            mimeType: mimeType,
            threadID: threadID,
            socketPath: socketPath,
            stagingDirectory: stagingDirectory
        )
        try? FileManager.default.removeItem(at: url)
    }

    private func sendNativeFileRequest(sourceURL: URL, originalFilename: String, mimeType: String, threadID: String, socketPath: String, stagingDirectory: URL) async {
        defer {
            isSendingFile = false
            drainNextQueuedFile()
        }
        let requestID = UUID().uuidString
        let optimisticID = "opt_media_\(requestID)"
        var previewImageData: Data?
        if mimeType.lowercased().hasPrefix("image/") {
            previewImageData = await Task.detached(priority: .userInitiated) {
                try? Data(contentsOf: sourceURL)
            }.value
            if let previewImageData {
                let optimisticURL = "messengernative-media://media/\(requestID)"
                NativeMediaCache.shared.seedImage(data: previewImageData, for: optimisticURL)
                let attachment = MessageAttachment(
                    id: requestID,
                    kind: "image",
                    url: optimisticURL,
                    title: originalFilename,
                    mimeType: mimeType
                )
                let optimisticMsg = ChatMessage(
                    id: optimisticID,
                    senderName: "You",
                    isOutgoing: true,
                    text: "",
                    timestampMs: Int64(Date().timeIntervalSince1970 * 1000),
                    attachments: [attachment],
                    deliveryStatus: "sending",
                    isOptimistic: true
                )
                var current = messagesByThread[threadID] ?? []
                current.append(optimisticMsg)
                setMessages(current, for: threadID)
                latestRevision &+= 1
            }
        }
        do {
            let result = try await BackendAPIClient(socketPath: socketPath).sendFile(
                threadID: threadID,
                clientRequestID: requestID,
                fileURL: sourceURL,
                filename: originalFilename,
                mimeType: mimeType,
                stagingDirectory: stagingDirectory
            )
            guard result.state == "sent" else { throw BackendAPIError.fileSendUncertain }
            if let previewImageData, let attID = result.attachmentID, !attID.isEmpty {
                let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
                let encoded = attID.addingPercentEncoding(withAllowedCharacters: allowed) ?? attID
                NativeMediaCache.shared.seedImage(data: previewImageData, for: "messengernative-media://media/\(encoded)")
            }
            if var current = messagesByThread[threadID] {
                let beforeCount = current.count
                current.removeAll { $0.id == optimisticID }
                if current.count != beforeCount {
                    setMessages(current, for: threadID)
                }
            }
            try await loadNativeMessages(threadID: threadID, socketPath: socketPath)
            fileSendErrorMessage = nil
        } catch {
            if var current = messagesByThread[threadID] {
                let beforeCount = current.count
                current.removeAll { $0.id == optimisticID }
                if current.count != beforeCount {
                    setMessages(current, for: threadID)
                }
            }
            fileSendErrorMessage = error.localizedDescription
            await reloadUncertainSends(socketPath: socketPath)
        }
    }

    private func drainNextQueuedFile() {
        guard !isSendingFile, !pendingFileQueue.isEmpty else { return }
        let next = pendingFileQueue.removeFirst()
        switch next.source {
        case .file(let url):
            sendNativeFile(from: url, threadID: next.threadID)
        case .data(let data, let filename, let mimeType):
            sendNativeFile(data: data, filename: filename, mimeType: mimeType, threadID: next.threadID)
        }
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
        guard nativeBackendSocketPath != nil,
              (selectedThreadID ?? activeHeader?.threadId) == threadID else { return }
        replyingToMessage = message
        composerFocusTrigger += 1
    }

    public func cancelReply() {
        replyingToMessage = nil
    }

    public func react(to message: ChatMessage, emoji: String) {
        guard !message.isOptimistic,
              let threadID = selectedThreadID ?? activeHeader?.threadId else { return }
        if let socketPath = nativeBackendSocketPath {
            // Tapping the reaction you already placed removes it (empty emoji
            // payload, supported by the backend on both Lightspeed and E2EE
            // threads); any other tap (re)sends the emoji. See ReactionToggle.
            let payloadEmoji = ReactionToggle.sendEmoji(
                tapped: emoji,
                on: message,
                selfID: BackendProcess.shared.activeAccountID
            )
            Task {
                do {
                    try await BackendAPIClient(socketPath: socketPath).react(
                        threadID: threadID,
                        messageID: message.id,
                        emoji: payloadEmoji
                    )
                    try await loadNativeMessages(threadID: threadID, socketPath: socketPath)
                } catch {
                    fileSendErrorMessage = error.localizedDescription
                }
            }
            return
        }
        fileSendErrorMessage = "The local Messenger backend is not connected."
    }

    public func loadOlderMessages() {
        guard historyRequest == nil,
              hasMoreCachedHistory || (historyConnectionStatus == "connected" && historyHasMoreBefore != false),
              let threadID = selectedThreadID ?? activeHeader?.threadId,
              let oldestID = activeMessages.first(where: { !$0.isOptimistic })?.id else { return }
        let requestID = UUID()
        if let socketPath = nativeBackendSocketPath {
            historyRequest = requestID
            isLoadingOlderMessages = true
            historyLoadNeedsRetry = false
            Task { [weak self] in
                guard let self else { return }
                do {
                    let timestamp = self.messageTimestampsByThread[threadID]?.values[oldestID]
                    if self.hasMoreCachedHistory {
                        guard let timestamp else { throw URLError(.cannotDecodeContentData) }
                        try await self.loadNativeMessages(threadID: threadID, socketPath: socketPath, before: timestamp, beforeMessageID: oldestID)
                    } else {
                        guard self.historyConnectionStatus == "connected", self.historyHasMoreBefore != false else {
                            self.historyRequest = nil
                            self.isLoadingOlderMessages = false
                            return
                        }
                        let result = try await BackendAPIClient(socketPath: socketPath).loadOlderMessages(threadID: threadID, beforeMessageID: oldestID)
                        if result.historyState == "restore_required" {
                            guard self.historyRequest == requestID else { return }
                            self.historyAvailability = "restore_required"
                            self.historyHasMoreBefore = nil
                            self.historyLoadNeedsRetry = false
                            self.historyRequest = nil
                            self.isLoadingOlderMessages = false
                            return
                        }
                        try await self.loadNativeMessages(threadID: threadID, socketPath: socketPath, before: timestamp, beforeMessageID: oldestID)
                    }
                    guard self.historyRequest == requestID else { return }
                    self.historyLoadNeedsRetry = false
                } catch {
                    self.historyLoadNeedsRetry = true
                }
                self.historyRequest = nil
                self.isLoadingOlderMessages = false
            }
            return
        }
        historyLoadNeedsRetry = true
        fileSendErrorMessage = "The local Messenger backend is not connected."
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
                do {
                    let rows = try await BackendAPIClient(socketPath: socketPath).searchThreads(query)
                    guard let self, self.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines) == query else { return }
                    self.isSearchingRemote = false
                    self.remoteSearchResults = rows.enumerated().map { index, row in
                        RemoteSearchResult(index: index, title: row.title, avatarURL: row.avatarURL, nativeThreadID: row.threadID)
                    }
                } catch {
                    if let self, self.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines) == query {
                        self.isSearchingRemote = false
                        self.remoteSearchResults = []
                    }
                }
            }
            return
        }
        isSearchingRemote = false
        remoteSearchResults = []
        fileSendErrorMessage = "The local Messenger backend is not connected."
    }

    public func openReactionDetails(for message: ChatMessage) {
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

    public var newChatGroupMode = false
    public private(set) var groupDraftSelections: [RemoteSearchResult] = []
    public var isCreatingGroup = false
    public var groupCreateErrorMessage: String?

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

    public func selectNewChatRecipient(_ result: RemoteSearchResult) {
        if let socketPath = nativeBackendSocketPath, let userID = result.nativeUserID {
            Task { [weak self] in
                do {
                    let api = BackendAPIClient(socketPath: socketPath)
                    let threadID = try await api.openChat(userID: userID)
                    try await self?.loadNativeThreads(socketPath: socketPath)
                    guard let self, let thread = self.threads.first(where: { $0.id == threadID }) else { return }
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
