import AppKit
import Foundation
import OSLog
import SwiftUI

extension MessengerStore {
    func beginAuthSubmission() {
        isSubmittingAuth = true
        authSubmitResetTask?.cancel()
        authSubmitResetTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(120))
            guard !Task.isCancelled else { return }
            self?.isSubmittingAuth = false
        }
    }

    func finishAuthSubmission() {
        authSubmitResetTask?.cancel()
        authSubmitResetTask = nil
        isSubmittingAuth = false
    }

    func waitForBackendReady(_ api: BackendAPIClient) async -> Bool {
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
        AuthService.hasRequiredSessionCookies(cookies)
    }

    static func isASCIIDigit(_ character: Character) -> Bool {
        AuthService.isASCIIDigit(character)
    }

    static func isSixDigitRestorePIN(_ value: String) -> Bool {
        AuthService.isSixDigitRestorePIN(value)
    }

    static func historyRestoreFailureMessage(state: String, error: String?) -> String {
        AuthService.historyRestoreFailureMessage(state: state, error: error)
    }

    static func parseSessionCookies(from rawInput: String) -> [String: String] {
        AuthService.parseSessionCookies(from: rawInput)
    }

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
                try await self.connectWithCookies(cookies)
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

    func connectWithCookies(_ cookies: [String: String]) async throws {
        let (api, _, socketPath) = try await ensureBackendReadyForAuth()
        try Task.checkCancellation()
        let login = try await api.login(cookies: cookies, platform: "messenger", nativeSession: nil)
        try Task.checkCancellation()
        let accountID = String(login.userID)
        let sessionAPI = api.scoped(to: accountID)
        let initialEventCursor = try await sessionAPI.currentEventCursor()
        let threadPage = try await sessionAPI.threadPage()
        try Task.checkCancellation()
        try SessionCredentialStore.save(cookies, platform: "messenger", nativeSession: nil, accountID: accountID)
        activateNativeSession(login: login, page: threadPage, socketPath: socketPath, eventCursor: initialEventCursor)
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

    final class CookieGrabberProcessController: @unchecked Sendable {
        private let lock = NSLock()
        private var process: Process?
        private var cancelled = false

        func attach(_ process: Process) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if cancelled { return false }
            self.process = process
            return true
        }

        func cancel() {
            lock.lock()
            cancelled = true
            let active = process
            lock.unlock()
            if let active, active.isRunning {
                active.terminate()
            }
        }
    }

    nonisolated static func runCookieGrabberProcess(
        helperURL: URL,
        mode: String,
        arguments: [String]? = nil,
        controller: CookieGrabberProcessController? = nil
    ) -> (Int32, String, String) {
        let process = Process()
        process.executableURL = helperURL
        process.arguments = arguments ?? ["cookie-import", mode]

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        if let controller, !controller.attach(process) {
            return (-1, "", "cancelled")
        }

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

    static func locateBackendHelper() -> URL? {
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

    func ensureBackendReadyForAuth() async throws -> (BackendAPIClient, BackendProcess, String) {
        let process = BackendProcess.shared
        try await process.start()
        guard let socketPath = process.socketPath else { throw BackendError.helperMissing }
        let api = BackendAPIClient(socketPath: socketPath)
        var ready = await waitForBackendReady(api)
        if !ready {
            try Task.checkCancellation()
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

    func loadEncryptedHistoryStatus(socketPath: String, accountID: String) {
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

    func refreshEncryptedHistoryStatus(socketPath: String) {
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
}
