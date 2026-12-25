import AppKit
import SwiftUI

struct ZaloContactPicker: View {
    let api: ZaloAPI
    let onSelect: (ZaloContactChoice) -> Void
    @State private var contacts: [ZaloContactChoice] = []
    @State private var query = ""
    @State private var loading = true
    @State private var error: String?

    private var filtered: [ZaloContactChoice] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return q.isEmpty ? contacts : contacts.filter {
            $0.title.localizedStandardContains(q) || ($0.phoneNumber?.contains(q) ?? false)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 9) {
                SolarIcon(name: .userID, size: 18).foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Gửi danh thiếp").font(.googleSans(size: 15, weight: .semibold))
                    Text("Chọn một liên hệ trong danh bạ Zalo")
                        .font(.googleSans(size: 11)).foregroundStyle(.secondary)
                }
                Spacer()
            }
            PickerSearchField(text: $query, placeholder: "Tìm theo tên hoặc số điện thoại")
            Group {
                if loading {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity, minHeight: 80)
                } else if let error {
                    VStack(spacing: 8) {
                        Text(error).font(.googleSans(size: 12)).foregroundStyle(.secondary)
                        Button("Thử lại") { Task { await load() } }
                            .buttonStyle(LiquidGlassCompactButtonStyle())
                    }.frame(maxWidth: .infinity, minHeight: 90)
                } else if filtered.isEmpty {
                    Text("Không tìm thấy liên hệ").font(.googleSans(size: 12)).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 90)
                } else {
                    CustomScrollView(showsIndicators: true) {
                        LazyVStack(alignment: .leading, spacing: 5) {
                            ForEach(filtered) { contact in
                                Button { onSelect(contact) } label: {
                                    HStack(spacing: 10) {
                                        CachedAvatarView(urlString: contact.avatarURL, title: contact.title, size: 34)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(contact.title).font(.googleSans(size: 12, weight: .medium)).lineLimit(1)
                                            if let phone = contact.phoneNumber?.trimmingCharacters(in: .whitespacesAndNewlines), !phone.isEmpty {
                                                Text(phone).font(.googleSans(size: 10)).foregroundStyle(.secondary).lineLimit(1)
                                            }
                                        }
                                        Spacer(minLength: 0)
                                        Image(systemName: "chevron.right").font(.system(size: 10)).foregroundStyle(.secondary)
                                    }
                                    .padding(.horizontal, 9).padding(.vertical, 7)
                                    .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                }
                                .buttonStyle(.plain)
                            }
                        }.padding(.trailing, 20)
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 270, alignment: loading ? .center : .top)
        }
        .padding(14)
        .frame(width: 320)
        .buttonStyle(LiquidGlassCompactButtonStyle())
        .task { await load() }
    }

    private func load() async {
        loading = true
        defer { loading = false }
        do { contacts = try await api.contacts(); error = nil }
        catch { self.error = error.localizedDescription }
    }
}
