//! UI-facing state shared by every provider.
use std::collections::BTreeMap;
use std::sync::Arc;

use messenger_core::api::Health;
use messenger_core::api::messenger::{MediaStorageStats, MessengerDiagnostics, ThreadBackfillSettings};
use messenger_core::l10n::{Language, language};
use messenger_core::model::*;

pub use messenger_core::usecase::grouping::MessageGroupInfo;
pub use messenger_core::usecase::shared_page::{SharedCursor, SharedPage};

#[derive(Clone, Copy, Debug, PartialEq, Eq, Default)]
pub enum ConnectionState {
    #[default]
    Online,
    Offline,
    Reconnecting,
    Syncing,
    Failed,
    Expired,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Default)]
pub enum ThreadLoadState {
    #[default]
    Idle,
    Loading,
    Recovering,
    EmptyTimeout,
}

#[derive(Clone, Debug)]
pub enum SessionEvent {
    /// A new incoming message in a conversation that is not being viewed.
    Incoming { thread_id: String, title: String, body: String },
    /// The composer should take focus (thread opened, reply or edit started).
    FocusComposer,
    /// `draft` was replaced by the store, so the input must reload it.
    DraftReplaced,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ThreadAction {
    MarkRead,
    Mute(bool),
    Pin(bool),
    Archive,
    Delete,
    Block(bool),
    OpenProfile,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ForwardOutcome {
    Sent,
    Failed,
    /// Delivery is unknown: do not offer a retry.
    Uncertain,
}

#[derive(Clone, Debug)]
pub enum GroupAction {
    Add(String),
    Remove(String),
    Rename(String),
    SetAdmin(String, bool),
}

#[derive(Clone, Debug)]
pub enum MediaPick {
    Sticker(StickerItem),
    PackSticker(PackSticker),
    RecentGif(RecentGif),
    RemoteGif(RemoteGif),
    CustomSticker(messenger_core::custom_stickers::CustomSticker),
}

/// Holds secrets: deliberately not `Debug`.
#[derive(Clone)]
pub enum LoginRequest {
    /// Cookies captured by the in-app WebView or parsed from pasted text.
    Cookies(BTreeMap<String, String>),
    /// Fields of the current native sign-in step (Messenger).
    NativeStep(BTreeMap<String, String>),
    NativeBack,
    /// Start or refresh QR sign-in (Zalo, Telegram, WhatsApp).
    Qr,
    /// Start WhatsApp 8-digit phone-number pairing.
    WhatsAppPairPhone(String),
    /// Configure Telegram API credentials.
    TelegramConfig { api_id: i64, api_hash: String },
    /// Start Telegram phone sign-in (with optional api_id/api_hash).
    TelegramPhone { phone: String, api_id: Option<i64>, api_hash: Option<String> },
    /// Submit Telegram login verification code.
    TelegramCode(String),
    /// Submit Telegram 2FA cloud password.
    TelegramPassword(String),
}

#[derive(Clone, Debug, Default, PartialEq)]
pub struct LoginField {
    pub id: String,
    pub label: String,
    pub secret: bool,
    pub hint: String,
}

#[derive(Clone, Debug, Default, PartialEq)]
pub struct LoginUi {
    /// Telegram reports whether API credentials have been saved.
    pub telegram_configured: Option<bool>,
    pub busy: bool,
    pub error: Option<String>,
    pub instructions: Option<String>,
    /// Fields requested by the current native step; empty on the first screen.
    pub fields: Vec<LoginField>,
    pub can_go_back: bool,
    /// Encoded image bytes of the QR code (Zalo).
    pub qr_image: Option<Arc<Vec<u8>>>,
    /// Name shown once the QR code was scanned.
    pub scanned_name: Option<String>,
    /// Current auth step (Telegram: idle, awaiting_code, awaiting_password, awaiting_qr, connected).
    pub auth_step: Option<String>,
    /// Login QR deep-link URL or raw QR payload (Telegram, WhatsApp).
    pub qr_url: Option<String>,
    /// 8-digit phone-number pairing code (WhatsApp).
    pub pair_code: Option<String>,
    /// Pairing/QR expiry Unix timestamp (WhatsApp).
    pub pair_expires_at: Option<i64>,
    /// Multi-device history sync progress 0.0..=1.0 (WhatsApp).
    pub history_sync_progress: Option<f32>,
    /// Multi-device history sync phase label (WhatsApp).
    pub sync_status: Option<String>,
    /// Number of chats synced during history sync (WhatsApp).
    pub synced_chats: Option<i64>,
    /// Number of messages synced during history sync (WhatsApp).
    pub synced_messages: Option<i64>,
}

/// Holds secrets: deliberately not `Debug`.
#[derive(Clone)]
pub enum RestoreRequest {
    Open,
    Pin(String),
    RecoveryCode(String),
    Dismiss,
    /// Zalo: pull history from the phone.
    StartPhoneSync,
    CancelPhoneSync,
}

#[derive(Clone, Debug, Default, PartialEq)]
pub struct RestoreUi {
    /// The banner asking for the E2EE PIN should show.
    pub needed: bool,
    pub open: bool,
    pub busy: bool,
    pub status: Option<String>,
    pub error: Option<String>,
    pub completed: bool,
}

/// Result of the latest backend health check.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum EngineHealth {
    Available(Health),
    Unavailable,
}

/// Messenger local backend: history backfill settings, status and health.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct EngineUi {
    pub settings: Option<ThreadBackfillSettings>,
    pub video_storage: Option<MediaStorageStats>,
    pub video_storage_cleared: Option<String>,
    pub diagnostics: Option<MessengerDiagnostics>,
    pub is_loading: bool,
    pub is_checking: bool,
    pub error: Option<String>,
    pub health: Option<EngineHealth>,
}

impl EngineUi {
    pub fn is_busy(&self) -> bool {
        self.is_loading || self.is_checking
    }

    /// Subtitle of the Thread Backfill Pages row.
    pub fn backfill_status(&self) -> String {
        match &self.settings {
            Some(settings) => backfill_status_text(settings, language()),
            None => language().pick("Chưa có trạng thái.", "Status unavailable.").to_owned(),
        }
    }

    /// Result of the latest health check, or its prompt before one runs.
    pub fn health_text(&self) -> String {
        engine_health_text(self.health.as_ref(), self.is_checking, language())
    }

    /// Formatted summary of clearable video blobs in the local database.
    pub fn video_storage_text(&self) -> String {
        if let Some(cleared) = &self.video_storage_cleared {
            return cleared.clone();
        }
        match &self.video_storage {
            Some(stats) if stats.db_video_blob_count > 0 => {
                let mb = stats.db_video_blob_bytes as f64 / (1024.0 * 1024.0);
                language()
                    .pick(
                        format!("{} video ({mb:.1} MB)", stats.db_video_blob_count),
                        format!("{} videos ({mb:.1} MB)", stats.db_video_blob_count),
                    )
            }
            Some(_) => language()
                .pick("Không có video nào có thể dọn", "No clearable video blobs")
                .to_owned(),
            None => language().pick("Chưa tải thống kê.", "Stats not loaded.").to_owned(),
        }
    }

    /// Compact summary line for backend diagnostics.
    pub fn diagnostics_text(&self) -> String {
        match &self.diagnostics {
            Some(diag) => language().pick(
                format!(
                    "{} hội thoại ({} E2EE) · {} liên hệ · {} lỗi gần đây",
                    diag.total_threads,
                    diag.e2ee_threads,
                    diag.contacts_count,
                    diag.recent_errors.len()
                ),
                format!(
                    "{} threads ({} E2EE) · {} contacts · {} recent errors",
                    diag.total_threads,
                    diag.e2ee_threads,
                    diag.contacts_count,
                    diag.recent_errors.len()
                ),
            ),
            None => language().pick("Nhấn để kiểm tra chi tiết.", "Click to load diagnostics.").to_owned(),
        }
    }
}

/// Status line under Thread Backfill Pages, with the loaded page count when there is one.
pub fn backfill_status_text(settings: &ThreadBackfillSettings, language: Language) -> String {
    let pages = settings.regular_pages_loaded + settings.e2ee_pages_loaded;
    let status = format!("{}{}", language.pick("Trạng thái: ", "Status: "), settings.status);
    if pages > 0 {
        format!("{status} ({pages} {})", language.pick("trang", "pages"))
    } else {
        status
    }
}

/// Text of the Connection row.
pub fn engine_health_text(health: Option<&EngineHealth>, checking: bool, language: Language) -> String {
    if checking {
        return language.pick("Đang kiểm tra…", "Checking…").to_owned();
    }
    match health {
        None => language.pick("Chưa kiểm tra", "Not checked").to_owned(),
        Some(EngineHealth::Unavailable) => {
            language.pick("Không kết nối được backend", "Backend unavailable").to_owned()
        }
        Some(EngineHealth::Available(health)) => {
            format!("API {} · Messenger {} · v{}", health.status, health.connection_status, health.protocol_version)
        }
    }
}

