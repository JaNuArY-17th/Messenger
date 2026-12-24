import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class ZaloAdapter: MessagingProvider {
    let id = MessagingProviderID.zalo
    let store = ZaloStore()
    var session: any MessagingSession { store }
    var capabilities: MessagingCapabilities { .zalo }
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
    @AppStorage("zalo.accountBar.enabled") private var showAccountBar = false
    @AppStorage("zalo.floatingChat.enabled") private var showFloatingChat = false
    @State private var backupStatus: String?
    @State private var backupKey = ""
    @State private var pendingBackupURL: URL?
    @State private var showKeyPrompt = false
    @State private var startingBackup = false
    @State private var backupJobID: String?
    @State private var backupSourceURL: URL?
    @State private var cancelingBackup = false
    private var isImportingBackup: Bool { startingBackup || backupJobID != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            SettingsCard(title: "Zalo") {
                DisclosureGroup("Tài khoản Zalo") {
                    Toggle("Hiện thanh tài khoản trên danh sách hội thoại", isOn: $showAccountBar)
                    Toggle("Bong bóng chat nổi Zalo", isOn: $showFloatingChat)
                    DisclosureGroup("Thiết bị gọi Zalo") {
                        ZaloCallDeviceSettings().padding(.vertical, 8)
                    }
                    ForEach(store.accountSlots) { slot in
                        HStack {
                            Text(slot.name)
                            Spacer()
                            if slot.id == store.selectedAccountSlot {
                                Text("Đang dùng").foregroundStyle(.secondary)
                            } else {
                                Button("Chuyển") { Task { await store.switchAccountSlot(slot.id) } }
                            }
                        }
                    }
                    Button("Thêm tài khoản…") { Task { await store.switchAccountSlot() } }
                }
                SettingsRowDivider()
                SettingsRow(
                    title: "Account",
                    subtitle: store.profile?.name ?? store.account ?? "Connected"
                ) {
                    SettingsMetricBadge(value: store.threads.count > 0 ? "\(store.threads.count) chats" : "Active")
                }

                SettingsRowDivider()

                ZaloPhoneSyncControls(store: store)

                SettingsRowDivider()

                if let api = store.api {
                    DisclosureGroup("Dữ liệu Zalo") {
                        ZaloDataStorageView(api: api).padding(.top, 8)
                    }
                    SettingsRowDivider()
                    DisclosureGroup("Trợ lý AI Zalo") {
                        ZaloAssistantSettingsView(store: store, api: api).padding(.top, 8)
                    }
                    SettingsRowDivider()
                    DisclosureGroup("Tin nhắn nhanh trên máy") {
                        ZaloQuickReplySettings(api: api).padding(.top, 8)
                    }
                    SettingsRowDivider()
                    DisclosureGroup("Trả lời tự động Zalo") {
                        ZaloAutoReplySettings(api: api).padding(.top, 8)
                    }
                    SettingsRowDivider()
                    DisclosureGroup("Bộ nhãn dán riêng") {
                        ZaloCustomStickerSettings(api: api).padding(.top, 8)
                    }
                    SettingsRowDivider()
                    DisclosureGroup("Quyền riêng tư Zalo") {
                        ZaloPrivacySettingsView(api: api).padding(.top, 8)
                    }
                    SettingsRowDivider()
                    DisclosureGroup("Danh bạ và lời mời kết bạn") {
                        ZaloPhoneLookupAndRequestsView(api: api)
                            .padding(.top, 8)
                    }
                    SettingsRowDivider()
                    DisclosureGroup("Lời mời nhóm và danh sách chặn") {
                        ZaloDirectoryListsView(api: api).padding(.top, 8)
                    }
                    SettingsRowDivider()
                }

                DisclosureGroup("Bảng màu Zalo") {
                    ZaloThemeSettingsView(store: store).padding(.top, 8)
                }
                SettingsRowDivider()

                SettingsRow(
                    title: "Zalo PC Backup (.zl.zip)",
                    subtitle: backupStatus ?? "Import exported history from Zalo PC."
                ) {
                    if let id = backupJobID {
                        SettingsActionPill(title: cancelingBackup ? "Canceling…" : "Cancel import") {
                            Task { await cancelBackup(id) }
                        }
                        .disabled(cancelingBackup)
                    } else {
                        SettingsActionPill(title: startingBackup ? "Importing…" : "Import backup…") {
                            pickBackupFile()
                        }
                        .disabled(startingBackup || store.api == nil)
                    }
                }

                SettingsRowDivider()
                SettingsRow(title: "Nhập lịch sử Zalolite", subtitle: "SQLite, JSON, JSONL hoặc thư mục lịch sử") {
                    SettingsActionPill(title: "Chọn nguồn…") { pickLegacyHistory() }
                        .disabled(isImportingBackup || store.api == nil || store.account == nil)
                }
                SettingsRow(title: "Nhập thư mục Zalo PC", subtitle: "Cơ sở dữ liệu lịch sử Zalo PC") {
                    SettingsActionPill(title: "Chọn thư mục…") { pickLegacyHistory(pc: true) }
                        .disabled(isImportingBackup || store.api == nil || store.account == nil)
                }

                SettingsRowDivider()

                SettingsRow(title: "Account Session") {
                    SettingsDestructivePill(title: "Sign out of Zalo") {
                        store.signOut()
                    }
                }
            }
        }
        .buttonStyle(LiquidGlassCompactButtonStyle())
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
        .task(id: store.account) {
            backupJobID = nil
            backupSourceURL = nil
            cancelingBackup = false
            guard let api = store.api, !isImportingBackup,
                  let job = try? await api.backupImportStatus(),
                  !Task.isCancelled, store.account == api.client.accountID, !isImportingBackup else { return }
            cancelingBackup = job.state == "canceling"
            backupJobID = job.id
        }
        .task(id: backupJobID) {
            guard let id = backupJobID, let api = store.api else { return }
            await monitorBackup(id, api: api)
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

    private func pickLegacyHistory(pc: Bool = false) {
        guard let account = store.account else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = !pc
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = pc ? "Chọn thư mục dữ liệu Zalo PC hoặc thư mục Message." : "Chọn tệp hoặc thư mục lịch sử Zalolite."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let alert = NSAlert()
        alert.messageText = "Nhập vào tài khoản Zalo \(account)?"
        alert.informativeText = "Nguồn cũ có thể không chứa ID tài khoản. Hãy xác nhận lịch sử này thuộc tài khoản đang chọn. Tin đã có sẽ được giữ nguyên."
        let keyField = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        if pc {
            keyField.placeholderString = "Khóa lịch sử nếu khác khóa mặc định"
            alert.accessoryView = keyField
        }
        alert.addButton(withTitle: "Nhập")
        alert.addButton(withTitle: "Hủy")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let key = pc ? keyField.stringValue : ""
        keyField.stringValue = ""
        Task {
            guard let api = store.api, store.account == account else { return }
            startingBackup = true
            defer { startingBackup = false }
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            do {
                let job = try await api.importLegacyHistory(path: url.path, account: account, pc: pc, key: key)
                backupStatus = pc ? "Đang nhập lịch sử Zalo PC…" : "Đang nhập lịch sử Zalolite…"
                cancelingBackup = false
                backupJobID = job.id
            } catch { backupStatus = error.localizedDescription }
        }
    }

    private func runBackupImport(url: URL, key: String) async {
        guard let api = store.api else {
            backupStatus = "Zalo backend unavailable."
            return
        }
        startingBackup = true
        backupStatus = key.isEmpty ? "Auto-detecting key & importing \(url.lastPathComponent)…" : "Importing \(url.lastPathComponent)…"
        defer { startingBackup = false }
        do {
            let res = try await api.importBackup(path: url.path, key: key)
            backupSourceURL = url
            cancelingBackup = false
            backupJobID = res.id
        } catch {
            backupStatus = "Import failed: \(error.localizedDescription)"
        }
    }

    private func cancelBackup(_ id: String) async {
        guard let api = store.api else { return }
        do {
            _ = try await api.cancelBackupImport(id)
            cancelingBackup = true
            backupStatus = "Canceling import…"
        } catch {
            backupStatus = "Could not cancel import: \(error.localizedDescription)"
        }
    }

    private func monitorBackup(_ id: String, api: ZaloAPI) async {
        while !Task.isCancelled, backupJobID == id, store.account == api.client.accountID {
            do {
                let job = try await api.backupImportStatus(id)
                switch job.state {
                case "completed":
                    backupStatus = "Imported \(job.imported) messages (skipped \(job.skipped)), linked \(job.mediaLinked ?? 0) media files."
                case "key_required":
                    backupStatus = "Auto-detect failed. Please enter the backup key."
                    if let url = backupSourceURL {
                        pendingBackupURL = url
                        showKeyPrompt = true
                    }
                case "failed":
                    backupStatus = "Import failed after \(job.imported) messages: \(job.message ?? "Unknown error")"
                case "canceled":
                    backupStatus = "Import canceled. \(job.imported) messages imported before cancellation."
                default:
                    cancelingBackup = job.state == "canceling"
                    if let bytes = job.bytes, let total = job.total, total > 0 {
                        let percent = min(99, Int(Double(bytes) / Double(total) * 100))
                        backupStatus = "Importing… \(percent)%"
                    }
                    try await Task.sleep(for: .milliseconds(700))
                    continue
                }
                backupJobID = nil
                backupSourceURL = nil
                cancelingBackup = false
                await store.refreshInbox()
                return
            } catch BackendTransportError.httpFailure(let status, _) where status == 404 {
                backupStatus = "Import service no longer has this job. Check the conversation before retrying."
                backupJobID = nil
                backupSourceURL = nil
                cancelingBackup = false
                await store.refreshInbox()
                return
            } catch {
                if Task.isCancelled { return }
                backupStatus = "Waiting for the import service…"
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
            }
        }
        if !Task.isCancelled {
            backupJobID = nil
            backupSourceURL = nil
            cancelingBackup = false
        }
    }
}

extension ZaloStore {
    func signInQR() async throws {
        await logoutTask?.value
        guard let api else { throw BackendAPIError.notReady }
        qrStatus = "starting"; qrImage = ""
        try await api.startQR()
        try await waitForZaloLogin(api)
    }
    func signInPassword(phone: String, password: String, iso: String) async throws {
        await logoutTask?.value
        guard let api else { throw BackendAPIError.notReady }
        qrStatus = "password_pending"; qrImage = ""
        do {
            try await api.startPasswordLogin(phone: phone, password: password, iso: iso)
        } catch {
            if Task.isCancelled { await cancelZaloLogin(api) }
            throw error
        }
        try await waitForZaloLogin(api)
    }
    private func waitForZaloLogin(_ api: ZaloAPI) async throws {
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
                if login.state == "password_failed" {
                    throw ZaloPasswordLoginError(message: login.error ?? "Không thể đăng nhập bằng mật khẩu.")
                }
                if login.state == "failed" || login.state == "expired" { throw ZaloError.loginFailed }
                try await Task.sleep(for: .seconds(1))
            }
            throw ZaloError.loginFailed
        } catch {
            await cancelZaloLogin(api)
            qrImage = ""; qrStatus = ""
            throw error
        }
    }
    private func cancelZaloLogin(_ api: ZaloAPI) async {
        await Task.detached {
            let _: BackendMutationResult? = try? await api.client.request("POST", path: "/v1/login/cancel", body: Data("{}".utf8))
        }.value
    }
}

private struct ZaloPasswordLoginError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}
