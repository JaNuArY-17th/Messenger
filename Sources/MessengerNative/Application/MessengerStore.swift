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
    private var draftSaveTasks: [String: Task<Void, Never>] = [:]
    private var draftRevisionByKey: [String: UInt64] = [:]

    // Auth & connection
    public var authState: AuthState = .needsAuth(AuthPromptInfo(
        stage: "nativeLogin",
        title: "Sign in to Messenger",
        message: "Connect your Messenger account to load conversations."
    ))
    public var isSubmittingAuth: Bool = false
    public var isGrabbingBrowserCookies: Bool = false
    public var browserGrabStatusMessage: String?
    public var browserGrabErrorMessage: String?
    private var authTask: Task<Void, Never>?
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
                historyRequest = nil
                isLoadingOlderMessages = false
                historyLoadNeedsRetry = false
                hasMoreCachedHistory = false
                historyHasMoreBefore = nil
                historyAvailability = "unknown"
                historyConnectionStatus = "disconnected"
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
    public var themeByThread: [String: ChatTheme] = [:]
    public var draftsByThread: [String: String] = [:]
    public var replyingToMessage: ChatMessage?
    public private(set) var isSendingFile = false
    public var fileSendErrorMessage: String?
    private var pendingFileQueue: [PendingFileSend] = []
    public var isOtherTyping: Bool = false
    private var pendingThreadSwitchID: String?
    private var pendingThreadSwitchAt: Date?
    private var historyRequest: UUID?
    private(set) var historyLoadNeedsRetry = false
    private var isNewChatSearchActive = false
    private var groupingByMessageIDByThread: [String: MessageGroupingCache] = [:]
    private var groupingGenerationByThread: [String: UInt64] = [:]
    private var groupingRevisionByThread: [String: UInt64] = [:]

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

    public func messageGroupingInfo(for messageID: String) -> MessageGroupInfo {
        guard let tid = selectedThreadID ?? activeHeader?.threadId else {
            return MessageGroupInfo(position: .single, samePrev: false, sameNext: false)
        }
        // Reading the revision makes SwiftUI observe in-place changes to the reference cache.
        _ = groupingRevisionByThread[tid]
        return groupingByMessageIDByThread[tid]?.info(for: messageID)
            ?? MessageGroupInfo(position: .single, samePrev: false, sameNext: false)
    }

    public var activeThread: ThreadItem? {
        guard let tid = selectedThreadID ?? activeHeader?.threadId else { return nil }
        return threads.first(where: { $0.id == tid })
    }

    public var activeChatTheme: ChatTheme? {
        guard let tid = selectedThreadID ?? activeHeader?.threadId else { return activeHeader?.theme }
        return themeByThread[tid] ?? activeHeader?.theme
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
                .appendingPathComponent("MessengerNative.app", isDirectory: true)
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
                if backfill != "complete" {
                    self.refreshEncryptedHistoryStatus(socketPath: socketPath)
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

    public func restoreNativeSession(socketPath: String) async {
        do {
            let api = BackendAPIClient(socketPath: socketPath)
            var ready = await waitForBackendReady(api)
            if !ready {
                try await BackendProcess.shared.restart()
                ready = await waitForBackendReady(api)
            }
            guard ready else { throw BackendAPIError.notReady }
            guard let session = SessionCredentialStore.load(), !session.cookies.isEmpty else { return }
            let login = try await api.login(cookies: session.cookies, platform: session.platform, nativeSession: session.nativeSession)
            let accountID = String(login.userID)
            let sessionAPI = api.scoped(to: accountID)
            BackendProcess.shared.setActiveAccountID(accountID)
            let initialEventCursor = try await sessionAPI.currentEventCursor()
            let threadPage = try await sessionAPI.threadPage()
            activateNativeSession(login: login, page: threadPage, socketPath: socketPath, eventCursor: initialEventCursor)
        } catch {
            // Keep credentials available for transient network failures. The native
            // sign-in view remains available if the stored session has expired.
        }
    }

    private func activateNativeSession(login: BackendLoginResult, page: BackendThreadPage, socketPath: String, eventCursor: Int64) {
        activateNativeSession(name: login.name, username: login.username, accountID: String(login.userID), page: page, socketPath: socketPath, eventCursor: eventCursor)
    }

    private func activateNativeSession(name: String, username: String, accountID: String, page: BackendThreadPage, socketPath: String, eventCursor: Int64) {
        if BackendProcess.shared.activeAccountID != accountID {
            NativeMediaCache.shared.clear()
        }
        BackendProcess.shared.setActiveAccountID(accountID)
        encryptedHistoryStatus = nil
        isE2EEPinChallengeDismissed = false
        restoreErrorMessage = nil
        messengerProfile = MessengerProfile(name: name, username: username)
        nativeBackendSocketPath = socketPath
        threadPageCursor = page.nextCursor
        threadPageFolder = selectedFolder
        hasMoreThreads = page.hasMore
        isLoadingMoreThreads = false
        self.threads = page.threads.map {
            ThreadItem(
                id: $0.id,
                href: "/t/\($0.id)/",
                title: $0.title,
                snippet: $0.snippet,
                timestampText: "",
                isUnread: $0.unread,
                isMuted: $0.muted
            )
        }
        threadGeneration &+= 1
        authState = .ready
        updateUnreadCount(titleCount: page.unreadCount)
        loadEncryptedHistoryStatus(socketPath: socketPath, accountID: accountID)
        startNativeEventStream(socketPath: socketPath, after: eventCursor)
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
                    let changedThreadIDs = Set(batch.events.map(\.threadID))
                    if !changedThreadIDs.isEmpty {
                        try await loadNativeThreads(socketPath: socketPath)
                        if let selectedThreadID, changedThreadIDs.contains(selectedThreadID) {
                            try await loadNativeMessages(threadID: selectedThreadID, socketPath: socketPath)
                            try await refreshNativeTypingIndicator(threadID: selectedThreadID, socketPath: socketPath)
                        }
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
            activeHeader = ActiveThreadHeader(threadId: thread.id, href: thread.href, title: thread.title)
            if let accountID = BackendProcess.shared.activeAccountID {
                loadDraft(accountID: accountID, threadID: thread.id, socketPath: socketPath)
            }
            Task { [weak self] in
                try? await self?.refreshNativeTypingIndicator(threadID: thread.id, socketPath: socketPath)
            }
            Task { [weak self] in
                guard let self else { return }
                let api = BackendAPIClient(socketPath: socketPath)
                Task { [weak self] in
                    try? await api.markThreadRead(threadID: thread.id)
                    try? await self?.loadNativeThreads(socketPath: socketPath)
                }
                do {
                    try await self.loadNativeMessages(threadID: thread.id, socketPath: socketPath)
                } catch {
                    self.fileSendErrorMessage = error.localizedDescription
                }
            }
            return
        }
        fileSendErrorMessage = "The local Messenger backend is not connected."
    }

    private func selectThreadByID(_ threadID: String) {
        guard let socketPath = nativeBackendSocketPath else { return }
        if selectedThreadID != threadID {
            NativeResponsivenessMetrics.shared.beginConversationSelection(threadID: threadID)
        }
        selectedThreadID = threadID
        activeHeader = ActiveThreadHeader(threadId: threadID, href: "/t/\(threadID)/", title: "Messenger")
        if let accountID = BackendProcess.shared.activeAccountID {
            loadDraft(accountID: accountID, threadID: threadID, socketPath: socketPath)
        }
        Task { [weak self] in
            try? await self?.refreshNativeTypingIndicator(threadID: threadID, socketPath: socketPath)
        }
        Task { [weak self] in
            do {
                try await self?.loadNativeMessages(threadID: threadID, socketPath: socketPath)
                try await self?.loadNativeThreads(socketPath: socketPath)
            } catch {
                self?.fileSendErrorMessage = error.localizedDescription
            }
        }
    }

    private func loadNativeMessages(threadID: String, socketPath: String, before: Int64? = nil, beforeMessageID: String? = nil) async throws {
        let page = try await BackendAPIClient(socketPath: socketPath).messages(
            threadID: threadID,
            before: before,
            beforeMessageID: beforeMessageID
        )
        guard selectedThreadID == threadID else { return }
        let existing = before == nil ? [] : (messagesByThread[threadID] ?? [])
        let (fetched, combined) = await Task.detached(priority: .userInitiated) {
            let formatter = DateFormatter()
            formatter.timeStyle = .short
            formatter.dateStyle = .none
            let fetched = page.messages.reversed().map { row in
                ChatMessage(
                    id: row.id,
                    senderName: row.outgoing ? "You" : row.senderID,
                    isOutgoing: row.outgoing,
                    text: row.body,
                    timestampText: formatter.string(from: Date(timeIntervalSince1970: Double(row.timestamp) / 1000)),
                    attachments: row.attachments,
                    reactions: row.reactions.map { MessageReaction(emoji: $0.emoji, count: $0.count) }
                )
            }
            // Cursor order is already authoritative. Keep mapping and the O(n)
            // overlap filter off MainActor so a large history cannot stall SwiftUI.
            let combined = before == nil
                ? fetched
                : MessageReconciler.prependOlderPage(fetched, to: existing)
            return (fetched, combined)
        }.value
        guard selectedThreadID == threadID, nativeBackendSocketPath == socketPath else { return }
        hasMoreCachedHistory = page.hasMoreCached
        historyHasMoreBefore = page.hasMoreBefore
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
    }

    private func loadNativeThreads(socketPath: String) async throws {
        let folder = selectedFolder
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
        threads = merge.threads
        threadGeneration &+= 1
        threadPageFolder = folder
        threadPageCursor = page.nextCursor
        hasMoreThreads = page.hasMore
        updateUnreadCount(titleCount: page.unreadCount)
    }

    func loadMoreNativeThreads() {
        guard !isLoadingMoreThreads,
              hasMoreThreads,
              let socketPath = nativeBackendSocketPath,
              let cursor = threadPageCursor else { return }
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
                self.threads.append(contentsOf: appended)
                self.threadGeneration &+= 1
                self.threadPageCursor = page.nextCursor
                self.hasMoreThreads = page.hasMore
                self.updateUnreadCount(titleCount: page.unreadCount)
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
            ReplyPreview(senderName: $0.isOutgoing ? "You" : $0.senderName, snippet: $0.text)
        }
        let replyToMessageID = replyingToMessage?.id
        let optID = "opt_\(UUID().uuidString)"
        let optimistic = ChatMessage(
            id: optID,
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
        NativeResponsivenessMetrics.shared.beginOptimisticSend(messageID: optID)
        setMessages(existingMessages + [optimistic], for: tid)
        if clearDraft {
            currentDraft = ""
            replyingToMessage = nil
        }

        if let socketPath = nativeBackendSocketPath {
            let requestID = UUID().uuidString
            Task { [weak self] in
                guard let self else { return }
                do {
                    let result = try await BackendAPIClient(socketPath: socketPath).sendText(
                        threadID: tid,
                        clientRequestID: requestID,
                        body: text,
                        replyToMessageID: replyToMessageID
                    )
                    if result.state == "queued" || result.state == "sending" {
                        return
                    }
                    if result.state == "failed" {
                        self.markMessageAsFailed(id: optID, in: tid)
                        return
                    }
                    guard result.state == "sent" else {
                        self.markMessageAsUncertain(id: optID, in: tid)
                        await self.reloadUncertainSends(socketPath: socketPath)
                        return
                    }
                    try await self.loadNativeMessages(threadID: tid, socketPath: socketPath)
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
                try await self?.loadNativeThreads(socketPath: socketPath)
                if let threadID = self?.selectedThreadID ?? self?.activeHeader?.threadId {
                    try await self?.loadNativeMessages(threadID: threadID, socketPath: socketPath)
                }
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
        let logoutAPI = socketPath.map { BackendAPIClient(socketPath: $0) }
        SessionCredentialStore.delete()
        nativeBackendSocketPath = nil
        BackendProcess.shared.setActiveAccountID(nil)
        NativeMediaCache.shared.clear()
        messengerProfile = nil
        uncertainSends = []
        threads = []
        threadGeneration &+= 1
        selectedThreadID = nil
        activeHeader = nil
        messagesByThread = [:]
        messageTimestampsByThread = [:]
        groupingByMessageIDByThread = [:]
        groupingGenerationByThread = [:]
        groupingRevisionByThread = [:]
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
        do {
            let requestID = UUID().uuidString
            let result = try await BackendAPIClient(socketPath: socketPath).sendFile(
                threadID: threadID,
                clientRequestID: requestID,
                fileURL: sourceURL,
                filename: originalFilename,
                mimeType: mimeType,
                stagingDirectory: stagingDirectory
            )
            guard result.state == "sent" else { throw BackendAPIError.fileSendUncertain }
            try await loadNativeMessages(threadID: threadID, socketPath: socketPath)
            fileSendErrorMessage = nil
        } catch {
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
            Task {
                do {
                    try await BackendAPIClient(socketPath: socketPath).react(
                        threadID: threadID,
                        messageID: message.id,
                        emoji: emoji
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
                        _ = try await BackendAPIClient(socketPath: socketPath).loadOlderMessages(threadID: threadID, beforeMessageID: oldestID)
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
            guard !query.isEmpty else { remoteSearchResults = []; return }
            Task { [weak self] in
                do {
                    let rows = try await BackendAPIClient(socketPath: socketPath).searchThreads(query)
                    guard let self, self.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines) == query else { return }
                    self.remoteSearchResults = rows.enumerated().map { index, row in
                        RemoteSearchResult(index: index, title: row.title, nativeThreadID: row.threadID)
                    }
                } catch {
                    self?.remoteSearchResults = []
                }
            }
            return
        }
        remoteSearchResults = []
        fileSendErrorMessage = "The local Messenger backend is not connected."
    }

    public func openNewChat() {
        isNewChatSearchActive = true
        newChatSearchQuery = ""
        newChatSearchResults = []
        newChatSearchHasCompleted = false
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
        if nativeBackendSocketPath != nil { triggerRemoteSearch() }
    }
}
