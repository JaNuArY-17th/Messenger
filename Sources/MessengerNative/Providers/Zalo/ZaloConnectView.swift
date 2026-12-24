import AppKit
import SwiftUI

struct ZaloConnectView: View {
    @Bindable var store: ZaloStore
    @Environment(\.locale) private var locale
    @Environment(\.connectFormUsesSharedBackground) private var sharedBackground
    @State private var loginTask: Task<Void, Never>?
    @State private var error: String?
    @State private var passwordMode = false
    @State private var phone = ""
    @State private var password = ""
    @State private var country = "VN"
    static let tint = Color(red: 1.0 / 255, green: 128.0 / 255, blue: 198.0 / 255)
    private func tr(_ vi: String, _ en: String) -> String {
        locale.language.languageCode?.identifier == "vi" ? vi : en
    }
    var body: some View {
        ZStack {
            if !sharedBackground { LiquidGlassBackground(accent: Self.tint).ignoresSafeArea(.container, edges: .top) }
            VStack(spacing: 22) {
                ProviderMark(provider: .zalo, size: 88)
                Text(tr("Chào mừng đến Zalo", "Welcome to Zalo"))
                    .font(.googleSans(size: 23, weight: .bold))
                if let data = Data(base64Encoded: store.qrImage), let image = NSImage(data: data) {
                    Image(nsImage: image).interpolation(.none).resizable().scaledToFit()
                        .frame(width: 220, height: 220)
                        .accessibilityLabel("Zalo QR code")
                    Text(store.qrStatus == "confirm"
                         ? tr("Xác nhận trên điện thoại", "Confirm on your phone")
                         : tr("Quét mã bằng ứng dụng Zalo", "Scan with the Zalo app"))
                        .font(.caption).foregroundStyle(.secondary)
                }
                if passwordMode && loginTask == nil {
                    TextField(tr("Số điện thoại", "Phone number"), text: $phone)
                        .textFieldStyle(LiquidGlassTextFieldStyle())
                    SecureField(tr("Mật khẩu", "Password"), text: $password)
                        .textFieldStyle(LiquidGlassTextFieldStyle())
                    TextField(tr("Mã quốc gia ISO", "Country ISO code"), text: $country)
                        .textFieldStyle(LiquidGlassTextFieldStyle())
                }
                Button {
                    if loginTask != nil { cancel() }
                    else if passwordMode { signInWithPassword() }
                    else { signIn() }
                } label: {
                    HStack {
                        if loginTask != nil && store.qrImage.isEmpty { ProgressView().controlSize(.small) }
                        Text(loginTask != nil ? tr("Hủy", "Cancel") :
                             passwordMode ? tr("Đăng nhập", "Sign in") : tr("Đăng nhập bằng QR", "Sign in with QR"))
                    }.frame(maxWidth: .infinity)
                }.buttonStyle(ConnectButtonStyle(tint: Self.tint, isSecondary: loginTask != nil))
                .disabled(passwordMode && loginTask == nil && (phone.isEmpty || password.isEmpty || country.count != 2))
                if loginTask == nil {
                    Button(passwordMode ? tr("Dùng mã QR", "Use QR code") : tr("Dùng số điện thoại và mật khẩu", "Use phone and password")) {
                        passwordMode.toggle()
                        password = ""
                        error = nil
                    }.buttonStyle(.plain).foregroundStyle(Self.tint)
                }
                if let error { Text(error).font(.caption).foregroundStyle(.red) }
            }.frame(width: 440).padding(24)
        }
        .onDisappear { password = ""; cancel() }
    }
    private func signIn() {
        error = nil
        loginTask = Task {
            defer { loginTask = nil }
            do { try await store.signInQR() }
            catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }
    private func signInWithPassword() {
        error = nil
        let submittedPassword = password
        password = ""
        let submittedPhone = phone.trimmingCharacters(in: .whitespacesAndNewlines)
        let submittedCountry = country.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        loginTask = Task {
            defer { loginTask = nil }
            do { try await store.signInPassword(phone: submittedPhone, password: submittedPassword, iso: submittedCountry) }
            catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }
    private func cancel() { loginTask?.cancel() }
}
