import SwiftUI

struct ZaloDirectoryListsView: View {
    let api: ZaloAPI
    @State private var invitations: [ZaloDirectoryItem] = []
    @State private var blocked: [ZaloDirectoryItem] = []
    @State private var page = 0
    @State private var moreBlocked = true
    @State private var busy = false
    @State private var error: String?
    @State private var pendingJoin: ZaloDirectoryItem?
    @State private var pendingUnblock: ZaloDirectoryItem?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Lời mời vào nhóm").font(.headline)
                Spacer()
                Button("Làm mới") { Task { await reload() } }.disabled(busy)
            }
            if invitations.isEmpty { Text("Chưa có lời mời hiển thị").foregroundStyle(.secondary) }
            ForEach(invitations) { item in
                row(item) {
                    Button("Tham gia") { pendingJoin = item }.disabled(busy)
                }
            }
            Text("Danh sách lời mời nhóm có thể chưa đầy đủ.")
                .font(.caption).foregroundStyle(.secondary)
            Divider()
            Text("Liên hệ đã chặn").font(.headline)
            if blocked.isEmpty { Text("Chưa có liên hệ hiển thị").foregroundStyle(.secondary) }
            ForEach(blocked) { item in
                row(item) {
                    Button("Bỏ chặn") { pendingUnblock = item }.disabled(busy)
                }
            }
            if moreBlocked {
                Button("Tải thêm") { Task { await loadBlocked() } }.disabled(busy)
            }
            if busy { ProgressView().controlSize(.small) }
            if let error { Text(error).foregroundStyle(.secondary) }
        }
        .buttonStyle(LiquidGlassCompactButtonStyle())
        .task { await reload() }
        .alert("Tham gia nhóm?", isPresented: Binding(
            get: { pendingJoin != nil }, set: { if !$0 { pendingJoin = nil } }
        )) {
            Button("Tham gia") {
                if let item = pendingJoin { Task { await join(item) } }
                pendingJoin = nil
            }
            Button("Hủy", role: .cancel) { pendingJoin = nil }
        } message: { Text(pendingJoin?.title ?? "") }
        .alert("Bỏ chặn liên hệ?", isPresented: Binding(
            get: { pendingUnblock != nil }, set: { if !$0 { pendingUnblock = nil } }
        )) {
            Button("Bỏ chặn") {
                if let item = pendingUnblock { Task { await unblock(item) } }
                pendingUnblock = nil
            }
            Button("Hủy", role: .cancel) { pendingUnblock = nil }
        } message: { Text(pendingUnblock?.title ?? "") }
    }

    private func row<Actions: View>(_ item: ZaloDirectoryItem, @ViewBuilder actions: () -> Actions) -> some View {
        HStack {
            CachedAvatarView(urlString: item.avatar, title: item.title, size: 30)
            Text(item.title).lineLimit(1)
            Spacer()
            actions()
        }
    }

    @MainActor private func reload() async {
        guard !busy else { return }
        busy = true
        error = nil
        defer { busy = false }
        do { invitations = try await api.groupInvitations().items }
        catch { self.error = error.localizedDescription }
        page = 0; blocked = []; moreBlocked = true
        await fetchBlocked()
    }

    @MainActor private func loadBlocked() async {
        guard !busy, moreBlocked else { return }
        busy = true
        error = nil
        defer { busy = false }
        await fetchBlocked()
    }

    @MainActor private func fetchBlocked() async {
        do {
            let result = try await api.blockedContacts(page: page + 1)
            let existing = Set(blocked.map(\.id))
            let new = result.items.filter { !existing.contains($0.id) }
            blocked += new
            page += 1
            moreBlocked = !new.isEmpty && page < 1000
        } catch { self.error = error.localizedDescription }
    }

    @MainActor private func join(_ item: ZaloDirectoryItem) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            try await api.joinGroupInvitation(item.id)
            invitations.removeAll { $0.id == item.id }
            error = nil
        } catch { self.error = error.localizedDescription }
    }

    @MainActor private func unblock(_ item: ZaloDirectoryItem) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            try await api.friendAction(userID: item.id, action: "unblock")
            blocked.removeAll { $0.id == item.id }
            error = nil
        } catch { self.error = error.localizedDescription }
    }
}
