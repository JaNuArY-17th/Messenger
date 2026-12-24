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
        case .contacts: text("Danh bạ", "Contacts")
        case .hidden: "Hidden"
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
    public var loginApprovalTitle: String { text("Chờ xác nhận đăng nhập", "Waiting for sign-in approval") }
    public var loginApprovalContinue: String { text("Tôi đã xác nhận, tiếp tục", "I approved, continue") }
    public var loginApprovalWaiting: String { text("Đang tự động kiểm tra xác nhận từ thiết bị khác…", "Automatically checking for approval on your other device…") }
    public var loginTryAnotherWay: String { text("Thử cách khác", "Try another way") }
    public var loginStepUnsupported: String {
        text(
            "Bước xác minh này cần một phiên đăng nhập web mà ứng dụng native hiện chưa hỗ trợ. Hãy hủy bước này và thử lại sau khi xử lý yêu cầu xác minh trong ứng dụng Messenger chính thức.",
            "This verification step requires a web sign-in session that the native app does not support yet. Cancel this step and retry after completing the verification in the official Messenger app."
        )
    }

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
    public var threadInfoHelp: String { text("Thông tin về cuộc trò chuyện", "Conversation information") }
    public var dropFileToSend: String { text("Thả tệp để gửi", "Drop file to send") }
    public var retryLoadOlder: String { text("Thử tải tin nhắn cũ", "Retry loading older messages") }
    public var noOlderMessages: String { text("Đã đến tin nhắn cũ nhất", "No older messages") }
    public var cachedHistoryOffline: String { text("Chưa kết nối · chỉ hiển thị tin đã lưu", "Not connected · showing cached messages") }
    public var beginningOfHistory: String { text("Đã đến đầu lịch sử trò chuyện", "Beginning of conversation history") }
    public var messagePlaceholder: String { text("Tin nhắn", "Message") }
    public var attachFile: String { text("Đính kèm tệp", "Attach file") }
    public var sendPhoto: String { text("Gửi ảnh", "Send photo") }
    public var sendSticker: String { text("Gửi sticker", "Send sticker") }
    public var sendGif: String { text("Gửi GIF", "Send GIF") }
    public var stickersPickerTitle: String { text("Sticker", "Stickers") }
    public var gifsPickerTitle: String { text("GIF", "GIFs") }
    public var noStickersYet: String { text("Sticker bạn nhận hoặc gửi trong các đoạn chat sẽ xuất hiện tại đây.", "Stickers you receive or send in your conversations will appear here.") }
    public var noGifsYet: String { text("GIF động từ các đoạn chat của bạn sẽ xuất hiện tại đây.", "Animated GIFs from your conversations will appear here.") }
    public var insertEmoji: String { text("Chèn biểu tượng cảm xúc", "Insert emoji") }
    public var sendQuickReaction: String { text("Gửi cảm xúc nhanh", "Send quick reaction") }
    public var sendShortcut: String { text("Gửi (Return)", "Send (Return)") }
    public var attachmentLabel: String { text("Tệp đính kèm", "Attachment") }
    public var uncertainSendWarning: String { text("Chưa xác định được tin trước đã gửi hay chưa. Hãy kiểm tra đoạn chat trước khi gửi lại.", "A previous send has an unknown result. Check this conversation before sending again.") }
    public var confirmSendDelivered: String { text("Đã xác nhận tin đã gửi", "Confirm it was delivered") }
    public var uncertainSendBadge: String { text("Cần kiểm tra trạng thái gửi", "Send status needs checking") }
    public var loadMoreConversations: String { text("Tải thêm đoạn chat", "Load more conversations") }
    public func replyingTo(_ name: String) -> String {
        text("Đang trả lời \(name)", "Replying to \(name)")
    }
    public var yourself: String { text("chính bạn", "yourself") }
    public var messageWord: String { text("tin nhắn", "message") }
    public var copyText: String { text("Sao chép văn bản", "Copy Text") }
    public var reply: String { text("Trả lời", "Reply") }
    public var react: String { text("Bày tỏ cảm xúc", "React") }
    public var editMessage: String { text("Chỉnh sửa", "Edit") }
    public var forwardMessage: String { text("Chuyển tiếp", "Forward") }
    public var pinnedMessage: String { text("Tin nhắn đã ghim", "Pinned message") }
    public var forwardTo: String { text("Chuyển tiếp đến", "Forward to") }
    public var searchConversations: String { text("Tìm đoạn chat", "Search conversations") }
    public var unsendConfirmTitle: String { text("Thu hồi tin nhắn?", "Unsend message?") }
    public var unsendConfirmBody: String { text("Tin nhắn sẽ bị thu hồi với mọi người trong đoạn chat.", "This removes the message for everyone in the conversation.") }
    public var forwardUncertain: String { text("Chưa rõ kết quả. Hãy kiểm tra đoạn chat trước khi gửi lại.", "Delivery is uncertain. Check the conversation before sending again.") }
    public var forwardSent: String { text("Đã gửi", "Sent") }
    public var forwardFailed: String { text("Gửi thất bại", "Failed") }
    public var forwardUnknown: String { text("Chưa rõ", "Uncertain") }
    public var noMatchingConversations: String { text("Không có đoạn chat phù hợp", "No matching conversations") }
    public var forwardSearchFailed: String { text("Không tải được đoạn chat. Hãy thử lại.", "Could not load conversations. Try again.") }
    public var createPoll: String { text("Tạo bình chọn", "Create poll") }
    public var pollQuestionPlaceholder: String { text("Câu hỏi bình chọn", "Poll question") }
    public var pollOptionPlaceholder: String { text("Lựa chọn", "Option") }
    public var addPollOption: String { text("Thêm lựa chọn", "Add option") }
    public var sendPoll: String { text("Gửi bình chọn", "Send poll") }
    public var pollOptionCountHint: String { text("Cần ít nhất 2 lựa chọn", "At least 2 options required") }
    public var stickerPacksTitle: String { text("Gói sticker", "Sticker packs") }
    public var recentStickersTitle: String { text("Sticker gần đây", "Recent stickers") }
    public var stickerSearchPlaceholder: String { text("Tìm sticker", "Search stickers") }
    public var stickerSearchHint: String { text("Nhập ít nhất 2 ký tự", "Enter at least 2 characters") }
    public var stickerSearchPartial: String { text("Một số gói chưa tải được", "Some packs could not be loaded") }
    public var gifSearchPlaceholder: String { text("Tìm GIF gần đây", "Search recent GIFs") }
    public var gifSearchTitle: String { text("Tìm GIF", "Search GIFs") }
    public var recentGifsTitle: String { text("Gần đây", "Recent") }
    public var editingBanner: String { text("Đang chỉnh sửa tin nhắn", "Editing message") }
    public var membersSection: String { text("Thành viên", "Members") }
    public var addMemberPlaceholder: String { text("Thêm thành viên…", "Add member…") }
    public var removeMemberLabel: String { text("Xóa khỏi nhóm", "Remove from group") }
    public var removeMemberConfirmTitle: String { text("Xóa thành viên?", "Remove member?") }
    public var removeMemberConfirmMessage: String { text("%1$@ sẽ bị xóa khỏi nhóm này.", "%1$@ will be removed from this group.") }
    public var adminBadgeLabel: String { text("Quản trị viên", "Admin") }
    public var selfBadgeLabel: String { text("Bạn", "You") }
    public var unsentDraftLabel: String { text("Chưa gửi", "Draft") }
    public var promoteAdminLabel: String { text("Đặt làm quản trị", "Make admin") }
    public var demoteAdminLabel: String { text("Bỏ quản trị", "Remove admin") }
    public var noMembersLabel: String { text("Chưa có thành viên nào được đồng bộ.", "No members synced yet.") }
    public var manageSection: String { text("Quản lý", "Manage") }
    public var renameThreadLabel: String { text("Đổi tên cuộc trò chuyện", "Rename conversation") }
    public var archiveThreadLabel: String { text("Lưu trữ cuộc trò chuyện", "Archive conversation") }
    public var acceptRequestLabel: String { text("Chấp nhận lời mời", "Accept request") }
    public var saveLabel: String { text("Lưu", "Save") }
    public var unsend: String { text("Thu hồi", "Unsend") }
    public var editedLabel: String { text("Đã chỉnh sửa", "Edited") }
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
    public var encryptedRestorePromptTitle: String { text("Cần khôi phục lịch sử mã hóa đầu cuối", "Encrypted history restore required") }
    public var encryptedRestorePromptBody: String { text("Nhập mã PIN hoặc mã khôi phục 40 ký tự để giải mã tin nhắn trong cuộc trò chuyện này.", "Enter your PIN or 40-character recovery code to decrypt messages in this conversation.") }

    // MARK: - Thread Info
    public var profileButton: String { text("Sao chép liên kết", "Copy profile link") }
    public var copyMessengerLink: String { text("Sao chép liên kết Messenger", "Copy Messenger link") }
    public var muteButton: String { text("Tắt thông báo", "Mute") }
    public var unmuteButton: String { text("Bật thông báo", "Unmute") }
    public var infoChatSection: String { text("Thông tin về đoạn chat", "Chat info") }
    public var customizeSection: String { text("Tùy chỉnh đoạn chat", "Customize chat") }
    public var mediaSection: String { text("File phương tiện và file", "Media & files") }
    public var privacySection: String { text("Quyền riêng tư và hỗ trợ", "Privacy & support") }
    public var themeApplied: String { text("Chủ đề đoạn chat đang áp dụng", "Chat theme applied") }
    public var quickEmojiLabel: String { text("Biểu tượng cảm xúc nhanh", "Quick reaction emoji") }
    public var defaultThemeLabel: String { text("Sử dụng giao diện mặc định", "Using default appearance") }
    public var noSharedMedia: String { text("Chưa có file phương tiện nào trong đoạn chat này.", "No shared media in this conversation yet.") }
    public var restoreEncrypted: String { text("Khôi phục tin nhắn đã mã hóa", "Restore encrypted messages") }
    public var resyncChat: String { text("Đồng bộ lại đoạn chat", "Resync conversation") }

    // MARK: - Settings
    public var generalTitle: String { text("Cài đặt chung", "General") }
    public var generalSubtitle: String { text("Khởi động và hành vi ứng dụng", "Startup and app behavior") }
    public var startAtLoginLabel: String { text("Khởi động cùng macOS", "Start at login") }
    public var startAtLoginHint: String { text("Tự động mở ứng dụng khi bạn đăng nhập vào máy.", "Automatically launch this app when you log in.") }
    public var startAtLoginRequiresApproval: String { text("Cần cho phép trong Cài đặt hệ thống → Mục đăng nhập.", "Allow in System Settings → Login Items.") }
    public var startAtLoginUnavailable: String { text("Chỉ khả dụng khi chạy từ gói ứng dụng (.app).", "Available when running from the packaged app (.app).") }
    public var platformLabel: String { text("Nền tảng", "Platform") }
    public var platformSubtitle: String { text("Cài đặt kết nối và đồng bộ cho từng nền tảng", "Connection and sync settings for each platform") }
    public var appearanceTitle: String { text("Giao diện", "Appearance") }
    public var appearanceSubtitle: String { text("Chế độ màu, hiệu ứng kính và kiểu chữ", "Color scheme, glass and chat styling") }
    public var notificationsTitle: String { text("Thông báo", "Notification") }
    public var notificationsSubtitle: String { text("Bật tắt thông báo toàn ứng dụng và từng nền tảng", "Manage app-wide and per-platform notifications") }
    public var perPlatformNotificationsSection: String { text("Thông báo theo nền tảng", "Per-Platform Notifications") }
    public var perPlatformNotificationsHint: String { text("Bật hoặc tắt thông báo macOS cho từng nền tảng riêng lẻ.", "Enable or disable macOS notifications for each platform.") }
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

    // MARK: - Message Reactions Modal
    public var messageReactionsTitle: String { text("Cảm xúc về tin nhắn", "Message reactions") }
    public var allReactionsTab: String { text("Tất cả", "All") }
    public var clickToRemoveReaction: String { text("Nhấn để gỡ", "Click to remove") }

}
