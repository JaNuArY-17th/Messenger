import SwiftUI
import AppKit

struct NativeAuthView: View {
    @Bindable var store: MessengerStore
    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled
    @Environment(\.colorScheme) private var colorScheme

    @State private var accountMode = false
    @State private var passwordVisible = false
    @FocusState private var accountField: String?
    @State private var inputs: [String: String] = [:]
    @Environment(\.locale) private var locale
    private func tr(_ vi: String, _ en: String) -> String { locale.language.languageCode?.identifier == "vi" ? vi : en }
    @State private var showAdvanced: Bool = false
    @State private var cUserInput: String = ""
    @State private var xsInput: String = ""
    @State private var datrInput: String = ""
    @State private var cookieValidationError: String?
    @State private var toastMessage: String?

    @FocusState private var focusedField: AuthField?

    private enum AuthField: Hashable {
        case cUser
        case xs
        case datr
    }

    private var accent: Color {
        store.accentTheme.color
    }

    #if DEBUG && INJECTION
    @ObservedObject var injection = InjectionObserver.shared
    #endif

    var body: some View {
        ZStack {
            LiquidGlassBackground(accent: accent)
                .ignoresSafeArea(.container, edges: .top)

            contentForAuthState
                .frame(width: 440)
                .padding(24)
        }
        .overlay(alignment: .bottomTrailing) {
            if let toastMessage {
                authToast(toastMessage)
                    .padding(20)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .task(id: toastMessage) {
            guard toastMessage != nil else { return }
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.2)) {
                toastMessage = nil
            }
        }
        .task(id: store.authState) {
            if case .needsAuth(let prompt) = store.authState,
               let error = prompt.errorMessage,
               !error.isEmpty {
                presentToast(error)
            }
        }
        .onChange(of: cookieValidationError) { _, error in
            if let error, !error.isEmpty { presentToast(error) }
        }
        .onChange(of: store.browserGrabErrorMessage) { _, error in
            if let error, !error.isEmpty { presentToast(error) }
        }
    }

    // MARK: - Stage Router

    @ViewBuilder
    private var contentForAuthState: some View {
        switch store.authState {
        case .loading:
            loadingView(title: "Connecting to Messenger", message: "Starting secure native session…")

        case .needsAuth(let prompt):
            switch prompt.stage {
            case "startupError":
                VStack(spacing: 14) {
                    Text(prompt.title)
                        .font(.googleSans(size: 21, weight: .bold))
                    Text(prompt.message)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    if let error = prompt.errorMessage {
                        errorBanner(error)
                    }
                    Button(tr("Thử kết nối lại", "Retry connection")) {
                        Task { await store.startSession() }
                    }
                }
            case "loading":
                loadingView(
                    title: prompt.title.isEmpty ? "Connecting to Messenger" : prompt.title,
                    message: prompt.message.isEmpty ? "Preparing your encrypted conversations…" : prompt.message
                )
            case "error":
                VStack(spacing: 14) {
                    Text(prompt.title.isEmpty ? "Sign-in failed" : prompt.title)
                        .font(.googleSans(size: 21, weight: .bold))
                    errorBanner(prompt.errorMessage ?? prompt.message)
                    if prompt.title == "Connection failed", let path = BackendProcess.shared.socketPath {
                        Button(tr("Thử kết nối lại", "Retry connection")) {
                            Task { await store.restoreNativeSession(socketPath: path) }
                        }
                    }
                    loginFormView()
                }
            default:
                loginFormView()
            }

        case .ready:
            loadingView(title: "Connected", message: "Opening your conversations…")
        }
    }

    // MARK: - Loading View

    private func loadingView(title: String, message: String) -> some View {
        VStack(spacing: 16) {
            VStack(spacing: 6) {
                Text(title)
                    .font(.googleSans(size: 20, weight: .bold))
                Text(message)
                    .font(.googleSans(size: 13, weight: .regular))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            VStack(spacing: 2) {
                ThreadRowSkeleton(isCompact: true, titleWidth: 112, snippetWidth: 158)
                ThreadRowSkeleton(isCompact: true, titleWidth: 94, snippetWidth: 138)
                ThreadRowSkeleton(isCompact: true, titleWidth: 126, snippetWidth: 148)
            }
            .padding(8)
            .frame(width: 310)
            .liquidGlassSurface(cornerRadius: 14, tint: accent, shadowRadius: 14, shadowY: 6)
            .padding(.vertical, 4)
        }
    }

    // MARK: - Login Form View

    private var messengerBlue: Color { Color(red: 0.06, green: 0.53, blue: 0.99) }
    private var messengerPurple: Color { Color(red: 0.60, green: 0.24, blue: 0.96) }

    private func loginFormView() -> some View {
        VStack(spacing: 22) {
            if let logo = NativeResourceLoader.loadImage(named: "messenger-logo", ext: "png") {
                Image(nsImage: logo)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 88, height: 88)
                    .accessibilityLabel("Messenger")
            }

            Text(tr("Chào mừng đến Messenger", "Welcome to Messenger"))
                .font(.googleSans(size: 23, weight: .bold))
            if accountMode || store.nativeLoginStep != nil {
                if let step = store.nativeLoginStep {
                    Text(step.displayInstructions).font(.callout)
                    if let wait = step.displayAndWait {
                        if let url = wait.imageURL, let imageURL = URL(string: url) {
                            AsyncImage(url: imageURL) { $0.resizable().scaledToFit() } placeholder: { ProgressView() }
                                .frame(maxHeight: 180)
                        }
                        Button(tr("Kiểm tra xác nhận", "Check approval")) { store.submitNativeSignIn([:]) }
                    }
                    ForEach(Array(step.inputAttachments.enumerated()), id: \.offset) { _, attachment in
                        if let data = attachment.content, let image = NSImage(data: data) {
                            Image(nsImage: image).resizable().scaledToFit().frame(maxHeight: 180)
                        }
                    }
                    ForEach(step.inputFields) { field in
                        VStack(alignment: .leading) {
                            Text(field.name).font(.caption)
                            if let options = field.options, !options.isEmpty {
                                Picker(field.name, selection: binding(field.id)) {
                                    Text(tr("Chọn", "Select")).tag("")
                                    ForEach(options, id: \.value) { option in
                                        Text(option.label).tag(option.value)
                                    }
                                }.labelsHidden()
                            } else if field.type == "password" {
                                SecureField(field.name, text: binding(field.id))
                                    .textContentType(.password)
                            } else {
                                TextField(field.name, text: binding(field.id))
                            }
                        }
                    }
                    if step.hasNativeInputFields {
                        Button(tr("Tiếp tục", "Continue")) {
                            store.submitNativeSignIn(inputs)
                            inputs.removeAll()
                        }.buttonStyle(MessengerLoginButtonStyle(tint: messengerBlue))
                    }
                } else {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 9) {
                            SolarIcon(name: .userID, size: 13)
                                .foregroundStyle(.secondary)
                            TextField(tr("Email hoặc số điện thoại", "Email or phone"), text: binding("username"))
                                .textFieldStyle(.plain)
                                .font(.googleSans(size: 12))
                                .textContentType(.username)
                                .focused($accountField, equals: "username")
                                .onSubmit { accountField = "password" }
                        }
                        .padding(.horizontal, 12)
                        .liquidGlassSingleLineInput(cornerRadius: 14, isFocused: accountField == "username", accent: accent)

                        HStack(spacing: 9) {
                            SolarIcon(name: .lock, size: 13)
                                .foregroundStyle(.secondary)
                            Group {
                                if passwordVisible {
                                    TextField(tr("Mật khẩu", "Password"), text: binding("password"))
                                } else {
                                    SecureField(tr("Mật khẩu", "Password"), text: binding("password"))
                                }
                            }
                            .textFieldStyle(.plain)
                                .font(.googleSans(size: 12))
                            .textContentType(.password)
                            .focused($accountField, equals: "password")
                            .onSubmit { submitAccountForm() }
                            Button {
                                passwordVisible.toggle()
                                accountField = "password"
                            } label: {
                                SolarIcon(name: passwordVisible ? .eyeOff : .eye, size: 13)
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(passwordVisible ? tr("Ẩn mật khẩu", "Hide password") : tr("Hiện mật khẩu", "Show password"))
                        }
                        .padding(.horizontal, 12)
                        .liquidGlassSingleLineInput(cornerRadius: 14, isFocused: accountField == "password", accent: accent)

                        Button(tr("Đăng nhập", "Sign in")) { submitAccountForm() }
                            .buttonStyle(LiquidGlassPrimaryButtonStyle(accent: accent))
                            .disabled(inputs["username", default: ""].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                                      inputs["password", default: ""].isEmpty || store.nativeLoginBusy)
                    }
                    .font(.googleSans(size: 12))
                    .frame(maxWidth: .infinity)
                    .onAppear { accountField = "username" }
                }
                if store.nativeLoginBusy { ProgressView().controlSize(.small) }
                if let error = store.nativeLoginError { Text(error).foregroundStyle(.red) }
                HStack {
                    if store.nativeLoginStep?.canCancelStep == true {
                        Button(tr("Bước trước", "Previous step")) {
                            inputs.removeAll()
                            store.backNativeSignIn()
                        }
                    }
                    Button(tr("Hủy", "Cancel")) {
                        inputs.removeAll()
                        accountMode = false
                        store.cancelNativeSignIn()
                    }
                }
            } else {
                Button { accountMode = true } label: {
                    loginMethodLabel(tr("Đăng nhập bằng tài khoản", "Sign in with account"), isBusy: false)
                }.buttonStyle(MessengerLoginButtonStyle(tint: messengerBlue))
                Button { store.runBrowserCookieGrabber(mode: "--login") } label: {
                    loginMethodLabel(tr("Đăng nhập qua trình duyệt", "Sign in with browser"), isBusy: store.isGrabbingBrowserCookies)
                }.buttonStyle(MessengerLoginButtonStyle(tint: messengerBlue))
                    .disabled(store.isGrabbingBrowserCookies || store.isSubmittingAuth)
            }
            if let status = store.browserGrabStatusMessage, !status.isEmpty {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text(status)
                        .font(.googleSans(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            }

            Button {
                withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
                    showAdvanced.toggle()
                    cookieValidationError = nil
                }
                if showAdvanced && cUserInput.isEmpty {
                    focusedField = .cUser
                }
            } label: {
                HStack(spacing: 7) {
                    Text("Advance")
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .rotationEffect(.degrees(showAdvanced ? 180 : 0))
                }
                .font(.googleSans(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if showAdvanced {
                advancedImportView
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func submitAccountForm() {
        guard !store.nativeLoginBusy,
              !(inputs["username"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !(inputs["password"] ?? "").isEmpty else { return }
        accountField = nil
        passwordVisible = false
        store.submitNativeSignIn(inputs)
        inputs.removeAll()
    }

    private func binding(_ key: String) -> Binding<String> {
        Binding(get: { inputs[key] ?? "" }, set: { inputs[key] = $0 })
    }

    private func loginMethodLabel(_ title: String, isBusy: Bool) -> some View {
        HStack(spacing: 9) {
            if isBusy {
                ProgressView()
                    .controlSize(.small)
                    .tint(.white)
            }
            Text(title)
                .font(.googleSans(size: 14, weight: .semibold))
        }
        .frame(maxWidth: .infinity)
    }

    private var advancedImportView: some View {
        VStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                Text("Open messenger.com in your browser and sign in.")
                Text("Copy c_user, xs, and datr from DevTools → Application → Cookies.")
            }
            .font(.googleSans(size: 11.5, weight: .regular))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 13)
            .padding(.vertical, 11)
            .background(liquidGlassEnabled ? AnyShapeStyle(.thinMaterial) : AnyShapeStyle(Color(nsColor: .controlBackgroundColor)), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
            .overlay {
                if liquidGlassEnabled {
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.20), lineWidth: 0.8)
                }
            }

            VStack(spacing: 10) {
                HStack(spacing: 9) {
                    SolarIcon(name: .userID, size: 13)
                        .foregroundStyle(.secondary)
                        .frame(width: 18)
                    TextField("c_user", text: $cUserInput)
                        .textFieldStyle(.plain)
                        .font(.googleSans(size: 12))
                        .focused($focusedField, equals: .cUser)
                        .onSubmit { focusedField = .xs }
                }
                .padding(.horizontal, 12)
                .liquidGlassSingleLineInput(cornerRadius: 14, isFocused: focusedField == .cUser, accent: messengerBlue)

                HStack(spacing: 9) {
                    SolarIcon(name: .lock, size: 13)
                        .foregroundStyle(.secondary)
                        .frame(width: 18)
                    SecureField("xs", text: $xsInput)
                        .textFieldStyle(.plain)
                        .font(.googleSans(size: 12))
                        .focused($focusedField, equals: .xs)
                        .onSubmit { focusedField = .datr }
                }
                .padding(.horizontal, 12)
                .liquidGlassSingleLineInput(cornerRadius: 14, isFocused: focusedField == .xs, accent: messengerBlue)

                HStack(spacing: 9) {
                    SolarIcon(name: .lock, size: 13)
                        .foregroundStyle(.secondary)
                        .frame(width: 18)
                    SecureField("datr", text: $datrInput)
                        .textFieldStyle(.plain)
                        .font(.googleSans(size: 12))
                        .focused($focusedField, equals: .datr)
                        .onSubmit { submitImportedSession() }
                }
                .padding(.horizontal, 12)
                .liquidGlassSingleLineInput(cornerRadius: 14, isFocused: focusedField == .datr, accent: messengerBlue)
            }

            Button {
                submitImportedSession()
            } label: {
                loginMethodLabel("Sign In", isBusy: store.isSubmittingAuth)
            }
            .buttonStyle(MessengerLoginButtonStyle(tint: messengerBlue))
            .disabled(store.isSubmittingAuth || cUserInput.isEmpty || xsInput.isEmpty || datrInput.isEmpty)
        }
    }

    private func submitImportedSession() {
        guard !store.isSubmittingAuth else { return }
        let ok = store.importSessionCookies(cUser: cUserInput, xs: xsInput, datr: datrInput)
        if ok {
            cookieValidationError = nil
        } else {
            cookieValidationError = "c_user, xs, and datr cookies are required."
        }
    }

    // MARK: - Error Banner

    private func errorBanner(_ message: String) -> some View {
        HStack(spacing: 8) {
            SolarIcon(name: .dangerTriangle, size: 13)
                .foregroundStyle(liquidGlassEnabled ? Color.red : Color.white)
            Text(message)
                .font(.googleSans(size: 12.5, weight: .medium))
                .foregroundStyle(liquidGlassEnabled ? Color.primary : Color.white)
                .multilineTextAlignment(.leading)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(liquidGlassEnabled ? Color.red.opacity(0.14) : Color.red, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            if liquidGlassEnabled {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.red.opacity(0.35), lineWidth: 0.8)
            }
        }
    }

    private func presentToast(_ message: String) {
        withAnimation(.easeInOut(duration: 0.2)) {
            toastMessage = message
        }
    }

    private func authToast(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 9) {
            SolarIcon(name: .dangerTriangle, size: 14)
                .foregroundStyle(.red)
                .padding(.top, 1)
            Text(message)
                .font(.googleSans(size: 12.5, weight: .medium))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: 340, alignment: .leading)
        .background(liquidGlassEnabled ? AnyShapeStyle(.ultraThinMaterial) : AnyShapeStyle(Color(nsColor: .controlBackgroundColor)), in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay {
            if liquidGlassEnabled {
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .strokeBorder(Color.red.opacity(0.42), lineWidth: 0.9)
            }
        }
        .shadow(color: liquidGlassEnabled ? .black.opacity(0.18) : .clear, radius: 16, y: 7)
        .accessibilityAddTraits(.updatesFrequently)
    }
}

private struct MessengerLoginButtonStyle: ButtonStyle {
    let tint: Color
    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(.white)
            .padding(.vertical, 12)
            .padding(.horizontal, 18)
            .background {
                if liquidGlassEnabled {
                    Capsule()
                        .fill(.ultraThinMaterial)
                        .overlay {
                            Capsule().fill(
                                LinearGradient(
                                    colors: [tint.opacity(0.88), tint.opacity(0.68)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                        }
                } else {
                    Capsule().fill(tint)
                }
            }
            .overlay {
                if liquidGlassEnabled {
                    Capsule()
                        .strokeBorder(
                            LinearGradient(
                                colors: [Color.white.opacity(0.62), Color.white.opacity(0.13)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 0.9
                        )
                }
            }
            .shadow(color: liquidGlassEnabled ? tint.opacity(configuration.isPressed ? 0.20 : 0.34) : .clear, radius: configuration.isPressed ? 5 : 12, y: configuration.isPressed ? 2 : 6)
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
            .animation(.easeOut(duration: 0.14), value: configuration.isPressed)
    }
}
