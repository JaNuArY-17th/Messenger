import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum ZaloToolPage: String, Identifiable {
    case savedMessages
    case wallpaper
    case category
    case scheduledMessages
    case reminders
    case localReminders
    case groupTools

    var id: String { rawValue }

    func title(_ l10n: L10n) -> String {
        switch self {
        case .savedMessages: l10n.threadInfo.savedMessages
        case .wallpaper: l10n.threadInfo.chatWallpaper
        case .category: l10n.threadInfo.conversationCategory
        case .scheduledMessages: l10n.threadInfo.scheduledMessages
        case .reminders: l10n.threadInfo.reminders
        case .localReminders: l10n.threadInfo.localReminders
        case .groupTools: l10n.threadInfo.zaloGroupTools
        }
    }
}

struct ZaloInfoSubpage: View {
    @Bindable var store: WorkspaceStore
    let threadID: String
    let page: ZaloToolPage
    let back: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                Button(action: back) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 28)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(store.l10n.close)

                Text(page.title(store.l10n))
                    .font(.googleSans(size: 15.5, weight: .bold))
                    .lineLimit(1)

                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)

            CustomScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    content
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.bottom, 16)
            }
        }
        .onExitCommand(perform: back)
    }

    @ViewBuilder
    private var content: some View {
        switch page {
        case .savedMessages:
            if let zalo = store.zaloSession {
                ZaloSavedMessagesView(store: zalo, threadID: threadID)
            }
        case .wallpaper:
            if let zalo = store.zaloSession {
                ZaloWallpaperPicker(store: zalo, threadID: threadID)
            }
        case .category:
            if let zalo = store.zaloSession {
                ZaloThreadCategoryView(store: zalo, threadID: threadID)
            }
        case .scheduledMessages:
            if let api = store.zaloSession?.api {
                ZaloScheduledMessagesView(api: api, threadID: threadID)
            }
        case .reminders:
            if let api = store.zaloSession?.api {
                ZaloRemindersView(api: api, threadID: threadID)
            }
        case .localReminders:
            if let api = store.zaloSession?.api {
                ZaloLocalRemindersView(api: api, threadID: threadID)
            }
        case .groupTools:
            if let api = store.zaloSession?.api {
                ZaloGroupToolsView(api: api, groupID: threadID)
            }
        }
    }
}

struct ZaloSavedMessagesView: View {
    let store: ZaloStore
    let threadID: String
    @State private var items: [ZaloSavedMessage] = []
    @State private var errorText: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(items) { item in
                HStack {
                    Button {
                        Task {
                            if await store.loadMessagesAround(threadID: threadID, messageID: item.id, timestampMs: item.timestamp) {
                                NotificationCenter.default.post(name: .zaloScrollToMessage, object: item.id)
                            } else { errorText = "Không tìm thấy tin nhắn." }
                        }
                    } label: {
                        Text(item.body.isEmpty ? "Tệp đính kèm" : item.body)
                            .font(.googleSans(size: 12.5))
                            .lineLimit(2)
                    }
                    Spacer()
                    if item.pinned { Image(systemName: "pin.fill").foregroundStyle(.secondary) }
                    Button(item.pinned ? "Bỏ ghim" : "Bỏ lưu") {
                        Task {
                            guard let api = store.api else { return }
                            do {
                                if item.pinned {
                                    try await api.setMessageFlag(threadID: threadID, messageID: item.id, pinned: false)
                                } else {
                                    try await api.setMessageFlag(threadID: threadID, messageID: item.id, starred: false)
                                }
                                await reload()
                            } catch { errorText = error.localizedDescription }
                        }
                    }
                }
            }
            if items.isEmpty { Text("Chưa có tin đã lưu").font(.googleSans(size: 12)).foregroundStyle(.secondary) }
            if let errorText { Text(errorText).font(.googleSans(size: 12)).foregroundStyle(.red) }
        }
        .buttonStyle(LiquidGlassCompactButtonStyle())
        .task(id: threadID) { await reload() }
    }
    private func reload() async {
        guard let api = store.api else { return }
        do { items = try await api.savedMessages(threadID: threadID); errorText = nil }
        catch { errorText = error.localizedDescription }
    }
}

enum ZaloWallpaperColor: String, CaseIterable {
    case blue, green, pink, purple
    var color: Color {
        switch self {
        case .blue: Color(red: 0.73, green: 0.84, blue: 0.97)
        case .green: Color(red: 0.75, green: 0.89, blue: 0.79)
        case .pink: Color(red: 0.96, green: 0.79, blue: 0.84)
        case .purple: Color(red: 0.82, green: 0.78, blue: 0.95)
        }
    }
}

struct ZaloWallpaperImage: View {
    let url: URL
    var dim: Double = 0.15
    @State private var image: NSImage?
    var body: some View {
        GeometryReader { geometry in
            if let image {
                Image(nsImage: image).resizable().scaledToFill()
                    .frame(width: geometry.size.width, height: geometry.size.height).clipped()
                    .overlay(Color.black.opacity(dim))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: url) { image = NSImage(contentsOf: url) }
    }
}

struct ZaloAvatarWallpaperImage: View {
    let url: String
    let dim: Double
    @State private var image: NSImage?
    var body: some View {
        GeometryReader { geometry in
            if let image {
                Image(nsImage: image).resizable().scaledToFill()
                    .frame(width: geometry.size.width, height: geometry.size.height)
                    .blur(radius: 16).clipped()
                    .overlay(Color.black.opacity(dim))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: url) {
            image = nil
            image = await NativeMediaCache.shared.loadImage(from: url, maxPixelSize: 1024)
        }
    }
}

struct ZaloWallpaperPicker: View {
    let store: ZaloStore
    let threadID: String
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                ForEach(ZaloWallpaperColor.allCases, id: \.self) { color in
                    Button { Task { await store.updateWallpaper(threadID: threadID, color: color.rawValue) } } label: {
                        Circle().fill(color.color).frame(width: 25, height: 25)
                    }.buttonStyle(.plain).accessibilityLabel(color.rawValue)
                }
            }
            Button("Chọn ảnh…") {
                let panel = NSOpenPanel()
                panel.allowedContentTypes = [.image]
                panel.allowsMultipleSelection = false
                if panel.runModal() == .OK, let url = panel.url {
                    Task { await store.updateWallpaper(threadID: threadID, image: url) }
                }
            }
            .buttonStyle(LiquidGlassCompactButtonStyle())
            Button("Ảnh đại diện làm nền") {
                Task { await store.updateWallpaper(threadID: threadID, avatar: true) }
            }
            .buttonStyle(LiquidGlassCompactButtonStyle())
            .disabled(store.threads.first(where: { $0.id == threadID })?.avatarURL == nil)
            Text("Làm dịu hình nền")
                .font(.googleSans(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
            Slider(value: Binding(get: { store.zaloWallpaperDim }, set: { store.setWallpaperDim($0, threadID: threadID) }), in: 0...0.8)
            Button("Mặc định") { Task { await store.updateWallpaper(threadID: threadID) } }
                .buttonStyle(LiquidGlassCompactButtonStyle())
        }
    }
}

struct ZaloDataStorageView: View {
    let api: ZaloAPI
    @State private var stats: ZaloAPI.StorageStats?
    @State private var status: String?
    @State private var busy = false
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let stats {
                Text("\(stats.threads) hội thoại · \(stats.messages) tin nhắn · \(stats.reactions) cảm xúc")
                    .font(.caption)
                if let bytes = stats.importedMediaBytes, let files = stats.importedMediaFiles {
                    Text("\(files) tệp đã nhập · \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))")
                        .font(.caption)
                }
            }
            Button("Xuất lịch sử đã lưu…") { export() }.disabled(busy)
            Button("Sao lưu SQLite…") { exportSQLite() }.disabled(busy)
            Button("Nhập bản sao SQLite…") { importSQLite() }.disabled(busy)
            Button("Dọn bộ nhớ đệm mạng Zalo") {
                ZaloMediaLoader.shared.clearNetworkCache()
                status = "Đã dọn bộ nhớ đệm mạng Zalo."
            }
            if let status { Text(status).font(.caption) }
        }
        .buttonStyle(LiquidGlassCompactButtonStyle())
        .task {
            do { stats = try await api.storageStats() }
            catch { status = error.localizedDescription }
        }
    }
    private func export() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Zalo-history.jsonl"
        panel.message = "Xuất lịch sử đã lưu và liên kết đính kèm. Tệp không chứa phiên đăng nhập."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            busy = true
            defer { busy = false }
            do { try await api.exportHistory(to: url); status = "Đã xuất lịch sử." }
            catch { status = error.localizedDescription }
        }
    }
    private func exportSQLite() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Zalo-backup.sqlite"
        panel.message = "Bản sao chỉ chứa lịch sử của tài khoản này và không được mã hóa. Chọn vị trí an toàn."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        runSQLite(url, importing: false)
    }
    private func importSQLite() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.database]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let alert = NSAlert()
        alert.messageText = "Nhập lịch sử SQLite?"
        alert.informativeText = "Chỉ nhập bản sao của tài khoản hiện tại. Tin đã có sẽ được giữ nguyên."
        alert.addButton(withTitle: "Nhập")
        alert.addButton(withTitle: "Hủy")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        runSQLite(url, importing: true)
    }
    private func runSQLite(_ url: URL, importing: Bool) {
        busy = true
        Task {
            defer { busy = false }
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            do {
                try await api.sqliteBackup(to: url, importing: importing)
                status = importing ? "Đã nhập bản sao." : "Đã sao lưu SQLite."
                stats = try? await api.storageStats()
            } catch { status = error.localizedDescription }
        }
    }
}

struct ZaloPrivacySettingsView: View {
    let api: ZaloAPI
    @State private var settings: [String: Int] = [:]
    @State private var pending: (String, Int)?
    @State private var errorText: String?
    @State private var busy = false
    @State private var twoFactorTarget: Bool?
    @State private var otp = ""

    private let rows: [(String, String, [Int])] = [
        ("show_online_status", "Hiển thị trạng thái online", [0, 1]),
        ("display_seen_status", "Hiển thị đã xem", [0, 1]),
        ("add_friend_via_phone", "Kết bạn qua số điện thoại", [0, 1]),
        ("add_friend_via_qr", "Kết bạn qua mã QR", [0, 1]),
        ("add_friend_via_group", "Kết bạn qua nhóm", [0, 1]),
        ("add_friend_via_contact", "Kết bạn qua danh bạ", [0, 1]),
        ("display_on_recommend_friend", "Hiển thị gợi ý kết bạn", [0, 1]),
        ("view_birthday", "Ngày sinh", [0, 1, 2]),
        ("receive_message", "Nhận tin nhắn", [1, 2]),
        ("accept_stranger_call", "Nhận cuộc gọi", [2, 4, 3])
    ]

    private func label(_ key: String, _ value: Int) -> String {
        switch key {
        case "view_birthday": return ["Ẩn", "Đầy đủ", "Ngày và tháng"][value]
        case "receive_message": return value == 1 ? "Mọi người" : "Bạn bè"
        case "accept_stranger_call":
            return value == 2 ? "Bạn bè" : value == 4 ? "Bạn bè và người từng liên hệ" : "Mọi người"
        default: return value == 1 ? "Bật" : "Tắt"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(rows, id: \.0) { key, title, values in
                if let current = settings[key], values.contains(current) {
                    Picker(title, selection: Binding(get: { current }, set: { pending = (key, $0) })) {
                        ForEach(values, id: \.self) { value in Text(label(key, value)).tag(value) }
                    }
                    .disabled(busy)
                }
            }
            if let status = settings["setting_2FA_status"] {
                Button(status == 1 ? "Tắt xác thực hai bước" : "Bật xác thực hai bước") {
                    twoFactorTarget = status != 1
                }
                .disabled(busy)
            }
            if let target = twoFactorTarget {
                Text(target ? "Xác nhận bật xác thực hai bước" : "Xác nhận tắt xác thực hai bước")
                SecureField("Mã OTP", text: $otp)
                    .textFieldStyle(LiquidGlassTextFieldStyle())
                HStack {
                    Button("Yêu cầu mã") { Task { await twoFactorRequest(target, code: nil) } }
                    Button("Xác nhận OTP") {
                        let code = otp
                        otp = ""
                        Task { await twoFactorRequest(target, code: code) }
                    }.disabled(!(4...12).contains(otp.count) || !otp.allSatisfy(\.isNumber))
                    Button("Hủy") { twoFactorTarget = nil; otp = "" }
                }.disabled(busy)
            }
            if let errorText { Text(errorText).font(.caption).foregroundStyle(.red) }
            Button("Tải lại") { Task { await reload() } }.disabled(busy)
        }
        .buttonStyle(LiquidGlassCompactButtonStyle())
        .task { await reload() }
        .alert("Thay đổi quyền riêng tư Zalo?", isPresented: Binding(
            get: { pending != nil }, set: { if !$0 { pending = nil } }
        )) {
            Button("Hủy", role: .cancel) { pending = nil }
            Button("Lưu") {
                guard let change = pending else { return }
                pending = nil
                Task {
                    busy = true
                    defer { busy = false }
                    do {
                        settings = try await api.updatePrivacySetting(change.0, value: change.1)
                        errorText = nil
                    } catch { errorText = error.localizedDescription; await reload() }
                }
            }
        }
    }
    private func reload() async {
        do { settings = try await api.privacySettings(); errorText = nil }
        catch { errorText = error.localizedDescription }
    }
    private func twoFactorRequest(_ enabled: Bool, code: String?) async {
        busy = true
        defer { busy = false; otp = "" }
        do {
            try await api.requestTwoFactor(enabled: enabled, otp: code)
            await reload()
            if settings["setting_2FA_status"] == (enabled ? 1 : 0) { twoFactorTarget = nil }
        } catch { errorText = error.localizedDescription }
    }
}

struct ZaloRemindersView: View {
    let api: ZaloAPI
    let threadID: String
    @State private var title = ""
    @State private var date = Date().addingTimeInterval(3600)
    @State private var reminders: [ZaloReminder] = []
    @State private var errorText: String?
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Nội dung nhắc hẹn", text: $title).textFieldStyle(LiquidGlassTextFieldStyle())
            DatePicker("Thời gian", selection: $date, in: Date()...)
            Button("Tạo nhắc hẹn") {
                Task {
                    busy = true
                    defer { busy = false }
                    do {
                        try await api.createReminder(threadID: threadID, title: title, date: date)
                        title = ""
                        await reload()
                    } catch { errorText = error.localizedDescription }
                }
            }
            .disabled(busy || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || date <= Date())
            ForEach(reminders) { item in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.title).font(.googleSans(size: 12.5, weight: .medium))
                        Text(Date(timeIntervalSince1970: Double(item.startTime) / 1000).formatted(date: .abbreviated, time: .shortened))
                            .font(.googleSans(size: 11.5)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Xóa") {
                        Task {
                            do { try await api.removeReminder(threadID: threadID, id: item.id); await reload() }
                            catch { errorText = error.localizedDescription }
                        }
                    }
                }
            }
            if let errorText { Text(errorText).font(.googleSans(size: 12)).foregroundStyle(.red) }
        }
        .font(.googleSans(size: 12.5))
        .buttonStyle(LiquidGlassCompactButtonStyle())
        .task(id: threadID) { await reload() }
    }
    private func reload() async {
        do { reminders = try await api.reminders(threadID: threadID); errorText = nil }
        catch { errorText = error.localizedDescription }
    }
}

struct ZaloScheduledMessagesView: View {
    let api: ZaloAPI
    let threadID: String
    @State private var bodyText = ""
    @State private var date = Date().addingTimeInterval(3600)
    @State private var messages: [ZaloScheduledMessage] = []
    @State private var errorText: String?
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Nội dung tin nhắn", text: $bodyText, axis: .vertical)
                .textFieldStyle(LiquidGlassTextFieldStyle())
            DatePicker("Thời gian gửi", selection: $date, in: Date()...)
            Button("Hẹn giờ gửi") {
                Task {
                    busy = true
                    defer { busy = false }
                    do {
                        _ = try await api.scheduleMessage(threadID: threadID, body: bodyText, date: date)
                        bodyText = ""
                        errorText = nil
                        await reload()
                    } catch { errorText = error.localizedDescription }
                }
            }
            .disabled(busy || bodyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || date <= Date())
            ForEach(messages.filter { $0.threadID == threadID }) { item in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.body).font(.googleSans(size: 12.5, weight: .medium)).lineLimit(2)
                        Text(Date(timeIntervalSince1970: Double(item.sendAt) / 1000).formatted(date: .abbreviated, time: .shortened))
                            .font(.googleSans(size: 11.5)).foregroundStyle(.secondary)
                        Text(item.state).font(.googleSans(size: 11)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if item.state == "pending" {
                        Button("Hủy") {
                            Task {
                                do { try await api.cancelScheduledMessage(item.id); await reload() }
                                catch { errorText = error.localizedDescription }
                            }
                        }
                    }
                }
            }
            if let errorText { Text(errorText).font(.googleSans(size: 12)).foregroundStyle(.red) }
        }
        .font(.googleSans(size: 12.5))
        .buttonStyle(LiquidGlassCompactButtonStyle())
        .task(id: threadID) { await reload() }
    }

    private func reload() async {
        do { messages = try await api.scheduledMessages() }
        catch { errorText = error.localizedDescription }
    }
}

/// Phone-number friend lookup and incoming/outgoing friend requests manager for Zalo.
struct ZaloPhoneLookupAndRequestsView: View {
    let api: ZaloAPI
    @State private var phoneQuery = ""
    @State private var lookupResult: ZaloPhoneLookupResult?
    @State private var lookupError: String?
    @State private var requests: ZaloFriendRequestsResult?
    @State private var busy = false
    @State private var requestError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Tìm bạn qua SĐT & Lời mời kết bạn")
                .font(.googleSans(size: 14, weight: .semibold))
            HStack(spacing: 8) {
                TextField("Nhập số điện thoại...", text: $phoneQuery)
                    .textFieldStyle(LiquidGlassTextFieldStyle())
                Button("Tìm") {
                    Task { await runLookup() }
                }
                .disabled(phoneQuery.trimmingCharacters(in: .whitespacesAndNewlines).count < 8 || busy)
            }
            if let lookupResult, let uid = lookupResult.uid, !uid.isEmpty {
                let name = lookupResult.displayName ?? lookupResult.zaloName ?? uid
                HStack(spacing: 10) {
                    CachedAvatarView(urlString: lookupResult.avatar, title: name, size: 34)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(name).font(.googleSans(size: 13, weight: .medium))
                        if let phone = lookupResult.phoneNumber {
                            Text(phone).font(.googleSans(size: 11)).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Button("Kết bạn") {
                        performAction(uid, action: "send")
                    }
                    .buttonStyle(LiquidGlassCompactButtonStyle(accent: .accentColor))
                }
                .padding(8)
                .liquidGlassSurface(cornerRadius: 8, shadowRadius: 0, shadowY: 0)
            } else if let lookupError {
                Text(lookupError).font(.googleSans(size: 12)).foregroundStyle(.secondary)
            }

            if let received = requests?.received, !received.isEmpty {
                Text("Lời mời đã nhận").font(.googleSans(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                ForEach(received) { req in
                    let name = req.title
                    HStack(spacing: 8) {
                        CachedAvatarView(urlString: req.avatar, title: name, size: 28)
                        Text(name).font(.googleSans(size: 12.5)).lineLimit(1)
                        Spacer()
                        if let uid = req.userId, !uid.isEmpty {
                            Button("Đồng ý") {
                                performAction(uid, action: "accept")
                            }
                            .buttonStyle(LiquidGlassCompactButtonStyle())
                            Button("Từ chối") { performAction(uid, action: "reject") }
                                .buttonStyle(LiquidGlassCompactButtonStyle())
                        }
                    }
                }
            }
            if let sent = requests?.sent, !sent.isEmpty {
                Text("Lời mời đã gửi").font(.googleSans(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                ForEach(sent) { req in
                    let name = req.title
                    HStack(spacing: 8) {
                        CachedAvatarView(urlString: req.avatar, title: name, size: 28)
                        Text(name).font(.googleSans(size: 12.5)).lineLimit(1)
                        Spacer()
                        if let uid = req.userId, !uid.isEmpty {
                            Button("Thu hồi") {
                                performAction(uid, action: "undo")
                            }
                            .buttonStyle(LiquidGlassCompactButtonStyle())
                        }
                    }
                }
            }
            if requests?.partial == true {
                Text("Chưa tải được đầy đủ lời mời.").foregroundStyle(.secondary)
            }
            if let requestError {
                Text(requestError).font(.googleSans(size: 12)).foregroundStyle(.secondary)
            }
        }
        .buttonStyle(LiquidGlassCompactButtonStyle())
        .task { await loadRequests() }
    }

    private func runLookup() async {
        busy = true
        lookupError = nil
        defer { busy = false }
        do {
            lookupResult = try await api.lookupPhone(phoneQuery.trimmingCharacters(in: .whitespacesAndNewlines))
        } catch {
            lookupResult = nil
            lookupError = "Không tìm thấy tài khoản Zalo."
        }
    }

    private func loadRequests() async {
        do { requests = try await api.friendRequests() }
        catch { requestError = error.localizedDescription }
    }

    private func performAction(_ id: String, action: String) {
        guard !busy else { return }
        busy = true
        requestError = nil
        Task {
            defer { busy = false }
            do {
                try await api.friendAction(userID: id, action: action)
                await loadRequests()
            } catch { requestError = error.localizedDescription }
        }
    }
}

/// Group invite link and note creation controls for Zalo group threads.
struct ZaloGroupToolsView: View {
    let api: ZaloAPI
    let groupID: String
    @State private var linkResult: ZaloGroupLinkResult?
    @State private var noteTitle = ""
    @State private var statusText: String?
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Liên kết mời nhóm").font(.googleSans(size: 13, weight: .semibold))
            HStack(spacing: 8) {
                if let link = linkResult?.link, !link.isEmpty {
                    Text(link).font(.googleSans(size: 11.5)).lineLimit(1).textSelection(.enabled)
                    Spacer()
                    Button("Sao chép") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(link, forType: .string)
                        statusText = "Đã sao chép liên kết"
                    }
                    Button("Tắt") {
                        guard !busy else { return }
                        busy = true
                        statusText = nil
                        Task {
                            defer { busy = false }
                            do {
                                try await api.disableGroupLink(groupID: groupID)
                                linkResult = try await api.groupLinkDetail(groupID: groupID)
                            } catch {
                                statusText = error.localizedDescription
                            }
                        }
                    }
                    .disabled(busy)
                } else {
                    Text("Liên kết chưa bật").font(.googleSans(size: 12)).foregroundStyle(.secondary)
                    Spacer()
                    Button("Bật liên kết") {
                        guard !busy else { return }
                        busy = true
                        statusText = nil
                        Task {
                            defer { busy = false }
                            do {
                                linkResult = try await api.enableGroupLink(groupID: groupID)
                            } catch {
                                statusText = error.localizedDescription
                            }
                        }
                    }
                    .disabled(busy)
                }
            }

            Text("Tạo ghi chú nhóm").font(.googleSans(size: 13, weight: .semibold))
            HStack(spacing: 8) {
                TextField("Nội dung ghi chú...", text: $noteTitle)
                    .textFieldStyle(LiquidGlassTextFieldStyle())
                Button("Đăng") {
                    let trimmed = noteTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty, !busy else { return }
                    busy = true
                    statusText = nil
                    Task {
                        defer { busy = false }
                        do {
                            try await api.createGroupNote(groupID: groupID, title: trimmed, pin: false)
                            noteTitle = ""
                            statusText = "Đã đăng ghi chú"
                        } catch {
                            statusText = error.localizedDescription
                        }
                    }
                }
                .disabled(busy || noteTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if let statusText {
                Text(statusText).font(.googleSans(size: 11)).foregroundStyle(.secondary)
            }
        }
        .buttonStyle(LiquidGlassCompactButtonStyle())
        .task(id: groupID) {
            do {
                linkResult = try await api.groupLinkDetail(groupID: groupID)
            } catch {
                statusText = error.localizedDescription
            }
        }
    }
}

/// Select from the currently loaded history and forward each message to the chosen chats.
struct ZaloBatchForwardView: View {
    let store: ZaloStore
    let threadID: String
    @Environment(\.dismiss) private var dismiss
    @State private var selected: Set<String> = []
    @State private var targets: Set<String> = []
    @State private var sending = false
    @State private var result: String?
    @State private var attempted = false

    private var messages: [Message] {
        (store.messageCache[threadID] ?? []).filter { $0.canForward && !$0.isOptimistic }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Chuyển tiếp nhiều tin").font(.headline)
                Spacer()
                Button("Đóng") { dismiss() }.disabled(sending)
            }
            Text("Tin nhắn đã tải").font(.subheadline)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(messages.reversed()) { message in
                        Toggle(isOn: binding(message.id, in: $selected)) {
                            Text(message.text.isEmpty ? "Tệp đính kèm" : message.text).lineLimit(2)
                        }.toggleStyle(.checkbox)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(height: 180)
            Divider()
            Text("Hội thoại nhận").font(.subheadline)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(store.threads.filter { $0.id != threadID }) { thread in
                        Toggle(thread.title, isOn: binding(thread.id, in: $targets)).toggleStyle(.checkbox)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(height: 150)
            if let result { Text(result).font(.caption).foregroundStyle(.secondary) }
            Button(sending ? "Đang chuyển tiếp…" : "Chuyển tiếp") { forward() }
                .disabled(selected.isEmpty || targets.isEmpty || sending || attempted)
        }
        .padding(20)
        .frame(width: 380)
        .liquidGlassSurface(cornerRadius: 16, shadowRadius: 10, shadowY: 5)
        .buttonStyle(LiquidGlassCompactButtonStyle())
        .disabled(sending)
    }

    private func binding(_ id: String, in set: Binding<Set<String>>) -> Binding<Bool> {
        Binding(get: { set.wrappedValue.contains(id) }, set: {
            if $0 { set.wrappedValue.insert(id) } else { set.wrappedValue.remove(id) }
        })
    }

    private func forward() {
        guard let api = store.api else { return }
        let ids = messages.filter { selected.contains($0.id) }.map(\.id)
        let destinations = Array(targets)
        sending = true
        attempted = true
        Task {
            var succeeded = 0
            for id in ids {
                for start in stride(from: 0, to: destinations.count, by: 20) {
                    let batch = Array(destinations[start..<min(start + 20, destinations.count)])
                    if let count = try? await api.forward(fromThread: threadID, messageID: id, toThreads: batch) {
                        succeeded += count
                    }
                }
            }
            result = "Đã chuyển tiếp \(succeeded)/\(ids.count * destinations.count) lượt. Kiểm tra hội thoại nhận trước khi thử lại."
            sending = false
        }
    }
}
