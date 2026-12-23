import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class ZaloAdapter: MessagingProvider {
    let id = MessagingProviderID.zalo
    let store = ZaloStore()
    var session: any MessagingSession { store }
    var capabilities: MessagingCapabilities { .outboxResolution }
    var accountID: MessagingAccountID? {
        store.account.map { MessagingAccountID(provider: id, value: $0) }
    }
    func start() async { await store.start() }
    func stop() { store.stop() }
    func authenticationView() -> AnyView { AnyView(ZaloConnectView(store: store)) }
    func restoreView() -> AnyView { AnyView(EmptyView()) }
    func settingsView(onRestore: @escaping @MainActor () -> Void) -> AnyView? {
        AnyView(ZaloEngineSettingsView(store: store))
    }
}

private struct ZaloEngineSettingsView: View {
    @Bindable var store: ZaloStore
    @State private var backupStatus: String?
    @State private var backupKey = ""
    @State private var pendingBackupURL: URL?
    @State private var showKeyPrompt = false
    @State private var isImportingBackup = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            SettingsCard(title: "Zalo") {
                SettingsRow(
                    title: "Account",
                    subtitle: store.profile?.name ?? store.account ?? "Connected"
                ) {
                    SettingsMetricBadge(value: store.threads.count > 0 ? "\(store.threads.count) chats" : "Active")
                }

                SettingsRowDivider()

                ZaloPhoneSyncControls(store: store)

                SettingsRowDivider()

                SettingsRow(
                    title: "Zalo PC Backup (.zl.zip)",
                    subtitle: backupStatus ?? "Import exported history from Zalo PC."
                ) {
                    SettingsActionPill(title: isImportingBackup ? "Importing…" : "Import backup…") {
                        pickBackupFile()
                    }
                    .disabled(isImportingBackup || store.api == nil)
                }

                SettingsRowDivider()

                SettingsRow(title: "Account Session") {
                    SettingsDestructivePill(title: "Sign out of Zalo") {
                        store.signOut()
                    }
                }
            }
        }
        .alert("Backup decryption key", isPresented: $showKeyPrompt) {
            TextField("Account UIN:dkey or export key", text: $backupKey)
            Button("Cancel", role: .cancel) {
                pendingBackupURL = nil
                backupKey = ""
            }
            Button("Import") {
                guard let url = pendingBackupURL else { return }
                let key = backupKey.trimmingCharacters(in: .whitespacesAndNewlines)
                pendingBackupURL = nil
                backupKey = ""
                Task { await runBackupImport(url: url, key: key) }
            }
        } message: {
            Text("Enter the export key for this Zalo PC backup file.")
        }
    }

    private func pickBackupFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "zip") ?? .archive]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Select"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await runBackupImport(url: url, key: "") }
    }

    private func runBackupImport(url: URL, key: String) async {
        guard let api = store.api else {
            backupStatus = "Zalo backend unavailable."
            return
        }
        isImportingBackup = true
        backupStatus = key.isEmpty ? "Auto-detecting key & importing \(url.lastPathComponent)…" : "Importing \(url.lastPathComponent)…"
        defer { isImportingBackup = false }
        do {
            let res = try await api.importBackup(path: url.path, key: key)
            backupStatus = "Imported \(res.imported) messages (skipped \(res.skipped))."
            await store.refreshInbox()
        } catch BackendTransportError.httpFailure(let status, _) where status == 422 && key.isEmpty {
            pendingBackupURL = url
            showKeyPrompt = true
            backupStatus = "Auto-detect failed. Please enter the backup key."
        } catch {
            backupStatus = "Import failed: \(error.localizedDescription)"
        }
    }
}

extension ZaloStore {
    func signInQR() async throws {
        await logoutTask?.value
        guard let api else { throw BackendAPIError.notReady }
        qrStatus = "starting"; qrImage = ""
        try await api.startQR()
        do {
            for _ in 0..<190 {
                try Task.checkCancellation()
                let login = try await api.status()
                qrStatus = login.state
                qrImage = login.image
                if login.state == "connected", !login.userID.isEmpty {
                    qrImage = ""
                    await activate(login)
                    return
                }
                if login.state == "failed" || login.state == "expired" { throw ZaloError.loginFailed }
                try await Task.sleep(for: .seconds(1))
            }
            throw ZaloError.loginFailed
        } catch {
            let _: BackendMutationResult? = try? await api.client.request("POST", path: "/v1/login/cancel", body: Data("{}".utf8))
            qrImage = ""; qrStatus = ""
            throw error
        }
    }
}
