import SwiftUI

extension ZaloStore {
    func rescheduleLocalReminders() async {
        guard let api, let account, NotificationManager.shared.isEnabled(for: .zalo),
              let reminders = try? await api.allLocalReminders() else { return }
        for item in reminders where !item.completed && item.remindAt > Int64(Date().timeIntervalSince1970 * 1000) {
            guard self.account == account, !Task.isCancelled else { return }
            _ = try? await NotificationManager.shared.scheduleZaloReminder(item, account: account)
        }
    }
}

struct ZaloLocalRemindersView: View {
    let api: ZaloAPI
    let threadID: String
    @State private var items: [ZaloLocalReminder] = []
    @State private var editing: ZaloLocalReminder?
    @State private var deleting: ZaloLocalReminder?
    @State private var status: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(items) { item in
                HStack {
                    Button {
                        var updated = item
                        updated.completed.toggle()
                        Task {
                            do { try await save(updated) }
                            catch { status = error.localizedDescription }
                        }
                    } label: {
                        Image(systemName: item.completed ? "checkmark.circle.fill" : "circle")
                    }.buttonStyle(.plain)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.title)
                            .font(.googleSans(size: 12.5, weight: .medium))
                            .strikethrough(item.completed)
                        Text(Date(timeIntervalSince1970: Double(item.remindAt) / 1000).formatted(date: .abbreviated, time: .shortened))
                            .font(.googleSans(size: 11.5)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Sửa") { editing = item }
                    Button("Xóa", role: .destructive) { deleting = item }
                }
            }
            Button("Thêm nhắc hẹn trên máy…") {
                editing = ZaloLocalReminder(id: UUID().uuidString, threadID: threadID, title: "",
                    remindAt: Int64(Date().addingTimeInterval(3600).timeIntervalSince1970 * 1000), completed: false)
            }
            if let status { Text(status).font(.googleSans(size: 12)).foregroundStyle(.secondary) }
        }
        .font(.googleSans(size: 12.5))
        .buttonStyle(LiquidGlassCompactButtonStyle())
        .task(id: threadID) { await reload() }
        .sheet(item: $editing) { item in
            ZaloLocalReminderEditor(item: item) { value in try await save(value) }
        }
        .confirmationDialog("Xóa nhắc hẹn trên máy?", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }
        )) {
            Button("Xóa", role: .destructive) {
                guard let item = deleting else { return }
                deleting = nil
                Task {
                    do {
                        try await api.deleteLocalReminder(thread: threadID, id: item.id)
                        if let account = api.client.accountID { NotificationManager.shared.removeZaloReminder(item.id, account: account) }
                        await reload()
                    } catch { status = error.localizedDescription }
                }
            }
            Button("Hủy", role: .cancel) { deleting = nil }
        }
    }

    private func reload() async {
        do { items = try await api.localReminders(thread: threadID) }
        catch { status = error.localizedDescription }
    }

    private func save(_ item: ZaloLocalReminder) async throws {
        let saved = try await api.saveLocalReminder(item)
        if let account = api.client.accountID {
            do {
                let scheduled = try await NotificationManager.shared.scheduleZaloReminder(saved, account: account)
                status = saved.completed || scheduled ? nil : "Đã lưu. Thông báo chưa được lên lịch."
            } catch { status = "Đã lưu nhưng không lên lịch được thông báo." }
        }
        await reload()
    }
}

private struct ZaloLocalReminderEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var item: ZaloLocalReminder
    let save: (ZaloLocalReminder) async throws -> Void
    @State private var busy = false
    @State private var errorText: String?
    private var date: Binding<Date> {
        Binding(get: { Date(timeIntervalSince1970: Double(item.remindAt) / 1000) },
                set: { item.remindAt = Int64($0.timeIntervalSince1970 * 1000) })
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Nhắc hẹn trên máy").font(.headline)
            TextField("Nội dung", text: $item.title)
                .textFieldStyle(LiquidGlassTextFieldStyle())
            DatePicker("Thời gian", selection: date)
            Toggle("Đã hoàn thành", isOn: $item.completed)
            if let errorText {
                Text(errorText).font(.caption).foregroundStyle(.red)
            }
            HStack {
                Button("Hủy") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Lưu") {
                    Task {
                        busy = true
                        errorText = nil
                        defer { busy = false }
                        do {
                            try await save(item)
                            dismiss()
                        } catch {
                            errorText = error.localizedDescription
                        }
                    }
                }.keyboardShortcut(.defaultAction)
                .disabled(busy || item.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                          (!item.completed && Double(item.remindAt) / 1000 <= Date().timeIntervalSince1970))
            }
        }.padding(20).frame(width: 380)
        .liquidGlassSurface(cornerRadius: 16, shadowRadius: 10, shadowY: 5)
        .buttonStyle(LiquidGlassCompactButtonStyle())
    }
}
