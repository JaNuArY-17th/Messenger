import AppKit
import SwiftUI

struct ZaloConnectView: View {
    @Bindable var store: ZaloStore
    var onConnected: (() -> Void)? = nil
    @Environment(\.connectLanguage) private var connectLanguage
    @Environment(\.connectFormUsesSharedBackground) private var sharedBackground
    @State private var loginTask: Task<Void, Never>?
    @State private var error: String?
    @State private var passwordMode = false
    @State private var phone = ""
    @State private var password = ""
    @State private var country = "VN"
    @State private var decodedQRImage: NSImage?
    static let tint = Color(red: 1.0 / 255, green: 128.0 / 255, blue: 198.0 / 255)
    private func tr(_ vi: String, _ en: String) -> String {
        L10n(language: connectLanguage).text(vi, en)
    }
    var body: some View {
        ZStack {
            if !sharedBackground { LiquidGlassBackground(accent: Self.tint).ignoresSafeArea(.container, edges: .top) }
            if store.account != nil && store.needsPostLoginImportPrompt {
                postLoginImportContent
            } else {
                loginFormContent
            }
        }
        .modifier(ZaloBackupKeyPromptModifier(controller: store.backupImport, store: store))
        .onChange(of: store.qrImage, initial: true) { _, newValue in
            if let data = Data(base64Encoded: newValue), let image = NSImage(data: data) {
                decodedQRImage = image
            } else {
                decodedQRImage = nil
            }
        }
        .onDisappear {
            password = ""
            cancel()
            if store.account != nil {
                store.needsPostLoginImportPrompt = false
            }
        }
    }

    private var loginFormContent: some View {
        VStack(spacing: 22) {
            ProviderMark(provider: .zalo, size: 88)
            Text(tr("Chào mừng đến Zalo", "Welcome to Zalo"))
                .font(.googleSans(size: 23, weight: .bold))
            if let image = decodedQRImage {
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
            .disabled(passwordMode && loginTask == nil && (
                phone.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                password.isEmpty ||
                country.trimmingCharacters(in: .whitespacesAndNewlines).count != 2
            ))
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

    private var postLoginImportContent: some View {
        let controller = store.backupImport
        return VStack(spacing: 16) {
            ProviderMark(provider: .zalo, size: 58)
            VStack(spacing: 4) {
                Text(tr("Đã đăng nhập Zalo", "Zalo connected"))
                    .font(.googleSans(size: 21, weight: .bold))
                Text(tr(
                    "Nhập lịch sử tin nhắn từ Zalo PC theo hướng dẫn bên dưới hoặc bỏ qua để nhập sau.",
                    "Import message history from Zalo PC using the guide below, or skip to import later."
                ))
                .font(.googleSans(size: 12.5))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            }

            ZaloExportGuideCard(compact: true)

            if let status = controller.backupStatus {
                HStack(spacing: 8) {
                    if controller.isImporting {
                        ProgressView().controlSize(.small)
                    }
                    Text(status)
                        .font(.googleSans(size: 12))
                        .foregroundStyle(controller.isCompleted ? .green : .secondary)
                        .multilineTextAlignment(.leading)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            VStack(spacing: 10) {
                if controller.backupJobID != nil {
                    Button {
                        Task { await controller.cancelBackup(store: store) }
                    } label: {
                        Text(controller.cancelingBackup ? tr("Đang hủy…", "Canceling…") : tr("Hủy nhập", "Cancel import"))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(ConnectButtonStyle(tint: .orange, isSecondary: true))
                    .disabled(controller.cancelingBackup)
                } else {
                    Button {
                        controller.pickBackupFile(store: store)
                    } label: {
                        Text(controller.startingBackup
                             ? tr("Đang bắt đầu nhập…", "Starting import…")
                             : tr("Chọn tệp sao lưu (.zl.zip)…", "Import backup (.zl.zip)…"))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(ConnectButtonStyle(tint: Self.tint, isSecondary: false))
                    .disabled(controller.startingBackup || store.api == nil)
                }

                Button {
                    completePostLoginPrompt()
                } label: {
                    Text(
                        controller.isCompleted
                            ? tr("Hoàn tất & vào Zalo", "Done & open Zalo")
                            : controller.isImporting
                                ? tr("Tiếp tục vào Zalo (nhập nền)", "Continue to Zalo (import in background)")
                                : tr("Bỏ qua, nhập sau", "Skip for now")
                    )
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(ConnectButtonStyle(tint: Self.tint, isSecondary: true))
            }

            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "info.circle")
                    .font(.system(size: 12))
                    .foregroundStyle(Self.tint)
                    .padding(.top, 1)
                Text(tr(
                    "Nếu bỏ qua, bạn có thể mở lại giao diện đồng bộ bất cứ lúc nào tại: Cài đặt → Nền tảng → Zalo → Đồng bộ tin nhắn Zalo.",
                    "If you skip, you can reopen sync anytime at: Settings → Platform → Zalo → Zalo Message Sync."
                ))
                .font(.googleSans(size: 11.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .frame(width: 500)
        .padding(24)
    }

    private func completePostLoginPrompt() {
        store.needsPostLoginImportPrompt = false
        onConnected?()
    }
    private func signIn() {
        error = nil
        loginTask = Task {
            defer { loginTask = nil }
            do {
                try await store.signInQR()
            }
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
            do {
                try await store.signInPassword(phone: submittedPhone, password: submittedPassword, iso: submittedCountry)
            }
            catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }
    private func cancel() { loginTask?.cancel() }
}
