import AppKit
import Foundation
import OSLog
@preconcurrency import WebKit

public struct ParsedCookie: Equatable, Sendable {
    public let name: String
    public let value: String

    public init(name: String, value: String) {
        self.name = name
        self.value = value
    }
}

private final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    private weak var target: (any WKScriptMessageHandler)?

    init(_ target: any WKScriptMessageHandler) {
        self.target = target
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(userContentController, didReceive: message)
    }
}

@MainActor
public final class MessengerWebEngine: NSObject, MessengerBackend {
    private static let logger = Logger(subsystem: "com.local.messengernative", category: "WebEngine")

    public let webView: WKWebView
    public var onPayload: (@MainActor (BridgePayload) -> Void)?
    public var onCookiesUpdated: (@MainActor ([HTTPCookie]) -> Void)?
    public private(set) var connectionStatus: ConnectionStatus = .connecting

    private let eventStreamStorage: AsyncStream<BackendTopicEvent>
    let eventContinuation: AsyncStream<BackendTopicEvent>.Continuation
    var eventSeq: UInt64 = 0

    public var eventStream: AsyncStream<BackendTopicEvent> { eventStreamStorage }

    private var contentRuleList: WKContentRuleList?
    private var lightspeedContentRuleList: WKContentRuleList?
    private var isUltraLite: Bool = true
    private var isAuthenticated: Bool = false
    private var isLightspeedActive: Bool = false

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
        let css = WebResourceLoader.loadText(named: "strip", ext: "css", subdirectory: nil)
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
        let messageIdentityJS = WebResourceLoader.loadText(named: "message-identity", ext: "js")
        if let bridgeScript = WebResourceLoader.loadMessengerBridgeScript() {
            let bridgeJS = [messageIdentityJS, bridgeScript]
                .filter { !$0.isEmpty }
                .joined(separator: "\n")
            let jsScript = WKUserScript(
                source: bridgeJS,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: true
            )
            controller.addUserScript(jsScript)
        } else {
            Self.logger.error("Messenger bridge resources are missing; WebView commands will be unavailable")
        }

        config.userContentController = controller

        let wv = WKWebView(frame: NSRect(x: 0, y: 0, width: 920, height: 720), configuration: config)
        wv.allowsBackForwardNavigationGestures = false
        wv.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.2 Safari/605.1.15"

        let (stream, continuation) = AsyncStream.makeStream(of: BackendTopicEvent.self)
        self.eventStreamStorage = stream
        self.eventContinuation = continuation

        self.webView = wv
        super.init()

        controller.add(WeakScriptMessageHandler(self), name: "messengerBridge")
        wv.navigationDelegate = self
        wv.uiDelegate = self

        installLightweightContentRules()
    }

    deinit {
        let controller = webView.configuration.userContentController
        Task { @MainActor in
            controller.removeScriptMessageHandler(forName: "messengerBridge")
        }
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
        webView.evaluateJavaScript(
            BridgeCommand.setUltraLite.statement(arguments: [enabled ? "true" : "false"]),
            completionHandler: nil
        )
        syncContentRuleList()
    }

    public func setLightspeedActive(_ active: Bool) {
        guard isLightspeedActive != active else { return }
        isLightspeedActive = active
        Self.logger.info("Lightspeed IndexedDB mode active=\(active, privacy: .public)")
        syncContentRuleList()
    }

    public func probeLightspeedSchema() {
        webView.evaluateJavaScript(BridgeCommand.probeLightspeed.statement(), completionHandler: nil)
    }

    public func submitLogin(email: String, password: String) {
        guard let encodedEmail = encodeJSONString(email),
              let encodedPassword = encodeJSONString(password) else { return }
        webView.evaluateJavaScript(
            BridgeCommand.submitLogin.statement(arguments: [encodedEmail, encodedPassword]),
            completionHandler: nil
        )
    }

    public func clickContinueAs() {
        webView.evaluateJavaScript(
            BridgeCommand.clickContinueAs.statement(),
            completionHandler: nil
        )
    }

    public func clickSwitchAccount() {
        webView.evaluateJavaScript(
            BridgeCommand.clickSwitchAccount.statement(),
            completionHandler: nil
        )
    }

    public func submitTwoFactorCode(_ code: String) {
        guard let encoded = encodeJSONString(code) else { return }
        webView.evaluateJavaScript(
            BridgeCommand.submitTwoFactorCode.statement(arguments: [encoded]),
            completionHandler: nil
        )
    }

    public func submitE2EEPin(_ pin: String) {
        guard let encoded = encodeJSONString(pin) else { return }
        webView.evaluateJavaScript(
            BridgeCommand.submitE2EEPin.statement(arguments: [encoded]),
            completionHandler: nil
        )
    }

    public func openE2EERestore() {
        webView.evaluateJavaScript(
            BridgeCommand.openE2EERestorePrompt.statement(),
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
            BridgeCommand.submitRestoreCode.booleanStatement(arguments: [encoded])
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
            BridgeCommand.switchRestoreMethod.statement(arguments: [encoded]),
            completionHandler: nil
        )
    }

    public func forceSync() {
        webView.evaluateJavaScript(BridgeCommand.forceSync.statement(), completionHandler: nil)
    }

    public func returnToMessengerHome() {
        webView.load(URLRequest(url: URL(string: "https://www.messenger.com/")!))
    }

    public func selectThread(href: String) {
        guard let encoded = encodeJSONString(href) else { return }
        webView.evaluateJavaScript(BridgeCommand.selectThread.statement(arguments: [encoded]), completionHandler: nil)
    }

    public func loadThreadURL(href: String) {
        guard href.hasPrefix("/"),
              let url = URL(string: "https://www.messenger.com\(href)") else { return }
        logAuthEvent(stage: "threadHardReload")
        webView.load(URLRequest(url: url))
    }

    func sendText(_ text: String, threadID: String, replyID: String?, replyRequestID: String?, requestID: String,
                  completion: @escaping @MainActor (Bool) -> Void) {
        Task {
            let result = try? await webView.callAsyncJavaScript(
                BridgeCommand.sendText.asyncReturn(arguments: ["text", "threadID", "replyID", "requestID", "replyRequestID"]),
                arguments: ["text": text, "threadID": threadID, "replyID": replyID ?? "",
                            "requestID": requestID, "replyRequestID": replyRequestID ?? ""],
                in: nil, contentWorld: .page
            )
            completion((result as? Bool) == true)
        }
    }

    public func toggleMuteThread(threadID: String, completion: (@MainActor (Bool) -> Void)? = nil) {
        guard let encoded = encodeJSONString(threadID) else {
            if let completion {
                Task { @MainActor in completion(false) }
            }
            return
        }
        webView.evaluateJavaScript(BridgeCommand.toggleMuteThread.booleanStatement(arguments: [encoded])) { result, error in
            let ok = (error == nil) && ((result as? Bool) == true)
            if let completion {
                Task { @MainActor in completion(ok) }
            }
        }
    }

    public func sendQuickReaction() {
        webView.evaluateJavaScript(BridgeCommand.sendQuickReaction.statement(), completionHandler: nil)
    }

    public func startCall(video: Bool) {
        webView.evaluateJavaScript(BridgeCommand.startCall.statement(arguments: [video ? "true" : "false"]), completionHandler: nil)
    }

    public func sendFile(data: Data, filename: String, mimeType: String, completion: @escaping @MainActor (Bool) -> Void) {
        let base64 = data.base64EncodedString()
        guard let b64 = encodeJSONString(base64),
              let name = encodeJSONString(filename),
              let mime = encodeJSONString(mimeType) else {
            completion(false)
            return
        }
        webView.evaluateJavaScript(BridgeCommand.sendFile.statement(arguments: [b64, name, mime])) { result, error in
            Task { @MainActor in
                completion(error == nil && result is String)
            }
        }
    }

    public func replyToMessage(messageID: String, threadID: String, requestID: String) async -> ReplyPreparationStatus {
        do {
            let result = try await webView.callAsyncJavaScript(
                BridgeCommand.replyToMessage.asyncReturn(arguments: ["messageID", "threadID", "requestID"]),
                arguments: ["messageID": messageID, "threadID": threadID, "requestID": requestID],
                in: nil, contentWorld: .page
            )
            guard let payload = result as? [String: Any],
                  payload["requestID"] as? String == requestID,
                  payload["threadID"] as? String == threadID,
                  payload["messageID"] as? String == messageID,
                  let rawStatus = payload["status"] as? String,
                  let status = ReplyPreparationStatus(rawValue: rawStatus) else {
                Self.logger.warning("Reply preparation returned an invalid response")
                return .bridgeError
            }
            if !status.isPrepared {
                if let info = payload["diagnostics"] as? [String: Any] {
                    let toolbar = info["toolbar"] as? Bool ?? false
                    let blocked = info["blocked"] as? Bool ?? false
                    let missing = info["missing"] as? Int ?? 0
                    let remounts = info["remounts"] as? Int ?? 0
                    Self.logger.warning("Reply lookup toolbar=\(toolbar, privacy: .public) blocked=\(blocked, privacy: .public) missing=\(missing, privacy: .public) remounts=\(remounts, privacy: .public)")
                }
                Self.logger.warning("Reply preparation failed: \(status.rawValue, privacy: .public)")
            }
            return status
        } catch {
            Self.logger.error("replyToMessage failed: \(error.localizedDescription, privacy: .public)")
            return .bridgeError
        }
    }

    public func cancelReply(requestID: String) {
        guard let encoded = encodeJSONString(requestID) else { return }
        webView.evaluateJavaScript(BridgeCommand.cancelReply.statement(arguments: [encoded]), completionHandler: nil)
    }

    public func reactToMessage(messageID: String, threadID: String, emoji: String) {
        guard let message = encodeJSONString(messageID), let thread = encodeJSONString(threadID),
              let reaction = encodeJSONString(emoji) else { return }
        webView.evaluateJavaScript(BridgeCommand.reactToMessage.statement(arguments: [message, thread, reaction]), completionHandler: nil)
    }

    enum HistoryStatus: String {
        case loaded, noChange, noViewport, exhausted, cancelled, bridgeError
    }

    struct HistoryLoadResult {
        let status: HistoryStatus
        let messages: [ChatMessage]
        let geometry: String
        let beforeCount: Int
        let afterCount: Int
        let boundaryIndex: Int
    }

    private static let historyLog = Logger(subsystem: "com.local.messengernative", category: "History")

    public func fetchReactionDetails(messageID: String, threadID: String) async -> [MessageReactionDetail] {
        let result = try? await webView.callAsyncJavaScript(
            BridgeCommand.fetchReactionDetails.asyncReturn(arguments: ["messageID", "threadID"]),
            arguments: ["messageID": messageID, "threadID": threadID],
            in: nil, contentWorld: .page
        )
        guard let result = result as? [String: Any],
              let json = result["itemsJSON"] as? String,
              let data = json.data(using: .utf8) else {
            return []
        }
        return (try? JSONDecoder().decode([MessageReactionDetail].self, from: data)) ?? []
    }

    func loadOlderMessages(requestID: UUID, threadID: String, oldestID: String) async -> HistoryLoadResult {
        Self.historyLog.info("History request \(requestID.uuidString, privacy: .private) thread \(threadID, privacy: .private) boundary \(oldestID, privacy: .private) started")
        let result = try? await webView.callAsyncJavaScript(
            BridgeCommand.loadOlderMessages.asyncReturn(arguments: ["requestID", "threadID", "oldestID"]),
            arguments: ["requestID": requestID.uuidString, "threadID": threadID, "oldestID": oldestID],
            in: nil, contentWorld: .page
        )
        guard let result = result as? [String: Any], result["requestId"] as? String == requestID.uuidString,
              result["threadId"] as? String == threadID,
              let rawStatus = result["status"] as? String,
              let status = HistoryStatus(rawValue: rawStatus) else {
            Self.historyLog.error("History bridge returned no result")
            return HistoryLoadResult(status: .bridgeError, messages: [], geometry: "", beforeCount: 0, afterCount: 0, boundaryIndex: -1)
        }
        let messages: [ChatMessage]
        if let json = result["messagesJSON"] as? String, let data = json.data(using: .utf8) {
            messages = (try? JSONDecoder().decode([ChatMessage].self, from: data)) ?? []
        } else {
            messages = []
        }
        let geometry = result["geometry"] as? String ?? ""
        let beforeCount = Int(result["beforeCount"] as? String ?? "0") ?? 0
        let afterCount = Int(result["afterCount"] as? String ?? "0") ?? 0
        let boundaryIndex = Int(result["boundaryIndex"] as? String ?? "-1") ?? -1
        Self.historyLog.info("History request \(requestID.uuidString, privacy: .private) finished \(status.rawValue, privacy: .public), viewport \(geometry, privacy: .public), rows \(beforeCount, privacy: .public)->\(afterCount, privacy: .public), boundary index \(boundaryIndex, privacy: .public)")
        return HistoryLoadResult(status: status, messages: messages, geometry: geometry, beforeCount: beforeCount, afterCount: afterCount, boundaryIndex: boundaryIndex)
    }

    enum ThreadLoadStatus: String {
        case loaded, noChange, noViewport, cancelled, bridgeError
    }

    func scrollToLatestMessages(requestID: UUID, threadID: String) async -> [ChatMessage]? {
        let value = try? await webView.callAsyncJavaScript(
            BridgeCommand.scrollToLatestMessages.asyncReturn(arguments: ["requestID", "threadID"]),
            arguments: ["requestID": requestID.uuidString, "threadID": threadID],
            in: nil, contentWorld: .page
        )
        guard let json = value as? String else { return nil }
        return try? JSONDecoder().decode([ChatMessage].self, from: Data(json.utf8))
    }

    func loadMoreThreads(requestID: UUID, knownIDs: [String]) async -> (status: ThreadLoadStatus, threads: [ThreadItem]) {
        let result = try? await webView.callAsyncJavaScript(
            BridgeCommand.loadMoreThreads.asyncReturn(arguments: ["requestID", "knownIDs"]),
            arguments: ["requestID": requestID.uuidString, "knownIDs": knownIDs],
            in: nil,
            contentWorld: .page
        )
        guard let payload = result as? [String: Any],
              payload["requestId"] as? String == requestID.uuidString,
              let rawStatus = payload["status"] as? String,
              let status = ThreadLoadStatus(rawValue: rawStatus) else {
            return (.bridgeError, [])
        }

        let threads: [ThreadItem]
        if let json = payload["threadsJSON"] as? String,
           let data = json.data(using: .utf8) {
            threads = (try? JSONDecoder().decode([ThreadItem].self, from: data)) ?? []
        } else {
            threads = []
        }
        Self.historyLog.info("Inbox \(requestID) \(rawStatus) rows \(threads.count)")
        return (status, threads)
    }

    public func switchFolder(_ folder: InboxFolder) {
        guard let encoded = encodeJSONString(folder.rawValue) else { return }
        webView.evaluateJavaScript(BridgeCommand.switchFolder.statement(arguments: [encoded]), completionHandler: nil)
    }

    public func searchThreads(_ query: String) {
        guard let encoded = encodeJSONString(query) else { return }
        webView.evaluateJavaScript(BridgeCommand.searchThreads.statement(arguments: [encoded]), completionHandler: nil)
    }

    public func selectSearchResult(index: Int) {
        webView.evaluateJavaScript(BridgeCommand.selectSearchResult.statement(arguments: [String(index)]), completionHandler: nil)
    }

    public func clearSessionData() {
        isAuthenticated = false
        isLightspeedActive = false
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
        // Block heavy web fonts & video streams in hidden ultra-lite mode to keep RAM low.
        // When Lightspeed IndexedDB is active, also block WebKit image loading since NativeMediaCache
        // fetches images directly on the Swift side.
        let ruleJSON = Self.ultraLiteContentRuleJSON(blockImages: false)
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

        let lightspeedRuleJSON = Self.ultraLiteContentRuleJSON(blockImages: true)
        WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: "MessengerNativeUltraLiteLightspeed",
            encodedContentRuleList: lightspeedRuleJSON
        ) { [weak self] ruleList, _ in
            guard let self, let ruleList else { return }
            Task { @MainActor in
                self.lightspeedContentRuleList = ruleList
                self.syncContentRuleList()
            }
        }
    }

    nonisolated static func ultraLiteContentRuleJSON(blockImages: Bool = false) -> String {
        let fontRules: [[String: Any]] = ["woff2", "woff", "ttf", "otf"].map { ext in
            [
                "trigger": ["url-filter": ".*\\.\(ext)", "resource-type": ["font"]],
                "action": ["type": "block"]
            ]
        }
        var rules = fontRules + [[
            "trigger": ["url-filter": ".*", "resource-type": ["media"]],
            "action": ["type": "block"]
        ]]
        if blockImages {
            rules.append([
                "trigger": ["url-filter": ".*", "resource-type": ["image"]],
                "action": ["type": "block"]
            ])
        }
        guard let data = try? JSONSerialization.data(withJSONObject: rules) else { return "[]" }
        return String(decoding: data, as: UTF8.self)
    }

    private func syncContentRuleList() {
        let ucc = webView.configuration.userContentController
        if let rules = contentRuleList {
            ucc.remove(rules)
        }
        if let lsRules = lightspeedContentRuleList {
            ucc.remove(lsRules)
        }
        guard isAuthenticated && isUltraLite else { return }
        // Keep image loading enabled in WebKit so Messenger's E2EE worker can fetch & decrypt
        // encrypted media blobs; strip.css `content-visibility: hidden` already prevents GPU painting.
        if let rules = contentRuleList {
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

    private func logLightspeedStatus(_ status: LightspeedStatus) {
        let logURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/MessengerNative-lightspeed.log")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let json = try? encoder.encode(status) else { return }
        let header = "[\(Self.authLogDateFormatter.string(from: Date()))]\n"
        var payload = Data(header.utf8)
        payload.append(json)
        payload.append(Data("\n".utf8))
        try? FileManager.default.createDirectory(at: logURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? payload.write(to: logURL, options: .atomic)
    }

    private func encodeJSONString(_ value: String) -> String? {
        guard let data = try? JSONEncoder().encode(value) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

extension MessengerWebEngine: WKScriptMessageHandler {
    public func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "messengerBridge" else { return }
        let payload: BridgePayload
        do {
            payload = try BridgeCodec.decodePayload(from: message.body)
        } catch {
            Self.logger.error("Rejected Messenger bridge event: \(error.localizedDescription, privacy: .public)")
            return
        }
        if payload.event == .authState {
            let stage = payload.authPrompt?.stage ?? payload.authStatus ?? "unknown"
            logAuthEvent(stage: stage)
        } else if payload.event == .lightspeedStatus, let status = payload.lightspeedStatus {
            logLightspeedStatus(status)
        } else if payload.event == .connectionStatus,
                  let rawStatus = payload.connectionStatus,
                  let status = ConnectionStatus(rawValue: rawStatus) {
            connectionStatus = status
        }
        emitTopicEvent(from: payload)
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
                event: .authState,
                protocolVersion: BridgePayload.currentProtocolVersion,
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
                e2eeRestoreMessage: nil,
                fileSendStatus: nil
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
