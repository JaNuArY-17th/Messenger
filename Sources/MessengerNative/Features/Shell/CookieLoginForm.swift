import AppKit
import SwiftUI

extension EnvironmentValues {
    @Entry var connectLanguage: AppLanguage = .system
}

struct CookieLoginForm<Logo: View>: View {
    let provider: MessagingProviderID
    let tint: Color
    let login: @MainActor ([String: String]) async throws -> Void
    @ViewBuilder let logo: () -> Logo
    @Environment(\.connectLanguage) private var language
    @State private var draft = CookieLoginDraft()
    @State private var values: [String: String] = [:]
    @FocusState private var focusedField: String?

    private var l: L10n { L10n(language: language) }
    private var busy: Bool { draft.status == .submitting }

    private func style(secondary: Bool) -> ConnectButtonStyle {
        ConnectButtonStyle(tint: tint, isSecondary: secondary, solidSecondaryFill: Color.primary.opacity(0.12))
    }

    private var columnWidth: CGFloat { 264 }
    private var columnSpacing: CGFloat { 16 }
    private var formInnerWidth: CGFloat { columnWidth * 2 + columnSpacing }

    var body: some View {
        VStack(spacing: 16) {
            logo().accessibilityHidden(true)
            Text(l.text("Chào mừng đến \(provider.title)", "Welcome to \(provider.title)"))
                .font(.googleSans(size: 23, weight: .bold))

            ConnectHelpPanel(lines: [
                l.text("Mở \(site) trong trình duyệt và đăng nhập.",
                       "Open \(site) in your browser and sign in."),
                l.text("Trong công cụ nhà phát triển, mở Application → Cookies. Sao chép giá trị từng cookie vào các ô bên dưới.",
                       "In developer tools, open Application → Cookies. Copy each cookie value into the fields below.")
            ])
            .frame(maxWidth: formInnerWidth)

            HStack(alignment: .top, spacing: columnSpacing) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(l.text("Bắt buộc", "Required"))
                        .font(.googleSans(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 4)
                    ForEach(requiredFieldNames, id: \.self) { name in
                        cookieInputRow(name)
                    }
                }
                .frame(width: columnWidth, alignment: .top)

                VStack(alignment: .leading, spacing: 8) {
                    Text(l.text("Tùy chọn", "Optional"))
                        .font(.googleSans(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 4)
                    ForEach(optionalFieldNames, id: \.self) { name in
                        cookieInputRow(name)
                    }
                }
                .frame(width: columnWidth, alignment: .top)
            }

            Button {
                focusedField = nil
                if let task = draft.submit(login) {
                    Task { @MainActor in
                        await task.value
                        if draft.status == .rejected { values.removeAll() }
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    if busy { ProgressView().controlSize(.small).tint(.white) }
                    Text(busy ? l.text("Đang đăng nhập…", "Signing in…") : l.text("Đăng nhập", "Sign in"))
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(style(secondary: !draft.canSubmit && !busy))
            .disabled(!draft.canSubmit)
            .opacity(draft.canSubmit || busy ? 1 : 0.62)
            .frame(maxWidth: 360)

            HStack(spacing: 6) {
                if draft.status == .ready {
                    SolarIcon(name: .checkCircle, size: 14).foregroundStyle(.green)
                }
                Text(message)
                    .font(.googleSans(size: 13, weight: .medium))
                    .multilineTextAlignment(.center)
            }
            .foregroundStyle(hasError ? Color.red : Color.secondary)
            .frame(minHeight: 24, alignment: .top)
            .accessibilityElement(children: .combine)
        }
        .frame(width: formInnerWidth)
        .padding(.horizontal, 24)
        .padding(.vertical, 16)
        .onDisappear {
            draft.clear()
            values.removeAll()
            focusedField = nil
        }
    }

    private var site: String { provider == .messenger ? "messenger.com" : "instagram.com" }

    private var requiredFieldNames: [String] {
        provider == .messenger ? ["c_user", "xs", "datr"] : ["sessionid", "csrftoken", "ds_user_id"]
    }

    private var optionalFieldNames: [String] {
        provider == .messenger
            ? AuthService.messengerCookieNames.filter { !requiredFieldNames.contains($0) }
            : InstagramStore.cookieNames.filter { !requiredFieldNames.contains($0) }
    }

    @ViewBuilder
    private func cookieInputRow(_ name: String) -> some View {
        let isPlainText = name == "c_user" || name == "ds_user_id" || name == "wd" || name == "ps_l" || name == "ps_n"
        ConnectInputRow(icon: name == "c_user" || name == "ds_user_id" ? .userID : .lock,
                        accent: tint, isFocused: focusedField == name) {
            Group {
                if isPlainText {
                    TextField(name, text: binding(name))
                } else {
                    SecureField(name, text: binding(name))
                }
            }
            .focused($focusedField, equals: name)
        }
    }

    private func binding(_ name: String) -> Binding<String> {
        Binding(get: { values[name] ?? "" }, set: { value in
            values[name] = value
            draft.updateField(name, value: value, for: provider)
        })
    }

    private var hasError: Bool {
        switch draft.status {
        case .empty, .ready, .submitting: false
        default: true
        }
    }

    private var message: String {
        switch draft.status {
        case .empty:
            l.text("Nhập cookie của \(provider.title) để tiếp tục.", "Enter your \(provider.title) cookies to continue.")
        case .missingText:
            l.text("Bộ nhớ tạm không có văn bản.", "There’s no text on the clipboard.")
        case .incomplete:
            l.text("Cookie chưa đủ hoặc sai định dạng. Hãy kiểm tra lại.", "Missing or invalid cookies. Please check the fields.")
        case .wrongPlatform:
            l.text("Chỉ dán cookie của \(provider.title).", "Paste cookies for \(provider.title) only.")
        case .ready:
            l.text("Đã nhận đủ cookie. Bạn có thể đăng nhập.", "Cookies received. Ready to sign in.")
        case .submitting:
            l.text("Đang xác thực phiên \(provider.title)…", "Verifying your \(provider.title) session…")
        case .rejected:
            l.text("Không thể xác thực phiên. Hãy nhập cookie mới.", "Couldn’t verify this session. Enter fresh cookies.")
        case .retry:
            l.text("Chưa thể đăng nhập. Kiểm tra kết nối và thử lại.", "Couldn’t sign in. Check your connection and try again.")
        }
    }
}
