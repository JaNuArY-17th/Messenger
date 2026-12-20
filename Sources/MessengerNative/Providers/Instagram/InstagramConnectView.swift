import SwiftUI

struct InstagramConnectView: View {
    @Bindable var store: InstagramStore
    @Environment(\.connectFormUsesSharedBackground) private var usesSharedBackground
    @Environment(\.connectLanguage) private var language

    static let tint = Color(red: 0.80, green: 0.17, blue: 0.49)

    var body: some View {
        ZStack {
            if !usesSharedBackground {
                LiquidGlassBackground(accent: Self.tint).ignoresSafeArea(.container, edges: .top)
            }
            switch store.authState {
            case .loading, .ready:
                ProgressView(L10n(language: language).text("Đang kết nối Instagram…", "Connecting to Instagram…"))
            case .needsAuth:
                CookieLoginForm(provider: .instagram, tint: Self.tint, login: { cookies in
                    try await store.connect(cookies: cookies)
                }) {
                    InstagramBrandMark(size: 88)
                }
            }
        }
    }
}
