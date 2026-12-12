import AppKit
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

@MainActor
@Observable
public final class MessengerStore {
    public let engine: MessengerWebEngine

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
    public var remoteSearchResults: [RemoteSearchResult] = []
    public var newChatSearchResults: [RemoteSearchResult] = []
    public var newChatSearchHasCompleted = false
    public var selectedThreadID: String? {
        didSet {
            if oldValue != selectedThreadID {
                historyRequest = nil
                isLoadingOlderMessages = false
                historyLoadNeedsRetry = false
            }
        }
    }
    public var activeHeader: ActiveThreadHeader?
    public var messagesByThread: [String: [ChatMessage]] = [:]
    public private(set) var isLoadingOlderMessages = false
    public var themeByThread: [String: ChatTheme] = [:]
    public var draftsByThread: [String: String] = [:]
    public var replyingToMessage: ChatMessage?
    public private(set) var isSendingFile = false
    public var fileSendErrorMessage: String?
    private var pendingFileQueue: [(data: Data, filename: String, mimeType: String)] = []
    public var isOtherTyping: Bool = false
    private var pendingThreadSwitchID: String?
    private var pendingThreadSwitchAt: Date?
    private var historyRequest: UUID?
    private(set) var historyLoadNeedsRetry = false
    private var isNewChatSearchActive = false
    public private(set) var groupingByThread: [String: [MessageGroupInfo]] = [:]

    // UI state
    public var searchQuery: String = ""
    public var showUnreadOnly: Bool = false
    public var showQuickSwitcher: Bool = false
    public var showThreadInfo: Bool = false
    public var showNewChatSheet: Bool = false
    public var newChatSearchQuery: String = ""
    public var previewImageURL: String?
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

    public var activeMessages: [ChatMessage] {
        guard let tid = selectedThreadID ?? activeHeader?.threadId else { return [] }
        return messagesByThread[tid] ?? []
    }

    public var activeMessageGrouping: [MessageGroupInfo] {
        guard let tid = selectedThreadID ?? activeHeader?.threadId else { return [] }
        if let cached = groupingByThread[tid], cached.count == (messagesByThread[tid]?.count ?? 0) {
            return cached
        }
        return MessageGrouping.compute(for: messagesByThread[tid] ?? [])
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
            return draftsByThread[tid] ?? ""
        }
        set {
            guard let tid = selectedThreadID ?? activeHeader?.threadId else { return }
            draftsByThread[tid] = newValue
        }
    }

    public init(engine: MessengerWebEngine = MessengerWebEngine(), autoStart: Bool = true) {
        self.engine = engine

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

        engine.setUltraLite(ultraLiteMode)
        NotificationManager.shared.isEnabled = notificationsEnabled
        NotificationManager.shared.onOpenThread = { [weak self] threadId in
            guard let self else { return }
            if let thread = self.threads.first(where: { $0.id == threadId }) {
                self.selectThread(thread)
            } else {
                self.selectedThreadID = threadId
                self.engine.selectThread(href: "/t/\(threadId)/")
            }
        }

        engine.onPayload = { [weak self] payload in
            self?.handleBridgePayload(payload)
        }
        engine.onCookiesUpdated = { cookies in
            NativeMediaCache.shared.updateCookies(cookies)
        }

        if autoStart {
            NotificationManager.shared.requestAuthorizationIfNeeded()
            engine.start()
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
                notifyIfNewUnread(oldThreads: threads, newThreads: incoming)
                threads = incoming
                if selectedThreadID == nil, let active = incoming.first(where: { $0.isActive }) {
                    selectedThreadID = active.id
                }
                updateUnreadCount(titleCount: payload.unreadTitleCount)
            }

        case .activeHeader:
            if let header = payload.activeHeader {
                if !shouldIgnoreStaleHeader(header) {
                    activeHeader = header
                    if let theme = header.theme {
                        themeByThread[header.threadId] = theme
                    }
                    if selectedThreadID == nil || selectedThreadID != header.threadId {
                        selectedThreadID = header.threadId
                    }
                }
            }

        case .messages:
            if let header = payload.activeHeader {
                if !shouldIgnoreStaleHeader(header) {
                    activeHeader = header
                    if let theme = header.theme {
                        themeByThread[header.threadId] = theme
                    }
                }
            }
            if let incoming = payload.messages,
               let tid = payload.activeHeader?.threadId {
                let existing = messagesByThread[tid] ?? []
                let failed = existing.filter { $0.id.hasPrefix("failed_") }
                let nonFailed = existing.filter { !$0.id.hasPrefix("failed_") }
                let confirmed = MessageReconciler.mergeMessageWindow(existing: nonFailed, incoming: incoming)
                let reconciled = MessageReconciler.reconcileMessages(existing: nonFailed, incoming: confirmed) + failed
                setMessages(reconciled, for: tid)
            }

        case .searchResults:
            if isNewChatSearchActive {
                newChatSearchResults = payload.searchResults ?? []
                newChatSearchHasCompleted = true
            } else {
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
        engine.selectThread(href: thread.href)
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
        selectedFolder = folder
        pendingThreadSwitchID = nil
        pendingThreadSwitchAt = nil
        engine.switchFolder(folder)
    }

    private func setMessages(_ messages: [ChatMessage], for threadID: String) {
        messagesByThread[threadID] = messages
        groupingByThread[threadID] = MessageGrouping.compute(for: messages)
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
            replyingToMessage = nil
        }

        engine.sendText(text) { [weak self] accepted in
            guard let self else { return }
            if !accepted {
                self.markMessageAsFailed(id: optID, in: tid)
            }
        }

        Task { [weak self] in
            try? await Task.sleep(for: .seconds(12))
            guard !Task.isCancelled else { return }
            self?.markMessageAsFailed(id: optID, in: tid)
        }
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
        Task {
            guard await engine.replyToMessage(messageID: message.id, threadID: threadID),
                  (selectedThreadID ?? activeHeader?.threadId) == threadID else { return }
            replyingToMessage = message
            composerFocusTrigger += 1
        }
    }

    public func cancelReply() {
        replyingToMessage = nil
        engine.cancelReply()
    }

    public func react(to message: ChatMessage, emoji: String) {
        guard !message.isOptimistic,
              let threadID = selectedThreadID ?? activeHeader?.threadId else { return }
        engine.reactToMessage(messageID: message.id, threadID: threadID, emoji: emoji)
    }

    public func loadOlderMessages() {
        guard historyRequest == nil,
              let threadID = selectedThreadID ?? activeHeader?.threadId,
              let oldestID = activeMessages.first(where: { !$0.isOptimistic })?.id else { return }
        let requestID = UUID()
        historyRequest = requestID
        isLoadingOlderMessages = true
        historyLoadNeedsRetry = false
        Task { [weak self, engine] in
            let result = await engine.loadOlderMessages(requestID: requestID, threadID: threadID, oldestID: oldestID)
            guard let self, historyRequest == requestID else { return }
            historyRequest = nil
            isLoadingOlderMessages = false
            historyLoadNeedsRetry = result == .noViewport || result == .noChange || result == .bridgeError
        }
    }

    public func triggerRemoteSearch() {
        engine.searchThreads(searchQuery)
    }

    public func openNewChat() {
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
