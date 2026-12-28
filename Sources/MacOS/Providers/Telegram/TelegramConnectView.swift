import AppKit
import CoreImage.CIFilterBuiltins
import SwiftUI

enum TelegramPalette {
    /// Brand Telegram blue (`#26A5E4`).
    static let brandTint = Color(red: 0x26 / 255.0, green: 0xA5 / 255.0, blue: 0xE4 / 255.0)
    /// Darker blue (`#0077B6`) with >= 4.9:1 contrast against white and light surfaces.
    static let lightReadable = Color(red: 0x00 / 255.0, green: 0x77 / 255.0, blue: 0xB6 / 255.0)
    /// Brighter sky blue (`#4DC0F5`) with >= 7.5:1 contrast against dark glass/solid surfaces.
    static let darkReadable = Color(red: 0x4D / 255.0, green: 0xC0 / 255.0, blue: 0xF5 / 255.0)

    static func readableAccent(for scheme: ColorScheme) -> Color {
        scheme == .dark ? darkReadable : lightReadable
    }

    /// Primary filled button tint ensuring white label meets WCAG AA (>= 4.5:1).
    static let primaryButtonFill = lightReadable
}

struct TelegramConnectView: View {
    @Bindable var store: TelegramStore
    var onConnected: (() -> Void)? = nil
    @Environment(\.connectFormUsesSharedBackground) private var sharedBackground
    @Environment(\.connectLanguage) private var connectLanguage
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @State private var apiIdText = ""
    @State private var apiHashText = ""
    @State private var showCredentials = false
    @State private var phone = ""
    @State private var code = ""
    @State private var password = ""
    @State private var qrMode = true
    @State private var authTransitionTask: Task<Void, Never>?
    @State private var qrPollTask: Task<Void, Never>?
    @State private var qrRemainingSeconds: Int?
    @FocusState private var focusedField: Field?

    private enum Field: Hashable {
        case apiId, apiHash, phone, code, password
    }

    static let tint = TelegramPalette.brandTint

    private var accent: Color { TelegramPalette.readableAccent(for: colorScheme) }
    private var useGlass: Bool { liquidGlassEnabled && !reduceTransparency }

    private func tr(_ vi: String, _ en: String) -> String {
        L10n(language: connectLanguage).text(vi, en)
    }

    var body: some View {
        ZStack {
            if !sharedBackground {
                LiquidGlassBackground(accent: Self.tint)
                    .ignoresSafeArea(.container, edges: .top)
            }
            ScrollView {
                VStack(spacing: 18) {
                    ProviderMark(provider: .telegram, size: 78)
                    VStack(spacing: 6) {
                        Text(tr("Liên kết Telegram", "Link Telegram"))
                            .font(.googleSans(size: 23, weight: .bold))
                        Text(tr("Liên kết Telegram bằng mã QR hoặc số điện thoại.",
                                "Connect Telegram with a QR code or phone number."))
                            .font(.googleSans(size: 13))
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }

                    credentialsSection
                    modePicker

                    if (qrMode || store.authStep == "awaiting_qr") && store.authStep != "awaiting_password" {
                        qrLoginSection
                    } else {
                        phoneFlowSection
                    }

                    if let error = store.authError, !error.isEmpty {
                        errorBanner(error)
                    }
                }
                .padding(28)
                .frame(maxWidth: 420)
            }
        }
        .onAppear {
            showCredentials = !store.hasApiCredentials
            if qrMode && store.hasApiCredentials && store.authStep == "idle" {
                startQRFlow()
            }
        }
        .onChange(of: store.hasApiCredentials) { _, configured in
            if configured {
                withAnimation(.easeInOut(duration: 0.2)) { showCredentials = false }
                if qrMode && store.authStep == "idle" { startQRFlow() }
            }
        }
        .onChange(of: store.authStep) { _, step in
            if step == "awaiting_password" || step == "awaiting_code" {
                qrPollTask?.cancel()
                qrMode = false
                qrRemainingSeconds = nil
                focusedField = step == "awaiting_password" ? .password : .code
            }
        }
        .onChange(of: store.authState) { _, next in
            if case .ready = next {
                qrPollTask?.cancel()
                onConnected?()
            }
        }
        .onDisappear {
            qrPollTask?.cancel()
            if store.authStep == "awaiting_qr" {
                Task { await store.cancelAuth() }
            }
            password = ""
        }
    }

    private var credentialsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                withAnimation(.easeInOut(duration: 0.22)) {
                    showCredentials.toggle()
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: store.hasApiCredentials ? "checkmark.shield.fill" : "key.fill")
                        .foregroundStyle(store.hasApiCredentials ? .green : accent)
                    Text(store.hasApiCredentials
                         ? tr("Đã cấu hình API Telegram", "API Credentials Configured")
                         : tr("Cần cấu hình API Telegram", "Telegram API Credentials Required"))
                        .font(.googleSans(size: 12.5, weight: .semibold))
                        .foregroundStyle(.primary)
                    Spacer()
                    Image(systemName: showCredentials ? "chevron.up" : "chevron.down")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(store.hasApiCredentials
                                ? tr("Đã cấu hình API Telegram", "API Credentials Configured")
                                : tr("Mở cài đặt API Telegram", "Toggle Telegram API credentials"))

            if showCredentials {
                VStack(alignment: .leading, spacing: 10) {
                    Text(tr("Tạo ứng dụng tại my.telegram.org/apps để lấy API ID và API Hash.",
                            "Create an app at my.telegram.org/apps to obtain your API ID and API Hash."))
                        .font(.googleSans(size: 11.5))
                        .foregroundStyle(.secondary)

                    ConnectInputRow(icon: .userID, accent: accent, isFocused: focusedField == .apiId) {
                        TextField(tr("API ID (ví dụ: 1234567)", "API ID (e.g. 1234567)"), text: $apiIdText)
                            .focused($focusedField, equals: .apiId)
                            .onSubmit { focusedField = .apiHash }
                    }

                    ConnectInputRow(icon: .key, accent: accent, isFocused: focusedField == .apiHash) {
                        SecureField("API Hash", text: $apiHashText)
                            .focused($focusedField, equals: .apiHash)
                            .onSubmit { submitCredentials() }
                    }

                    HStack {
                        if let url = URL(string: "https://my.telegram.org/apps") {
                            Link(tr("Mở my.telegram.org/apps", "Open my.telegram.org/apps"), destination: url)
                                .font(.googleSans(size: 11.5, weight: .medium))
                                .foregroundStyle(accent)
                        }
                        Spacer()
                        Button {
                            submitCredentials()
                        } label: {
                            HStack(spacing: 6) {
                                if store.isAuthBusy { ProgressView().controlSize(.small) }
                                Text(tr("Lưu API", "Save Credentials"))
                            }
                        }
                        .buttonStyle(ConnectButtonStyle(tint: TelegramPalette.primaryButtonFill, fillsWidth: false))
                        .disabled(store.isAuthBusy || Int(apiIdText.trimmingCharacters(in: .whitespaces)) == nil || apiHashText.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
                .padding(.top, 4)
                .transition(.connectDisclosure)
            }
        }
        .padding(14)
        .nativeGlass(14)
        .overlay {
            if useGlass {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.08), lineWidth: 0.75)
            }
        }
    }

    private var modePicker: some View {
        HStack(spacing: 4) {
            modeSegment(true, title: tr("Mã QR", "QR Code"))
            modeSegment(false, title: tr("Số điện thoại", "Phone Number"))
        }
        .padding(3)
        .modifier(NativeGlass(shape: Capsule()))
        .frame(maxWidth: 340)
    }

    private func selectMode(_ isQR: Bool) {
        guard qrMode != isQR else { return }
        qrPollTask?.cancel()
        qrRemainingSeconds = nil
        store.authError = nil
        if store.authStep != "idle" {
            authTransitionTask = Task { await store.cancelAuth() }
        }
        qrMode = isQR
        if isQR && store.hasApiCredentials { startQRFlow() }
    }

    private func modeSegment(_ selected: Bool, title: String) -> some View {
        Button {
            withAnimation(.easeOut(duration: 0.14)) { selectMode(selected) }
        } label: {
            Text(title)
                .font(.googleSans(size: 12.5, weight: qrMode == selected ? .semibold : .medium))
                .foregroundStyle(qrMode == selected ? Color.white : Color.primary)
                .frame(maxWidth: .infinity)
                .frame(height: 32)
                .background { if qrMode == selected { Capsule().fill(TelegramPalette.primaryButtonFill) } }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(qrMode == selected ? .isSelected : [])
    }

    @ViewBuilder
    private var phoneFlowSection: some View {
        VStack(spacing: 12) {
            switch store.authStep {
            case "awaiting_code":
                Text(tr("Nhập mã xác minh đã gửi tới ứng dụng Telegram hoặc SMS.",
                        "Enter the verification code sent to your Telegram app or SMS."))
                    .font(.googleSans(size: 12))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                ConnectInputRow(icon: .shield, accent: accent, isFocused: focusedField == .code) {
                    TextField(tr("Mã xác minh", "Verification code"), text: $code)
                        .focused($focusedField, equals: .code)
                        .onSubmit { submitCode() }
                }
                HStack(spacing: 10) {
                    Button(tr("Hủy", "Cancel")) {
                        code = ""
                        Task { await store.cancelAuth() }
                    }
                    .buttonStyle(ConnectButtonStyle(tint: TelegramPalette.primaryButtonFill, isSecondary: true))
                    Button {
                        submitCode()
                    } label: {
                        HStack(spacing: 6) {
                            if store.isAuthBusy { ProgressView().controlSize(.small) }
                            Text(tr("Xác minh", "Verify Code"))
                        }
                    }
                    .buttonStyle(ConnectButtonStyle(tint: TelegramPalette.primaryButtonFill))
                    .disabled(store.isAuthBusy || code.trimmingCharacters(in: .whitespaces).isEmpty)
                }

            case "awaiting_password":
                Text(tr("Xác minh hai bước đang bật. Nhập mật khẩu đám mây của bạn.",
                        "Two-Step Verification is enabled. Enter your cloud password."))
                    .font(.googleSans(size: 12))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                ConnectInputRow(icon: .lock, accent: accent, isFocused: focusedField == .password) {
                    SecureField(tr("Mật khẩu 2FA", "2FA Cloud Password"), text: $password)
                        .focused($focusedField, equals: .password)
                        .onSubmit { submitPassword() }
                }
                HStack(spacing: 10) {
                    Button(tr("Hủy", "Cancel")) {
                        password = ""
                        Task { await store.cancelAuth() }
                    }
                    .buttonStyle(ConnectButtonStyle(tint: TelegramPalette.primaryButtonFill, isSecondary: true))
                    Button {
                        submitPassword()
                    } label: {
                        HStack(spacing: 6) {
                            if store.isAuthBusy { ProgressView().controlSize(.small) }
                            Text(tr("Đăng nhập", "Sign In"))
                        }
                    }
                    .buttonStyle(ConnectButtonStyle(tint: TelegramPalette.primaryButtonFill))
                    .disabled(store.isAuthBusy || password.isEmpty)
                }

            default:
                ConnectInputRow(icon: .phone, accent: accent, isFocused: focusedField == .phone) {
                    TextField("+84 912 345 678", text: $phone)
                        .focused($focusedField, equals: .phone)
                        .onSubmit { submitPhone() }
                }
                HStack(spacing: 10) {
                    if store.isAuthBusy {
                        Button(tr("Hủy", "Cancel")) {
                            Task { await store.cancelAuth() }
                        }
                        .buttonStyle(ConnectButtonStyle(tint: TelegramPalette.primaryButtonFill, fillsWidth: false, isSecondary: true))
                    }
                    Button {
                        submitPhone()
                    } label: {
                        HStack(spacing: 6) {
                            if store.isAuthBusy { ProgressView().controlSize(.small) }
                            Text(store.isAuthBusy
                                 ? tr("Đang gửi mã…", "Sending Code…")
                                 : tr("Tiếp tục bằng số điện thoại", "Continue with Phone"))
                        }
                    }
                    .buttonStyle(ConnectButtonStyle(tint: TelegramPalette.primaryButtonFill))
                    .disabled(store.isAuthBusy || phone.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }

    private var qrLoginSection: some View {
        VStack(spacing: 14) {
            if !store.hasApiCredentials {
                Text(tr("Lưu cấu hình API để tạo mã QR.", "Save API credentials to generate a QR code."))
                    .font(.googleSans(size: 12))
                    .foregroundStyle(.secondary)
            } else if let qr = store.qrURL, let image = renderQRCode(from: qr) {
                Image(nsImage: image)
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 210, height: 210)
                    .padding(16)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .accessibilityLabel(tr("Mã QR đăng nhập Telegram", "Telegram login QR code"))
            } else if store.authError != nil {
                Button(tr("Thử lại", "Retry")) { startQRFlow() }
                    .buttonStyle(ConnectButtonStyle(tint: TelegramPalette.primaryButtonFill, fillsWidth: false))
            } else {
                ProgressView(tr("Đang tạo mã QR…", "Generating QR code…"))
                    .frame(width: 210, height: 210)
            }
            if let remaining = qrRemainingSeconds, remaining > 0 {
                Text(tr("Mã hết hạn sau \(remaining) giây", "Expires in \(remaining)s"))
                    .font(.googleSans(size: 11.5, weight: .medium))
                    .foregroundStyle(remaining > 0 ? Color.secondary : Color.orange)
            }
            Text(tr("Mở Telegram trên điện thoại → Cài đặt → Thiết bị → Liên kết máy tính",
                    "Open Telegram on your phone → Settings → Devices → Link Desktop Device"))
                .font(.googleSans(size: 12))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
                .font(.system(size: 12))
            Text(message)
                .font(.googleSans(size: 12))
                .foregroundStyle(.primary)
                .multilineTextAlignment(.leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(Color.red.opacity(colorScheme == .dark ? 0.16 : 0.10), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(Color.red.opacity(0.35), lineWidth: 0.75)
        )
        .accessibilityLabel(message)
    }

    private func submitCredentials() {
        guard !store.isAuthBusy,
              let id = Int(apiIdText.trimmingCharacters(in: .whitespaces)) else { return }
        let hash = apiHashText.trimmingCharacters(in: .whitespaces)
        guard !hash.isEmpty else { return }
        Task {
            await store.configureCredentials(apiId: id, apiHash: hash)
            if store.hasApiCredentials { apiHashText = "" }
        }
    }

    private func submitPhone() {
        let trimmedPhone = phone.trimmingCharacters(in: .whitespaces)
        guard !store.isAuthBusy, !trimmedPhone.isEmpty else { return }
        let parsedID = Int(apiIdText.trimmingCharacters(in: .whitespaces))
        let trimmedHash = apiHashText.trimmingCharacters(in: .whitespaces)
        Task {
            await store.startPhoneAuth(
                phone: trimmedPhone,
                apiId: parsedID,
                apiHash: trimmedHash.isEmpty ? nil : trimmedHash
            )
        }
    }

    private func submitCode() {
        let trimmed = code.trimmingCharacters(in: .whitespaces)
        guard !store.isAuthBusy, !trimmed.isEmpty else { return }
        Task { await store.submitCode(trimmed) }
    }

    private func submitPassword() {
        guard !store.isAuthBusy, !password.isEmpty else { return }
        let value = password
        password = ""
        Task { await store.submitPassword(value) }
    }

    private func startQRFlow() {
        guard store.hasApiCredentials, qrMode else { return }
        qrPollTask?.cancel()
        qrPollTask = Task { await runQRPollingLoop() }
    }

    private func runQRPollingLoop() async {
        await authTransitionTask?.value
        guard !Task.isCancelled, qrMode, store.hasApiCredentials else { return }
        await store.startQRAuth()
        updateRemainingTime()
        while !Task.isCancelled && qrMode && store.authStep == "awaiting_qr" {
            updateRemainingTime()
            if let exp = store.qrExpiresAt, exp > 0, Int64(Date().timeIntervalSince1970) >= exp {
                store.qrURL = nil
                qrRemainingSeconds = 0
            }
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, qrMode else { break }
            let ok = await store.pollQRAuth()
            updateRemainingTime()
            if !ok { break }
        }
    }

    private func updateRemainingTime() {
        guard let exp = store.qrExpiresAt, exp > 0 else {
            qrRemainingSeconds = nil
            return
        }
        qrRemainingSeconds = max(0, Int(exp - Int64(Date().timeIntervalSince1970)))
    }

    private func renderQRCode(from string: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(string.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        let rep = NSCIImageRep(ciImage: scaled)
        let image = NSImage(size: rep.size)
        image.addRepresentation(rep)
        return image
    }
}
