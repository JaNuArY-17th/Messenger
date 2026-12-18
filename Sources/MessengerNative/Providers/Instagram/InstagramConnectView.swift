import SwiftUI

struct InstagramConnectView: View {
    @Bindable var store: InstagramStore
    @Environment(\.locale) private var locale
    @Environment(\.liquidGlassEnabled) private var glass
    @Environment(\.connectFormUsesSharedBackground) private var usesSharedBackground
    @State private var accountLogin = false
    @State private var advanced = false
    @State private var busy = false
    @State private var sessionID = ""
    @State private var csrf = ""
    @State private var userID = ""
    @State private var error: String?
    @FocusState private var field: Int?

    static let tint = Color(red: 0.80, green: 0.17, blue: 0.49)
    private var tint: Color { Self.tint }
    private func tr(_ vi: String, _ en: String) -> String {
        locale.language.languageCode?.identifier == "vi" ? vi : en
    }

    var body: some View {
        ZStack {
            if !usesSharedBackground {
                LiquidGlassBackground(accent: tint).ignoresSafeArea(.container, edges: .top)
            }
            VStack(spacing: 22) {
                InstagramBrandMark(size: 88)
                    .accessibilityLabel("Instagram")
                Text(tr("Chào mừng đến Instagram", "Welcome to Instagram"))
                    .font(.googleSans(size: 23, weight: .bold))
                Button { accountLogin = true } label: {
                    Text(tr("Đăng nhập bằng tài khoản", "Sign in with account"))
                        .font(.googleSans(size: 14, weight: .semibold)).frame(maxWidth: .infinity)
                }.buttonStyle(MessengerLoginButtonStyle(tint: tint))
                Button { runBrowser() } label: {
                    HStack(spacing: 8) {
                        if busy { ProgressView().controlSize(.small) }
                        Text(tr("Đăng nhập qua trình duyệt", "Sign in with browser"))
                            .font(.googleSans(size: 14, weight: .semibold))
                    }.frame(maxWidth: .infinity)
                }.buttonStyle(MessengerLoginButtonStyle(tint: tint)).disabled(busy)
                Button {
                    withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) { advanced.toggle() }
                    if advanced { field = 0 }
                } label: {
                    HStack(spacing: 7) {
                        Text(tr("Nâng cao", "Advance"))
                        Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
                            .rotationEffect(.degrees(advanced ? 180 : 0))
                    }.font(.googleSans(size: 13, weight: .medium)).foregroundStyle(.secondary)
                }.buttonStyle(.plain)
                if advanced {
                    VStack(spacing: 10) {
                        ConnectHelpPanel(lines: [
                            tr("Mở instagram.com trong trình duyệt và đăng nhập.", "Open instagram.com in your browser and sign in."),
                            tr("Sao chép sessionid, csrftoken và ds_user_id từ DevTools → Application → Cookies.",
                               "Copy sessionid, csrftoken and ds_user_id from DevTools → Application → Cookies.")
                        ])
                        VStack(spacing: 10) {
                            ConnectInputRow(icon: .lock, accent: tint, isFocused: field == 0) {
                                SecureField("sessionid", text: $sessionID)
                                    .focused($field, equals: 0)
                                    .onSubmit { field = 1 }
                            }
                            ConnectInputRow(icon: .lock, accent: tint, isFocused: field == 1) {
                                SecureField("csrftoken", text: $csrf)
                                    .focused($field, equals: 1)
                                    .onSubmit { field = 2 }
                            }
                            ConnectInputRow(icon: .userID, accent: tint, isFocused: field == 2) {
                                TextField("ds_user_id", text: $userID)
                                    .focused($field, equals: 2)
                                    .onSubmit { submit() }
                            }
                        }
                        Button { submit() } label: {
                            Text(tr("Đăng nhập", "Sign in")).frame(maxWidth: .infinity)
                        }.buttonStyle(MessengerLoginButtonStyle(tint: tint))
                        .disabled(busy || sessionID.isEmpty || csrf.isEmpty || userID.isEmpty)
                    }
                    .transition(.connectDisclosure)
                }
                if let error { Text(error).font(.caption).foregroundStyle(.red).multilineTextAlignment(.center) }
            }
            .frame(width: 440)
            .padding(24)
        }
        .sheet(isPresented: $accountLogin) {
            InstagramAuthenticationView(store: store)
                .frame(minWidth: 560, minHeight: 440)
        }
        .onChange(of: store.account) { _, account in
            if account != nil { accountLogin = false; clearFields() }
        }
    }

    private func clearFields() { sessionID = ""; csrf = ""; userID = "" }
    private func submit() {
        guard !busy else { return }
        let cookies = ["sessionid": sessionID, "csrftoken": csrf, "ds_user_id": userID]
        guard let data = try? JSONEncoder().encode(cookies), let raw = String(data: data, encoding: .utf8) else { return }
        busy = true; error = nil
        Task {
            defer { busy = false }
            do { try await store.importCookies(raw); clearFields() }
            catch { self.error = error.localizedDescription }
        }
    }
    private func runBrowser() {
        guard !busy else { return }
        busy = true; error = nil
        Task {
            defer { busy = false }
            do { try await store.browserSignIn(); clearFields() }
            catch { self.error = error.localizedDescription }
        }
    }
}
