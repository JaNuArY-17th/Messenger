import SwiftUI
import WebKit

struct InstagramAuthenticationView: View {
    @Bindable var store: InstagramStore
    @State private var webStore = WKWebsiteDataStore.nonPersistent()
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Text(L10n(language: AppLanguage(rawValue: UserDefaults.standard.string(forKey: SettingsService.PrefKey.appLanguage) ?? "") ?? .system).auth.signInInstagram).font(.headline)
                Spacer()
                Button(L10n(language: AppLanguage(rawValue: UserDefaults.standard.string(forKey: SettingsService.PrefKey.appLanguage) ?? "") ?? .system).auth.connectSession) { connect() }
                    .font(.googleSans(size: 14, weight: .semibold))
                    .buttonStyle(ConnectButtonStyle(tint: InstagramConnectView.tint, fillsWidth: false))
                    .disabled(busy)
            }
            .padding(.horizontal, 16).padding(.top, 12)
            InstagramLoginWebView(dataStore: webStore)
            if let error {
                Text(error).font(.caption).foregroundStyle(.red).padding(.horizontal)
            }
        }
        .frame(minWidth: 560, minHeight: 440)
    }

    private func connect() {
        busy = true
        error = nil
        Task { @MainActor in
            defer { busy = false }
            let cookies = await webStore.httpCookieStore.allCookies()
            let allowed = Set(["sessionid", "csrftoken", "ds_user_id", "mid", "ig_did", "rur", "shbid", "shbts"])
            var values: [String: String] = [:]
            for cookie in cookies where allowed.contains(cookie.name) {
                let domain = cookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
                if domain == "instagram.com" || domain.hasSuffix(".instagram.com") {
                    values[cookie.name] = cookie.value
                }
            }
            guard ["sessionid", "csrftoken", "ds_user_id"].allSatisfy({ !(values[$0] ?? "").isEmpty }) else {
                error = L10n(language: AppLanguage(rawValue: UserDefaults.standard.string(forKey: SettingsService.PrefKey.appLanguage) ?? "") ?? .system).auth.finishInstagramSignIn
                return
            }
            do { try await store.connect(cookies: values) }
            catch { self.error = error.localizedDescription }
        }
    }
}

private struct InstagramLoginWebView: NSViewRepresentable {
    let dataStore: WKWebsiteDataStore
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = dataStore
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.load(URLRequest(url: URL(string: "https://www.instagram.com/accounts/login/")!))
        return view
    }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
    final class Coordinator: NSObject, WKNavigationDelegate {
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard let url = action.request.url, url.scheme == "https", let host = url.host?.lowercased(),
                  ["instagram.com", "facebook.com", "fbcdn.net", "cdninstagram.com"].contains(where: {
                      host == $0 || host.hasSuffix("." + $0)
                  }) else { return .cancel }
            return .allow
        }
    }
}
