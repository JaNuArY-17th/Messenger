import AppKit
import AVFoundation
import Observation
import os
import SwiftUI
import WebKit

private let callLog = Logger(subsystem: "com.local.messengernative", category: "Calls")
let callSafariUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"

final class CallPanelWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor @Observable
final class CallWebSession: NSObject, WKNavigationDelegate, WKUIDelegate, NSWindowDelegate {
    let account: MessagingAccountID
    let adapter: any CallWebAdapter
    private(set) var phase: CallPhase = .preparing
    private(set) var title: String = ""
    @ObservationIgnored let webView: WKWebView
    @ObservationIgnored var onIncoming: ((CallWebSession) -> Void)?
    @ObservationIgnored private var window: NSWindow?
    @ObservationIgnored private var monitor: Task<Void, Never>?
    @ObservationIgnored private var pending: (CallDestination, CallKind)?
    @ObservationIgnored private var loaded = false
    @ObservationIgnored private var authenticated = false
    @ObservationIgnored private var hasLoadedOnce = false
    @ObservationIgnored private var mediaAllowed = false
    @ObservationIgnored private var mediaPermissionGranted = false
    @ObservationIgnored private var requestedAt: Date?
    @ObservationIgnored private var missingEndCount = 0
    @ObservationIgnored private var dismissing = false
    @ObservationIgnored private var answering = false
    @ObservationIgnored private var stopped = false
    @ObservationIgnored private var lastAuthLogAt: Date?
    @ObservationIgnored private var lastAuthLogKey: String?
    @ObservationIgnored private var retriedCookieRestore = false
    @ObservationIgnored private var retriedDestinationNavigation = false
    private(set) var kind: CallKind = .audio
    private(set) var muted = false
    private(set) var cameraOff = false
    private(set) var videoVisible = false
    private(set) var showingWebFallback = false
    private(set) var mediaNotice: String?
    private(set) var retryDestination: CallDestination?
    @ObservationIgnored private var authWindow: CallAuthenticationWindow?

    init(account: MessagingAccountID, adapter: any CallWebAdapter) {
        self.account = account
        self.adapter = adapter
        let config = WKWebViewConfiguration()
        config.websiteDataStore = CallWebDataStore.store(for: account)
        config.preferences.inactiveSchedulingPolicy = .none
        config.mediaTypesRequiringUserActionForPlayback = []
        webView = WKWebView(frame: .zero, configuration: config)
        super.init()
        webView.customUserAgent = callSafariUserAgent
        webView.navigationDelegate = self
        webView.uiDelegate = self
        makeWindow()
        monitor = Task { @MainActor [weak self] in
            await self?.prepareSession()
            while !Task.isCancelled {
                guard let self else { return }
                await self.refresh()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func makeWindow() {
        let window = CallPanelWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 650),
                              styleMask: [.borderless, .resizable, .miniaturizable],
                              backing: .buffered, defer: false)
        window.title = "\(account.provider.title) Calls"
        window.isMovableByWindowBackground = true
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.isExcludedFromWindowsMenu = true
        window.delegate = self
        window.contentViewController = NSHostingController(rootView: CallWindowView(session: self))
        window.center()
        self.window = window
    }

    func show() {
        window?.deminiaturize(nil)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func start(_ destination: CallDestination, kind: CallKind) {
        guard !stopped, destination.account == account else { return }
        guard phase != .incoming && phase != .inCall && phase != .opening else { show(); return }
        pending = (destination, kind)
        retryDestination = destination
        self.kind = kind
        title = destination.title
        requestedAt = Date()
        mediaAllowed = true
        mediaNotice = nil
        showingWebFallback = false
        show()
        if !hasLoadedOnce && phase == .preparing {
            phase = .opening
            callLog.info("Queued call for \(self.account.provider.rawValue, privacy: .public) while session prepares")
            return
        }
        guard authenticated else {
            if phase == .signIn {
                authenticate()
                return
            }
            phase = .opening
            Task { @MainActor [weak self] in
                guard let self, !self.stopped else { return }
                let matches = await self.currentAccountMatches()
                guard !self.stopped else { return }
                if matches {
                    self.authenticated = true
                    self.openPending()
                } else {
                    self.phase = .signIn
                    self.authenticate()
                }
            }
            return
        }
        openPending()
    }

    private func restoreCookiesIfNeeded() async -> Bool {
        let store = webView.configuration.websiteDataStore.httpCookieStore
        guard let credentials = try? SessionCredentialStore.loadChecked(provider: account.provider) else {
            callLog.notice("Keychain credentials missing for \(self.account.provider.rawValue, privacy: .public)")
            return false
        }
        let accountMatches = credentials.accountID == account.value
        let platformMatches = adapter.acceptsCredentialPlatform(credentials.platform)
        let matchingNames = credentials.cookies.keys.filter { adapter.allowedCookieNames.contains($0) }.sorted()
        guard accountMatches, platformMatches else {
            callLog.notice("Keychain mismatch for \(self.account.provider.rawValue, privacy: .public) (accountMatch=\(accountMatches), platformMatch=\(platformMatches), platform=\(credentials.platform, privacy: .public), cookieNames=\(matchingNames.joined(separator: ","), privacy: .public))")
            return false
        }
        let expires = Date(timeIntervalSinceNow: 60 * 60 * 24 * 30)
        var restoredCount = 0
        for domain in adapter.cookieDomains {
            for (name, value) in credentials.cookies where adapter.allowedCookieNames.contains(name) && !value.isEmpty {
                if let cookie = HTTPCookie(properties: [
                    .domain: domain,
                    .path: "/",
                    .name: name,
                    .value: value,
                    .secure: "TRUE",
                    .expires: expires
                ]) {
                    await store.setCookie(cookie)
                    restoredCount += 1
                }
            }
        }
        let matchedAfter = await currentAccountMatches()
        callLog.info("Restored \(restoredCount) cookies for \(self.account.provider.rawValue, privacy: .public) names=[\(matchingNames.joined(separator: ","), privacy: .public)] domains=[\(self.adapter.cookieDomains.joined(separator: ","), privacy: .public)] matchedAfter=\(matchedAfter)")
        return matchedAfter
    }

    private func prepareSession() async {
        let alreadyMatched = await currentAccountMatches()
        if !alreadyMatched {
            _ = await restoreCookiesIfNeeded()
        } else {
            callLog.info("Existing session cookies matched for \(self.account.provider.rawValue, privacy: .public)")
        }
        guard !stopped else { return }
        if pending != nil {
            openPending()
        } else {
            webView.load(URLRequest(url: adapter.homeURL))
        }
    }

    func authenticate() {
        mediaAllowed = false
        guard authWindow == nil else { authWindow?.show(); return }
        let savedDestination = retryDestination
        let savedKind = kind
        pending = nil
        let auth = CallAuthenticationWindow(account: account, adapter: adapter, dataStore: webView.configuration.websiteDataStore) { [weak self] verified in
            guard let self, !self.stopped else { return }
            self.authWindow = nil
            if verified, let destination = savedDestination {
                self.retryDestination = destination
                self.pending = (destination, savedKind)
                self.kind = savedKind
                self.title = destination.title
                self.phase = .opening
                self.requestedAt = Date()
                self.mediaAllowed = true
                self.loaded = false
                callLog.info("Authentication verified; resuming pending call for \(self.account.provider.rawValue, privacy: .public)")
                self.webView.load(URLRequest(url: destination.url))
            } else {
                if !verified {
                    self.retryDestination = nil
                    self.title = ""
                }
                self.pending = nil
                self.phase = .preparing
                self.webView.load(URLRequest(url: self.adapter.homeURL))
            }
        }
        authWindow = auth
        auth.show()
    }

    func retryCall() {
        guard let destination = retryDestination else { return }
        start(destination, kind: kind)
    }

    private func openPending() {
        guard let (destination, _) = pending else { return }
        phase = .opening
        requestedAt = Date()
        mediaAllowed = true
        loaded = false
        retriedDestinationNavigation = false
        callLog.info("Opening destination \(destination.url.path, privacy: .public)")
        webView.load(URLRequest(url: destination.url))
    }

    private func currentAccountMatches() async -> Bool {
        let cookies = await webView.configuration.websiteDataStore.httpCookieStore.allCookies()
        return cookies.contains { cookie in
            let domain = cookie.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
            return adapter.acceptsCookieDomain(domain) && cookie.name == adapter.cookieName && cookie.value == account.value
        }
    }

    private func refresh() async {
        guard !stopped, loaded, let url = webView.url, let host = url.host?.lowercased(),
              adapter.acceptsHost(host) else { return }
        let matches = await currentAccountMatches()
        guard !stopped, webView.url == url else { return }
        let path = url.path.lowercased()
        let loginPage = path.contains("/login") || path.contains("/challenge") || path.contains("/checkpoint")
        authenticated = matches && !loginPage
        guard matches && !loginPage else {
            let wasOpening = phase == .opening
            mediaAllowed = false
            phase = .signIn
            let logKey = "\(matches)|\(loginPage)|\(path)"
            let now = Date()
            if lastAuthLogKey != logKey || lastAuthLogAt.map({ now.timeIntervalSince($0) >= 30 }) ?? true {
                lastAuthLogKey = logKey
                lastAuthLogAt = now
                callLog.notice("Auth required for \(self.account.provider.rawValue, privacy: .public) (matches=\(matches), loginPage=\(loginPage), path=\(path, privacy: .public))")
            }
            if !matches && !loginPage && !retriedCookieRestore {
                retriedCookieRestore = true
                if await restoreCookiesIfNeeded() {
                    webView.load(URLRequest(url: url))
                    return
                }
            }
            if wasOpening { authenticate() }
            return
        }
        lastAuthLogKey = nil
        lastAuthLogAt = nil
        retriedCookieRestore = false
        if phase == .signIn || phase == .preparing {
            phase = .listening
        }
        guard let state = try? await webView.callAsyncJavaScript(
            CallWebScript.snapshot, arguments: [:], in: nil, contentWorld: .defaultClient
        ) as? [String: Bool], !stopped, webView.url == url else { return }
        if phase == .inCall {
            muted = state["muted"] ?? false
            cameraOff = state["cameraOff"] ?? false
        }
        if kind == .video && phase == .inCall {
            videoVisible = (try? await webView.callAsyncJavaScript(CallWebScript.videoLayout,
                arguments: [:], in: nil, contentWorld: .defaultClient) as? Bool) == true
        } else {
            if videoVisible {
                _ = try? await webView.callAsyncJavaScript(CallWebScript.clearVideoLayout,
                    arguments: [:], in: nil, contentWorld: .defaultClient)
            }
            videoVisible = false
        }

        if state["incoming"] == false {
            if dismissing && state["end"] != true {
                finishLocally()
                return
            }
            answering = false
        }
        if state["incoming"] == true && !dismissing && !answering && phase != .incoming && phase != .inCall {
            pending = nil
            retryDestination = nil
            kind = state["incomingVideo"] == true ? .video : .audio
            title = ""
            phase = .incoming
            onIncoming?(self)
            return
        }
        if phase == .incoming && state["incoming"] == false {
            phase = .listening
            mediaAllowed = false
        }
        let onCallSurface = state["end"] == true || state["onCallURL"] == true
        if onCallSurface {
            missingEndCount = 0
            if !dismissing && (phase == .opening || phase == .incoming || phase == .unconfirmed) {
                phase = .inCall
                pending = nil
                mediaAllowed = true
                callLog.info("Call active for \(self.account.provider.rawValue, privacy: .public)")
            }
            if dismissing, let requestedAt, Date().timeIntervalSince(requestedAt) > 15 {
                dismissing = false
                phase = .unconfirmed
            }
        } else if phase == .inCall {
            missingEndCount += 1
            if missingEndCount >= 6 {
                callLog.info("Ending call locally after \(self.missingEndCount) polls without end control")
                finishLocally()
            }
        }
        if phase == .opening, let (destination, kind) = pending {
            if !adapter.matchesThread(url: url, destination: destination.url),
               requestedAt.map({ Date().timeIntervalSince($0) <= 15 }) ?? true {
                if !retriedDestinationNavigation, let requestedAt, Date().timeIntervalSince(requestedAt) > 2 {
                    retriedDestinationNavigation = true
                    callLog.info("Navigating from \(url.path, privacy: .public) to pending destination \(destination.url.path, privacy: .public)")
                    webView.load(URLRequest(url: destination.url))
                }
                return
            }
            if state[kind.rawValue] == true {
                pending = nil
                mediaAllowed = true
                let clicked = await perform(kind.rawValue)
                callLog.info("Trigger \(kind.rawValue, privacy: .public) button result=\(clicked)")
                if !clicked {
                    phase = .unconfirmed
                    showingWebFallback = true
                }
                return
            }
        }
        if phase == .opening, let requestedAt, Date().timeIntervalSince(requestedAt) > 15 {
            pending = nil
            phase = .unconfirmed
            showingWebFallback = true
            let diag = (try? await webView.callAsyncJavaScript(
                CallWebScript.diagnostics, arguments: [:], in: nil, contentWorld: .defaultClient
            ) as? String) ?? "unavailable"
            callLog.notice("Opening timed out after 15s on \(url.path, privacy: .public); diag=\(diag, privacy: .public)")
        }
    }

    private func perform(_ action: String) async -> Bool {
        guard authenticated, let url = webView.url, let host = url.host?.lowercased(),
              adapter.acceptsHost(host), await currentAccountMatches(), webView.url == url else { return false }
        return (try? await webView.callAsyncJavaScript(
            CallWebScript.action, arguments: ["action": action], in: nil, contentWorld: .defaultClient
        ) as? Bool) == true
    }

    func answer() {
        guard phase == .incoming else { return }
        mediaAllowed = true
        answering = true
        Task { @MainActor in
            if await perform("accept") { phase = .opening; requestedAt = Date() }
            else { answering = false; mediaAllowed = false; phase = .unconfirmed; show() }
        }
    }

    func decline() {
        guard phase == .incoming else { return }
        dismissing = true
        requestedAt = Date()
        Task { @MainActor in
            if await perform("decline") { phase = .unconfirmed }
            else { dismissing = false; phase = .unconfirmed; show() }
        }
    }

    func end() {
        dismissing = true
        requestedAt = Date()
        Task { @MainActor in
            if await perform("end") {
                phase = .unconfirmed
                mediaAllowed = false
            } else {
                dismissing = false
                phase = .unconfirmed
                show()
            }
        }
    }

    func enableMediaForPage() {
        guard authenticated else { return }
        mediaAllowed = true
        phase = .unconfirmed
    }

    func toggleWebFallback() {
        showingWebFallback.toggle()
    }

    func toggleMicrophone() { control("mic") }
    func toggleCamera() { control("camera") }

    private func control(_ action: String) {
        Task { @MainActor in
            guard authenticated, phase == .inCall else { return }
            if await perform(action) {
                // The next snapshot reads the actual state from the page.
            } else { phase = .unconfirmed }
        }
    }

    func closeWindow() { window?.orderOut(nil) }

    private func finishLocally() {
        pending = nil
        mediaAllowed = false
        missingEndCount = 0
        dismissing = false
        answering = false
        title = ""
        retryDestination = nil
        videoVisible = false
        muted = false
        cameraOff = false
        phase = .listening
        loaded = false
        Task { @MainActor [weak self] in
            guard let self else { return }
            _ = try? await self.webView.callAsyncJavaScript(CallWebScript.clearVideoLayout,
                arguments: [:], in: nil, contentWorld: .defaultClient)
            guard !self.stopped else { return }
            self.webView.load(URLRequest(url: self.adapter.homeURL))
        }
    }

    func stop(clearData: Bool = false) {
        stopped = true
        authWindow?.close()
        authWindow = nil
        monitor?.cancel()
        monitor = nil
        onIncoming = nil
        webView.setCameraCaptureState(.none, completionHandler: nil)
        webView.setMicrophoneCaptureState(.none, completionHandler: nil)
        let dataStore = webView.configuration.websiteDataStore
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        window?.delegate = nil
        window?.orderOut(nil)
        window?.contentViewController = nil
        window = nil
        if clearData {
            dataStore.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(),
                                 modifiedSince: .distantPast, completionHandler: {})
        }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        sender.orderOut(nil)
        return false
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        loaded = false
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loaded = true
        hasLoadedOnce = true
        if let host = webView.url?.host?.lowercased(), !adapter.acceptsHost(host) {
            phase = .signIn
            Task { @MainActor [weak self] in
                guard let self, await self.currentAccountMatches(), !self.stopped else { return }
                self.webView.load(URLRequest(url: self.adapter.homeURL))
            }
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        navigationFailed(error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        navigationFailed(error)
    }

    private func navigationFailed(_ error: Error) {
        if (error as NSError).code == NSURLErrorCancelled { return }
        loaded = false
        authenticated = false
        mediaAllowed = false
        phase = .failed("The call page could not be loaded. Reopen it to retry.")
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        authenticated = false
        mediaAllowed = false
        pending = nil
        phase = .failed("The call page stopped. Reload to reconnect.")
    }

    func reload() {
        pending = nil
        mediaAllowed = false
        dismissing = false
        answering = false
        phase = .preparing
        loaded = false
        webView.load(URLRequest(url: adapter.homeURL))
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = action.request.url, adapter.allowsNavigation(url) else { return .cancel }
        if action.targetFrame == nil {
            webView.load(action.request)
            return .cancel
        }
        return .allow
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = navigationAction.request.url, adapter.allowsNavigation(url) {
            callLog.info("Redirecting popup navigation into session webView: \(url.host ?? "", privacy: .public)\(url.path, privacy: .public)")
            webView.load(navigationAction.request)
        }
        return nil
    }

    func webView(_ webView: WKWebView, decideMediaCapturePermissionsFor origin: WKSecurityOrigin,
                 initiatedBy frame: WKFrameInfo, type: WKMediaCaptureType) async -> WKPermissionDecision {
        let canAllow = mediaAllowed || phase == .opening || phase == .inCall || phase == .incoming
        guard canAllow, origin.protocol == "https",
              origin.port == 0 || origin.port == 443, adapter.acceptsHost(origin.host.lowercased()),
              await currentAccountMatches() else {
            callLog.notice("Denied media capture for \(origin.host, privacy: .public) (canAllow=\(canAllow))")
            return .deny
        }
        if type == .microphone || type == .cameraAndMicrophone {
            let status = AVCaptureDevice.authorizationStatus(for: .audio)
            if status == .denied || status == .restricted {
                mediaNotice = "Microphone access is disabled in System Settings."
            }
        }
        if type == .camera || type == .cameraAndMicrophone {
            let status = AVCaptureDevice.authorizationStatus(for: .video)
            if status == .denied || status == .restricted {
                mediaNotice = "Camera access is disabled in System Settings."
            }
        }
        if mediaPermissionGranted {
            return .grant
        }
        mediaPermissionGranted = true
        callLog.info("Prompting media capture for \(origin.host, privacy: .public)")
        return .prompt
    }
}
