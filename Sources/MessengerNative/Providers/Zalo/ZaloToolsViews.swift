import AppKit
import SwiftUI

/// Phone-number friend lookup and incoming/outgoing friend requests manager for Zalo.
struct ZaloPhoneLookupAndRequestsView: View {
    let api: ZaloAPI
    @State private var phoneQuery = ""
    @State private var lookupResult: ZaloPhoneLookupResult?
    @State private var lookupError: String?
    @State private var requests: ZaloFriendRequestsResult?
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Tìm bạn qua SĐT & Lời mời kết bạn")
                .font(.googleSans(size: 14, weight: .semibold))
            HStack(spacing: 8) {
                TextField("Nhập số điện thoại...", text: $phoneQuery)
                    .textFieldStyle(.roundedBorder)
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
                        Task {
                            try? await api.friendAction(userID: uid, action: "send")
                            await loadRequests()
                        }
                    }
                    .buttonStyle(.borderedProminent)
                }
                .padding(8)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
            } else if let lookupError {
                Text(lookupError).font(.googleSans(size: 12)).foregroundStyle(.secondary)
            }

            if let received = requests?.received, !received.isEmpty {
                Text("Lời mời đã nhận").font(.googleSans(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                ForEach(received) { req in
                    let name = req.displayName ?? req.zaloName ?? req.id
                    HStack(spacing: 8) {
                        CachedAvatarView(urlString: req.avatar, title: name, size: 28)
                        Text(name).font(.googleSans(size: 12.5)).lineLimit(1)
                        Spacer()
                        Button("Đồng ý") {
                            Task {
                                try? await api.friendAction(userID: req.id, action: "accept")
                                await loadRequests()
                            }
                        }
                        .buttonStyle(.bordered)
                    }
                }
            }
            if let sent = requests?.sent, !sent.isEmpty {
                Text("Lời mời đã gửi").font(.googleSans(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                ForEach(sent) { req in
                    let name = req.displayName ?? req.zaloName ?? req.id
                    HStack(spacing: 8) {
                        CachedAvatarView(urlString: req.avatar, title: name, size: 28)
                        Text(name).font(.googleSans(size: 12.5)).lineLimit(1)
                        Spacer()
                        Button("Thu hồi") {
                            Task {
                                try? await api.friendAction(userID: req.id, action: "undo")
                                await loadRequests()
                            }
                        }
                        .buttonStyle(.bordered)
                    }
                }
            }
        }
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
        requests = try? await api.friendRequests()
    }
}

/// Group invite link and note creation controls for Zalo group threads.
struct ZaloGroupToolsView: View {
    let api: ZaloAPI
    let groupID: String
    @State private var linkResult: ZaloGroupLinkResult?
    @State private var noteTitle = ""
    @State private var statusText: String?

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
                        Task {
                            try? await api.disableGroupLink(groupID: groupID)
                            linkResult = try? await api.groupLinkDetail(groupID: groupID)
                        }
                    }
                } else {
                    Text("Liên kết chưa bật").font(.googleSans(size: 12)).foregroundStyle(.secondary)
                    Spacer()
                    Button("Bật liên kết") {
                        Task {
                            linkResult = try? await api.enableGroupLink(groupID: groupID)
                        }
                    }
                }
            }

            Text("Tạo ghi chú nhóm").font(.googleSans(size: 13, weight: .semibold))
            HStack(spacing: 8) {
                TextField("Nội dung ghi chú...", text: $noteTitle)
                    .textFieldStyle(.roundedBorder)
                Button("Đăng") {
                    let trimmed = noteTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return }
                    Task {
                        try? await api.createGroupNote(groupID: groupID, title: trimmed, pin: false)
                        noteTitle = ""
                        statusText = "Đã đăng ghi chú"
                    }
                }
                .disabled(noteTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if let statusText {
                Text(statusText).font(.googleSans(size: 11)).foregroundStyle(.secondary)
            }
        }
        .task(id: groupID) {
            linkResult = try? await api.groupLinkDetail(groupID: groupID)
        }
    }
}
