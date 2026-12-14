import Foundation

public enum AppLanguage: String, CaseIterable, Identifiable, Sendable {
    case system
    case vietnamese
    case english

    public var id: String { rawValue }

    public var resolved: AppLanguage {
        switch self {
        case .system:
            let preferred = Locale.preferredLanguages.first?.lowercased() ?? "en"
            return preferred.hasPrefix("vi") ? .vietnamese : .english
        case .vietnamese, .english:
            return self
        }
    }

    public func title(for displayLanguage: AppLanguage) -> String {
        let isVi = displayLanguage.resolved == .vietnamese
        switch self {
        case .system: return isVi ? "Hệ thống" : "System"
        case .vietnamese: return "Tiếng Việt"
        case .english: return "English"
        }
    }
}

public struct L10n: Sendable {
    public let isVietnamese: Bool

    public init(language: AppLanguage) {
        self.isVietnamese = language.resolved == .vietnamese
    }

    public func text(_ vi: String, _ en: String) -> String {
        isVietnamese ? vi : en
    }

    // MARK: - Folders & Navigation
    public func folderTitle(_ folder: InboxFolder) -> String {
        switch folder {
        case .chats: text("Đoạn chat", "Chats")
        case .marketplace: "Marketplace"
        case .requests: text("Tin nhắn chờ", "Requests")
        case .archive: text("Kho lưu trữ", "Archive")
        }
    }

    // MARK: - Common
    public var close: String { text("Đóng", "Close") }
    public var cancel: String { text("Hủy", "Cancel") }
    public var retry: String { text("Thử lại", "Retry") }
    public var delete: String { text("Xóa", "Delete") }
    public var search: String { text("Tìm kiếm", "Search") }
    public var settings: String { text("Cài đặt", "Settings") }
    public var signOut: String { text("Đăng xuất", "Sign out") }
    public var account: String { text("Tài khoản", "Account") }
    public var messengerAccount: String { text("Tài khoản Messenger", "Messenger account") }

    // MARK: - Sidebar & Search
    public var newChat: String { text("Đoạn chat mới", "New chat") }
    public var searchMessenger: String { text("Tìm kiếm trên Messenger", "Search Messenger") }
    public var filterAll: String { text("Tất cả", "All") }
    public func filterUnread(_ count: Int) -> String {
        if count > 0 {
            return isVietnamese ? "Chưa đọc (\(count))" : "Unread (\(count))"
        }
        return text("Chưa đọc", "Unread")
    }
    public var noConversations: String { text("Không có đoạn chat nào", "No Conversations") }
    public var connecting: String { text("Đang kết nối…", "Connecting…") }
    public var tryAnotherFilter: String { text("Thử từ khóa hoặc bộ lọc khác.", "Try another search or filter.") }
    public var waitingSession: String { text("Đang chờ phiên Messenger.", "Waiting for Messenger session.") }
    public var remoteResultsHeader: String { text("KẾT QUẢ MESSENGER", "MESSENGER RESULTS") }
    public var tapToOpen: String { text("Nhấn để mở", "Tap to open") }
    public var e2eeBadge: String { text("Được mã hóa đầu cuối", "End-to-end encrypted") }
    public var mutedBadge: String { text("Đã tắt thông báo", "Muted") }

    // MARK: - Chat & Composer
    public var noThreadSelected: String { text("Chưa chọn đoạn chat nào", "No conversation selected") }
    public var typingIndicator: String { text("Đang nhập…", "Typing…") }
    public var audioCall: String { text("Gọi thoại", "Audio call") }
    public var videoCall: String { text("Gọi video", "Video call") }
    public var threadInfoHelp: String { text("Thông tin về cuộc trò chuyện", "Conversation information") }
    public var dropFileToSend: String { text("Thả tệp để gửi", "Drop file to send") }
    public var retryLoadOlder: String { text("Thử tải tin nhắn cũ", "Retry loading older messages") }
    public var noOlderMessages: String { text("Đã đến tin nhắn cũ nhất", "No older messages") }
    public var messagePlaceholder: String { text("Tin nhắn", "Message") }
    public var attachFile: String { text("Đính kèm tệp", "Attach file") }
    public var sendPhoto: String { text("Gửi ảnh", "Send photo") }
    public var insertEmoji: String { text("Chèn biểu tượng cảm xúc", "Insert emoji") }
    public var sendQuickReaction: String { text("Gửi cảm xúc nhanh", "Send quick reaction") }
    public var sendShortcut: String { text("Gửi (Return)", "Send (Return)") }
    public var attachmentLabel: String { text("Tệp đính kèm", "Attachment") }
    public func replyingTo(_ name: String) -> String {
        text("Đang trả lời \(name)", "Replying to \(name)")
    }
    public var yourself: String { text("chính bạn", "yourself") }
    public var messageWord: String { text("tin nhắn", "message") }
    public var copyText: String { text("Sao chép văn bản", "Copy Text") }
    public var reply: String { text("Trả lời", "Reply") }
    public var react: String { text("Bày tỏ cảm xúc", "React") }
    public var more: String { text("Thêm", "More") }
    public var sendingStatus: String { text("Đang gửi", "Sending") }
    public var sentStatus: String { text("Đã gửi", "Sent") }
    public var deliveredStatus: String { text("Đã nhận", "Delivered") }
    public func seenBy(_ names: String) -> String {
        text("Đã xem bởi \(names)", "Seen by \(names)")
    }
    public var failedStatus: String { text("Gửi thất bại", "Failed to send") }
    public var scrollToLatest: String { text("Tin nhắn mới nhất", "Latest messages") }
    public var loadingMessages: String { text("Đang tải tin nhắn...", "Loading messages...") }
    public var syncingEncryptedMessages: String { text("Đang đồng bộ tin nhắn mã hóa...", "Syncing encrypted messages...") }
    public var reloadingConversation: String { text("Đang tải lại đoạn chat...", "Reloading conversation...") }
    public var messagesNotLoadedYet: String { text("Chưa tải được tin nhắn", "Messages haven't loaded yet") }
    public var reloadChat: String { text("Tải lại đoạn chat", "Reload Chat") }
    public var restoreEncryptedMessages: String { text("Khôi phục tin nhắn mã hóa", "Restore Encrypted Messages") }

    // MARK: - Thread Info
    public var profileButton: String { text("Trang cá nhân", "Profile") }
    public var muteButton: String { text("Tắt thông báo", "Mute") }
    public var unmuteButton: String { text("Bật thông báo", "Unmute") }
    public var infoChatSection: String { text("Thông tin về đoạn chat", "Chat info") }
    public var mediaSection: String { text("File phương tiện và file", "Media & files") }
    public var privacySection: String { text("Quyền riêng tư và hỗ trợ", "Privacy & support") }
    public var noSharedMedia: String { text("Chưa có file phương tiện nào trong đoạn chat này.", "No shared media in this conversation yet.") }
    public var restoreEncrypted: String { text("Khôi phục tin nhắn đã mã hóa", "Restore encrypted messages") }
    public var resyncChat: String { text("Đồng bộ lại đoạn chat", "Resync conversation") }

    // MARK: - Settings
    public var appearanceTitle: String { text("Giao diện", "Appearance") }
    public var appearanceSubtitle: String { text("Chế độ màu, hiệu ứng kính và kiểu chữ", "Color scheme, glass and chat styling") }
    public var engineTitle: String { text("Hệ thống & Thông báo", "Engine & Notifications") }
    public var engineSubtitle: String { text("Kết nối, đồng bộ và thông báo macOS", "Connection, sync and macOS notifications") }
    public var languageLabel: String { text("Ngôn ngữ", "Language") }
    public var colorSchemeLabel: String { text("Chế độ màu", "Color Scheme") }
    public var liquidGlassLabel: String { text("Hiệu ứng Liquid Glass", "Liquid Glass") }
    public var notificationsSection: String { text("Thông báo hệ thống", "System Notifications") }
    public var enableNotificationsLabel: String { text("Bật thông báo macOS khi có tin nhắn mới", "Show macOS notifications for new messages") }
    public var notificationsHint: String { text("Các đoạn chat đã tắt thông báo sẽ không hiện thông báo hệ thống.", "Muted conversations will not trigger system notifications.") }

    // MARK: - Custom Fonts
    public var fontSectionTitle: String { text("Font chữ", "Font") }
    public var defaultFontName: String { text("Google Sans (Mặc định)", "Google Sans (Default)") }
    public var importFontButton: String { text("Tải font lên…", "Import Font…") }
    public var fontImportSubtitle: String {
        text(
            "Hỗ trợ .ttf, .otf, .ttc. Ký tự tiếng Việt bị thiếu sẽ tự động fallback về Google Sans.",
            "Supports .ttf, .otf, .ttc. Missing Vietnamese glyphs automatically fall back to Google Sans."
        )
    }
    public var vietnameseSupportedBadge: String { text("Việt hóa đầy đủ", "Vietnamese ready") }
    public var vietnameseFallbackBadge: String { text("Fallback Google Sans", "Fallback: Google Sans") }
    public var fontPreviewLabel: String { text("Xem trước", "Preview") }
    public var fontPreviewSample: String {
        text(
            "Tiếng Việt có dấu: Ăn cơm chưa bạn ơi? Đẹp quá!",
            "Vietnamese fallback: Tiếng Việt có dấu đầy đủ — Ăn cơm chưa?"
        )
    }
    public var removeFontHelp: String { text("Xóa font này", "Remove font") }

    // MARK: - Cookie Import Confirmation
    public var importConfirmTitle: String { text("Nhập phiên đăng nhập từ liên kết?", "Import session from link?") }
    public var importConfirmMessage: String {
        text(
            "Một liên kết bên ngoài muốn thay thế cookie phiên Messenger hiện tại của bạn. Chỉ tiếp tục nếu bạn tin tưởng nguồn này.",
            "An external link wants to replace your current Messenger session cookies. Only proceed if you trust this source."
        )
    }
    public var importConfirmAction: String { text("Nhập phiên", "Import Session") }

    // MARK: - Message Reactions Modal
    public var messageReactionsTitle: String { text("Cảm xúc về tin nhắn", "Message reactions") }
    public var allReactionsTab: String { text("Tất cả", "All") }
    public var clickToRemoveReaction: String { text("Nhấn để gỡ", "Click to remove") }
}
