import SwiftUI

struct ZaloQuickMessagesPicker: View {
    let api: ZaloAPI
    let onSelect: (ZaloQuickMessage) -> Void
    let onSelectLocal: (ZaloLocalQuickReply) -> Void

    @State private var localReplies: [ZaloLocalQuickReply] = []
    @State private var quickMessages: [ZaloQuickMessage] = []
    @State private var query = ""
    @State private var loading = true
    @State private var error: String?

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
                SolarIcon(name: .chatRoundDots, size: 18).foregroundStyle(Color.accentColor)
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
                                    Button { onSelectLocal(item) } label: {
                                        HStack(spacing: 10) {
                                            SolarIcon(name: .reply, size: 16).foregroundStyle(Color.accentColor)
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text("/\(item.shortcut)")
                                                    .font(.googleSans(size: 12, weight: .semibold))
                                                Text(item.text).font(.googleSans(size: 11)).foregroundStyle(.secondary).lineLimit(2)
                                            }
                                            Spacer(minLength: 0)
                                        }
                                        .padding(.horizontal, 10).padding(.vertical, 8)
                                        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            if !filteredRemote.isEmpty {
                                sectionTitle("Tin nhắn Zalo")
                                ForEach(filteredRemote) { item in
                                    Button { onSelect(item) } label: {
                                        HStack(spacing: 10) {
                                            SolarIcon(name: item.type == 1 ? .gallery : .send, size: 16).foregroundStyle(Color.accentColor)
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(item.keyword.isEmpty ? item.message.title : item.keyword)
                                                    .font(.googleSans(size: 12, weight: .semibold)).lineLimit(1)
                                                if !item.message.title.isEmpty {
                                                    Text(item.message.title).font(.googleSans(size: 11)).foregroundStyle(.secondary).lineLimit(2)
                                                }
                                            }
                                            Spacer(minLength: 0)
                                        }
                                        .padding(.horizontal, 10).padding(.vertical, 8)
                                        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                        .padding(.trailing, 10)
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 260, alignment: loading ? .center : .top)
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
        do {
            async let local = api.localQuickReplies()
            async let remote = api.quickMessages()
            let (localItems, remoteItems) = try await (local, remote)
            localReplies = localItems
            quickMessages = remoteItems
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}
