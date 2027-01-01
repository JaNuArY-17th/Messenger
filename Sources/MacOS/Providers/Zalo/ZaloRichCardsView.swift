import AppKit
import MapKit
import SwiftUI

/// Zalo-specific contact card ("Danh thiếp Zalo") inspired by zalolite ContactCard.swift.
struct ZaloContactCardView: View {
    let attachment: MessageAttachment
    var onOpenDirect: ((String, String, String?) -> Void)? = nil
    var onAddFriend: ((String) async -> Bool)? = nil
    var onPreviewQR: ((String) -> Void)? = nil
    @State private var requested = false
    @State private var addFriendFailed = false

    private var userID: String {
        if !attachment.id.isEmpty { return attachment.id }
        return attachment.previewDescription ?? ""
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 12) {
                HStack(spacing: 10) {
                    CachedAvatarView(urlString: attachment.previewURL, title: attachment.title ?? "Zalo", size: 42)
                        .overlay { Circle().strokeBorder(.white.opacity(0.65), lineWidth: 1.5) }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(attachment.title ?? "Danh thiếp Zalo")
                            .font(.googleSans(size: 14, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(2)
                        Text("Danh thiếp Zalo")
                            .font(.googleSans(size: 11.5))
                            .foregroundStyle(.white.opacity(0.85))
                    }
                }
                Spacer(minLength: 8)
                if !attachment.url.isEmpty {
                    CachedAvatarView(urlString: attachment.url, title: "QR", size: 46)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .onTapGesture { onPreviewQR?(attachment.url) }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                LinearGradient(
                    colors: [Color(red: 0.13, green: 0.36, blue: 0.85), Color(red: 0.20, green: 0.50, blue: 0.95)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )

            if !userID.isEmpty {
                HStack(spacing: 0) {
                    Button {
                        addFriendFailed = false
                        Task {
                            let ok = await (onAddFriend?(userID) ?? false)
                            if ok {
                                requested = true
                            } else {
                                addFriendFailed = true
                            }
                        }
                    } label: {
                        Text(requested ? "Đã gửi lời mời" : (addFriendFailed ? "Thử lại" : "Kết bạn"))
                            .font(.googleSans(size: 12.5, weight: .semibold))
                            .foregroundStyle(requested ? AnyShapeStyle(.secondary) : AnyShapeStyle(addFriendFailed ? Color.red : Color.accentColor))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(requested)

                    Divider().frame(height: 18)

                    Button {
                        onOpenDirect?(userID, attachment.title ?? userID, attachment.previewURL)
                    } label: {
                        Text("Nhắn tin")
                            .font(.googleSans(size: 12.5, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .frame(width: 280)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        }
        .liquidGlassSurface(cornerRadius: 14, shadowRadius: 8, shadowY: 3)
    }
}

/// Compact Zalo call card (audio / video / missed / declined) inspired by zalolite MediaCards.swift.
struct ZaloCallCardView: View {
    let attachment: MessageAttachment
    let isOutgoing: Bool
    var chatBackground: Color? = nil
    var accent: Color = .accentColor
    @Environment(\.colorScheme) private var colorScheme

    private var isVideo: Bool { attachment.id == "video" }
    private var title: String { attachment.title ?? (isVideo ? "Cuộc gọi video" : "Cuộc gọi thoại") }
    private var displayTitle: String {
        guard let dur = attachment.fileSize, dur > 0 else { return title }
        let formatted = String(format: "%d:%02d", dur / 60, dur % 60)
        for separator in [" · ", " - "] {
            let suffix = separator + formatted
            if title.hasSuffix(suffix) {
                return String(title.dropLast(suffix.count))
            }
        }
        return title.replacingOccurrences(
            of: #"\s*[·\-]\s*\d+:\d{2}$"#,
            with: "",
            options: .regularExpression
        )
    }
    private var callState: ZaloCallState { ZaloCallState.resolve(title: title, isOutgoing: isOutgoing) }

    var body: some View {
        HStack(spacing: 10) {
            ZaloCallStatusIcon(state: callState, isVideo: isVideo)
            VStack(alignment: .leading, spacing: 2) {
                Text(displayTitle)
                    .font(.googleSans(size: 13, weight: .semibold))
                    .foregroundStyle(chatBackground == nil ? Color.primary : ZaloCallCardStyle.textColor(background: chatBackground, scheme: colorScheme))
                if let dur = attachment.fileSize, dur > 0 {
                    Text(String(format: "%d:%02d", dur / 60, dur % 60))
                        .font(.googleSans(size: 11))
                        .foregroundStyle(chatBackground == nil ? Color.secondary : ZaloCallCardStyle.textColor(background: chatBackground, scheme: colorScheme).opacity(0.75))
                }
                Button("Gọi lại") {
                    NotificationCenter.default.post(name: .zaloCallAgain, object: isVideo)
                }
                .buttonStyle(.borderless)
                .font(.caption)
                .foregroundStyle(accent)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background { ZaloCallCardStyle(background: chatBackground, accent: accent) }
    }
}

/// Centered muted notice pill for Zalo group system notices.
struct ZaloSystemNoticeRow: View {
    let text: String

    var body: some View {
        HStack {
            Spacer(minLength: 24)
            Text(text)
                .font(.googleSans(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 12)
                .padding(.vertical, 4)
                .liquidGlassPill()
            Spacer(minLength: 24)
        }
        .padding(.vertical, 4)
    }
}

extension Notification.Name {
    static let zaloScrollToMessage = Notification.Name("ZaloScrollToMessage")
    static let zaloCallAgain = Notification.Name("ZaloCallAgain")
}

/// In-conversation search bar (`n/N`, Enter / ⇧Enter, Esc).
struct ZaloInChatSearchBar: View {
    @Binding var query: String
    let matches: [InThreadMessageMatch]
    @Binding var currentIndex: Int
    var emptyHint: String? = nil
    let onJump: (String) -> Void
    let onClose: () -> Void
    @FocusState private var isFocused: Bool

    private var counterText: String {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return "" }
        guard !matches.isEmpty else { return "0/0" }
        return "\(currentIndex + 1)/\(matches.count)"
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.secondary)

            TextField("Tìm trong hội thoại…", text: $query)
                .textFieldStyle(.plain)
                .font(.googleSans(size: 13))
                .focused($isFocused)
                .onSubmit {
                    step(delta: NSEvent.modifierFlags.contains(.shift) ? -1 : 1)
                }

            if !counterText.isEmpty {
                if matches.isEmpty, let emptyHint, !emptyHint.isEmpty {
                    Text(emptyHint)
                        .font(.googleSans(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Text(counterText)
                    .font(.googleSans(size: 11.5, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }

            Button { step(delta: -1) } label: {
                Image(systemName: "chevron.up")
                    .font(.system(size: 11, weight: .semibold))
            }
            .buttonStyle(.plain)
            .disabled(matches.isEmpty)
            .help("Kết quả mới hơn (⇧Enter)")

            Button { step(delta: 1) } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 11, weight: .semibold))
            }
            .buttonStyle(.plain)
            .disabled(matches.isEmpty)
            .help("Kết quả cũ hơn (Enter)")

            Button(action: onClose) {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.escape, modifiers: [])
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .liquidGlassSurface(cornerRadius: 10, shadowRadius: 8, shadowY: 3)
        .overlay(alignment: .bottom) { Divider() }
        .onAppear { isFocused = true }
    }

    private func step(delta: Int) {
        guard !matches.isEmpty else { return }
        let next = (currentIndex + delta + matches.count) % matches.count
        currentIndex = next
        onJump(matches[next].id)
    }
}

/// Profile popover shown when clicking a Zalo `@mention` in chat (inspired by zalolite re-notes/88).
struct ZaloMentionProfilePopover: View {
    let userID: String
    let name: String
    let avatarURL: String?
    let onMessage: () -> Void
    let onAddFriend: () async -> Bool
    let onClose: () -> Void
    @State private var requested = false
    @State private var requesting = false
    @State private var detailedProfile: DetailedZaloProfile?

    init(
        userID: String,
        name: String,
        avatarURL: String?,
        onMessage: @escaping () -> Void,
        onAddFriend: @escaping () async -> Bool,
        onClose: @escaping () -> Void
    ) {
        self.userID = userID
        self.name = name
        self.avatarURL = avatarURL
        self.onMessage = onMessage
        self.onAddFriend = onAddFriend
        self.onClose = onClose
    }

    init(
        userID: String,
        name: String,
        avatarURL: String?,
        onMessage: @escaping () -> Void,
        onAddFriend: @escaping () -> Void,
        onClose: @escaping () -> Void
    ) {
        self.init(
            userID: userID,
            name: name,
            avatarURL: avatarURL,
            onMessage: onMessage,
            onAddFriend: {
                onAddFriend()
                return true
            },
            onClose: onClose
        )
    }

    private struct DetailedZaloProfile: Decodable {
        let userID: String
        let displayName: String
        let avatarURL: String?
        let status: String?
        let isOfficial: Bool?
        let friendship: String?
    }

    var body: some View {
        let shownName = (detailedProfile?.displayName.isEmpty == false) ? detailedProfile!.displayName : name
        let shownAvatar = detailedProfile?.avatarURL ?? avatarURL
        let isOfficial = detailedProfile?.isOfficial == true
        let isFriend = detailedProfile?.friendship == "friend"

        VStack(spacing: 12) {
            HStack(spacing: 10) {
                CachedAvatarView(urlString: shownAvatar, title: shownName, size: 42)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text(shownName)
                            .font(.googleSans(size: 14, weight: .semibold))
                            .lineLimit(2)
                        if isOfficial {
                            Image(systemName: "checkmark.seal.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(.blue)
                        }
                    }
                    if let status = detailedProfile?.status, !status.isEmpty {
                        Text(status)
                            .font(.googleSans(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    } else {
                        Text("ID: \(userID)")
                            .font(.googleSans(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
            }

            HStack(spacing: 8) {
                if !isOfficial && !isFriend {
                    Button {
                        Task {
                            requesting = true
                            defer { requesting = false }
                            if await onAddFriend() {
                                requested = true
                            }
                        }
                    } label: {
                        Text(requested ? "Đã gửi lời mời" : "Kết bạn")
                            .font(.googleSans(size: 12, weight: .semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(LiquidGlassCompactButtonStyle())
                    .disabled(requested || requesting)
                }

                Button {
                    onMessage()
                    onClose()
                } label: {
                    Text("Nhắn tin")
                        .font(.googleSans(size: 12, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(LiquidGlassCompactButtonStyle(accent: .accentColor))
            }
        }
        .padding(14)
        .frame(width: 260)
        .task(id: userID) {
            guard let socketPath = BackendProcess.shared.socketPath,
                  !userID.isEmpty else { return }
            let api = BackendAPIClient(socketPath: socketPath, accountID: BackendProcess.shared.activeAccountID)
            detailedProfile = try? await api.get("/v1/zalo/profile/" + api.encodedPathSegment(userID))
        }
    }
}

/// Interactive MapKit card for Zalo `chat.location` / `chat.location.new` messages.
struct ZaloLocationCardView: View {
    let attachment: MessageAttachment
    let maxWidth: CGFloat

    private var coordinate: CLLocationCoordinate2D? {
        guard let desc = attachment.previewDescription else { return nil }
        let parts = desc.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count == 2, let lat = Double(parts[0]), let lon = Double(parts[1]) else { return nil }
        return CLLocationCoordinate2D(latitude: lat, longitude: lon)
    }

    var body: some View {
        Button {
            if let url = URL(string: attachment.url) {
                SafeURLOpener.open(url)
            }
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                if let coord = coordinate {
                    let region = MKCoordinateRegion(
                        center: coord,
                        span: MKCoordinateSpan(latitudeDelta: 0.01, longitudeDelta: 0.01)
                    )
                    Map(initialPosition: .region(region), interactionModes: []) {
                        Marker(attachment.title ?? "Location", coordinate: coord)
                    }
                    .frame(width: maxWidth, height: 136)
                    .clipped()
                }
                HStack(spacing: 8) {
                    Image(systemName: "mappin.and.ellipse")
                        .foregroundStyle(.red)
                    Text(attachment.title ?? "Vị trí được chia sẻ")
                        .font(.googleSans(size: 12.5, weight: .medium))
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
            }
            .frame(width: maxWidth, alignment: .leading)
            .liquidGlassSurface(cornerRadius: 12, shadowRadius: 0, shadowY: 0)
        }
        .buttonStyle(.plain)
    }
}

/// Multi-part Official Account / e-card / broadcast card (`chat.list.action`, `chat.ecard`, `chat.webcontent`).
struct ZaloBoardCardView: View {
    let attachment: MessageAttachment
    let maxWidth: CGFloat

    @State private var broadcastText: String?
    @State private var broadcastBanner: String?
    @State private var parts: [Part]

    private struct Part: Decodable {
        let title: String?
        let desc: String?
        let thumb: String?
        let url: String?
        let header: Bool?
    }

    private struct ZinstantSummary: Decodable {
        let text: String
        let bannerURL: String
    }

    init(attachment: MessageAttachment, maxWidth: CGFloat) {
        self.attachment = attachment
        self.maxWidth = maxWidth
        _parts = State(initialValue: Self.decodeParts(from: attachment))
    }

    private static func decodeParts(from attachment: MessageAttachment) -> [Part] {
        guard attachment.kind == "board",
              let raw = attachment.previewDescription?.data(using: .utf8),
              let decoded = try? JSONDecoder().decode([Part].self, from: raw) else {
            return []
        }
        return decoded
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !parts.isEmpty {
                ForEach(Array(parts.enumerated()), id: \.offset) { idx, part in
                    Button {
                        if let raw = part.url, let url = URL(string: raw) {
                            SafeURLOpener.open(url)
                        }
                    } label: {
                        if part.header == true || idx == 0 {
                            VStack(alignment: .leading, spacing: 6) {
                                if let thumb = part.thumb, !thumb.isEmpty {
                                    CachedPhotoView(urlString: thumb, maxWidth: maxWidth, ratio: 16/9, cornerRadius: 0) {}
                                }
                                VStack(alignment: .leading, spacing: 3) {
                                    if let title = part.title, !title.isEmpty {
                                        Text(title).font(.googleSans(size: 13, weight: .semibold)).lineLimit(2)
                                    }
                                    if let desc = part.desc, !desc.isEmpty {
                                        Text(desc).font(.googleSans(size: 12)).foregroundStyle(.secondary).lineLimit(3)
                                    }
                                }
                                .padding(.horizontal, 10)
                                .padding(.bottom, 8)
                            }
                        } else {
                            Divider()
                            HStack(spacing: 8) {
                                if let title = part.title, !title.isEmpty {
                                    Text(title).font(.googleSans(size: 12.5)).lineLimit(2).multilineTextAlignment(.leading)
                                }
                                Spacer(minLength: 4)
                                if let thumb = part.thumb, !thumb.isEmpty {
                                    CachedPhotoView(urlString: thumb, maxWidth: 42, ratio: 1, cornerRadius: 6) {}
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                        }
                    }
                    .buttonStyle(.plain)
                }
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    if let banner = broadcastBanner ?? attachment.previewURL, !banner.isEmpty {
                        CachedPhotoView(urlString: banner, maxWidth: maxWidth, ratio: 16/9, cornerRadius: 0) {}
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        if let title = attachment.title, !title.isEmpty {
                            Text(title).font(.googleSans(size: 13, weight: .semibold)).lineLimit(2)
                        }
                        if let bodyText = broadcastText ?? attachment.previewDescription, !bodyText.isEmpty {
                            Text(bodyText).font(.googleSans(size: 12)).foregroundStyle(.secondary).lineLimit(6)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.bottom, 10)
                }
            }
        }
        .frame(width: maxWidth, alignment: .leading)
        .liquidGlassSurface(cornerRadius: 12, shadowRadius: 0, shadowY: 0)
        .onChange(of: attachment.previewDescription) { _, _ in
            parts = Self.decodeParts(from: attachment)
        }
        .task(id: attachment.playableURL) {
            guard let pageURL = attachment.playableURL,
                  let parsedURL = URL(string: pageURL),
                  parsedURL.scheme?.lowercased() == "https",
                  parsedURL.host?.lowercased() == "zinst-stc.zadn.vn",
                  let socketPath = BackendProcess.shared.socketPath else { return }
            let api = BackendAPIClient(socketPath: socketPath, accountID: BackendProcess.shared.activeAccountID)
            if let summary: ZinstantSummary = try? await api.get("/v1/zalo/zinstant?url=" + api.encodedPathSegment(pageURL)) {
                if !summary.text.isEmpty { broadcastText = summary.text }
                if !summary.bannerURL.isEmpty { broadcastBanner = summary.bannerURL }
            }
        }
    }
}

struct ZaloFileTypeBadge: Equatable {
    let label: String
    let ext: String
    let color: Color

    static func resolve(filename: String?, mimeType: String? = nil) -> ZaloFileTypeBadge {
        let rawExt = ((filename ?? "") as NSString).pathExtension.lowercased()
        let ext = rawExt.isEmpty ? extensionFromMime(mimeType) : rawExt
        switch ext {
        case "doc", "docx", "rtf", "odt":
            return ZaloFileTypeBadge(label: "W", ext: ext.uppercased(), color: Color(red: 0.17, green: 0.49, blue: 0.91))
        case "pdf":
            return ZaloFileTypeBadge(label: "PDF", ext: "PDF", color: Color(red: 0.90, green: 0.22, blue: 0.21))
        case "xls", "xlsx", "xlsm", "csv", "ods":
            return ZaloFileTypeBadge(label: "X", ext: ext.uppercased(), color: Color(red: 0.18, green: 0.49, blue: 0.20))
        case "ppt", "pptx", "key", "odp":
            return ZaloFileTypeBadge(label: "P", ext: ext.uppercased(), color: Color(red: 0.96, green: 0.49, blue: 0.00))
        case "zip", "rar", "7z", "tar", "gz", "tgz", "bz2":
            return ZaloFileTypeBadge(label: "ZIP", ext: ext.uppercased(), color: Color(red: 0.48, green: 0.12, blue: 0.64))
        case "html", "htm", "css", "js", "ts", "tsx", "jsx", "json", "xml", "yml", "yaml", "swift", "go", "py", "rs", "sh", "sql":
            return ZaloFileTypeBadge(label: "</>", ext: ext.uppercased(), color: Color(red: 0.33, green: 0.43, blue: 0.48))
        case "txt", "md", "log":
            return ZaloFileTypeBadge(label: "TXT", ext: ext.uppercased(), color: Color(red: 0.38, green: 0.47, blue: 0.54))
        case "mp3", "wav", "m4a", "aac", "flac", "ogg":
            return ZaloFileTypeBadge(label: "♪", ext: ext.uppercased(), color: Color(red: 0.00, green: 0.59, blue: 0.53))
        case "dmg", "pkg", "app", "exe", "msi", "apk", "ipa":
            return ZaloFileTypeBadge(label: "APP", ext: ext.uppercased(), color: Color(red: 0.27, green: 0.35, blue: 0.39))
        default:
            let short = ext.isEmpty ? "FILE" : String(ext.prefix(4)).uppercased()
            return ZaloFileTypeBadge(label: short, ext: ext.isEmpty ? "FILE" : ext.uppercased(), color: Color(red: 0.42, green: 0.46, blue: 0.51))
        }
    }

    private static func extensionFromMime(_ mime: String?) -> String {
        guard let mime = mime?.lowercased() else { return "" }
        if mime.contains("pdf") { return "pdf" }
        if mime.contains("word") || mime.contains("msword") { return "docx" }
        if mime.contains("excel") || mime.contains("spreadsheet") { return "xlsx" }
        if mime.contains("powerpoint") || mime.contains("presentation") { return "pptx" }
        if mime.contains("zip") { return "zip" }
        if mime.contains("html") { return "html" }
        return ""
    }
}

/// Zalo-style file attachment card with type badge (W, PDF, X, P, ZIP),
/// formatted file size, and open/download action.
struct ZaloFileCardView: View {
    let attachment: MessageAttachment
    let isOutgoing: Bool
    var timestampText: String = ""
    var maxWidth: CGFloat = 300
    var onOpen: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled

    private var badge: ZaloFileTypeBadge {
        ZaloFileTypeBadge.resolve(filename: attachment.title ?? URL(string: attachment.url)?.lastPathComponent, mimeType: attachment.mimeType)
    }

    private var displayTitle: String {
        let t = (attachment.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty { return t }
        let last = URL(string: attachment.url)?.lastPathComponent ?? ""
        return last.isEmpty ? "Tệp đính kèm" : last
    }

    private var formattedSize: String? {
        guard let bytes = attachment.fileSize, bytes > 0 else { return nil }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private var subtitleText: String {
        if let size = formattedSize {
            return "\(size) · \(badge.ext)"
        }
        return badge.ext
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let preview = attachment.previewURL, !preview.isEmpty {
                CachedPhotoView(urlString: preview, maxWidth: maxWidth, ratio: 16/9, cornerRadius: 0) {}
                    .frame(width: maxWidth, height: 124)
                    .clipped()
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(badge.color)
                        .frame(width: 38, height: 38)
                        .overlay {
                            Text(badge.label)
                                .font(.system(size: badge.label.count >= 3 ? 11 : 17, weight: .bold, design: .rounded))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                        }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(displayTitle)
                            .font(.googleSans(size: 13, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                            .truncationMode(.middle)
                        Text(subtitleText)
                            .font(.googleSans(size: 11.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Button(action: openFile) {
                        Image(systemName: "arrow.down.circle")
                            .font(.system(size: 18, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 28, height: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Mở tệp")
                }
                if !timestampText.isEmpty {
                    Text(timestampText)
                        .font(.googleSans(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
        }
        .frame(width: maxWidth, alignment: .leading)
        .background { cardBackgroundView }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            if liquidGlassEnabled {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(cardBorderStyle, lineWidth: 0.9)
            }
        }
        .shadow(
            color: liquidGlassEnabled ? Color.black.opacity(colorScheme == .dark ? 0.24 : 0.08) : .clear,
            radius: liquidGlassEnabled ? 8 : 0,
            y: liquidGlassEnabled ? 3 : 0
        )
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .onTapGesture(perform: openFile)
    }

    @ViewBuilder
    private var cardBackgroundView: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        if liquidGlassEnabled {
            Color.clear
                .nativeGlass(in: shape)
                .overlay {
                    if isOutgoing {
                        shape.fill(Color.accentColor.opacity(colorScheme == .dark ? 0.12 : 0.06))
                    }
                }
        } else {
            shape.fill(solidCardBackground)
        }
    }

    private var solidCardBackground: Color {
        switch (isOutgoing, colorScheme) {
        case (true, .dark):
            return Color(.sRGB, red: 0.13, green: 0.21, blue: 0.34, opacity: 1)
        case (true, _):
            return Color(.sRGB, red: 0.89, green: 0.94, blue: 1.00, opacity: 1)
        case (false, .dark):
            return Color(.sRGB, white: 0.24, opacity: 1)
        case (false, _):
            return Color(.sRGB, white: 0.94, opacity: 1)
        }
    }

    private var cardBorderStyle: AnyShapeStyle {
        if liquidGlassEnabled {
            let topOpacity: Double = colorScheme == .dark ? 0.26 : 0.65
            let bottomOpacity: Double = colorScheme == .dark ? 0.06 : 0.10
            let tint = isOutgoing ? Color.accentColor.opacity(colorScheme == .dark ? 0.45 : 0.32) : Color.white.opacity(topOpacity)
            return AnyShapeStyle(LinearGradient(
                colors: [tint, Color.primary.opacity(bottomOpacity)],
                startPoint: .top,
                endPoint: .bottom
            ))
        }
        switch (isOutgoing, colorScheme) {
        case (true, .dark):
            return AnyShapeStyle(Color.accentColor.opacity(0.45))
        case (true, _):
            return AnyShapeStyle(Color.accentColor.opacity(0.30))
        case (false, .dark):
            return AnyShapeStyle(Color.white.opacity(0.10))
        case (false, _):
            return AnyShapeStyle(Color.black.opacity(0.08))
        }
    }

    private func openFile() {
        if attachment.url.hasPrefix("messengernative-media://") {
            onOpen()
        } else if let url = URL(string: attachment.url) {
            SafeURLOpener.open(url)
        } else {
            onOpen()
        }
    }
}
