import AppKit
import SwiftUI

struct NativeAuthView: View {
    @Bindable var store: MessengerStore

    @State private var authMode: AuthMode = .signIn
    @State private var showImportOverride: Bool = false
    @State private var email: String = ""
    @State private var password: String = ""
    @State private var showPassword: Bool = false
    @State private var cUserInput: String = ""
    @State private var xsInput: String = ""
    @State private var rawCookieInput: String = ""
    @State private var useRawCookieInput: Bool = false
    @State private var cookieValidationError: String?
    @State private var twoFactorCode: String = ""
    @State private var manualCodeEntry: Bool = false
    @State private var e2eePin: String = ""
    @State private var showReloadHint: Bool = false

    @FocusState private var focusedField: AuthField?

    private enum AuthMode: String, CaseIterable, Identifiable {
        case signIn = "Sign In"
        case importSession = "Import Session"

        var id: String { rawValue }
    }

    private enum AuthField: Hashable {
        case email
        case password
        case cUser
        case xs
        case rawCookie
        case twoFactor
        case e2eePin
    }

    private var accent: Color {
        store.accentTheme.color
    }

    var body: some View {
        ZStack {
            LiquidGlassBackground(accent: accent)
                .ignoresSafeArea(.container, edges: .top)

            VStack(spacing: 22) {
                headerBadge

                contentForAuthState
            }
            .padding(30)
            .frame(width: 420)
            .liquidGlassSurface(cornerRadius: 28, shadowRadius: 24, shadowY: 12)
            .padding(24)
        }
        .task(id: store.authState) {
            showReloadHint = false
            showImportOverride = false
            if case .loading = store.authState {
                try? await Task.sleep(for: .seconds(6))
                if !Task.isCancelled, case .loading = store.authState {
                    withAnimation(.easeInOut(duration: 0.25)) {
                        showReloadHint = true
                    }
                }
            }
        }
    }

    // MARK: - Top Glowing Messenger Squircle Badge

    private var headerBadge: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            accent.opacity(0.95),
                            Color.indigo.opacity(0.92),
                            Color(red: 0.85, green: 0.26, blue: 0.65).opacity(0.88)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .frame(width: 56, height: 56)
                .overlay {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(
                            LinearGradient(
                                colors: [Color.white.opacity(0.65), Color.white.opacity(0.10)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 1
                        )
                }
                .shadow(color: accent.opacity(0.40), radius: 14, y: 6)

            Image(systemName: badgeIconName)
                .font(.system(size: 25, weight: .semibold))
                .foregroundStyle(.white)
        }
    }

    private var badgeIconName: String {
        if case .needsAuth(let prompt) = store.authState {
            switch prompt.stage {
            case "e2eePin": return "lock.shield.fill"
            case "twoFactor": return "checkmark.shield.fill"
            case "continueAs": return "person.crop.circle.fill"
            case "error": return "exclamationmark.triangle.fill"
            default: return "bubble.left.and.bubble.right.fill"
            }
        }
        return "bubble.left.and.bubble.right.fill"
    }

    // MARK: - Stage Router

    @ViewBuilder
    private var contentForAuthState: some View {
        switch store.authState {
        case .loading:
            loadingView(title: "Connecting to Messenger", message: "Starting secure native session…")

        case .needsAuth(let prompt):
            switch prompt.stage {
            case "loading":
                loadingView(
                    title: prompt.title.isEmpty ? "Connecting to Messenger" : prompt.title,
                    message: prompt.message.isEmpty ? "Preparing your encrypted conversations…" : prompt.message
                )
            case "continueAs":
                continueAsView(prompt: prompt)
            case "twoFactor":
                twoFactorView(prompt: prompt)
            case "e2eePin":
                e2eePinView(prompt: prompt)
            case "error":
                if showImportOverride {
                    loginFormView(prompt: prompt)
                } else {
                    errorView(prompt: prompt)
                }
            default:
                loginFormView(prompt: prompt)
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
                    .font(.system(size: 20, weight: .bold, design: .rounded))
                Text(message)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            ProgressView()
                .controlSize(.regular)
                .padding(.vertical, 6)

            if showReloadHint {
                Button {
                    showReloadHint = false
                    store.engine.reload()
                } label: {
                    Label("Reload Engine", systemImage: "arrow.clockwise")
                }
                .buttonStyle(LiquidGlassSecondaryButtonStyle())
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
    }

    // MARK: - Login Form View

    private func loginFormView(prompt: AuthPromptInfo) -> some View {
        VStack(spacing: 16) {
            VStack(spacing: 5) {
                Text(authMode == .importSession
                     ? "Import Messenger Session"
                     : (prompt.title.isEmpty ? "Sign in to Messenger" : prompt.title))
                    .font(.system(size: 21, weight: .bold, design: .rounded))
                Text(authMode == .importSession
                     ? "Connect using your browser session cookies."
                     : (prompt.message.isEmpty ? "Use your Facebook or Messenger account." : prompt.message))
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            authModeSwitcher

            if authMode == .signIn {
                signInFieldsView(prompt: prompt)
            } else {
                importSessionView
            }
        }
        .onAppear {
            if authMode == .signIn && email.isEmpty {
                focusedField = .email
            }
        }
    }

    private var authModeSwitcher: some View {
        HStack(spacing: 4) {
            ForEach(AuthMode.allCases) { mode in
                let isSelected = authMode == mode
                Button {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                        authMode = mode
                        cookieValidationError = nil
                    }
                } label: {
                    Text(mode.rawValue)
                        .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? .primary : .secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .background {
                            if isSelected {
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(.regularMaterial)
                                    .overlay {
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .strokeBorder(Color.white.opacity(0.38), lineWidth: 0.8)
                                    }
                                    .shadow(color: Color.black.opacity(0.08), radius: 4, y: 2)
                            }
                        }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(Color.white.opacity(0.20), lineWidth: 0.8)
        }
    }

    private func signInFieldsView(prompt: AuthPromptInfo) -> some View {
        VStack(spacing: 14) {
            if let error = prompt.errorMessage, !error.isEmpty {
                errorBanner(error)
            }

            VStack(spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "envelope.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .frame(width: 18)
                    TextField("Email address or phone number", text: $email)
                        .textFieldStyle(.plain)
                        .font(.system(size: 13.5))
                        .focused($focusedField, equals: .email)
                        .onSubmit {
                            focusedField = .password
                        }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .liquidGlassInputContainer(cornerRadius: 14, isFocused: focusedField == .email, accent: accent)

                HStack(spacing: 8) {
                    Image(systemName: "key.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .frame(width: 18)
                    Group {
                        if showPassword {
                            TextField("Password", text: $password)
                        } else {
                            SecureField("Password", text: $password)
                        }
                    }
                    .textFieldStyle(.plain)
                    .font(.system(size: 13.5))
                    .focused($focusedField, equals: .password)
                    .onSubmit {
                        submitLoginIfValid()
                    }

                    Button {
                        showPassword.toggle()
                    } label: {
                        Image(systemName: showPassword ? "eye.slash.fill" : "eye.fill")
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help(showPassword ? "Hide password" : "Show password")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .liquidGlassInputContainer(cornerRadius: 14, isFocused: focusedField == .password, accent: accent)
            }

            Button {
                submitLoginIfValid()
            } label: {
                HStack(spacing: 8) {
                    if store.isSubmittingAuth {
                        ProgressView()
                            .controlSize(.small)
                            .tint(.white)
                    }
                    Text(store.isSubmittingAuth ? "Signing In…" : "Sign In")
                }
            }
            .buttonStyle(LiquidGlassPrimaryButtonStyle(accent: accent))
            .disabled(store.isSubmittingAuth || email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || password.isEmpty)
            .opacity((store.isSubmittingAuth || email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || password.isEmpty) ? 0.65 : 1.0)

            Button {
                store.useFacebookFirstPartyLogin()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.up.right.square")
                        .font(.system(size: 11.5))
                    Text("Try Facebook First-Party Login")
                        .font(.system(size: 12, weight: .medium))
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(.ultraThinMaterial, in: Capsule())
                .overlay {
                    Capsule()
                        .strokeBorder(Color.white.opacity(0.20), lineWidth: 0.7)
                }
            }
            .buttonStyle(.plain)
            .disabled(store.isSubmittingAuth)
        }
    }

    private var importSessionView: some View {
        VStack(spacing: 12) {
            browserAutoImportSection

            VStack(alignment: .leading, spacing: 5) {
                Text("Or paste manually:")
                    .font(.system(size: 11.5, weight: .semibold))
                Text("1. Open messenger.com in Chrome or Safari and sign in.")
                Text("2. DevTools → Application > Cookies (or Cookie-Editor) → copy c_user & xs.")
            }
            .font(.system(size: 11.5))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.8)
            }

            HStack(spacing: 8) {
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        useRawCookieInput = false
                        cookieValidationError = nil
                    }
                } label: {
                    Text("c_user + xs")
                        .font(.system(size: 11.5, weight: useRawCookieInput ? .medium : .semibold))
                        .foregroundStyle(useRawCookieInput ? .secondary : .primary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(
                            useRawCookieInput ? AnyShapeStyle(.clear) : AnyShapeStyle(.thinMaterial),
                            in: Capsule()
                        )
                }
                .buttonStyle(.plain)

                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        useRawCookieInput = true
                        cookieValidationError = nil
                    }
                } label: {
                    Text("Raw Cookie / JSON")
                        .font(.system(size: 11.5, weight: useRawCookieInput ? .semibold : .medium))
                        .foregroundStyle(useRawCookieInput ? .primary : .secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(
                            useRawCookieInput ? AnyShapeStyle(.thinMaterial) : AnyShapeStyle(.clear),
                            in: Capsule()
                        )
                }
                .buttonStyle(.plain)

                Spacer()

                Button {
                    pasteCookiesFromClipboard()
                } label: {
                    Label("Paste from Clipboard", systemImage: "doc.on.clipboard")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(accent)
                }
                .buttonStyle(.plain)
            }

            if let cookieValidationError, !cookieValidationError.isEmpty {
                errorBanner(cookieValidationError)
            }

            if useRawCookieInput {
                ZStack(alignment: .topLeading) {
                    if rawCookieInput.isEmpty {
                        Text("Paste Cookie header (c_user=...; xs=...) or JSON array [{\"name\":\"c_user\",...}]")
                            .font(.system(size: 12))
                            .foregroundStyle(.tertiary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 10)
                            .allowsHitTesting(false)
                    }
                    TextEditor(text: $rawCookieInput)
                        .font(.system(size: 12, design: .monospaced))
                        .scrollContentBackground(.hidden)
                        .focused($focusedField, equals: .rawCookie)
                        .padding(6)
                }
                .frame(height: 86)
                .liquidGlassInputContainer(cornerRadius: 14, isFocused: focusedField == .rawCookie, accent: accent)
            } else {
                VStack(spacing: 10) {
                    HStack(spacing: 8) {
                        Image(systemName: "person.text.rectangle.fill")
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                            .frame(width: 18)
                        TextField("c_user", text: $cUserInput)
                            .textFieldStyle(.plain)
                            .font(.system(size: 13, design: .monospaced))
                            .focused($focusedField, equals: .cUser)
                            .onSubmit {
                                focusedField = .xs
                            }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .liquidGlassInputContainer(cornerRadius: 14, isFocused: focusedField == .cUser, accent: accent)

                    HStack(spacing: 8) {
                        Image(systemName: "lock.rectangle.fill")
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                            .frame(width: 18)
                        SecureField("xs", text: $xsInput)
                            .textFieldStyle(.plain)
                            .font(.system(size: 13, design: .monospaced))
                            .focused($focusedField, equals: .xs)
                            .onSubmit {
                                submitImportedSession()
                            }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .liquidGlassInputContainer(cornerRadius: 14, isFocused: focusedField == .xs, accent: accent)
                }
            }

            Button {
                submitImportedSession()
            } label: {
                HStack(spacing: 8) {
                    if store.isSubmittingAuth {
                        ProgressView()
                            .controlSize(.small)
                            .tint(.white)
                    }
                    Text(store.isSubmittingAuth ? "Connecting Session…" : "Connect Session")
                }
            }
            .buttonStyle(LiquidGlassPrimaryButtonStyle(accent: accent))
            .disabled(store.isSubmittingAuth)
        }
    }

    private func pasteCookiesFromClipboard() {
        guard let pasted = NSPasteboard.general.string(forType: .string)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !pasted.isEmpty else {
            cookieValidationError = "Clipboard does not contain text."
            return
        }
        cookieValidationError = nil
        let parsed = MessengerWebEngine.parseSessionCookies(from: pasted)
        if !parsed.isEmpty {
            useRawCookieInput = true
            rawCookieInput = pasted
            if let user = parsed.first(where: { $0.name == "c_user" })?.value {
                cUserInput = user
            }
            if let xs = parsed.first(where: { $0.name == "xs" })?.value {
                xsInput = xs
            }
        } else if useRawCookieInput {
            rawCookieInput = pasted
        } else if cUserInput.isEmpty {
            cUserInput = pasted
        } else {
            xsInput = pasted
        }
    }

    private func submitImportedSession() {
        guard !store.isSubmittingAuth else { return }
        let ok: Bool
        if useRawCookieInput {
            ok = store.importSessionCookies(rawInput: rawCookieInput)
        } else {
            ok = store.importSessionCookies(cUser: cUserInput, xs: xsInput)
        }
        if ok {
            cookieValidationError = nil
        } else {
            cookieValidationError = "Both c_user and xs cookies are required."
        }
    }

    private func submitLoginIfValid() {
        guard !store.isSubmittingAuth,
              !email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !password.isEmpty else { return }
        store.submitLogin(email: email, password: password)
    }

    // MARK: - Continue As Saved Account View

    private func continueAsView(prompt: AuthPromptInfo) -> some View {
        let accountName = prompt.continueAsName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName = (accountName?.isEmpty == false) ? accountName! : "Saved Account"

        return VStack(spacing: 16) {
            VStack(spacing: 6) {
                Text(prompt.title.isEmpty ? "Welcome Back" : prompt.title)
                    .font(.system(size: 21, weight: .bold, design: .rounded))
                Text(prompt.message.isEmpty ? "Continue with your saved Messenger session." : prompt.message)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            if let error = prompt.errorMessage, !error.isEmpty {
                errorBanner(error)
            }

            VStack(spacing: 10) {
                Button {
                    store.continueSavedAccount()
                } label: {
                    HStack(spacing: 8) {
                        if store.isSubmittingAuth {
                            ProgressView()
                                .controlSize(.small)
                                .tint(.white)
                        }
                        Text(store.isSubmittingAuth ? "Continuing…" : "Continue as \(displayName)")
                    }
                }
                .buttonStyle(LiquidGlassPrimaryButtonStyle(accent: accent))
                .disabled(store.isSubmittingAuth)

                Button("Switch Account") {
                    store.switchAccount()
                }
                .buttonStyle(LiquidGlassSecondaryButtonStyle())
                .disabled(store.isSubmittingAuth)
            }
        }
    }

    // MARK: - Two-Factor Authentication View

    private func twoFactorView(prompt: AuthPromptInfo) -> some View {
        let showCodeInput = prompt.requiresCodeInput || manualCodeEntry

        return VStack(spacing: 16) {
            VStack(spacing: 6) {
                Text(prompt.title.isEmpty ? "Two-Factor Verification" : prompt.title)
                    .font(.system(size: 20, weight: .bold, design: .rounded))
                Text(prompt.message.isEmpty ? "Approve this login on another device or enter your 6-digit security code." : prompt.message)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            if let error = prompt.errorMessage, !error.isEmpty {
                errorBanner(error)
            }

            if showCodeInput {
                TextField("000000", text: $twoFactorCode)
                    .textFieldStyle(.plain)
                    .font(.system(size: 22, weight: .semibold, design: .monospaced))
                    .multilineTextAlignment(.center)
                    .focused($focusedField, equals: .twoFactor)
                    .onSubmit {
                        submitTwoFactorIfValid()
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .liquidGlassInputContainer(cornerRadius: 14, isFocused: focusedField == .twoFactor, accent: accent)

                Button {
                    submitTwoFactorIfValid()
                } label: {
                    HStack(spacing: 8) {
                        if store.isSubmittingAuth {
                            ProgressView()
                                .controlSize(.small)
                                .tint(.white)
                        }
                        Text(store.isSubmittingAuth ? "Verifying…" : "Verify")
                    }
                }
                .buttonStyle(LiquidGlassPrimaryButtonStyle(accent: accent))
                .disabled(store.isSubmittingAuth || twoFactorCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } else {
                HStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Waiting for approval on your device…")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 6)
            }

            HStack(spacing: 10) {
                Button {
                    store.engine.forceSync()
                } label: {
                    Label("Check Status", systemImage: "arrow.clockwise")
                }
                .buttonStyle(LiquidGlassSecondaryButtonStyle())

                if !prompt.requiresCodeInput {
                    Button(manualCodeEntry ? "Wait for Device" : "Enter Code") {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            manualCodeEntry.toggle()
                        }
                    }
                    .buttonStyle(LiquidGlassSecondaryButtonStyle())
                }
            }

            Button("Cancel / Back to Messenger") {
                store.returnToMessengerHome()
            }
            .buttonStyle(.plain)
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(.secondary)
            .disabled(store.isSubmittingAuth)
        }
        .onAppear {
            if showCodeInput {
                focusedField = .twoFactor
            }
        }
    }

    private func submitTwoFactorIfValid() {
        let trimmed = twoFactorCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !store.isSubmittingAuth, !trimmed.isEmpty else { return }
        store.submitTwoFactorCode(trimmed)
    }

    // MARK: - E2EE PIN View

    private func e2eePinView(prompt: AuthPromptInfo) -> some View {
        let digits = Array(e2eePin.prefix(6))

        return VStack(spacing: 16) {
            VStack(spacing: 6) {
                Text(prompt.title.isEmpty ? "Unlock Encrypted Chats" : prompt.title)
                    .font(.system(size: 20, weight: .bold, design: .rounded))
                Text(prompt.message.isEmpty ? "Enter your 6-digit Messenger PIN to restore end-to-end encrypted history." : prompt.message)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            if let error = prompt.errorMessage, !error.isEmpty {
                errorBanner(error)
            }

            // Squircle 6-digit PIN visual indicator
            HStack(spacing: 8) {
                ForEach(0..<6, id: \.self) { idx in
                    ZStack {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(.thinMaterial)
                            .overlay {
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .strokeBorder(
                                        idx < digits.count ? accent.opacity(0.75) : Color.white.opacity(0.22),
                                        lineWidth: idx < digits.count ? 1.3 : 0.8
                                    )
                            }
                            .frame(width: 44, height: 48)

                        if idx < digits.count {
                            Circle()
                                .fill(Color.primary)
                                .frame(width: 10, height: 10)
                        }
                    }
                }
            }

            SecureField("6-digit PIN", text: $e2eePin)
                .textFieldStyle(.plain)
                .font(.system(size: 16, weight: .semibold, design: .monospaced))
                .multilineTextAlignment(.center)
                .focused($focusedField, equals: .e2eePin)
                .onChange(of: e2eePin) { _, newValue in
                    let filtered = newValue.filter(\.isNumber)
                    if filtered != newValue || filtered.count > 6 {
                        e2eePin = String(filtered.prefix(6))
                    }
                }
                .onSubmit {
                    submitE2EEPinIfValid()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .liquidGlassInputContainer(cornerRadius: 14, isFocused: focusedField == .e2eePin, accent: accent)

            Button {
                submitE2EEPinIfValid()
            } label: {
                HStack(spacing: 8) {
                    if store.isSubmittingAuth {
                        ProgressView()
                            .controlSize(.small)
                            .tint(.white)
                    }
                    Text(store.isSubmittingAuth ? "Unlocking…" : "Unlock Encrypted Chats")
                }
            }
            .buttonStyle(LiquidGlassPrimaryButtonStyle(accent: accent))
            .disabled(store.isSubmittingAuth || e2eePin.count < 6)
            .opacity((store.isSubmittingAuth || e2eePin.count < 6) ? 0.65 : 1.0)
        }
        .onAppear {
            focusedField = .e2eePin
        }
    }

    private func submitE2EEPinIfValid() {
        let trimmed = e2eePin.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !store.isSubmittingAuth, !trimmed.isEmpty else { return }
        store.submitE2EEPin(trimmed)
    }

    private var browserAutoImportSection: some View {
        VStack(spacing: 8) {
            Button {
                cookieValidationError = nil
                store.runBrowserCookieGrabber(mode: "--from-browser")
            } label: {
                Label("Auto-Import from Browser", systemImage: "safari.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(LiquidGlassSecondaryButtonStyle())
            .disabled(store.isGrabbingBrowserCookies || store.isSubmittingAuth)

            Button {
                cookieValidationError = nil
                store.runBrowserCookieGrabber(mode: "--login")
            } label: {
                Label("Open Web Login & Auto-Capture", systemImage: "globe.badge.chevron.backward")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(LiquidGlassSecondaryButtonStyle())
            .disabled(store.isGrabbingBrowserCookies || store.isSubmittingAuth)

            if store.isGrabbingBrowserCookies {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text(store.browserGrabStatusMessage ?? "Reading browser cookies…")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 2)
            }

            if let grabError = store.browserGrabErrorMessage, !grabError.isEmpty {
                errorBanner(grabError)
            }
        }
    }

    // MARK: - Error Recovery View

    private func errorView(prompt: AuthPromptInfo) -> some View {
        let explanation = (prompt.errorMessage?.isEmpty == false)
            ? prompt.errorMessage!
            : "The login or verification redirect expired. Return to Messenger to sign in again."

        return VStack(spacing: 16) {
            VStack(spacing: 6) {
                Text(prompt.title.isEmpty ? "Content Unavailable" : prompt.title)
                    .font(.system(size: 20, weight: .bold, design: .rounded))
                    .multilineTextAlignment(.center)
                Text(prompt.message.isEmpty ? "This content isn't available right now." : prompt.message)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            HStack(spacing: 8) {
                Image(systemName: "info.circle.fill")
                    .foregroundStyle(.secondary)
                    .font(.system(size: 13))
                Text(explanation)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.8)
            }

            Button {
                store.useFacebookFirstPartyLogin()
            } label: {
                HStack(spacing: 8) {
                    if store.isSubmittingAuth {
                        ProgressView()
                            .controlSize(.small)
                            .tint(.white)
                    }
                    Text(store.isSubmittingAuth ? "Connecting…" : "Try Facebook First-Party Login")
                }
            }
            .buttonStyle(LiquidGlassPrimaryButtonStyle(accent: accent))
            .disabled(store.isSubmittingAuth)

            Button("Import Session Cookies") {
                withAnimation(.easeInOut(duration: 0.2)) {
                    authMode = .importSession
                    showImportOverride = true
                    cookieValidationError = nil
                }
            }
            .buttonStyle(LiquidGlassSecondaryButtonStyle())
            .disabled(store.isSubmittingAuth)

            browserAutoImportSection

            HStack(spacing: 10) {
                Button("Return to Messenger") {
                    store.returnToMessengerHome()
                }
                .buttonStyle(LiquidGlassSecondaryButtonStyle())
                .disabled(store.isSubmittingAuth)

                Button("Reset Session") {
                    store.engine.clearSessionData()
                }
                .buttonStyle(LiquidGlassSecondaryButtonStyle())
                .disabled(store.isSubmittingAuth)
            }
        }
    }

    // MARK: - Error Banner

    private func errorBanner(_ message: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
                .font(.system(size: 13))
            Text(message)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.primary)
                .multilineTextAlignment(.leading)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(Color.red.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.red.opacity(0.35), lineWidth: 0.8)
        }
    }
}
