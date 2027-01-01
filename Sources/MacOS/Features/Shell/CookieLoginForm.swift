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
    @State private var isImporting = false
    @State private var importStatus: DefaultBrowserCookieImportService.ImportStatus?
    @State private var importError: String?
    @State private var importErrorKind: DefaultBrowserCookieImportService.ImportError?
    @State private var importTask: Task<Void, Never>?
    @FocusState private var focusedField: String?

    private var l: L10n { L10n(language: language) }
    private var busy: Bool { draft.status == .submitting }
    private var controlsDisabled: Bool { isImporting || busy }

    private func style(secondary: Bool) -> ConnectButtonStyle {
        ConnectButtonStyle(tint: tint, isSecondary: secondary, solidSecondaryFill: Color.primary.opacity(0.12))
    }

    private var columnWidth: CGFloat { 264 }
    private var columnSpacing: CGFloat { 16 }
    private var formInnerWidth: CGFloat { columnWidth * 2 + columnSpacing }

    var body: some View {
        VStack(spacing: 16) {
            logo().accessibilityHidden(true)
            Text(l.auth.welcomeTitle(provider.title))
                .font(.googleSans(size: 23, weight: .bold))

            ConnectHelpPanel(lines: [
                l.auth.cookieStepOpen(site),
                l.auth.cookieStepDevTools
            ])
            .frame(maxWidth: formInnerWidth)

            Button {
                startBrowserImport()
            } label: {
                HStack(spacing: 8) {
                    if isImporting { ProgressView().controlSize(.small) }
                    Text(importButtonTitle)
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(style(secondary: true))
            .disabled(controlsDisabled)
            .opacity(controlsDisabled ? 0.62 : 1)
            .frame(maxWidth: 360)

            HStack(alignment: .top, spacing: columnSpacing) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(l.auth.required)
                        .font(.googleSans(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 4)
                    ForEach(requiredFieldNames, id: \.self) { name in
                        cookieInputRow(name)
                    }
                }
                .frame(width: columnWidth, alignment: .top)

                VStack(alignment: .leading, spacing: 8) {
                    Text(l.auth.optional)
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
                    Text(busy ? l.auth.signingIn : l.auth.signIn)
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(style(secondary: !draft.canSubmit && !busy))
            .disabled(!draft.canSubmit || isImporting)
            .opacity(draft.canSubmit || busy ? 1 : 0.62)
            .frame(maxWidth: 360)

            HStack(spacing: 6) {
                if draft.status == .ready && importError == nil && !isImporting {
                    SolarIcon(name: .checkCircle, size: 14).foregroundStyle(.green)
                }
                Text(message)
                    .font(.googleSans(size: 13, weight: .medium))
                    .multilineTextAlignment(.center)
            }
            .foregroundStyle(hasError ? Color.red : Color.secondary)
            .frame(minHeight: 24, alignment: .top)
            .accessibilityElement(children: .combine)

            if importErrorKind == .permissionDenied {
                Button(l.auth.cookieImportOpenSettings) {
                    DefaultBrowserCookieImportService.openFullDiskAccessSettings()
                }
                .buttonStyle(style(secondary: true))
                .frame(maxWidth: 260)
            }
        }
        .frame(width: formInnerWidth)
        .padding(.horizontal, 24)
        .padding(.vertical, 16)
        .onDisappear {
            importTask?.cancel()
            importTask = nil
            isImporting = false
            importStatus = nil
            importError = nil
            importErrorKind = nil
            draft.clear()
            values.removeAll()
            focusedField = nil
        }
    }

    private var importButtonTitle: String {
        guard isImporting else { return l.auth.cookieImportButton }
        return importStatus == .waiting ? l.auth.cookieImportWaiting : l.auth.cookieImportReading
    }

    private func startBrowserImport() {
        guard !controlsDisabled else { return }
        importTask?.cancel()
        focusedField = nil
        importError = nil
        importErrorKind = nil
        importStatus = .reading
        isImporting = true
        importTask = Task { @MainActor in
            do {
                let imported = try await DefaultBrowserCookieImportService.importCookies(
                    for: provider,
                    onStatus: { status in
                        importStatus = status
                    }
                )
                guard !Task.isCancelled else { return }
                values = imported
                draft.adopt(imported, for: provider)
                isImporting = false
                importStatus = nil
                importTask = nil
                if let task = draft.submit(login) {
                    await task.value
                    if draft.status == .rejected { values.removeAll() }
                }
            } catch is CancellationError {
                isImporting = false
                importStatus = nil
                importTask = nil
            } catch let error as DefaultBrowserCookieImportService.ImportError {
                guard !Task.isCancelled else { return }
                isImporting = false
                importStatus = nil
                importTask = nil
                importErrorKind = error
                switch error {
                case .permissionDenied:
                    importError = l.auth.cookieImportPermissionDenied
                case .keychainDenied:
                    importError = l.auth.cookieImportKeychainDenied
                default:
                    importError = error.localizedDescription.isEmpty
                        ? l.auth.cookieImportFailed
                        : error.localizedDescription
                }
            } catch {
                guard !Task.isCancelled else { return }
                isImporting = false
                importStatus = nil
                importTask = nil
                importErrorKind = nil
                importError = error.localizedDescription.isEmpty
                    ? l.auth.cookieImportFailed
                    : error.localizedDescription
            }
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
        if importError != nil { return true }
        if isImporting { return false }
        return switch draft.status {
        case .empty, .ready, .submitting: false
        default: true
        }
    }

    private var message: String {
        if let importError { return importError }
        if isImporting {
            return importStatus == .waiting ? l.auth.cookieImportWaiting : l.auth.cookieImportReading
        }
        return switch draft.status {
        case .empty:
            l.auth.cookieEmpty(provider.title)
        case .missingText:
            l.auth.cookieNoClipboard
        case .incomplete:
            l.auth.cookieIncomplete
        case .wrongPlatform:
            l.auth.cookieWrongPlatform(provider.title)
        case .ready:
            l.auth.cookieReady
        case .submitting:
            l.auth.cookieSubmitting(provider.title)
        case .rejected:
            l.auth.cookieRejected
        case .retry:
            l.auth.cookieRetry
        case .backendUnavailable:
            l.auth.cookieBackendUnavailable
        }
    }
}
