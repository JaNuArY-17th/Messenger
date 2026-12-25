import SwiftUI

struct ZaloQuickMessagesPicker: View {
    let api: ZaloAPI
    var accent: Color = .accentColor
    let onSelect: (ZaloQuickMessage) -> Void
    let onSelectLocal: (ZaloLocalQuickReply) -> Void
    var onAdd: (() -> Void)? = nil

    @Environment(\.colorScheme) private var colorScheme
    @State private var localReplies: [ZaloLocalQuickReply] = []
    @State private var quickMessages: [ZaloQuickMessage] = []
    @State private var query = ""
    @State private var loading = true
    @State private var error: String?
    @State private var hoveredID: String?
    @State private var isAddHovered = false

    private var filteredLocal: [ZaloLocalQuickReply] {
        let value = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? localReplies : localReplies.filter {
            $0.shortcut.localizedCaseInsensitiveContains(value) || $0.text.localizedCaseInsensitiveContains(value)
        }
    }

    private var filteredRemote: [ZaloQuickMessage] {
        let value = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let available = quickMessages.filter { $0.type == 0 || $0.type == 1 }
        return value.isEmpty ? available : available.filter {
            $0.keyword.localizedCaseInsensitiveContains(value) || $0.message.title.localizedCaseInsensitiveContains(value)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 9) {
                SolarIcon(name: .chatRoundDots, size: 18).foregroundStyle(accent)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Tin nhắn nhanh").font(.googleSans(size: 15, weight: .semibold))
                    Text("Chọn nội dung để chèn vào cuộc trò chuyện")
                        .font(.googleSans(size: 11)).foregroundStyle(.secondary)
                }
                Spacer()
            }
            PickerSearchField(text: $query, placeholder: "Tìm tin nhắn nhanh")
            Group {
                if loading {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity, minHeight: 80)
                } else if let error {
                    VStack(spacing: 8) {
                        Text(error).font(.googleSans(size: 12)).foregroundStyle(.secondary)
                        Button("Thử lại") { Task { await load() } }
                            .buttonStyle(LiquidGlassCompactButtonStyle())
                    }.frame(maxWidth: .infinity, minHeight: 90)
                } else if filteredLocal.isEmpty && filteredRemote.isEmpty {
                    Text("Không tìm thấy tin nhắn nhanh")
                        .font(.googleSans(size: 12)).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 90)
                } else {
                    CustomScrollView(showsIndicators: true) {
                        LazyVStack(alignment: .leading, spacing: 6) {
                            if !filteredLocal.isEmpty {
                                sectionTitle("Trả lời trên máy")
                                ForEach(filteredLocal) { item in
                                    let rowID = "local-\(item.id)"
                                    Button { onSelectLocal(item) } label: {
                                        HStack(spacing: 10) {
                                            SolarIcon(name: .reply, size: 16).foregroundStyle(accent)
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(ZaloSlashCommandItem.displayCommand(item.shortcut))
                                                    .font(.googleSans(size: 12, weight: .semibold))
                                                Text(item.text).font(.googleSans(size: 11)).foregroundStyle(.secondary).lineLimit(2)
                                            }
                                            Spacer(minLength: 0)
                                        }
                                        .padding(.horizontal, 10).padding(.vertical, 8)
                                        .background {
                                            if hoveredID == rowID {
                                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                    .fill(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.06))
                                            }
                                        }
                                        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                    }
                                    .buttonStyle(.plain)
                                    .onHover { hovering in
                                        if hovering { hoveredID = rowID }
                                        else if hoveredID == rowID { hoveredID = nil }
                                    }
                                }
                            }
                            if !filteredRemote.isEmpty {
                                sectionTitle("Tin nhắn Zalo")
                                ForEach(filteredRemote) { item in
                                    let rowID = "remote-\(item.id)"
                                    Button { onSelect(item) } label: {
                                        HStack(spacing: 10) {
                                            SolarIcon(name: item.type == 1 ? .gallery : .send, size: 16).foregroundStyle(accent)
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(ZaloSlashCommandItem.displayCommand(item.keyword, fallback: item.message.title))
                                                    .font(.googleSans(size: 12, weight: .semibold)).lineLimit(1)
                                                if !item.message.title.isEmpty {
                                                    Text(item.message.title).font(.googleSans(size: 11)).foregroundStyle(.secondary).lineLimit(2)
                                                }
                                            }
                                            Spacer(minLength: 0)
                                        }
                                        .padding(.horizontal, 10).padding(.vertical, 8)
                                        .background {
                                            if hoveredID == rowID {
                                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                    .fill(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.06))
                                            }
                                        }
                                        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                    }
                                    .buttonStyle(.plain)
                                    .onHover { hovering in
                                        if hovering { hoveredID = rowID }
                                        else if hoveredID == rowID { hoveredID = nil }
                                    }
                                }
                            }
                        }
                        .padding(.trailing, 10)
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 240, alignment: loading ? .center : .top)

            if let onAdd {
                Divider()
                    .opacity(colorScheme == .dark ? 0.45 : 0.65)
                Button(action: onAdd) {
                    HStack(spacing: 8) {
                        SolarIcon(name: .addCircle, size: 16)
                            .foregroundStyle(accent)
                        Text("Thêm lệnh mới")
                            .font(.googleSans(size: 12.5, weight: .medium))
                            .foregroundStyle(.primary)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background {
                        if isAddHovered {
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.06))
                        }
                    }
                    .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                }
                .buttonStyle(.plain)
                .onHover { isAddHovered = $0 }
            }
        }
        .padding(14)
        .frame(width: 320)
        .buttonStyle(LiquidGlassCompactButtonStyle())
        .task { await load() }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title.uppercased())
            .font(.googleSans(size: 10, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 3).padding(.top, 4)
    }

    @MainActor private func load() async {
        loading = true
        defer { loading = false }
        var errors: [String] = []
        do {
            localReplies = try await api.localQuickReplies()
        } catch is CancellationError {
            return
        } catch {
            errors.append(error.localizedDescription)
        }
        do {
            quickMessages = try await api.quickMessages()
        } catch is CancellationError {
            return
        } catch {
            errors.append(error.localizedDescription)
        }
        self.error = errors.isEmpty ? nil : errors.joined(separator: "\n")
    }
}
