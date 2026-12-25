import SwiftUI
import WebKit

struct CallWindowView: View {
    let session: CallWebSession

    var body: some View {
        ZStack {
            Color(red: 0.09, green: 0.09, blue: 0.11)
            CallWebViewContent(webView: session.webView)
                .opacity((session.videoVisible || session.showingWebFallback) ? 1 : 0)
                .allowsHitTesting(session.showingWebFallback)
            if !session.videoVisible && !session.showingWebFallback {
                VStack(spacing: 16) {
                    Circle().fill(.white.opacity(0.12))
                        .overlay {
                            AsyncImage(url: session.retryDestination?.avatarURL.flatMap(URL.init(string:))) { image in
                                image.resizable().scaledToFill()
                            } placeholder: {
                                Image(systemName: "person.fill").font(.system(size: 42))
                                    .foregroundStyle(.white.opacity(0.8))
                            }
                        }
                        .frame(width: 104, height: 104)
                        .clipShape(Circle())
                    Text(session.title.isEmpty ? session.account.provider.title : session.title)
                        .font(.title2.weight(.semibold))
                    Text(status).font(.callout).foregroundStyle(.white.opacity(0.7))
                    if let notice = session.mediaNotice {
                        Text(notice).font(.caption).foregroundStyle(.orange)
                    }
                }
            }
            VStack {
                HStack(spacing: 8) {
                    Spacer()
                    Button { session.toggleWebFallback() } label: {
                        Image(systemName: session.showingWebFallback ? "eye.slash" : "globe")
                            .frame(width: 32, height: 32)
                            .background(.white.opacity(0.12), in: Circle())
                    }.help(session.showingWebFallback ? "Hide web page" : "Show web page")
                    Button { session.closeWindow() } label: {
                        Image(systemName: "xmark").frame(width: 32, height: 32)
                            .background(.white.opacity(0.12), in: Circle())
                    }.help(L10n(language: AppLanguage(rawValue: UserDefaults.standard.string(forKey: SettingsService.PrefKey.appLanguage) ?? "") ?? .system).calls.hideWindow)
                }
                Spacer()
                HStack(spacing: 18) {
                    if session.phase == .signIn {
                        Button(L10n(language: AppLanguage(rawValue: UserDefaults.standard.string(forKey: SettingsService.PrefKey.appLanguage) ?? "") ?? .system).auth.signIn) { session.authenticate() }
                    } else if session.phase == .incoming {
                        Button(L10n(language: AppLanguage(rawValue: UserDefaults.standard.string(forKey: SettingsService.PrefKey.appLanguage) ?? "") ?? .system).calls.decline) { session.decline() }.tint(.red)
                        Button(L10n(language: AppLanguage(rawValue: UserDefaults.standard.string(forKey: SettingsService.PrefKey.appLanguage) ?? "") ?? .system).calls.answer) { session.answer() }.tint(.green)
                    } else if session.phase == .inCall {
                        control(session.muted ? "mic.slash.fill" : "mic.fill", label: "Toggle microphone") {
                            session.toggleMicrophone()
                        }
                        if session.kind == .video {
                            control(session.cameraOff ? "video.slash.fill" : "video.fill", label: "Toggle camera") {
                                session.toggleCamera()
                            }
                        }
                        control("phone.down.fill", label: "End call", destructive: true) { session.end() }
                    } else if session.phase == .listening, session.retryDestination != nil {
                        Button(L10n(language: AppLanguage(rawValue: UserDefaults.standard.string(forKey: SettingsService.PrefKey.appLanguage) ?? "") ?? .system).calls.callAgain) { session.retryCall() }
                    } else if session.phase == .unconfirmed {
                        if session.retryDestination != nil {
                            Button(L10n(language: AppLanguage(rawValue: UserDefaults.standard.string(forKey: SettingsService.PrefKey.appLanguage) ?? "") ?? .system).calls.callAgain) { session.retryCall() }
                        }
                        Button(L10n(language: AppLanguage(rawValue: UserDefaults.standard.string(forKey: SettingsService.PrefKey.appLanguage) ?? "") ?? .system).calls.showPage) { session.toggleWebFallback() }
                        Button(L10n(language: AppLanguage(rawValue: UserDefaults.standard.string(forKey: SettingsService.PrefKey.appLanguage) ?? "") ?? .system).calls.reconnect) { session.reload() }
                    } else if case .failed = session.phase {
                        if session.retryDestination != nil {
                            Button(L10n(language: AppLanguage(rawValue: UserDefaults.standard.string(forKey: SettingsService.PrefKey.appLanguage) ?? "") ?? .system).calls.callAgain) { session.retryCall() }
                        }
                        Button(L10n(language: AppLanguage(rawValue: UserDefaults.standard.string(forKey: SettingsService.PrefKey.appLanguage) ?? "") ?? .system).calls.reconnect) { session.reload() }
                    }
                }
            }
            .padding(20)
        }
        .foregroundStyle(.white)
        .buttonStyle(.bordered)
        .frame(minWidth: 440, minHeight: 320)
        .clipShape(RoundedRectangle(cornerRadius: 20))
    }

    private func control(_ symbol: String, label: String, destructive: Bool = false,
                         action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 19, weight: .semibold))
                .frame(width: 52, height: 52)
                .background(destructive ? Color.red : Color.white.opacity(0.18), in: Circle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }

    private var status: String {
        switch session.phase {
        case .preparing: "Preparing call"
        case .signIn: "Sign in to continue, then call again"
        case .listening: "Ready for calls"
        case .opening: "Connecting"
        case .incoming: "Incoming call"
        case .inCall: "Call in progress"
        case .unconfirmed: "Call status could not be confirmed"
        case .failed(let message): message
        }
    }
}

private struct CallWebViewContent: NSViewRepresentable {
    let webView: WKWebView
    func makeNSView(context: Context) -> WKWebView { webView }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
}
