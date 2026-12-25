import SwiftUI

struct ZaloQuickReplySettings: View {
    let api: ZaloAPI
    @State private var items: [ZaloLocalQuickReply] = []
    @State private var editing: ZaloLocalQuickReply?
    @State private var deleting: ZaloLocalQuickReply?
    @State private var error: String?
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Tin nhanh trên máy, dùng bằng / trong ô soạn.")
                .font(.caption).foregroundStyle(.secondary)
            ForEach(items) { item in
                HStack {
                    VStack(alignment: .leading) {
                        Text("/" + item.shortcut).font(.headline)
                        Text(item.text).lineLimit(2).font(.caption)
                    }
                    Spacer()
                    Button("Sửa") { editing = item }
                    Button("Xóa", role: .destructive) { deleting = item }
                }
            }
            if let error { Text(error).font(.caption).foregroundStyle(.red) }
            Button("Thêm tin nhanh…") {
                editing = ZaloLocalQuickReply(id: UUID().uuidString, shortcut: "", text: "")
            }
        }
        .buttonStyle(LiquidGlassCompactButtonStyle())
        .disabled(busy)
        .task { await reload() }
        .sheet(item: $editing) { item in
            ZaloQuickReplyEditor(item: item) { value in
                let saved = try await api.saveLocalQuickReply(value)
                if let index = items.firstIndex(where: { $0.id == saved.id }) { items[index] = saved }
                else { items.append(saved) }
                items.sort { $0.shortcut < $1.shortcut }
            }
        }
        .confirmationDialog("Xóa tin nhanh?", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }
        )) {
            Button("Xóa", role: .destructive) {
                guard let item = deleting else { return }
                deleting = nil
                Task {
                    busy = true
                    defer { busy = false }
                    do {
                        try await api.deleteLocalQuickReply(item.id)
                        items.removeAll { $0.id == item.id }
                        error = nil
                    } catch { self.error = error.localizedDescription }
                }
            }
            Button("Hủy", role: .cancel) { deleting = nil }
        }
    }

    private func reload() async {
        do { items = try await api.localQuickReplies(); error = nil }
        catch { self.error = error.localizedDescription }
    }
}

struct ZaloQuickReplyEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var item: ZaloLocalQuickReply
    var accent: Color = .accentColor
    let save: (ZaloLocalQuickReply) async throws -> Void
    @State private var error: String?
    @State private var busy = false

    private var sanitizedShortcut: String {
        let trimmed = item.shortcut.trimmingCharacters(in: .whitespacesAndNewlines)
        return String(trimmed.drop(while: { $0 == "/" }))
    }

    private var canSave: Bool {
        !sanitizedShortcut.isEmpty &&
            !sanitizedShortcut.contains(where: \.isWhitespace) &&
            !sanitizedShortcut.contains("/") &&
            !item.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            !busy
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                SolarIcon(name: .chatRoundDots, size: 18)
                    .foregroundStyle(accent)
                Text("Tin nhắn nhanh")
                    .font(.googleSans(size: 15, weight: .semibold))
                Spacer()
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Phím tắt")
                    .font(.googleSans(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                HStack(spacing: 4) {
                    Text("/")
                        .font(.googleSans(size: 13.5, weight: .semibold))
                        .foregroundStyle(accent)
                        .padding(.leading, 10)
                    TextField("vidu", text: $item.shortcut)
                        .textFieldStyle(.plain)
                        .font(.googleSans(size: 13))
                        .padding(.vertical, 8)
                        .padding(.trailing, 10)
                }
                .liquidGlassInputContainer(cornerRadius: 10, isFocused: false, accent: accent)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Nội dung")
                    .font(.googleSans(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                TextEditor(text: $item.text)
                    .font(.googleSans(size: 13))
                    .frame(height: 140)
                    .scrollContentBackground(.hidden)
                    .padding(8)
                    .liquidGlassInputContainer(cornerRadius: 10, isFocused: false, accent: accent)
            }

            if let error {
                Text(error)
                    .font(.googleSans(size: 11.5))
                    .foregroundStyle(.red)
            }

            HStack {
                Button("Hủy") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(LiquidGlassCompactButtonStyle())
                Spacer()
                Button("Lưu") {
                    Task {
                        busy = true
                        defer { busy = false }
                        do {
                            var payload = item
                            payload.shortcut = sanitizedShortcut
                            try await save(payload)
                            dismiss()
                        } catch {
                            self.error = error.localizedDescription
                        }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(LiquidGlassCompactButtonStyle(accent: accent))
                .disabled(!canSave)
            }
        }
        .padding(20)
        .frame(width: 380)
        .liquidGlassSurface(cornerRadius: 16, shadowRadius: 10, shadowY: 5)
    }
}
