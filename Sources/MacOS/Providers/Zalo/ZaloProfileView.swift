import AppKit
import SwiftUI

private struct ZaloContactProfile: Decodable, Sendable {
    let userID: String
    let displayName: String
    let zaloName: String?
    let avatarURL: String?
    let coverURL: String?
    let phoneNumber: String?
    let status: String?
    let gender: Int?
    let sdob: String?
    let isOfficial: Bool?
    let friendship: String?
    let fullProfile: Bool?
    let profileState: String?
}

struct ZaloProfileView: View {
    let threadID: String
    let fallbackName: String
    let api: ZaloAPI
    var onClose: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var profile: ZaloContactProfile?
    @State private var failed = false
    @State private var loading = true

    private var displayedName: String {
        guard let name = profile?.displayName, !name.isEmpty else { return fallbackName }
        return name
    }

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Text("Hồ sơ Zalo").font(.googleSans(size: 15, weight: .semibold))
                Spacer()
                CloseCircleButton(
                    size: 24,
                    iconSize: 10,
                    accessibilityLabelText: "Đóng",
                    action: handleClose
                )
                .keyboardShortcut(.cancelAction)
            }
            ZaloProfileCover(rawURL: profile?.coverURL, client: api.client)
                .frame(height: 150)
                .clipShape(RoundedRectangle(cornerRadius: 12))
            HStack(spacing: 12) {
                CachedAvatarView(urlString: profile?.avatarURL, title: displayedName, size: 54)
                VStack(alignment: .leading, spacing: 3) {
                    Text(displayedName).font(.googleSans(size: 17, weight: .semibold)).lineLimit(2)
                    if let zaloName = profile?.zaloName, !zaloName.isEmpty, zaloName != displayedName {
                        Text(zaloName).font(.googleSans(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            if profile?.isOfficial == true {
                Label("Tài khoản chính thức", systemImage: "checkmark.seal.fill")
                    .font(.googleSans(size: 11, weight: .medium)).foregroundStyle(Color.accentColor)
            }
            if loading {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, minHeight: 54)
            } else if failed {
                VStack(spacing: 8) {
                    Text("Không tải được hồ sơ Zalo.").font(.googleSans(size: 12)).foregroundStyle(.secondary)
                    Button("Thử lại") { Task { await loadProfile() } }
                        .buttonStyle(LiquidGlassCompactButtonStyle())
                }.frame(maxWidth: .infinity, minHeight: 66)
            } else if let profile {
                CustomScrollView(showsIndicators: true) {
                    VStack(alignment: .leading, spacing: 7) {
                        if let status = profile.status, !status.isEmpty {
                            ZaloProfileFieldRow(title: "Trạng thái", value: status)
                        }
                        ZaloProfileFieldRow(title: "ID Zalo", value: profile.userID)
                        if let phone = profile.phoneNumber, !phone.isEmpty {
                            ZaloProfileFieldRow(title: "Số điện thoại", value: phone)
                        }
                        if let gender = profile.gender {
                            ZaloProfileFieldRow(title: "Giới tính", value: genderLabel(gender))
                        }
                        if let birthday = profile.sdob, !birthday.isEmpty {
                            ZaloProfileFieldRow(title: "Ngày sinh", value: birthdayLabel(birthday))
                        }
                        if let relationship = relationshipLabel(profile.friendship) {
                            ZaloProfileFieldRow(title: "Quan hệ", value: relationship)
                        }
                        if profile.profileState == "limited" {
                            profileNotice("Zalo chỉ trả về hồ sơ rút gọn cho liên hệ này.")
                        } else if profile.profileState == "cached" {
                            profileNotice("Đang hiển thị thông tin cơ bản đã lưu trong danh sách chat.")
                        } else if profile.profileState == "unavailable" {
                            profileNotice("Hiện chưa nhận được thông tin hồ sơ từ Zalo.")
                        } else if profile.fullProfile == false {
                            profileNotice("Một số trường hồ sơ không được Zalo trả về.")
                        }
                    }
                    .padding(.trailing, 18)
                }
                .frame(maxHeight: 250)
            }
        }
        .padding(22)
        .frame(width: 380)
        .liquidGlassSurface(cornerRadius: 16, shadowRadius: 10, shadowY: 5)
        .task(id: threadID) { await loadProfile() }
    }

    private func handleClose() {
        if let onClose {
            onClose()
        } else {
            dismiss()
        }
    }

    private func loadProfile() async {
        profile = nil
        loading = true
        failed = false
        defer { if !Task.isCancelled { loading = false } }
        do {
            let result: ZaloContactProfile = try await api.client.get("/v1/zalo/profile/" + api.client.encodedPathSegment(threadID))
            guard !Task.isCancelled else { return }
            profile = result
        } catch {
            if !Task.isCancelled { failed = true }
        }
    }

    private func genderLabel(_ value: Int) -> String {
        switch value {
        case 0: "Nam"
        case 1: "Nữ"
        default: "Khác (\(value))"
        }
    }

    private func birthdayLabel(_ raw: String) -> String {
        let parts = raw.split(separator: "/").compactMap { Int($0) }
        guard parts.count == 3 else { return raw }
        return "\(parts[0]) tháng \(parts[1]), \(parts[2])"
    }

    private func relationshipLabel(_ value: String?) -> String? {
        switch value {
        case "friend": "Bạn bè"
        case "outgoing": "Đã gửi lời mời kết bạn"
        case "incoming": "Có lời mời kết bạn"
        case "none": "Chưa kết bạn"
        default: nil
        }
    }

    private func profileNotice(_ text: String) -> some View {
        Text(text)
            .font(.googleSans(size: 11))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }
}

private struct ZaloProfileFieldRow: View {
    let title: String
    let value: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Text(title).foregroundStyle(.secondary).frame(width: 96, alignment: .leading)
            Text(value).foregroundStyle(.primary).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.googleSans(size: 11.5))
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }
}

private struct ZaloProfileCover: View {
    let rawURL: String?
    let client: BackendAPIClient
    @State private var image: NSImage?

    var body: some View {
        ZStack {
            Color.accentColor.opacity(0.12)
            if let image {
                Image(nsImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: "person.crop.rectangle").font(.largeTitle).foregroundStyle(.secondary)
            }
        }
        .clipped()
        .task(id: rawURL) {
            image = nil
            guard let rawURL, let url = URL(string: rawURL), ZaloMediaLoader.accepts(url) else { return }
            ZaloMediaLoader.shared.register(rawURL, client: client)
            guard let data = try? await ZaloMediaLoader.shared.data(from: url), !Task.isCancelled else { return }
            image = NSImage(data: data)
        }
    }
}
