import AppKit
import Foundation
@preconcurrency import WebKit

public struct ParsedCookie: Equatable, Sendable {
    public let name: String
    public let value: String

    public init(name: String, value: String) {
        self.name = name
        self.value = value
    }
}

@MainActor
public final class MessengerWebEngine: NSObject {
    public let webView: WKWebView
    public var onPayload: (@MainActor (BridgePayload) -> Void)?
    public var onCookiesUpdated: (@MainActor ([HTTPCookie]) -> Void)?

    private var contentRuleList: WKContentRuleList?
    private var isUltraLite: Bool = true
    private var isAuthenticated: Bool = false

    private static let authLogDateFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    public override init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.applicationNameForUserAgent = "Version/18.2 Safari/605.1.15"
        config.preferences.isElementFullscreenEnabled = false
        config.defaultWebpagePreferences.allowsContentJavaScript = true

        let controller = WKUserContentController()

        // Inject lightweight strip.css at document start
        let css = AppResources.loadText(named: "strip", ext: "css")
        if !css.isEmpty {
            let escapedCSS = css
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "`", with: "\\`")
            let cssScript = WKUserScript(
                source: """
                (function() {
                    var style = document.createElement('style');
                    style.id = 'mn-strip-css';
                    style.textContent = `\(escapedCSS)`;
                    (document.head || document.documentElement).appendChild(style);
                })();
                """,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: true
            )
            controller.addUserScript(cssScript)
        }

        // Inject bridge.js at document start
        let bridgeJS = AppResources.loadText(named: "bridge", ext: "js")
        if !bridgeJS.isEmpty {
            let jsScript = WKUserScript(
                source: bridgeJS,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: true
            )
            controller.addUserScript(jsScript)
        }

        config.userContentController = controller

        let wv = WKWebView(frame: NSRect(x: 0, y: 0, width: 920, height: 720), configuration: config)
        wv.allowsBackForwardNavigationGestures = false
        wv.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.2 Safari/605.1.15"

        self.webView = wv
        super.init()

        controller.add(self, name: "messengerBridge")
        wv.navigationDelegate = self
        wv.uiDelegate = self

        installLightweightContentRules()
    }

    public func start() {
        guard let url = URL(string: "https://www.messenger.com/") else { return }
        logAuthEvent(stage: "start")
        webView.load(URLRequest(url: url))
    }

    public func startWithFacebookLogin() {
        guard let url = URL(string: "https://www.facebook.com/login/?next=https%3A%2F%2Fwww.messenger.com%2F") else { return }
        logAuthEvent(stage: "startFacebookLogin")
        webView.load(URLRequest(url: url))
    }

    public static func parseSessionCookies(from raw: String) -> [ParsedCookie] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        var parsed: [ParsedCookie] = []

        if trimmed.hasPrefix("[") {
            struct JSONCookieEntry: Decodable {
                let name: String?
                let value: String?
            }
            if let data = trimmed.data(using: .utf8),
               let entries = try? JSONDecoder().decode([JSONCookieEntry].self, from: data) {
                for entry in entries {
                    let name = (entry.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    let value = (entry.value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !name.isEmpty, !value.isEmpty else { continue }
                    parsed.append(ParsedCookie(name: name, value: value))
                }
            }
        } else {
            var headerBody = trimmed
            if headerBody.lowercased().hasPrefix("cookie:") {
                headerBody = String(headerBody.dropFirst("cookie:".count))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            for pair in headerBody.split(separator: ";") {
                let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                guard parts.count == 2 else { continue }
                let name = String(parts[0]).trimmingCharacters(in: .whitespacesAndNewlines)
                let value = String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty, !value.isEmpty else { continue }
                parsed.append(ParsedCookie(name: name, value: value))
            }
        }

        // Deduplicate by cookie name while preserving order (latest value wins).
        var orderedNames: [String] = []
        var valuesByName: [String: String] = [:]
        for cookie in parsed {
            if valuesByName[cookie.name] == nil {
                orderedNames.append(cookie.name)
            }
            valuesByName[cookie.name] = cookie.value
        }
        return orderedNames.compactMap { name in
            guard let value = valuesByName[name] else { return nil }
            return ParsedCookie(name: name, value: value)
        }
    }

    public static func parseSessionCookies(cUser: String, xs: String, datr: String? = nil) -> [ParsedCookie] {
        var result: [ParsedCookie] = []
        let trimmedUser = cUser.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedXs = xs.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedUser.isEmpty {
            result.append(ParsedCookie(name: "c_user", value: trimmedUser))
        }
        if !trimmedXs.isEmpty {
            result.append(ParsedCookie(name: "xs", value: trimmedXs))
        }
        if let datr {
            let trimmedDatr = datr.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedDatr.isEmpty {
                result.append(ParsedCookie(name: "datr", value: trimmedDatr))
            }
        }
        return result
    }

    public func importSessionCookies(_ cookies: [ParsedCookie]) {
        guard !cookies.isEmpty, let url = URL(string: "https://www.messenger.com/") else { return }

        let expiresDate = Date().addingTimeInterval(60 * 60 * 24 * 90)
        let domains = [".messenger.com", ".facebook.com"]
        var httpCookies: [HTTPCookie] = []
        httpCookies.reserveCapacity(cookies.count * domains.count)

        for cookie in cookies {
            for domain in domains {
                let properties: [HTTPCookiePropertyKey: Any] = [
                    .domain: domain,
                    .path: "/",
                    .name: cookie.name,
                    .value: cookie.value,
                    .secure: "TRUE",
                    .expires: expiresDate
                ]
                if let httpCookie = HTTPCookie(properties: properties) {
                    httpCookies.append(httpCookie)
                }
            }
        }

        let cookieStore = webView.configuration.websiteDataStore.httpCookieStore
        let importedCount = cookies.count
        Task { @MainActor [weak self] in
            for httpCookie in httpCookies {
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    cookieStore.setCookie(httpCookie) {
                        continuation.resume()
                    }
                }
            }
            guard let self else { return }
            self.logAuthEvent(stage: "cookieImport count=\(importedCount)")
            self.webView.load(URLRequest(url: url))
        }
    }

    public func reload() {
        webView.reload()
    }

    public func setAuthenticated(_ isReady: Bool) {
        guard isAuthenticated != isReady else { return }
        isAuthenticated = isReady
        syncContentRuleList()
    }

    public func setUltraLite(_ enabled: Bool) {
        self.isUltraLite = enabled
        let js = "window.__MessengerBridge && window.__MessengerBridge.setUltraLite(\(enabled ? "true" : "false"));"
        webView.evaluateJavaScript(js, completionHandler: nil)
        syncContentRuleList()
    }

    public func submitLogin(email: String, password: String) {
        guard let encodedEmail = encodeJSONString(email),
              let encodedPassword = encodeJSONString(password) else { return }
        webView.evaluateJavaScript(
            "window.__MessengerBridge && window.__MessengerBridge.submitLogin(\(encodedEmail), \(encodedPassword));",
            completionHandler: nil
        )
    }

    public func clickContinueAs() {
        webView.evaluateJavaScript(
            "window.__MessengerBridge && window.__MessengerBridge.clickContinueAs();",
            completionHandler: nil
        )
    }

    public func clickSwitchAccount() {
        webView.evaluateJavaScript(
            "window.__MessengerBridge && window.__MessengerBridge.clickSwitchAccount();",
            completionHandler: nil
        )
    }

    public func submitTwoFactorCode(_ code: String) {
        guard let encoded = encodeJSONString(code) else { return }
        webView.evaluateJavaScript(
            "window.__MessengerBridge && window.__MessengerBridge.submitTwoFactorCode(\(encoded));",
            completionHandler: nil
        )
    }

    public func submitE2EEPin(_ pin: String) {
        guard let encoded = encodeJSONString(pin) else { return }
        webView.evaluateJavaScript(
            "window.__MessengerBridge && window.__MessengerBridge.submitE2EEPin(\(encoded));",
            completionHandler: nil
        )
    }

    public func openE2EERestore() {
        webView.evaluateJavaScript(
            "window.__MessengerBridge && window.__MessengerBridge.openE2EERestorePrompt();",
            completionHandler: nil
        )
    }

    public func submitRestoreCode(_ code: String, completion: (@MainActor (Bool) -> Void)? = nil) {
        guard let encoded = encodeJSONString(code) else {
            if let completion {
                Task { @MainActor in completion(false) }
            }
            return
        }
        webView.evaluateJavaScript(
            "Boolean(window.__MessengerBridge && window.__MessengerBridge.submitRestoreCode(\(encoded)));"
        ) { result, error in
            let ok = (error == nil) && ((result as? Bool) == true)
            if let completion {
                Task { @MainActor in
                    completion(ok)
                }
            }
        }
    }

    public func switchRestoreMethod(_ method: String) {
        guard let encoded = encodeJSONString(method) else { return }
        webView.evaluateJavaScript(
            "window.__MessengerBridge && window.__MessengerBridge.switchRestoreMethod(\(encoded));",
            completionHandler: nil
        )
    }

    public func forceSync() {
        webView.evaluateJavaScript("window.__MessengerBridge && window.__MessengerBridge.forceSync();", completionHandler: nil)
    }

    public func returnToMessengerHome() {
        webView.load(URLRequest(url: URL(string: "https://www.messenger.com/")!))
    }

    public func selectThread(href: String) {
        guard let encoded = encodeJSONString(href) else { return }
        webView.evaluateJavaScript("window.__MessengerBridge && window.__MessengerBridge.selectThread(\(encoded));", completionHandler: nil)
    }

    public func sendText(_ text: String) {
        guard let encoded = encodeJSONString(text) else { return }
        webView.evaluateJavaScript("window.__MessengerBridge && window.__MessengerBridge.sendText(\(encoded));", completionHandler: nil)
    }

    public func sendQuickReaction() {
        webView.evaluateJavaScript("window.__MessengerBridge && window.__MessengerBridge.sendQuickReaction();", completionHandler: nil)
    }

    public func startCall(video: Bool) {
        webView.evaluateJavaScript("window.__MessengerBridge && window.__MessengerBridge.startCall(\(video ? "true" : "false"));", completionHandler: nil)
    }

    public func sendFile(data: Data, filename: String, mimeType: String) {
        let base64 = data.base64EncodedString()
        guard let b64 = encodeJSONString(base64),
              let name = encodeJSONString(filename),
              let mime = encodeJSONString(mimeType) else { return }
        webView.evaluateJavaScript("window.__MessengerBridge && window.__MessengerBridge.sendFile(\(b64), \(name), \(mime));", completionHandler: nil)
    }

    public func replyToMessage(domIndex: Int) {
        webView.evaluateJavaScript("window.__MessengerBridge && window.__MessengerBridge.replyToMessage(\(domIndex));", completionHandler: nil)
    }

    public func cancelReply() {
        webView.evaluateJavaScript("window.__MessengerBridge && window.__MessengerBridge.cancelReply();", completionHandler: nil)
    }

    public func reactToMessage(domIndex: Int, emoji: String) {
        guard let encoded = encodeJSONString(emoji) else { return }
        webView.evaluateJavaScript("window.__MessengerBridge && window.__MessengerBridge.reactToMessage(\(domIndex), \(encoded));", completionHandler: nil)
    }

    public func loadOlderMessages() {
        webView.evaluateJavaScript("window.__MessengerBridge && window.__MessengerBridge.loadOlderMessages();", completionHandler: nil)
    }

    public func switchFolder(_ folder: InboxFolder) {
        guard let encoded = encodeJSONString(folder.rawValue) else { return }
        webView.evaluateJavaScript("window.__MessengerBridge && window.__MessengerBridge.switchFolder(\(encoded));", completionHandler: nil)
    }

    public func searchThreads(_ query: String) {
        guard let encoded = encodeJSONString(query) else { return }
        webView.evaluateJavaScript("window.__MessengerBridge && window.__MessengerBridge.searchThreads(\(encoded));", completionHandler: nil)
    }

    public func selectSearchResult(index: Int) {
        webView.evaluateJavaScript("window.__MessengerBridge && window.__MessengerBridge.selectSearchResult(\(index));", completionHandler: nil)
    }

    public func clearSessionData() {
        isAuthenticated = false
        syncContentRuleList()
        URLCache.shared.removeAllCachedResponses()
        if let blankURL = URL(string: "about:blank") {
            webView.load(URLRequest(url: blankURL))
        }

        let dataStore = webView.configuration.websiteDataStore
        let cookieStore = dataStore.httpCookieStore
        cookieStore.getAllCookies { [weak self] cookies in
            let group = DispatchGroup()
            for cookie in cookies {
                group.enter()
                cookieStore.delete(cookie) {
                    group.leave()
                }
            }
            group.notify(queue: .main) {
                let types = WKWebsiteDataStore.allWebsiteDataTypes()
                dataStore.removeData(ofTypes: types, modifiedSince: .distantPast) { [weak self] in
                    Task { @MainActor in
                        self?.logAuthEvent(stage: "sessionReset")
                        self?.start()
                    }
                }
            }
        }
    }

    public func syncCookies() {
        webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { [weak self] cookies in
            Task { @MainActor in
                self?.onCookiesUpdated?(cookies)
            }
        }
    }

    private func installLightweightContentRules() {
        // Block heavy web fonts & video streams in hidden ultra-lite mode to keep RAM low
        let ruleJSON = """
        [
          {
            "trigger": { "url-filter": ".*\\\\.(woff2?|ttf|otf)(\\\\?.*)?$", "resource-type": ["font"] },
            "action": { "type": "block" }
          },
          {
            "trigger": { "url-filter": ".*", "resource-type": ["media"] },
            "action": { "type": "block" }
          }
        ]
        """
        WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: "MessengerNativeUltraLite",
            encodedContentRuleList: ruleJSON
        ) { [weak self] ruleList, _ in
            guard let self, let ruleList else { return }
            Task { @MainActor in
                self.contentRuleList = ruleList
                self.syncContentRuleList()
            }
        }
    }

    private func syncContentRuleList() {
        guard let rules = contentRuleList else { return }
        let ucc = webView.configuration.userContentController
        ucc.remove(rules)
        if isAuthenticated && isUltraLite {
            ucc.add(rules)
        }
    }

    private func logAuthEvent(stage: String, error: Error? = nil) {
        let timestamp = Self.authLogDateFormatter.string(from: Date())
        let host = webView.url?.host ?? "-"
        let path = webView.url?.path ?? "-"
        var line = "[\(timestamp)] host=\(host) path=\(path) stage=\(stage)"
        if let error {
            let nsError = error as NSError
            line += " error=\(nsError.domain)(\(nsError.code)) message=\"\(nsError.localizedDescription)\""
        }
        line += "\n"

        let logURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/MessengerNative-auth.log")
        let fm = FileManager.default
        try? fm.createDirectory(at: logURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let data = line.data(using: .utf8) else { return }
        if fm.fileExists(atPath: logURL.path) {
            if let handle = try? FileHandle(forWritingTo: logURL) {
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: data)
                try? handle.close()
            }
        } else {
            try? data.write(to: logURL, options: .atomic)
        }
    }

    private func encodeJSONString(_ value: String) -> String? {
        guard let data = try? JSONEncoder().encode(value) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

extension MessengerWebEngine: WKScriptMessageHandler {
    public func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "messengerBridge" else { return }
        guard JSONSerialization.isValidJSONObject(message.body),
              let data = try? JSONSerialization.data(withJSONObject: message.body),
              let payload = try? JSONDecoder().decode(BridgePayload.self, from: data) else {
            return
        }
        if payload.type == "authState" {
            let stage = payload.authPrompt?.stage ?? payload.authStatus ?? "unknown"
            logAuthEvent(stage: stage)
        }
        onPayload?(payload)
    }
}

extension MessengerWebEngine: WKNavigationDelegate {
    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        logAuthEvent(stage: "didFinish")
        setUltraLite(isUltraLite)
        syncCookies()
        forceSync()
    }

    public func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        logAuthEvent(stage: "didFailProvisionalNavigation", error: error)
        surfaceNavigationError(error)
    }

    public func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        logAuthEvent(stage: "didFailNavigation", error: error)
        surfaceNavigationError(error)
    }

    private func surfaceNavigationError(_ error: Error) {
        let nsError = error as NSError
        guard nsError.code != NSURLErrorCancelled, nsError.code != 102 else { return }
        guard !isAuthenticated else { return }
        onPayload?(
            BridgePayload(
                type: "authState",
                authStatus: "needsLogin",
                authReason: error.localizedDescription,
                authPrompt: AuthPromptInfo(
                    stage: "loginForm",
                    title: "Connection Error",
                    message: "Unable to load Messenger.",
                    errorMessage: error.localizedDescription
                ),
                unreadTitleCount: nil,
                threads: nil,
                searchResults: nil,
                profile: nil,
                activeHeader: nil,
                messages: nil,
                isTyping: nil,
                metrics: nil,
                error: nil,
                replyTarget: nil,
                e2eeRestoreAvailable: nil,
                e2eeRestoreMessage: nil
            )
        )
    }

    public func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
    ) {
        if let url = navigationAction.request.url,
           let host = url.host?.lowercased() {
            // Allow messenger.com, facebook.com (for 2FA/OAuth), fbcdn.net
            let allowed = host.hasSuffix("messenger.com") ||
                          host.hasSuffix("facebook.com") ||
                          host.hasSuffix("fbcdn.net") ||
                          host.hasSuffix("fbsbx.com")
            if !allowed && navigationAction.navigationType == .linkActivated {
                NSWorkspace.shared.open(url)
                decisionHandler(.cancel)
                return
            }
        }
        decisionHandler(.allow)
    }
}

extension MessengerWebEngine: WKUIDelegate {
    public func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if let url = navigationAction.request.url {
            if let host = url.host?.lowercased(), host.hasSuffix("messenger.com") || host.hasSuffix("facebook.com") {
                webView.load(URLRequest(url: url))
            } else {
                NSWorkspace.shared.open(url)
            }
        }
        return nil
    }
}
