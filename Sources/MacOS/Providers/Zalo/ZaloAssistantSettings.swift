import AppKit
import SwiftUI

struct ZaloAssistantSettings: Codable, Sendable {
    var enabled: Bool
    var threads: [String]
}

extension ZaloAPI {
    func assistantSettings() async throws -> ZaloAssistantSettings {
        try await client.get("/v1/zalo/assistant/settings")
    }
    func saveAssistantSettings(_ settings: ZaloAssistantSettings) async throws -> ZaloAssistantSettings {
        try await client.request("PUT", path: "/v1/zalo/assistant/settings", body: JSONEncoder().encode(settings))
    }
}

struct ZaloAssistantSettingsView: View {
    let store: ZaloStore
    let api: ZaloAPI
    @State private var settings = ZaloAssistantSettings(enabled: false, threads: [])
    @State private var loaded = false
    @State private var busy = false
    @State private var status: String?
    @State private var query = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Chỉ chia sẻ nội dung văn bản đã lưu của hội thoại được chọn. Khi hỏi AI, nội dung có thể được gửi tới dịch vụ AI bạn sử dụng.")
                .font(.caption).foregroundStyle(.secondary)
            Toggle("Cho phép trợ lý AI đọc hội thoại đã chọn", isOn: Binding(
                get: { settings.enabled },
                set: { value in settings.enabled = value; save() }))
                .disabled(!loaded || busy)
            if settings.enabled {
                TextField("Tìm hội thoại", text: $query)
                    .textFieldStyle(LiquidGlassTextFieldStyle())
                ScrollView {
                    LazyVStack(alignment: .leading) {
                        ForEach(store.threads.filter { query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) }) { thread in
                            Toggle(thread.title, isOn: Binding(
                                get: { settings.threads.contains(thread.id) },
                                set: { selected in
                                    if selected { if !settings.threads.contains(thread.id) { settings.threads.append(thread.id) } }
                                    else { settings.threads.removeAll { $0 == thread.id } }
                                    save()
                                }))
                        }
                    }
                }.frame(maxHeight: 200).disabled(busy)
            }
            HStack {
                Menu("Chép cấu hình") {
                    Button("Codex") { copyConfig(for: .codex) }
                    Button("Claude Desktop") { copyConfig(for: .desktop) }
                    Button("Claude Code") { copyConfig(for: .code) }
                }.disabled(!loaded || busy || !settings.enabled)
            }
            if let status { Text(status).font(.caption).foregroundStyle(.secondary) }
            Text("Messenger phải đang chạy và đăng nhập đúng tài khoản để trợ lý đọc được lịch sử.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .buttonStyle(LiquidGlassCompactButtonStyle())
        .task {
            do { settings = try await api.assistantSettings(); loaded = true }
            catch { status = error.localizedDescription }
        }
    }

    private func save() {
        busy = true
        Task {
            defer { busy = false }
            do { settings = try await api.saveAssistantSettings(settings); status = "Đã lưu quyền chia sẻ." }
            catch {
                status = error.localizedDescription
                if let actual = try? await api.assistantSettings() { settings = actual }
                else { loaded = false }
            }
        }
    }

    private enum Client { case codex, desktop, code }

    private func copyConfig(for client: Client) {
        guard let socket = store.process.socketPath, let account = store.account else {
            status = "Chưa kết nối tài khoản Zalo để tạo cấu hình."
            return
        }
        let helper = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/MessengerBackend").path
        func quoted(_ value: String) -> String {
            let encoder = JSONEncoder()
            encoder.outputFormatting = .withoutEscapingSlashes
            guard let data = try? encoder.encode(value), let text = String(data: data, encoding: .utf8) else { return "\"\"" }
            return text
        }
        let config: String
        switch client {
        case .codex:
            config = """
            [mcp_servers.messenger-zalo]
            command = \(quoted(helper))
            args = ["zalo-mcp", "--socket", \(quoted(socket)), "--account", \(quoted(account))]
            """
        case .desktop:
            let object: [String: Any] = ["mcpServers": ["messenger-zalo": [
                "command": helper, "args": ["zalo-mcp", "--socket", socket, "--account", account]
            ]]]
            guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]),
                  let value = String(data: data, encoding: .utf8) else { return }
            config = value
        case .code:
            func shellQuote(_ value: String) -> String {
                "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
            }
            config = "claude mcp add --transport stdio messenger-zalo -- \(shellQuote(helper)) zalo-mcp --socket \(shellQuote(socket)) --account \(shellQuote(account))"
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(config, forType: .string)
        status = "Đã chép cấu hình. Thêm vào trợ lý tương ứng rồi khởi động lại trợ lý."
    }
}
