import AppKit
import SwiftUI

struct ZaloConnectView: View {
    @Bindable var store: ZaloStore
    @Environment(\.locale) private var locale
    @Environment(\.connectFormUsesSharedBackground) private var sharedBackground
    @State private var loginTask: Task<Void, Never>?
    @State private var error: String?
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
                Button { if loginTask != nil { cancel() } else { signIn() } } label: {
                    HStack {
                        if loginTask != nil && store.qrImage.isEmpty { ProgressView().controlSize(.small) }
                        Text(loginTask == nil ? tr("Đăng nhập bằng QR", "Sign in with QR") : tr("Hủy", "Cancel"))
                    }.frame(maxWidth: .infinity)
                }.buttonStyle(ConnectButtonStyle(tint: Self.tint, isSecondary: loginTask != nil))
                if let error { Text(error).font(.caption).foregroundStyle(.red) }
            }.frame(width: 440).padding(24)
        }
        .onDisappear { cancel() }
    }
    private func signIn() {
        error = nil
        loginTask = Task {
            defer { loginTask = nil }
            do { try await store.signInQR() }
            catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }
    private func cancel() { loginTask?.cancel() }
}
