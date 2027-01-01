import AppKit
import Observation
import SwiftUI
import UniformTypeIdentifiers

@MainActor
@Observable
final class ZaloAdapter: MessagingProvider {
    let id = MessagingProviderID.zalo
    let accounts: ZaloAccountCoordinator
    init(userDefaults: UserDefaults = .standard) { accounts = ZaloAccountCoordinator(userDefaults: userDefaults) }
    var storesBySlot: [String: ZaloStore] { accounts.storesBySlot }
    var selectedSlotID: String { accounts.selectedSlotID }
    var pendingLoginSlotID: String? { accounts.pendingLoginSlotID }
    var store: ZaloStore { accounts.store }
    var connectedStores: [ZaloStore] { accounts.connectedStores }
    @discardableResult func selectAccount(_ accountID: String) -> Bool { accounts.selectAccount(accountID) }
    func selectConnectedAccountIfNeeded() { accounts.selectConnectedAccountIfNeeded() }
    func selectSlot(_ slot: String) async { await accounts.selectSlot(slot) }
    func signOut(slot: String, wipeLocalData: Bool = false) async throws {
        try await accounts.signOut(slot: slot, wipeLocalData: wipeLocalData)
    }
    func addAccount() async { await accounts.addAccount() }
    func closePendingLogin() { accounts.closePendingLogin() }
    var session: any MessagingSession { store }
    var capabilities: MessagingCapabilities { .zalo }
    var accountID: MessagingAccountID? {
        store.account.map { MessagingAccountID(provider: id, value: $0) }
    }
    func start() async { await accounts.start() }
    func stop() { accounts.stop() }
    func authenticationView() -> AnyView { AnyView(ZaloConnectView(store: store)) }
    func restoreView() -> AnyView { AnyView(EmptyView()) }
    func settingsView(onRestore: @escaping @MainActor () -> Void) -> AnyView? {
        AnyView(ZaloEngineSettingsView(adapter: self))
    }
}

private struct ZaloEngineSettingsView: View {
    @Bindable var adapter: ZaloAdapter
    private var store: ZaloStore { adapter.store }
    @AppStorage("zalo.accountBar.enabled") private var showAccountBar = false
    @AppStorage("zalo.floatingChat.enabled") private var showFloatingChat = false
    @State private var confirmSignOut = false
    @State private var signOutError: String?
    private let showAlternativeSyncMethods = false
    private var backupController: ZaloBackupImportController { store.backupImport }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            SettingsCard(title: "Tài khoản") {
                SettingsRow(
                    title: "Tài khoản đang dùng",
                    subtitle: store.profile?.name ?? store.account ?? "Đã kết nối"
                ) {
                    SettingsMetricBadge(value: store.threads.count > 0 ? "\(store.threads.count) hội thoại" : "Hoạt động")
                }

                SettingsRowDivider()

                SettingsDisclosureRow(title: "Quản lý tài khoản & giao diện", insetContent: false) {
                    SettingsRowDivider()
                    SettingsRow(title: "Hiện thanh tài khoản trên danh sách hội thoại") {
                        Toggle("Hiện thanh tài khoản trên danh sách hội thoại", isOn: $showAccountBar)
                            .labelsHidden().toggleStyle(.switch)
                            .tint(ZaloConnectView.tint)
                    }
                    SettingsRowDivider()
                    SettingsRow(title: "Bong bóng chat nổi Zalo") {
                        Toggle("Bong bóng chat nổi Zalo", isOn: $showFloatingChat)
                            .labelsHidden().toggleStyle(.switch)
                            .tint(ZaloConnectView.tint)
                    }
                    SettingsRowDivider()
                    SettingsDisclosureRow(title: "Thiết bị gọi Zalo") {
                        ZaloCallDeviceSettings()
                    }
                    ForEach(store.accountSlots) { slot in
                        SettingsRowDivider()
                        SettingsRow(title: slot.name, subtitle: slot.accountID) {
                            if slot.id == store.selectedAccountSlot {
                                SettingsMetricBadge(value: "Đang dùng")
                            } else {
                                SettingsActionPill(title: "Chuyển") { Task { await adapter.selectSlot(slot.id) } }
                            }
                        }
                    }
                    SettingsRowDivider()
                    SettingsRow(title: "Thêm tài khoản Zalo") {
                        SettingsActionPill(title: "Thêm tài khoản…", emphasized: true) { Task { await adapter.addAccount() } }
                    }
                }
            }

            SettingsCard(title: "Đồng bộ & Dữ liệu") {
                if showAlternativeSyncMethods {
                    ZaloPhoneSyncControls(store: store)
                    SettingsRowDivider()
                }

                ZaloManualSyncSettingsSection(store: store)

                if let api = store.api {
                    SettingsRowDivider()
                    SettingsDisclosureRow(title: "Dữ liệu Zalo") {
                        ZaloDataStorageView(api: api)
                    }
                }

                if showAlternativeSyncMethods {
                    SettingsRowDivider()
                    SettingsRow(
                        title: "Zalo PC Backup (.zl.zip)",
                        subtitle: backupController.backupStatus ?? "Import exported history from Zalo PC."
                    ) {
                        if backupController.backupJobID != nil {
                            SettingsActionPill(title: backupController.cancelingBackup ? "Canceling…" : "Cancel import") {
                                Task { await backupController.cancelBackup(store: store) }
                            }
                            .disabled(backupController.cancelingBackup)
                        } else {
                            SettingsActionPill(title: backupController.startingBackup ? "Importing…" : "Import backup…") {
                                backupController.pickBackupFile(store: store)
                            }
                            .disabled(backupController.startingBackup || store.api == nil)
                        }
                    }

                    SettingsRowDivider()
                    SettingsRow(title: "Nhập lịch sử Zalolite", subtitle: "SQLite, JSON, JSONL hoặc thư mục lịch sử") {
                        SettingsActionPill(title: "Chọn nguồn…") { pickLegacyHistory() }
                            .disabled(backupController.isImporting || store.api == nil || store.account == nil)
                    }
                    SettingsRow(title: "Nhập thư mục Zalo PC", subtitle: "Cơ sở dữ liệu lịch sử Zalo PC") {
                        SettingsActionPill(title: "Chọn thư mục…") { pickLegacyHistory(pc: true) }
                            .disabled(backupController.isImporting || store.api == nil || store.account == nil)
                    }
                }
            }

            if let api = store.api {
                SettingsCard(title: "Tính năng & Tự động hóa") {
                    SettingsDisclosureRow(title: "Trợ lý AI Zalo") {
                        ZaloAssistantSettingsView(store: store, api: api)
                    }
                    SettingsRowDivider()
                    SettingsDisclosureRow(title: "Tin nhắn nhanh trên máy") {
                        ZaloQuickReplySettings(api: api)
                    }
                    SettingsRowDivider()
                    SettingsDisclosureRow(title: "Trả lời tự động Zalo") {
                        ZaloAutoReplySettings(api: api)
                    }
                    SettingsRowDivider()
                    SettingsDisclosureRow(title: "Bộ nhãn dán riêng") {
                        ZaloCustomStickerSettings(api: api)
                    }
                }

                SettingsCard(title: "Quyền riêng tư & Danh bạ") {
                    SettingsDisclosureRow(title: "Quyền riêng tư Zalo") {
                        ZaloPrivacySettingsView(api: api)
                    }
                    SettingsRowDivider()
                    SettingsDisclosureRow(title: "Danh bạ và lời mời kết bạn") {
                        ZaloPhoneLookupAndRequestsView(api: api)
                    }
                    SettingsRowDivider()
                    SettingsDisclosureRow(title: "Lời mời nhóm và danh sách chặn") {
                        ZaloDirectoryListsView(api: api)
                    }
                }
            }

            SettingsCard(title: "Giao diện & Phiên đăng nhập") {
                SettingsDisclosureRow(title: "Bảng màu Zalo") {
                    ZaloThemeSettingsView(store: store)
                }
                SettingsRowDivider()
                SettingsRow(title: "Phiên đăng nhập") {
                    SettingsDestructivePill(title: "Đăng xuất khỏi Zalo") {
                        confirmSignOut = true
                    }
                }
            }
        }
        .modifier(ZaloBackupKeyPromptModifier(controller: backupController, store: store))
        .alert("Đăng xuất tài khoản Zalo?", isPresented: $confirmSignOut) {
            Button("Hủy", role: .cancel) {}
            Button("Đăng xuất", role: .destructive) {
                let slot = store.fixedAccountSlot
                Task {
                    do { try await adapter.signOut(slot: slot, wipeLocalData: true) }
                    catch { signOutError = error.localizedDescription }
                }
            }
        } message: {
            Text("Đăng xuất sẽ xóa toàn bộ tin nhắn, media và dữ liệu đã lưu cục bộ của tài khoản này. Khi đăng nhập lại, bạn sẽ cần import lại dữ liệu.")
        }
        .alert("Không thể đăng xuất", isPresented: Binding(
            get: { signOutError != nil }, set: { if !$0 { signOutError = nil } }
        )) {
            Button("Đóng") { signOutError = nil }
        } message: {
            Text(signOutError ?? "")
        }
        .task(id: store.account) {
            await backupController.syncExistingJobIfNeeded(store: store)
        }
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
            backupController.startingBackup = true
            defer { backupController.startingBackup = false }
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            do {
                let job = try await api.importLegacyHistory(path: url.path, account: account, pc: pc, key: key)
                backupController.backupStatus = pc ? "Đang nhập lịch sử Zalo PC…" : "Đang nhập lịch sử Zalolite…"
                backupController.cancelingBackup = false
                backupController.startingBackup = false
                await backupController.syncExistingJobIfNeeded(store: store)
                if backupController.backupJobID == nil {
                    backupController.backupJobID = job.id
                }
            } catch { backupController.backupStatus = error.localizedDescription }
        }
    }
}

private struct ZaloManualSyncSettingsSection: View {
    @Bindable var store: ZaloStore

    var body: some View {
        let controller = store.backupImport
        VStack(alignment: .leading, spacing: 0) {
            SettingsRow(
                title: "Đồng bộ tin nhắn Zalo",
                subtitle: controller.backupStatus ?? "Nhập thủ công lịch sử tin nhắn đã xuất từ Zalo PC (.zl.zip)."
            ) {
                if controller.backupJobID != nil {
                    SettingsActionPill(
                        title: controller.cancelingBackup ? "Đang hủy…" : "Hủy nhập",
                        accent: .orange
                    ) {
                        Task { await controller.cancelBackup(store: store) }
                    }
                    .disabled(controller.cancelingBackup)
                } else {
                    SettingsActionPill(
                        title: controller.startingBackup ? "Đang nhập…" : "Nhập tệp sao lưu (.zl.zip)…",
                        emphasized: store.api != nil && !controller.startingBackup
                    ) {
                        controller.pickBackupFile(store: store)
                    }
                    .disabled(controller.startingBackup || store.api == nil)
                }
            }

            ZaloExportGuideCard(layout: .horizontal, forceVietnamese: true)
                .padding(.horizontal, 14)
                .padding(.bottom, 12)
        }
    }
}

extension ZaloStore {
    private func prepareLogin() async throws -> ZaloAPI? {
        await logoutTask?.value
        try Task.checkCancellation()
        if isStartingBackend || !process.isRunning { await start() }
        try Task.checkCancellation()
        // A concurrent restore may have signed in while the form was visible.
        guard account == nil else { return nil }
        let current = generation
        guard process.isRunning, let api, try await api.client.health().status == "ready" else {
            throw BackendAPIError.notReady
        }
        try Task.checkCancellation()
        guard current == generation, account == nil else { throw CancellationError() }
        return api
    }

    func signInQR() async throws {
        guard let api = try await prepareLogin() else { return }
        qrStatus = "starting"; qrImage = ""
        try await runLogin(api) { try await api.startQR() }
    }
    func signInPassword(phone: String, password: String, iso: String) async throws {
        guard let api = try await prepareLogin() else { return }
        qrStatus = "password_pending"; qrImage = ""
        try await runLogin(api) {
            try await api.startPasswordLogin(phone: phone, password: password, iso: iso)
        }
    }

    private func runLogin(_ api: ZaloAPI, begin: () async throws -> Void) async throws {
        let current = generation
        var started = false
        do {
            try await begin()
            started = true
            try await waitForZaloLogin(generation: current) { try await api.status() }
        } catch {
            if current == generation {
                qrImage = ""; qrStatus = ""
                if started || Task.isCancelled { await cancelZaloLogin(api) }
            }
            throw error
        }
    }

    func waitForZaloLogin(generation current: UUID, status: () async throws -> ZaloLogin) async throws {
        for _ in 0..<190 {
            try Task.checkCancellation()
            guard generation == current else { throw CancellationError() }
            let login = try await status()
            // Unix socket requests can finish after the sign-in form is dismissed.
            try Task.checkCancellation()
            guard generation == current else { throw CancellationError() }
            qrStatus = login.state
            qrImage = login.image
            if login.state == "connected", !login.userID.isEmpty {
                qrImage = ""
                await activate(login, interactive: true)
                guard account == login.userID else { throw ZaloError.loginFailed }
                return
            }
            if login.state == "password_failed" {
                throw ZaloPasswordLoginError(message: login.error ?? "Không thể đăng nhập bằng mật khẩu.")
            }
            if login.state == "failed" || login.state == "expired" {
                if let message = login.error, ["Zalo account is already connected in another slot",
                    "Zalo account does not match the saved account slot"].contains(message) {
                    throw ZaloPasswordLoginError(message: message)
                }
                throw ZaloError.loginFailed
            }
            try await Task.sleep(for: .seconds(1))
        }
        throw ZaloError.loginFailed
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

private struct SettingsDisclosureRow<Content: View>: View {
    let title: String
    var subtitle: String? = nil
    var insetContent: Bool = true
    @ViewBuilder let content: () -> Content
    @State private var isExpanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.easeInOut(duration: 0.16)) {
                    isExpanded.toggle()
                }
            } label: {
                HStack(spacing: 14) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title)
                            .font(.googleSans(size: 13, weight: .medium))
                            .foregroundStyle(.primary)
                        if let subtitle, !subtitle.isEmpty {
                            Text(subtitle)
                                .font(.googleSans(size: 11.5))
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 12)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                if insetContent {
                    content()
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 14)
                        .padding(.bottom, 12)
                } else {
                    content()
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }
}
