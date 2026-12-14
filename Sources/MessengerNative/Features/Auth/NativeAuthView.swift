import SwiftUI

struct NativeAuthView: View {
    @Bindable var store: MessengerStore
    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled
    @Environment(\.colorScheme) private var colorScheme

    @State private var showImportOverride: Bool = false
    @State private var cUserInput: String = ""
    @State private var xsInput: String = ""
    @State private var cookieValidationError: String?
    @State private var toastMessage: String?
    @State private var showAdvanced: Bool = false
    @State private var twoFactorCode: String = ""
    @State private var manualCodeEntry: Bool = false
    @State private var e2eePin: String = ""
    @State private var showReloadHint: Bool = false

    @FocusState private var focusedField: AuthField?

    private enum AuthField: Hashable {
        case cUser
        case xs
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
            showReloadHint = false
            showImportOverride = false
            if case .needsAuth(let prompt) = store.authState,
               let error = prompt.errorMessage,
               !error.isEmpty {
                presentToast(error)
            }
            if case .loading = store.authState {
                try? await Task.sleep(for: .seconds(6))
                if !Task.isCancelled, case .loading = store.authState {
                    withAnimation(.easeInOut(duration: 0.25)) {
                        showReloadHint = true
                    }
                }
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
                    loginFormView()
                } else {
                    errorView(prompt: prompt)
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

            if showReloadHint {
                Button {
                    showReloadHint = false
                    store.engine.reload()
                } label: {
                    Label { Text("Reload Engine") } icon: { SolarIcon(name: .refresh, size: 14) }
                }
                .buttonStyle(LiquidGlassSecondaryButtonStyle())
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
    }

    // MARK: - Login Form View

    private var messengerBlue: Color { Color(red: 0.06, green: 0.53, blue: 0.99) }
    private var messengerPurple: Color { Color(red: 0.60, green: 0.24, blue: 0.96) }

    private func loginFormView() -> some View {
        VStack(spacing: 22) {
            if let logo = WebResourceLoader.loadImage(named: "messenger-logo", ext: "png") {
                Image(nsImage: logo)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 88, height: 88)
                    .accessibilityLabel("Messenger")
            }

            Text("Messenger Sign-in")
                .font(.googleSans(size: 23, weight: .bold))

            VStack(spacing: 12) {
                Button {
                    cookieValidationError = nil
                    store.runBrowserCookieGrabber(mode: "--from-browser")
                } label: {
                    loginMethodLabel("Auto-Import from Browser", isBusy: store.isGrabbingBrowserCookies)
                }
                .buttonStyle(MessengerLoginButtonStyle(tint: messengerBlue))
                .disabled(store.isGrabbingBrowserCookies || store.isSubmittingAuth)

                Button {
                    cookieValidationError = nil
                    store.runBrowserCookieGrabber(mode: "--login")
                } label: {
                    loginMethodLabel("Open Web Login & Auto-Capture", isBusy: store.isGrabbingBrowserCookies)
                }
                .buttonStyle(MessengerLoginButtonStyle(tint: messengerPurple))
                .disabled(store.isGrabbingBrowserCookies || store.isSubmittingAuth)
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
                Text("Copy c_user and xs from DevTools → Application → Cookies.")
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
                        .onSubmit { submitImportedSession() }
                }
                .padding(.horizontal, 12)
                .liquidGlassSingleLineInput(cornerRadius: 14, isFocused: focusedField == .xs, accent: messengerBlue)
            }

            Button {
                submitImportedSession()
            } label: {
                loginMethodLabel("Sign In", isBusy: store.isSubmittingAuth)
            }
            .buttonStyle(MessengerLoginButtonStyle(tint: messengerBlue))
            .disabled(store.isSubmittingAuth || cUserInput.isEmpty || xsInput.isEmpty)
        }
    }

    private func submitImportedSession() {
        guard !store.isSubmittingAuth else { return }
        let ok = store.importSessionCookies(cUser: cUserInput, xs: xsInput)
        if ok {
            cookieValidationError = nil
        } else {
            cookieValidationError = "Both c_user and xs cookies are required."
        }
    }

    // MARK: - Continue As Saved Account View

    private func continueAsView(prompt: AuthPromptInfo) -> some View {
        let accountName = prompt.continueAsName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName = (accountName?.isEmpty == false) ? accountName! : "Saved Account"

        return VStack(spacing: 16) {
            VStack(spacing: 6) {
                Text(prompt.title.isEmpty ? "Welcome Back" : prompt.title)
                    .font(.googleSans(size: 21, weight: .bold))
                Text(prompt.message.isEmpty ? "Continue with your saved Messenger session." : prompt.message)
                    .font(.googleSans(size: 13, weight: .regular))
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
                    .font(.googleSans(size: 20, weight: .bold))
                Text(prompt.message.isEmpty ? "Approve this login on another device or enter your 6-digit security code." : prompt.message)
                    .font(.googleSans(size: 13, weight: .regular))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            if let error = prompt.errorMessage, !error.isEmpty {
                errorBanner(error)
            }

            if showCodeInput {
                TextField("000000", text: $twoFactorCode)
                    .textFieldStyle(.plain)
                    .font(.googleSans(size: 12, weight: .semibold))
                    .multilineTextAlignment(.center)
                    .focused($focusedField, equals: .twoFactor)
                    .onSubmit {
                        submitTwoFactorIfValid()
                    }
                    .padding(.horizontal, 14)
                    .liquidGlassSingleLineInput(cornerRadius: 14, isFocused: focusedField == .twoFactor, accent: accent)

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
                        .font(.googleSans(size: 12.5, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 6)
            }

            HStack(spacing: 10) {
                Button {
                    store.engine.forceSync()
                } label: {
                    Label { Text("Check Status") } icon: { SolarIcon(name: .refresh, size: 14) }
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
            .font(.googleSans(size: 12.5, weight: .medium))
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
                    .font(.googleSans(size: 20, weight: .bold))
                Text(prompt.message.isEmpty ? "Enter your 6-digit Messenger PIN to restore end-to-end encrypted history." : prompt.message)
                    .font(.googleSans(size: 13, weight: .regular))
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
                            .fill(liquidGlassEnabled ? AnyShapeStyle(.thinMaterial) : AnyShapeStyle(MessengerSolidPalette.input(for: colorScheme)))
                            .overlay {
                                if liquidGlassEnabled {
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .strokeBorder(
                                            idx < digits.count ? accent.opacity(0.75) : Color.white.opacity(0.22),
                                            lineWidth: idx < digits.count ? 1.3 : 0.8
                                        )
                                }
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
                .font(.googleSans(size: 12, weight: .semibold))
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
                .liquidGlassSingleLineInput(cornerRadius: 14, isFocused: focusedField == .e2eePin, accent: accent)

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
                loginMethodLabel("Auto-Import from Browser", isBusy: store.isGrabbingBrowserCookies)
            }
            .buttonStyle(MessengerLoginButtonStyle(tint: messengerBlue))
            .disabled(store.isGrabbingBrowserCookies || store.isSubmittingAuth)

            Button {
                cookieValidationError = nil
                store.runBrowserCookieGrabber(mode: "--login")
            } label: {
                loginMethodLabel("Open Web Login & Auto-Capture", isBusy: store.isGrabbingBrowserCookies)
            }
            .buttonStyle(MessengerLoginButtonStyle(tint: messengerPurple))
            .disabled(store.isGrabbingBrowserCookies || store.isSubmittingAuth)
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
                    .font(.googleSans(size: 20, weight: .bold))
                    .multilineTextAlignment(.center)
                Text(prompt.message.isEmpty ? "This content isn't available right now." : prompt.message)
                    .font(.googleSans(size: 13, weight: .regular))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            HStack(spacing: 8) {
                SolarIcon(name: .infoCircle, size: 13)
                    .foregroundStyle(.secondary)
                Text(explanation)
                    .font(.googleSans(size: 12.5, weight: .regular))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(liquidGlassEnabled ? AnyShapeStyle(.thinMaterial) : AnyShapeStyle(Color(nsColor: .controlBackgroundColor)), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay {
                if liquidGlassEnabled {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.8)
                }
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
