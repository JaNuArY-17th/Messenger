import SwiftUI

struct ZaloKeywordRule: Codable, Identifiable, Sendable {
    var id = UUID().uuidString
    var keyword = ""
    var matchMode = "contains"
    var replyText = ""
    var enabled = true
    var scope = "direct"
}
struct ZaloKeywordSettings: Codable, Sendable {
    var enabled = false
    var includeGroups = false
    var cooldownMinutes = 180
    var rules: [ZaloKeywordRule] = []
}
struct ZaloKeywordDelivery: Decodable, Sendable {
    let attemptAt: Int64
    let state: String
}

// Zalo may return numeric or string IDs. Preserve their original type for updates.
enum ZaloBusinessReplyID: Codable, Sendable, Equatable, Hashable {
    case number(Int64), string(String)
    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        if let n = try? value.decode(Int64.self) { self = .number(n) }
        else { self = .string(try value.decode(String.self)) }
    }
    func encode(to encoder: Encoder) throws {
        var value = encoder.singleValueContainer()
        switch self {
        case .number(let n): try value.encode(n)
        case .string(let s): try value.encode(s)
        }
    }
    var path: String {
        switch self { case .number(let n): String(n); case .string(let s): s }
    }
}
struct ZaloBusinessReply: Codable, Sendable {
    var id: ZaloBusinessReplyID?
    var enable = true
    var content = ""
    var startTime = Int64(Date().timeIntervalSince1970 * 1000)
    var endTime = Int64(Date().addingTimeInterval(3600).timeIntervalSince1970 * 1000)
    var recurrence = ["RRULE:FREQ=DAILY;"]
    var scope = 0
    var uids: [String] = []
    init() {}
    private enum CodingKeys: String, CodingKey {
        case id, enable, content, startTime, endTime, recurrence, scope, uids
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(ZaloBusinessReplyID.self, forKey: .id)
        enable = try c.decodeIfPresent(Bool.self, forKey: .enable) ?? false
        content = try c.decodeIfPresent(String.self, forKey: .content) ?? ""
        startTime = try c.decodeIfPresent(Int64.self, forKey: .startTime) ?? 0
        endTime = try c.decodeIfPresent(Int64.self, forKey: .endTime) ?? 0
        recurrence = try c.decodeIfPresent([String].self, forKey: .recurrence) ?? []
        scope = try c.decodeIfPresent(Int.self, forKey: .scope) ?? 0
        uids = (try c.decodeIfPresent([ZaloBusinessReplyID].self, forKey: .uids) ?? []).map(\.path)
    }
}
private struct ZaloBusinessReplyList: Decodable, Sendable {
    let item: [ZaloBusinessReply]?
}
extension ZaloAPI {
    func keywordSettings() async throws -> ZaloKeywordSettings {
        try await client.get("/v1/zalo/keyword-replies")
    }
    func saveKeywordSettings(_ settings: ZaloKeywordSettings) async throws -> ZaloKeywordSettings {
        try await client.request("PUT", path: "/v1/zalo/keyword-replies", body: JSONEncoder().encode(settings))
    }
    func keywordDelivery() async throws -> ZaloKeywordDelivery {
        try await client.get("/v1/zalo/keyword-replies/status")
    }
    func businessReplies() async throws -> [ZaloBusinessReply] {
        let response: ZaloBusinessReplyList = try await client.get("/v1/zalo/business-auto-replies")
        return response.item ?? []
    }
    func saveBusinessReply(_ reply: ZaloBusinessReply) async throws {
        let _: ZaloBusinessReplyList = try await client.request("PUT", path: "/v1/zalo/business-auto-replies", body: JSONEncoder().encode(reply))
    }
    func deleteBusinessReply(_ id: ZaloBusinessReplyID) async throws {
        let _: ZaloBusinessReplyList = try await client.request("DELETE", path: "/v1/zalo/business-auto-replies/" + client.encodedPathSegment(id.path), body: nil)
    }
}

struct ZaloAutoReplySettings: View {
    let api: ZaloAPI
    @State private var settings = ZaloKeywordSettings()
    @State private var business: [ZaloBusinessReply] = []
    @State private var loaded = false
    @State private var busy = false
    @State private var status: String?
    @State private var delivery: ZaloKeywordDelivery?
    @State private var editing: BusinessEditorItem?
    @State private var deleting: ZaloBusinessReplyID?
    private struct BusinessEditorItem: Identifiable {
        let id = UUID()
        var reply: ZaloBusinessReply
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Trả lời theo từ khóa trên máy chỉ hoạt động khi ứng dụng và phiên Zalo đang chạy.")
                .font(.caption).foregroundStyle(.secondary)
            Toggle("Bật trả lời theo từ khóa", isOn: $settings.enabled)
            Toggle("Cho phép trong nhóm", isOn: $settings.includeGroups)
            Stepper("Chờ \(settings.cooldownMinutes) phút", value: $settings.cooldownMinutes, in: 5...1440)
            ForEach($settings.rules) { $rule in
                VStack(alignment: .leading, spacing: 5) {
                    Toggle("Bật quy tắc", isOn: $rule.enabled)
                    TextField("Từ khóa", text: $rule.keyword)
                        .textFieldStyle(LiquidGlassTextFieldStyle())
                    TextField("Nội dung trả lời", text: $rule.replyText)
                        .textFieldStyle(LiquidGlassTextFieldStyle())
                    Picker("Cách khớp", selection: $rule.matchMode) {
                        Text("Chứa").tag("contains"); Text("Chính xác").tag("exact"); Text("Bắt đầu").tag("prefix")
                    }
                    Picker("Phạm vi", selection: $rule.scope) {
                        Text("Cá nhân").tag("direct"); Text("Nhóm").tag("group"); Text("Tất cả").tag("all")
                    }
                    Button("Xóa quy tắc", role: .destructive) { settings.rules.removeAll { $0.id == rule.id } }
                }.padding(8).border(Color.secondary.opacity(0.2))
            }
            HStack {
                Button("Thêm quy tắc") { settings.rules.append(ZaloKeywordRule()) }.disabled(settings.rules.count >= 50)
                Button("Lưu trên máy") {
                    Task {
                        busy = true
                        defer { busy = false }
                        do { settings = try await api.saveKeywordSettings(settings); status = "Đã lưu." }
                        catch { status = error.localizedDescription }
                    }
                }.disabled(!loaded)
                Button("Kiểm tra lần gửi cuối") {
                    Task {
                        do { delivery = try await api.keywordDelivery() }
                        catch { status = error.localizedDescription }
                    }
                }
            }
            if let delivery, delivery.attemptAt > 0 {
                Text("\(delivery.state == "sent" ? "Đã gửi" : "Chưa xác nhận được") · \(Date(timeIntervalSince1970: Double(delivery.attemptAt) / 1000).formatted())")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Divider()
            DisclosureGroup("Trả lời tự động Zalo Business") {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Quy tắc trên máy chủ có thể chạy khi ứng dụng đóng và cần tài khoản Zalo Business.")
                        .font(.caption).foregroundStyle(.secondary)
                    Button("Tải quy tắc máy chủ") { Task { await loadBusiness() } }
                    ForEach(business, id: \.id) { reply in
                        HStack {
                            Text(reply.content).lineLimit(2)
                            Spacer()
                            Button("Sửa") { editing = BusinessEditorItem(reply: reply) }
                            if let id = reply.id { Button("Xóa", role: .destructive) { deleting = id } }
                        }
                    }
                    Button("Tạo quy tắc máy chủ") { editing = BusinessEditorItem(reply: ZaloBusinessReply()) }
                }
            }
            if let status { Text(status).font(.caption).foregroundStyle(.secondary) }
        }
        .buttonStyle(LiquidGlassCompactButtonStyle())
        .disabled(busy)
        .task {
            do { settings = try await api.keywordSettings(); loaded = true }
            catch { status = error.localizedDescription }
        }
        .sheet(item: $editing) { item in
            ZaloBusinessReplyEditor(reply: item.reply) { reply in
                try await api.saveBusinessReply(reply)
                await loadBusiness()
            }
        }
        .confirmationDialog("Xóa quy tắc trên máy chủ?", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }
        )) {
            Button("Xóa", role: .destructive) {
                guard let id = deleting else { return }
                deleting = nil
                Task {
                    do { try await api.deleteBusinessReply(id); await loadBusiness() }
                    catch { status = error.localizedDescription }
                }
            }
            Button("Hủy", role: .cancel) { deleting = nil }
        }
    }
    private func loadBusiness() async {
        do { business = try await api.businessReplies(); status = nil }
        catch { status = error.localizedDescription }
    }
}

private struct ZaloBusinessReplyEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var reply: ZaloBusinessReply
    let save: (ZaloBusinessReply) async throws -> Void
    @State private var uidText = ""
    @State private var recurrenceText = ""
    @State private var error: String?
    @State private var busy = false
    private func date(_ key: WritableKeyPath<ZaloBusinessReply, Int64>) -> Binding<Date> {
        Binding(get: { Date(timeIntervalSince1970: Double(reply[keyPath: key]) / 1000) },
                set: { reply[keyPath: key] = Int64($0.timeIntervalSince1970 * 1000) })
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Trả lời tự động Zalo Business").font(.headline)
            Toggle("Bật trên máy chủ", isOn: $reply.enable)
            TextEditor(text: $reply.content)
                .scrollContentBackground(.hidden)
                .padding(8)
                .frame(height: 100)
                .liquidGlassInputContainer(cornerRadius: 10, isFocused: false)
            DatePicker("Bắt đầu", selection: date(\.startTime))
            DatePicker("Kết thúc", selection: date(\.endTime))
            Picker("Đối tượng", selection: $reply.scope) {
                Text("Tất cả").tag(0); Text("Người lạ").tag(1)
                Text("Bạn bè đã chọn").tag(2); Text("Trừ bạn bè đã chọn").tag(3)
            }
            if reply.scope >= 2 {
                TextField("ID bạn bè, cách nhau bằng dấu phẩy", text: $uidText)
                    .textFieldStyle(LiquidGlassTextFieldStyle())
            }
            TextField("RRULE, mỗi dòng một lịch lặp", text: $recurrenceText, axis: .vertical)
                .lineLimit(2...5)
                .textFieldStyle(LiquidGlassTextFieldStyle())
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                Button("Hủy") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Lưu trên máy chủ") {
                    Task {
                        busy = true
                        defer { busy = false }
                        var value = reply
                        value.uids = uidText.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                        value.recurrence = recurrenceText.split(separator: "\n").map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                        do { try await save(value); dismiss() } catch { self.error = error.localizedDescription }
                    }
                }.disabled(busy || reply.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || reply.endTime <= reply.startTime)
            }
        }.padding(20).frame(width: 420)
        .liquidGlassSurface(cornerRadius: 16, shadowRadius: 10, shadowY: 5)
        .buttonStyle(LiquidGlassCompactButtonStyle())
        .onAppear { uidText = reply.uids.joined(separator: ", "); recurrenceText = reply.recurrence.joined(separator: "\n") }
    }
}
