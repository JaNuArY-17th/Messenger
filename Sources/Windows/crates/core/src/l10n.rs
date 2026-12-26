//! Interface text in Vietnamese and English.
//!
//! [`tr`] uses the process-wide language set by [`set_language`]; pass a [`Language`] to
//! [`Key::text`] when the language must be explicit.

use std::sync::atomic::{AtomicU8, Ordering};

use serde::{Deserialize, Serialize};

use crate::model::InboxFolder;

/// A language the interface is written in.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Language {
    Vi,
    #[default]
    En,
}

impl Language {
    /// Picks one of two texts.
    pub fn pick<T>(self, vi: T, en: T) -> T {
        match self {
            Self::Vi => vi,
            Self::En => en,
        }
    }
}

/// The language setting as the user chose it.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum AppLanguage {
    /// Follow Windows.
    #[default]
    System,
    Vietnamese,
    English,
}

impl AppLanguage {
    pub const ALL: [Self; 3] = [Self::System, Self::Vietnamese, Self::English];

    pub fn resolved(self) -> Language {
        match self {
            Self::System => system_language(),
            Self::Vietnamese => Language::Vi,
            Self::English => Language::En,
        }
    }

    /// Name of this option in the settings, shown in `language`.
    pub fn title(self, language: Language) -> &'static str {
        match self {
            Self::System => language.pick("Hệ thống", "System"),
            Self::Vietnamese => "Tiếng Việt",
            Self::English => "English",
        }
    }
}

fn system_language() -> Language {
    const LANG_VIETNAMESE: u16 = 0x2a;
    // SAFETY: takes no arguments and only reads the user's setting.
    let id = unsafe { windows_sys::Win32::Globalization::GetUserDefaultUILanguage() };
    if id & 0x3ff == LANG_VIETNAMESE { Language::Vi } else { Language::En }
}

const UNSET: u8 = u8::MAX;
static CURRENT: AtomicU8 = AtomicU8::new(UNSET);

/// Changes the language used by [`tr`] and the formatting helpers.
pub fn set_language(language: Language) {
    CURRENT.store(language as u8, Ordering::Relaxed);
}

/// The current language. Follows Windows until [`set_language`] is called.
pub fn language() -> Language {
    match CURRENT.load(Ordering::Relaxed) {
        0 => Language::Vi,
        1 => Language::En,
        _ => {
            let language = system_language();
            // Keep a value stored by another thread in the meantime.
            let _ = CURRENT.compare_exchange(UNSET, language as u8, Ordering::Relaxed, Ordering::Relaxed);
            language
        }
    }
}

/// Text of `key` in the current language.
pub fn tr(key: Key) -> &'static str {
    key.text(language())
}

macro_rules! keys {
    ($($key:ident: $vi:literal, $en:literal;)*) => {
        /// Every fixed interface text.
        #[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
        pub enum Key { $($key),* }

        impl Key {
            pub const ALL: &'static [Self] = &[$(Self::$key),*];

            /// Text in `language`.
            pub const fn text(self, language: Language) -> &'static str {
                match (self, language) {
                    $((Self::$key, Language::Vi) => $vi, (Self::$key, Language::En) => $en,)*
                }
            }
        }
    };
}

keys! {
    // Common
    Close: "Đóng", "Close";
    Cancel: "Hủy", "Cancel";
    Retry: "Thử lại", "Retry";
    Delete: "Xóa", "Delete";
    Search: "Tìm kiếm", "Search";
    Settings: "Cài đặt", "Settings";
    SignOut: "Đăng xuất", "Sign out";
    Account: "Tài khoản", "Account";
    MessengerAccount: "Tài khoản Messenger", "Messenger account";
    LoginApprovalTitle: "Chờ xác nhận đăng nhập", "Waiting for sign-in approval";
    LoginApprovalContinue: "Tôi đã xác nhận, tiếp tục", "I approved, continue";
    LoginApprovalWaiting: "Đang tự động kiểm tra xác nhận từ thiết bị khác…", "Automatically checking for approval on your other device…";
    LoginTryAnotherWay: "Thử cách khác", "Try another way";
    LoginStepUnsupported: "Bước xác minh này cần một phiên đăng nhập web mà ứng dụng native hiện chưa hỗ trợ. Hãy hủy bước này và thử lại sau khi xử lý yêu cầu xác minh trong ứng dụng Messenger chính thức.", "This verification step requires a web sign-in session that the native app does not support yet. Cancel this step and retry after completing the verification in the official Messenger app.";

    // Sidebar & Search
    NewChat: "Đoạn chat mới", "New chat";
    SearchMessenger: "Tìm kiếm trên Messenger", "Search Messenger";
    FilterAll: "Tất cả", "All";
    NoConversations: "Không có đoạn chat nào", "No Conversations";
    Connecting: "Đang kết nối…", "Connecting…";
    TryAnotherFilter: "Thử từ khóa hoặc bộ lọc khác.", "Try another search or filter.";
    WaitingSession: "Đang chờ phiên Messenger.", "Waiting for Messenger session.";
    RemoteResultsHeader: "KẾT QUẢ MESSENGER", "MESSENGER RESULTS";
    TapToOpen: "Nhấn để mở", "Tap to open";
    InboxMediaPhoto: "Hình ảnh", "Photo";
    InboxMediaFile: "Tệp", "File";
    E2eeBadge: "Được mã hóa đầu cuối", "End-to-end encrypted";
    MutedBadge: "Đã tắt thông báo", "Muted";

    // Chat & Composer
    NoThreadSelected: "Chưa chọn đoạn chat nào", "No conversation selected";
    TypingIndicator: "Đang nhập…", "Typing…";
    ThreadInfoHelp: "Thông tin về cuộc trò chuyện", "Conversation information";
    DropFileToSend: "Thả tệp để gửi", "Drop file to send";
    RetryLoadOlder: "Thử tải tin nhắn cũ", "Retry loading older messages";
    NoOlderMessages: "Đã đến tin nhắn cũ nhất", "No older messages";
    CachedHistoryOffline: "Chưa kết nối · chỉ hiển thị tin đã lưu", "Not connected · showing cached messages";
    BeginningOfHistory: "Đã đến đầu lịch sử trò chuyện", "Beginning of conversation history";
    MessagePlaceholder: "Tin nhắn", "Message";
    AttachFile: "Đính kèm tệp", "Attach file";
    SendPhoto: "Gửi ảnh", "Send photo";
    SendSticker: "Gửi sticker", "Send sticker";
    SendGif: "Gửi GIF", "Send GIF";
    StickersPickerTitle: "Sticker", "Stickers";
    GifsPickerTitle: "GIF", "GIFs";
    NoStickersYet: "Sticker bạn nhận hoặc gửi trong các đoạn chat sẽ xuất hiện tại đây.", "Stickers you receive or send in your conversations will appear here.";
    NoGifsYet: "GIF động từ các đoạn chat của bạn sẽ xuất hiện tại đây.", "Animated GIFs from your conversations will appear here.";
    InsertEmoji: "Chèn biểu tượng cảm xúc", "Insert emoji";
    SendQuickReaction: "Gửi cảm xúc nhanh", "Send quick reaction";
    SendShortcut: "Gửi (Return)", "Send (Return)";
    AttachmentLabel: "Tệp đính kèm", "Attachment";
    UncertainSendWarning: "Chưa xác định được tin trước đã gửi hay chưa. Hãy kiểm tra đoạn chat trước khi gửi lại.", "A previous send has an unknown result. Check this conversation before sending again.";
    ConfirmSendDelivered: "Đã xác nhận tin đã gửi", "Confirm it was delivered";
    UncertainSendBadge: "Cần kiểm tra trạng thái gửi", "Send status needs checking";
    LoadMoreConversations: "Tải thêm đoạn chat", "Load more conversations";
    Yourself: "chính bạn", "yourself";
    MessageWord: "tin nhắn", "message";
    CopyText: "Sao chép văn bản", "Copy Text";
    Reply: "Trả lời", "Reply";
    React: "Bày tỏ cảm xúc", "React";
    EditMessage: "Chỉnh sửa", "Edit";
    ForwardMessage: "Chuyển tiếp", "Forward";
    PinnedMessage: "Tin nhắn đã ghim", "Pinned message";
    ForwardTo: "Chuyển tiếp đến", "Forward to";
    SearchConversations: "Tìm đoạn chat", "Search conversations";
    UnsendConfirmTitle: "Thu hồi tin nhắn?", "Unsend message?";
    UnsendConfirmBody: "Tin nhắn sẽ bị thu hồi với mọi người trong đoạn chat.", "This removes the message for everyone in the conversation.";
    ForwardUncertain: "Chưa rõ kết quả. Hãy kiểm tra đoạn chat trước khi gửi lại.", "Delivery is uncertain. Check the conversation before sending again.";
    ForwardSent: "Đã gửi", "Sent";
    ForwardFailed: "Gửi thất bại", "Failed";
    ForwardUnknown: "Chưa rõ", "Uncertain";
    NoMatchingConversations: "Không có đoạn chat phù hợp", "No matching conversations";
    ForwardSearchFailed: "Không tải được đoạn chat. Hãy thử lại.", "Could not load conversations. Try again.";
    CreatePoll: "Tạo bình chọn", "Create poll";
    PollQuestionPlaceholder: "Câu hỏi bình chọn", "Poll question";
    PollOptionPlaceholder: "Lựa chọn", "Option";
    AddPollOption: "Thêm lựa chọn", "Add option";
    SendPoll: "Gửi bình chọn", "Send poll";
    PollOptionCountHint: "Cần ít nhất 2 lựa chọn", "At least 2 options required";
    StickerPacksTitle: "Gói sticker", "Sticker packs";
    RecentStickersTitle: "Sticker gần đây", "Recent stickers";
    StickerSearchPlaceholder: "Tìm sticker", "Search stickers";
    StickerSearchHint: "Nhập ít nhất 2 ký tự", "Enter at least 2 characters";
    StickerSearchPartial: "Một số gói chưa tải được", "Some packs could not be loaded";

    // Custom accent, video storage & Zalo slash commands
    CustomAccentTitle: "Màu tùy chỉnh", "Custom Color";
    CustomAccentHexInvalid: "Mã màu HEX không hợp lệ (ví dụ #0085FF)", "Invalid HEX color (e.g. #0085FF)";
    VideoStorageTitle: "Dung lượng video đã lưu", "Cached video storage";
    VideoStorageClear: "Dọn video trong DB", "Clear DB video blobs";
    VideoStorageEmpty: "Không có video nào có thể dọn", "No clearable video blobs";
    SlashCommandsTitle: "Lệnh nhanh", "Slash commands";
    SlashCommandsEmpty: "Chưa có lệnh nào", "No commands yet";
    SlashCommandsAdd: "Thêm lệnh nhanh", "Add quick reply";
    DiagnosticsTitle: "Chẩn đoán backend", "Backend diagnostics";
    FeedbackTitle: "Gửi phản hồi", "Send feedback";
    ReactionDetailsTitle: "Chi tiết cảm xúc", "Reaction details";
    FriendsTitle: "Bạn bè", "Friends";
    GroupsTitle: "Nhóm", "Groups";
    StickersTitle: "Nhãn dán", "Stickers";
    RemindersTitle: "Nhắc hẹn", "Reminders";
    ScheduledMessagesTitle: "Tin nhắn hẹn giờ", "Scheduled messages";
    AutoRepliesTitle: "Trả lời tự động", "Auto-replies";
    CategoriesTitle: "Phân loại", "Categories";
    BackupTitle: "Sao lưu & Khôi phục", "Backup & Restore";
    GifSearchPlaceholder: "Tìm GIF gần đây", "Search recent GIFs";
    GifSearchTitle: "Tìm GIF", "Search GIFs";
    RecentGifsTitle: "Gần đây", "Recent";
    EditingBanner: "Đang chỉnh sửa tin nhắn", "Editing message";
    MembersSection: "Thành viên", "Members";
    AddMemberPlaceholder: "Thêm thành viên…", "Add member…";
    RemoveMemberLabel: "Xóa khỏi nhóm", "Remove from group";
    RemoveMemberConfirmTitle: "Xóa thành viên?", "Remove member?";
    AdminBadgeLabel: "Quản trị viên", "Admin";
    SelfBadgeLabel: "Bạn", "You";
    PromoteAdminLabel: "Đặt làm quản trị", "Make admin";
    DemoteAdminLabel: "Bỏ quản trị", "Remove admin";
    NoMembersLabel: "Chưa có thành viên nào được đồng bộ.", "No members synced yet.";
    ManageSection: "Quản lý", "Manage";
    RenameThreadLabel: "Đổi tên cuộc trò chuyện", "Rename conversation";
    ArchiveThreadLabel: "Lưu trữ cuộc trò chuyện", "Archive conversation";
    AcceptRequestLabel: "Chấp nhận lời mời", "Accept request";
    SaveLabel: "Lưu", "Save";
    Unsend: "Thu hồi", "Unsend";
    EditedLabel: "Đã chỉnh sửa", "Edited";
    More: "Thêm", "More";
    SendingStatus: "Đang gửi", "Sending";
    SentStatus: "Đã gửi", "Sent";
    DeliveredStatus: "Đã nhận", "Delivered";
    FailedStatus: "Gửi thất bại", "Failed to send";
    ScrollToLatest: "Tin nhắn mới nhất", "Latest messages";
    LoadingMessages: "Đang tải tin nhắn...", "Loading messages...";
    SyncingEncryptedMessages: "Đang đồng bộ tin nhắn mã hóa...", "Syncing encrypted messages...";
    ReloadingConversation: "Đang tải lại đoạn chat...", "Reloading conversation...";
    MessagesNotLoadedYet: "Chưa tải được tin nhắn", "Messages haven't loaded yet";
    ReloadChat: "Tải lại đoạn chat", "Reload Chat";
    RestoreEncryptedMessages: "Khôi phục tin nhắn mã hóa", "Restore Encrypted Messages";
    EncryptedRestorePromptTitle: "Cần khôi phục lịch sử mã hóa đầu cuối", "Encrypted history restore required";
    EncryptedRestorePromptBody: "Nhập mã PIN hoặc mã khôi phục 40 ký tự để giải mã tin nhắn trong cuộc trò chuyện này.", "Enter your PIN or 40-character recovery code to decrypt messages in this conversation.";

    // Thread Info
    ProfileButton: "Sao chép liên kết", "Copy profile link";
    CopyMessengerLink: "Sao chép liên kết Messenger", "Copy Messenger link";
    MuteButton: "Tắt thông báo", "Mute";
    UnmuteButton: "Bật thông báo", "Unmute";
    InfoChatSection: "Thông tin về đoạn chat", "Chat info";
    CustomizeSection: "Tùy chỉnh đoạn chat", "Customize chat";
    MediaSection: "File phương tiện và file", "Media & files";
    PrivacySection: "Quyền riêng tư và hỗ trợ", "Privacy & support";
    ThemeApplied: "Chủ đề đoạn chat đang áp dụng", "Chat theme applied";
    QuickEmojiLabel: "Biểu tượng cảm xúc nhanh", "Quick reaction emoji";
    DefaultThemeLabel: "Sử dụng giao diện mặc định", "Using default appearance";
    NoSharedMedia: "Chưa có file phương tiện nào trong đoạn chat này.", "No shared media in this conversation yet.";
    RestoreEncrypted: "Khôi phục tin nhắn đã mã hóa", "Restore encrypted messages";
    ResyncChat: "Đồng bộ lại đoạn chat", "Resync conversation";

    // Settings
    GeneralTitle: "Cài đặt chung", "General";
    GeneralSubtitle: "Khởi động và hành vi ứng dụng", "Startup and app behavior";
    StartAtLoginLabel: "Khởi động cùng Windows", "Start at login";
    StartAtLoginHint: "Tự động mở ứng dụng khi bạn đăng nhập vào máy.", "Automatically launch this app when you log in.";
    StartAtLoginRequiresApproval: "Cần cho phép trong Cài đặt Windows → Ứng dụng → Khởi động.", "Allow in Windows Settings → Apps → Startup.";
    StartAtLoginUnavailable: "Chỉ khả dụng khi chạy từ bản đã cài đặt.", "Available when running the installed app.";
    PlatformLabel: "Nền tảng", "Platform";
    AppearanceTitle: "Giao diện", "Appearance";
    AppearanceSubtitle: "Chế độ màu, hiệu ứng kính và kiểu chữ", "Color scheme, glass and chat styling";
    EngineTitle: "Hệ thống & Thông báo", "Engine & Notifications";
    EngineSubtitle: "Kết nối, đồng bộ và thông báo Windows", "Connection, sync and Windows notifications";
    LanguageLabel: "Ngôn ngữ", "Language";
    ColorSchemeLabel: "Chế độ màu", "Color Scheme";
    LiquidGlassLabel: "Hiệu ứng Liquid Glass", "Liquid Glass";
    NotificationsSection: "Thông báo hệ thống", "System Notifications";
    EnableNotificationsLabel: "Bật thông báo Windows khi có tin nhắn mới", "Show Windows notifications for new messages";
    NotificationsHint: "Các đoạn chat đã tắt thông báo sẽ không hiện thông báo hệ thống.", "Muted conversations will not trigger system notifications.";

    // Custom Fonts
    FontSectionTitle: "Font chữ", "Font";
    DefaultFontName: "Google Sans (Mặc định)", "Google Sans (Default)";
    ImportFontButton: "Tải font lên…", "Import Font…";
    FontImportSubtitle: "Hỗ trợ .ttf, .otf. Ký tự tiếng Việt bị thiếu sẽ tự động fallback về Google Sans.", "Supports .ttf, .otf. Missing Vietnamese glyphs automatically fall back to Google Sans.";
    VietnameseSupportedBadge: "Việt hóa đầy đủ", "Vietnamese ready";
    VietnameseFallbackBadge: "Fallback Google Sans", "Fallback: Google Sans";
    FontPreviewLabel: "Xem trước", "Preview";
    FontPreviewSample: "Tiếng Việt có dấu: Ăn cơm chưa bạn ơi? Đẹp quá!", "Vietnamese fallback: Tiếng Việt có dấu đầy đủ — Ăn cơm chưa?";
    RemoveFontHelp: "Xóa font này", "Remove font";

    // Message Reactions Modal
    MessageReactionsTitle: "Cảm xúc về tin nhắn", "Message reactions";
    AllReactionsTab: "Tất cả", "All";
    ClickToRemoveReaction: "Nhấn để gỡ", "Click to remove";
}

/// Name of an inbox folder.
pub fn folder_title(folder: InboxFolder, language: Language) -> &'static str {
    match folder {
        InboxFolder::Chats => language.pick("Đoạn chat", "Chats"),
        InboxFolder::Marketplace => "Marketplace",
        InboxFolder::Requests => language.pick("Tin nhắn chờ", "Requests"),
        InboxFolder::Archive => language.pick("Kho lưu trữ", "Archive"),
    }
}

/// Label of the unread filter, with the count when there is one.
pub fn filter_unread(count: i64, language: Language) -> String {
    let label = language.pick("Chưa đọc", "Unread");
    if count > 0 { format!("{label} ({count})") } else { label.to_owned() }
}

pub fn replying_to(name: &str, language: Language) -> String {
    format!("{} {name}", language.pick("Đang trả lời", "Replying to"))
}

pub fn seen_by(names: &str, language: Language) -> String {
    format!("{} {names}", language.pick("Đã xem bởi", "Seen by"))
}

/// Body of the remove-member confirmation.
pub fn remove_member_confirm_message(name: &str, language: Language) -> String {
    format!("{name} {}", language.pick("sẽ bị xóa khỏi nhóm này.", "will be removed from this group."))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn every_key_has_both_languages() {
        for key in Key::ALL {
            assert!(!key.text(Language::Vi).is_empty() && !key.text(Language::En).is_empty(), "{key:?}");
            assert!(!key.text(Language::En).contains("macOS"), "{key:?}");
        }
        assert_eq!(Key::Close.text(Language::Vi), "Đóng");
        assert_eq!(Key::Close.text(Language::En), "Close");
    }

    #[test]
    fn formatted_texts() {
        assert_eq!(filter_unread(3, Language::Vi), "Chưa đọc (3)");
        assert_eq!(filter_unread(0, Language::En), "Unread");
        assert_eq!(replying_to("Ada", Language::En), "Replying to Ada");
        assert_eq!(seen_by("Ada, Bo", Language::Vi), "Đã xem bởi Ada, Bo");
        assert_eq!(remove_member_confirm_message("Ada", Language::En), "Ada will be removed from this group.");
        assert_eq!(folder_title(InboxFolder::Archive, Language::Vi), "Kho lưu trữ");
        assert_eq!(AppLanguage::System.title(Language::Vi), "Hệ thống");
    }

    #[test]
    fn switching_language_changes_tr() {
        set_language(Language::Vi);
        assert_eq!(tr(Key::Reply), "Trả lời");
        set_language(Language::En);
        assert_eq!(tr(Key::Reply), "Reply");
        assert_eq!(AppLanguage::Vietnamese.resolved(), Language::Vi);
    }
}
