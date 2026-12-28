import AppKit
import WebKit

@MainActor
final class CallAuthenticationWindow: NSObject, WKNavigationDelegate, NSWindowDelegate {
    private let adapter: any CallWebAdapter
    private let account: MessagingAccountID
    private let webView: WKWebView
    private let window: NSWindow
    private var completion: ((Bool) -> Void)?
    private var verified = false

    init(account: MessagingAccountID, adapter: any CallWebAdapter, dataStore: WKWebsiteDataStore, completion: @escaping (Bool) -> Void) {
        self.account = account
        self.adapter = adapter
        self.completion = completion
        let config = WKWebViewConfiguration()
        config.websiteDataStore = dataStore
        webView = WKWebView(frame: .zero, configuration: config)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 850, height: 650),
                          styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        super.init()
        webView.customUserAgent = callSafariUserAgent
        window.title = "\(adapter.provider.title) Sign In"
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.delegate = self
        webView.navigationDelegate = self
        window.contentView = webView
        window.center()
        webView.load(URLRequest(url: adapter.homeURL))
    }

    func show() { window.makeKeyAndOrderFront(nil) }

    func close() { window.close() }

    func windowWillClose(_ notification: Notification) {
        webView.stopLoading()
        webView.navigationDelegate = nil
        window.delegate = nil
        let callback = completion
        completion = nil
        callback?(verified)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let cookies = await self.webView.configuration.websiteDataStore.httpCookieStore.allCookies()
            if cookies.contains(where: {
                $0.name == self.adapter.cookieName && $0.value == self.account.value &&
                self.adapter.acceptsCookieDomain($0.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased())
            }),
               let host = self.webView.url?.host?.lowercased(), self.adapter.acceptsHost(host),
               let path = self.webView.url?.path.lowercased(),
               !path.contains("/login"), !path.contains("/challenge"), !path.contains("/checkpoint") {
                self.verified = true
                self.close()
            }
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = action.request.url, adapter.allowsNavigation(url) else { return .cancel }
        return .allow
    }
}
