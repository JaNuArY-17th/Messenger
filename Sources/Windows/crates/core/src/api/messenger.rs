//! Messenger endpoints.

use std::collections::HashMap;
use std::io::{self, Write};
use std::path::{Path, PathBuf};
use std::sync::Arc;

use jiff::ZonedDateTime;
use serde::{Deserialize, Deserializer, Serialize};
use serde_json::json;

use super::{BackendClient, BackendError, Empty, State, encode};
use crate::dates::{is_same_day_in, message_time_at, thread_timestamp};
use crate::l10n::Language;
use crate::model::*;
use crate::secrets::{Cookies, NativeSession};

// ---------------------------------------------------------------------------------------------
// Session and sign-in

#[derive(Clone, Debug, Default, PartialEq, Eq, Deserialize)]
pub struct BackendProfile {
    #[serde(rename = "accountID")]
    pub account_id: String,
    pub name: String,
    #[serde(rename = "avatarURL", default)]
    pub avatar_url: String,
}

/// The current session, to be saved after cookies change.
#[derive(Clone, Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SessionCredentials {
    #[serde(rename = "userID")]
    pub user_id: i64,
    pub platform: String,
    #[serde(default, deserialize_with = "null_default")]
    pub cookies: Cookies,
    pub native_session: Option<NativeSession>,
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct LoginResult {
    pub status: String,
    #[serde(rename = "userID")]
    pub user_id: i64,
    pub name: String,
    pub username: String,
    #[serde(rename = "avatarURL")]
    pub avatar_url: Option<String>,
    pub initial_table_loaded: bool,
}

/// Answer of a native sign-in step.
#[derive(Clone, Debug, Default, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct NativeLoginResponse {
    /// `input_required`, `waiting`, `cancelled` or `connected`. The fields below `step` are set
    /// only when connected.
    pub state: String,
    pub step: Option<NativeLoginStep>,
    #[serde(rename = "userID")]
    pub user_id: Option<i64>,
    pub name: Option<String>,
    pub username: Option<String>,
    #[serde(rename = "avatarURL")]
    pub avatar_url: Option<String>,
    pub platform: Option<String>,
    pub cookies: Option<Cookies>,
    pub native_session: Option<NativeSession>,
}

/// One screen of the native sign-in.
#[derive(Clone, Debug, Default, PartialEq, Deserialize)]
pub struct NativeLoginStep {
    /// `user_input`, `display_and_wait`, or a kind this app cannot show, such as `cookies`.
    #[serde(rename = "type")]
    pub kind: String,
    pub step_id: Option<String>,
    pub txn_id: Option<String>,
    #[serde(default, deserialize_with = "display_text")]
    pub instructions: Option<String>,
    pub user_input: Option<NativeLoginUserInput>,
    pub display_and_wait: Option<NativeLoginDisplayAndWait>,
}

impl NativeLoginStep {
    pub fn fields(&self) -> &[NativeLoginField] {
        self.user_input.as_ref().map_or(&[], |input| &input.fields)
    }

    /// Images to show with the fields, such as a captcha.
    pub fn attachments(&self) -> &[NativeLoginAttachment] {
        self.user_input.as_ref().map_or(&[], |input| &input.attachments)
    }

    /// Whether the app can show this step as a form.
    pub fn has_input_fields(&self) -> bool {
        self.kind == "user_input" && !self.fields().is_empty()
    }

    pub fn can_cancel(&self) -> bool {
        let can_cancel = if self.kind == "display_and_wait" {
            self.display_and_wait.as_ref().and_then(|wait| wait.can_cancel)
        } else {
            self.user_input.as_ref().and_then(|input| input.can_cancel)
        };
        can_cancel == Some(true)
    }

    /// Changes when the step does; use it to reset the form.
    pub fn identity(&self) -> String {
        let fields: Vec<_> = self.fields().iter().map(|field| field.id.as_str()).collect();
        let optional = |text: &Option<String>| text.clone().unwrap_or_default();
        [
            self.kind.clone(),
            optional(&self.step_id),
            optional(&self.txn_id),
            fields.join(","),
            optional(&self.instructions),
        ]
        .join("|")
    }
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Deserialize)]
pub struct NativeLoginDisplayAndWait {
    #[serde(rename = "type")]
    pub kind: Option<String>,
    pub data: Option<String>,
    pub image_url: Option<String>,
    pub can_cancel: Option<bool>,
}

#[derive(Clone, Debug, Default, PartialEq, Deserialize)]
pub struct NativeLoginUserInput {
    #[serde(default, deserialize_with = "null_default")]
    pub fields: Vec<NativeLoginField>,
    #[serde(default, deserialize_with = "null_default")]
    pub attachments: Vec<NativeLoginAttachment>,
    pub can_cancel: Option<bool>,
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Deserialize)]
pub struct NativeLoginAttachment {
    #[serde(rename = "type")]
    pub kind: Option<String>,
    pub filename: Option<String>,
    /// Decoded file data.
    #[serde(default, deserialize_with = "base64_bytes")]
    pub content: Option<Vec<u8>>,
    pub info: Option<NativeLoginAttachmentInfo>,
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Deserialize)]
pub struct NativeLoginAttachmentInfo {
    pub mimetype: Option<String>,
    #[serde(rename = "w")]
    pub width: Option<i64>,
    #[serde(rename = "h")]
    pub height: Option<i64>,
    pub size: Option<i64>,
}

#[derive(Clone, Debug, Default, PartialEq, Deserialize)]
pub struct NativeLoginField {
    /// Key of the answer in [`MessengerApi::native_login`].
    pub id: String,
    #[serde(deserialize_with = "display_text")]
    pub name: Option<String>,
    /// For example `username`, `password`, `2fa_code`, `captcha_code` or `select`.
    #[serde(rename = "type")]
    pub kind: String,
    #[serde(default, deserialize_with = "display_text")]
    pub description: Option<String>,
    pub default_value: Option<String>,
    pub optional: Option<bool>,
    pub pattern: Option<String>,
    pub min_length: Option<i64>,
    pub max_length: Option<i64>,
    /// Choices of a `select` field.
    #[serde(default, deserialize_with = "null_default")]
    pub options: Vec<NativeLoginOption>,
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct NativeLoginOption {
    pub value: String,
    pub label: String,
}

/// Text that arrives as a string or as `{"text": …}`.
#[derive(Deserialize)]
#[serde(untagged)]
enum DisplayText {
    Plain(String),
    Object { text: String },
}

impl From<DisplayText> for String {
    fn from(text: DisplayText) -> Self {
        match text {
            DisplayText::Plain(text) | DisplayText::Object { text } => text,
        }
    }
}

fn display_text<'de, D: Deserializer<'de>>(deserializer: D) -> Result<Option<String>, D::Error> {
    Ok(Option::<DisplayText>::deserialize(deserializer)?.map(Into::into))
}

fn base64_bytes<'de, D: Deserializer<'de>>(deserializer: D) -> Result<Option<Vec<u8>>, D::Error> {
    use base64::Engine;
    let text = Option::<String>::deserialize(deserializer)?;
    let decode = |text| base64::engine::general_purpose::STANDARD.decode(text);
    text.map(decode).transpose().map_err(|_| serde::de::Error::custom("invalid base64"))
}

impl<'de> Deserialize<'de> for NativeLoginOption {
    fn deserialize<D: Deserializer<'de>>(deserializer: D) -> Result<Self, D::Error> {
        #[derive(Deserialize)]
        #[serde(untagged)]
        enum Wire {
            Plain(String),
            Object { value: String, label: Option<DisplayText> },
        }
        Ok(match Wire::deserialize(deserializer)? {
            Wire::Plain(value) => Self { label: value.clone(), value },
            Wire::Object { value, label } => Self { label: label.map_or_else(|| value.clone(), Into::into), value },
        })
    }
}

/// State of encrypted history.
#[derive(Clone, Debug, Default, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct HistoryStatus {
    pub available: bool,
    pub enrolled: bool,
    pub backfill_state: String,
    pub state: String,
}

/// Result of restoring encrypted history. Explain failures with
/// [`crate::usecase::cookies::history_restore_failure_message`].
#[derive(Clone, Debug, Default, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct HistoryRestoreResult {
    pub available: Option<bool>,
    pub enrolled: Option<bool>,
    pub backfill_state: Option<String>,
    pub state: String,
    pub error: Option<String>,
    /// Set when `state` is `invalid_pin`.
    pub attempts_remaining: Option<i64>,
}

// ---------------------------------------------------------------------------------------------
// Inbox

/// One inbox row as the backend stores it.
#[derive(Clone, Debug, Default, PartialEq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct BackendThread {
    pub id: ThreadId,
    pub title: String,
    pub snippet: String,
    pub last_message_kind: Option<String>,
    pub last_attachment_name: Option<String>,
    #[serde(rename = "avatarURL")]
    pub avatar_url: Option<String>,
    pub avatar_members: Option<Vec<ConversationAvatarMember>>,
    pub updated_at: i64,
    pub unread: bool,
    pub muted: bool,
    pub is_group: Option<bool>,
    #[serde(rename = "isE2EE")]
    pub is_e2ee: Option<bool>,
    pub custom_emoji: Option<String>,
    #[serde(rename = "customEmojiImageURL")]
    pub custom_emoji_image_url: Option<String>,
}

impl BackendThread {
    pub fn to_conversation(&self, language: Language) -> Conversation {
        Conversation {
            id: self.id.clone(),
            href: format!("/t/{}/", self.id),
            title: self.title.clone(),
            snippet: self.snippet.clone(),
            timestamp_text: thread_timestamp(self.updated_at, language),
            last_message_kind: self.last_message_kind.clone(),
            last_attachment_name: self.last_attachment_name.clone(),
            avatar_url: self.avatar_url.clone().filter(|url| !url.is_empty()),
            avatar_members: self.avatar_members.clone().filter(|_| self.is_group == Some(true)),
            is_unread: self.unread,
            is_e2ee: self.is_e2ee == Some(true),
            custom_emoji: self.custom_emoji.clone(),
            custom_emoji_image_url: self.custom_emoji_image_url.clone(),
            is_muted: self.muted,
            last_activity_timestamp_ms: Some(self.updated_at).filter(|ms| *ms > 0),
            ..Default::default()
        }
    }
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Hash, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ThreadPageCursor {
    pub updated_at: i64,
    #[serde(rename = "threadID")]
    pub thread_id: ThreadId,
}

#[derive(Clone, Debug, Default, PartialEq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ThreadPage {
    #[serde(default, deserialize_with = "null_default")]
    pub threads: Vec<BackendThread>,
    pub next_cursor: Option<ThreadPageCursor>,
    pub has_more: bool,
    /// Unread threads in the folder.
    pub unread_count: i64,
    pub unread_message_count: Option<i64>,
}

impl ThreadPage {
    pub fn conversations(&self, language: Language) -> Vec<Conversation> {
        self.threads.iter().map(|thread| thread.to_conversation(language)).collect()
    }
}

/// How many older inbox pages the backend loads by itself, and its progress.
#[derive(Clone, Debug, Default, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ThreadBackfillSettings {
    /// 0 turns it off.
    pub batch_count: i64,
    pub batch_delay_ms: i64,
    /// `idle`, `running`, `complete` or `disabled`.
    pub status: String,
    pub regular_completed: bool,
    pub e2ee_completed: bool,
    pub regular_pages_loaded: i64,
    pub e2ee_pages_loaded: i64,
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct FetchMoreThreadsResult {
    pub state: String,
    pub threads_fetched: i64,
    pub has_more: bool,
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Deserialize)]
pub struct UserSearchResult {
    #[serde(rename = "userID")]
    pub user_id: UserId,
    pub title: String,
    #[serde(rename = "avatarURL")]
    pub avatar_url: Option<String>,
}

/// Quick emoji and theme of a thread. Empty strings mean the default.
#[derive(Clone, Debug, Default, PartialEq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ThreadEmoji {
    #[serde(default)]
    pub custom_emoji: String,
    #[serde(rename = "customEmojiImageURL", default)]
    pub custom_emoji_image_url: String,
    pub theme: Option<ConversationTheme>,
}

// ---------------------------------------------------------------------------------------------
// Messages

/// One message as the backend stores it.
#[derive(Clone, Debug, Default, PartialEq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct BackendMessage {
    pub id: MessageId,
    #[serde(rename = "threadID")]
    pub thread_id: ThreadId,
    #[serde(rename = "senderID")]
    pub sender_id: UserId,
    pub sender_name: Option<String>,
    #[serde(rename = "senderAvatarURL")]
    pub sender_avatar_url: Option<String>,
    pub body: String,
    pub timestamp: i64,
    pub outgoing: bool,
    pub delivery_status: Option<String>,
    pub reply_to: Option<ReplyPreview>,
    #[serde(default, deserialize_with = "null_default")]
    pub read_receipts: Vec<MessageReadReceipt>,
    #[serde(default, deserialize_with = "null_default")]
    pub reactions: Vec<MessageReaction>,
    #[serde(default, deserialize_with = "null_default")]
    pub reaction_details: Vec<MessageReactionDetail>,
    #[serde(default, deserialize_with = "null_default")]
    pub attachments: Vec<MessageAttachment>,
    pub poll: Option<PollContent>,
    pub mentions: Option<Vec<MessageMention>>,
    #[serde(default)]
    pub is_edited: bool,
    #[serde(default)]
    pub is_pinned: bool,
    #[serde(default)]
    pub can_forward: bool,
    #[serde(default)]
    pub is_admin: bool,
}

/// A page of messages, newest first.
#[derive(Clone, Debug, Default, PartialEq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct MessagesPage {
    /// Set on the newest page only, like `thread_emoji`.
    pub theme: Option<ConversationTheme>,
    pub thread_emoji: Option<ThreadEmoji>,
    #[serde(default, deserialize_with = "null_default")]
    pub messages: Vec<BackendMessage>,
    /// Older messages are stored locally.
    pub has_more_cached: bool,
    /// `exhausted` at the start of the conversation; `restore_required` when encrypted history
    /// must be restored first.
    pub history_state: String,
    /// Whether Messenger has older messages; `None` if unknown.
    pub has_more_before: Option<bool>,
    pub connection_status: String,
}

impl MessagesPage {
    /// Converts the page for display, oldest first. `peer_title` names the sender of messages
    /// without a known sender; pass `None` for groups.
    pub fn to_messages(&self, peer_title: Option<&str>, language: Language) -> Vec<Message> {
        self.to_messages_at(peer_title, language, &ZonedDateTime::now())
    }

    fn to_messages_at(&self, peer_title: Option<&str>, language: Language, now: &ZonedDateTime) -> Vec<Message> {
        let peer_title = peer_title.map(str::trim).filter(|title| !title.is_empty());
        let mut previous: Option<i64> = None;
        self.messages
            .iter()
            .rev()
            .map(|row| {
                // Rows are in the backend's order, so a slightly older timestamp is not a gap.
                let before = previous
                    .map(|ms| if is_same_day_in(ms, row.timestamp, now.time_zone()) { ms.min(row.timestamp) } else { ms });
                let time = message_time_at(row.timestamp, before, language, now);
                let timestamp_ms = Some(row.timestamp).filter(|ms| *ms > 0);
                previous = timestamp_ms.or(previous);
                let known_name =
                    row.sender_name.as_deref().map(str::trim).filter(|n| !n.is_empty() && *n != row.sender_id);
                let sender_name = if row.outgoing {
                    "You"
                } else {
                    known_name.or(peer_title).or(row.sender_name.as_deref()).unwrap_or(&row.sender_id)
                };
                let is_placeholder = row.body == "[Attachment]" && !row.attachments.is_empty();
                Message {
                    id: row.id.clone(),
                    sender_name: sender_name.to_owned(),
                    sender_id: Some(row.sender_id.clone()),
                    sender_avatar_url: row.sender_avatar_url.clone().filter(|url| !url.is_empty()),
                    is_outgoing: row.outgoing,
                    text: if is_placeholder { String::new() } else { crate::model::trim_trailing_empty_lines(&row.body) },
                    timestamp_text: time.time,
                    timestamp_ms,
                    section_timestamp: time.section,
                    attachments: row.attachments.clone(),
                    reactions: row.reactions.clone(),
                    reply_to: row.reply_to.clone(),
                    delivery_status: row.delivery_status.clone(),
                    read_receipts: row.read_receipts.clone(),
                    is_edited: row.is_edited,
                    is_pinned: row.is_pinned,
                    can_forward: row.can_forward,
                    is_admin: row.is_admin,
                    poll: row.poll.clone(),
                    mentions: row.mentions.clone(),
                    ..Default::default()
                }
            })
            .collect()
    }

    /// Who reacted, for messages with reactions.
    pub fn reaction_details(&self) -> HashMap<MessageId, Vec<MessageReactionDetail>> {
        let rows = self.messages.iter().filter(|row| !row.reaction_details.is_empty());
        rows.map(|row| (row.id.clone(), row.reaction_details.clone())).collect()
    }
}

/// Which messages to load. `Default` is the newest 50.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct MessagesQuery {
    /// Timestamp of the oldest loaded message.
    pub before: Option<i64>,
    pub before_message_id: Option<MessageId>,
    /// 1 to 100.
    pub limit: u32,
    /// Ask Messenger when nothing older is stored locally.
    pub fetch_remote: bool,
}

impl Default for MessagesQuery {
    fn default() -> Self {
        Self { before: None, before_message_id: None, limit: 50, fetch_remote: false }
    }
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct HistoryLoadResult {
    pub state: String,
    pub history_state: String,
    pub has_more_before: Option<bool>,
    pub messages_fetched: i64,
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TypingStatus {
    pub is_typing: bool,
    #[serde(default)]
    pub senders: Vec<TypingSender>,
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Deserialize)]
pub struct TypingAck {
    pub typing: bool,
    pub encrypted: Option<bool>,
}

/// Something changed in a thread; reload it.
#[derive(Clone, Debug, Default, PartialEq, Eq, Deserialize)]
pub struct SyncEvent {
    pub sequence: i64,
    #[serde(rename = "threadID")]
    pub thread_id: ThreadId,
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SyncEventBatch {
    /// Pass this to the next call.
    pub cursor: i64,
    /// Events were lost; reload everything.
    pub reset_required: bool,
    pub connection_status: Option<String>,
    #[serde(default, deserialize_with = "null_default")]
    pub events: Vec<SyncEvent>,
}

/// Result of sending. Only `sent` with a message id is certain; treat anything but `sent` and
/// `failed` as uncertain.
#[derive(Clone, Debug, Default, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SendResult {
    #[serde(rename = "clientRequestID")]
    pub client_request_id: String,
    pub state: String,
    #[serde(rename = "offlineThreadingID")]
    pub offline_threading_id: Option<String>,
    #[serde(rename = "messageID")]
    pub message_id: Option<MessageId>,
    #[serde(rename = "attachmentID")]
    pub attachment_id: Option<String>,
}

/// A text message to send. Create a new `client_request_id` per message and reuse it on retry,
/// so the backend never sends it twice.
#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SendText {
    #[serde(rename = "clientRequestID")]
    pub client_request_id: String,
    #[serde(rename = "threadID")]
    pub thread_id: ThreadId,
    pub body: String,
    #[serde(rename = "replyToMessageID", skip_serializing_if = "Option::is_none")]
    pub reply_to_message_id: Option<MessageId>,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub mentions: Vec<MessageMention>,
}

/// Content of a file message.
#[derive(Clone, Debug)]
pub enum FileSource {
    Path(PathBuf),
    Data(Arc<[u8]>),
}

/// A file message to send. See [`SendText`] about `client_request_id`.
#[derive(Clone, Debug)]
pub struct SendFile {
    pub client_request_id: String,
    pub thread_id: ThreadId,
    pub source: FileSource,
    /// Name the recipient sees.
    pub filename: String,
    pub mime_type: String,
}

// ---------------------------------------------------------------------------------------------
// Client

/// Every Messenger endpoint the app uses.
#[derive(Clone, Debug)]
pub struct MessengerApi {
    pub client: BackendClient,
}

fn thread_path(thread_id: &str, rest: &str) -> String {
    format!("/v1/threads/{}/{rest}", encode(thread_id))
}

impl MessengerApi {
    pub fn new(client: BackendClient) -> Self {
        Self { client }
    }

    // Session

    /// `refresh` asks Messenger instead of using the stored profile.
    pub async fn profile(&self, refresh: bool) -> Result<BackendProfile, BackendError> {
        self.client.get(if refresh { "/v1/profile?refresh=1" } else { "/v1/profile" }).await
    }

    pub async fn session_credentials(&self) -> Result<SessionCredentials, BackendError> {
        self.client.get("/v1/session/credentials").await
    }

    /// Signs in with a saved or pasted session. `platform` comes from the saved session;
    /// use `messenger` for pasted cookies.
    pub async fn login(
        &self,
        cookies: &Cookies,
        platform: &str,
        native_session: Option<&NativeSession>,
    ) -> Result<LoginResult, BackendError> {
        let body = json!({ "platform": platform, "cookies": cookies, "nativeSession": native_session });
        self.client.send("POST", "/v1/login/cookies", &body).await
    }

    /// Starts or continues native sign-in. `user_input` maps field ids to answers; `reset`
    /// starts over.
    pub async fn native_login(
        &self,
        user_input: &HashMap<String, String>,
        reset: bool,
    ) -> Result<NativeLoginResponse, BackendError> {
        let body = json!({ "userInput": user_input, "reset": reset });
        self.client.send("POST", "/v1/login/native/steps", &body).await
    }

    pub async fn step_back_native_login(&self) -> Result<NativeLoginResponse, BackendError> {
        self.client.send("POST", "/v1/login/native/back", &Empty {}).await
    }

    pub async fn cancel_native_login(&self) -> Result<(), BackendError> {
        self.client.command("POST", "/v1/login/native/cancel", &Empty {}).await
    }

    pub async fn logout(&self) -> Result<(), BackendError> {
        self.client.command("POST", "/v1/logout", &Empty {}).await
    }

    pub async fn history_status(&self) -> Result<HistoryStatus, BackendError> {
        self.client.get("/v1/history/status").await
    }

    /// Restores encrypted history with either a PIN or a recovery code.
    pub async fn restore_history(
        &self,
        pin: Option<&str>,
        recovery_code: Option<&str>,
    ) -> Result<HistoryRestoreResult, BackendError> {
        let body = json!({ "pin": pin, "recoveryCode": recovery_code });
        self.client.send("POST", "/v1/history/restore", &body).await
    }

    // Events

    /// Position of the newest event; start [`Self::events`] here.
    pub async fn current_event_cursor(&self) -> Result<i64, BackendError> {
        #[derive(Deserialize)]
        struct Cursor {
            cursor: i64,
        }
        self.client.get("/v1/events/cursor").await.map(|Cursor { cursor }| cursor)
    }

    /// Waits up to 20 seconds for events after `cursor`. `limit` is 1 to 1000.
    pub async fn events(&self, cursor: i64, limit: u32) -> Result<SyncEventBatch, BackendError> {
        check_limit(limit, 1000)?;
        self.client.get(format!("/v1/events?after={}&limit={limit}&wait=20", cursor.max(0))).await
    }

    pub async fn force_sync(&self) -> Result<(), BackendError> {
        self.client.command("POST", "/v1/sync", &Empty {}).await
    }

    // Inbox

    /// `limit` is 1 to 200.
    pub async fn thread_page(
        &self,
        folder: InboxFolder,
        cursor: Option<&ThreadPageCursor>,
        unread_only: bool,
        limit: u32,
    ) -> Result<ThreadPage, BackendError> {
        check_limit(limit, 200)?;
        let mut path = format!("/v1/threads/page?folder={}&limit={limit}", folder.as_str());
        if unread_only {
            path += "&unreadOnly=true";
        }
        if let Some(cursor) = cursor {
            path += &format!("&beforeUpdatedAt={}&beforeID={}", cursor.updated_at, encode(&cursor.thread_id));
        }
        self.client.get(path).await
    }

    /// Loads specific threads. Returns nothing unless there are 1 to 200 ids, all positive numbers.
    pub async fn threads(&self, folder: InboxFolder, ids: &[ThreadId]) -> Result<Vec<BackendThread>, BackendError> {
        let numeric = ids.iter().all(|id| id.parse::<i64>().is_ok_and(|id| id > 0));
        if ids.is_empty() || ids.len() > 200 || !numeric {
            return Ok(Vec::new());
        }
        let path = format!("/v1/threads/page?folder={}&limit=200&ids={}", folder.as_str(), encode(&ids.join(",")));
        self.client.get(path).await.map(|page: ThreadPage| page.threads)
    }

    /// Loads older conversations from Messenger into the local database.
    pub async fn fetch_more_remote_threads(&self) -> Result<FetchMoreThreadsResult, BackendError> {
        self.client.send("POST", "/v1/threads/fetch-more", &Empty {}).await
    }

    pub async fn thread_backfill_settings(&self) -> Result<ThreadBackfillSettings, BackendError> {
        self.client.get("/v1/settings/thread-backfill").await
    }

    pub async fn update_thread_backfill_settings(
        &self,
        batch_count: i64,
        batch_delay_ms: i64,
    ) -> Result<ThreadBackfillSettings, BackendError> {
        let body = json!({ "batchCount": batch_count, "batchDelayMs": batch_delay_ms });
        self.client.send("PUT", "/v1/settings/thread-backfill", &body).await
    }

    pub async fn search_threads(&self, query: &str) -> Result<Vec<ForwardTarget>, BackendError> {
        self.client.get(format!("/v1/search/threads?q={}", encode(query))).await
    }

    pub async fn search_users(&self, query: &str) -> Result<Vec<UserSearchResult>, BackendError> {
        self.client.get(format!("/v1/search/users?q={}", encode(query))).await
    }

    /// Opens a direct chat and returns its thread id.
    pub async fn open_chat(&self, user_id: &str) -> Result<ThreadId, BackendError> {
        self.client.send("POST", "/v1/chats", &json!({ "userID": user_id })).await.map(|t: NewThread| t.thread_id)
    }

    // Thread actions

    /// Returns `false` when there was nothing to mark.
    pub async fn mark_thread_read(&self, thread_id: &str) -> Result<bool, BackendError> {
        let state: State = self.client.send("POST", thread_path(thread_id, "read"), &Empty {}).await?;
        Ok(state.state == "read")
    }

    pub async fn set_muted(&self, thread_id: &str, muted: bool) -> Result<(), BackendError> {
        self.client.command("POST", thread_path(thread_id, "mute"), &json!({ "muted": muted })).await
    }

    pub async fn archive_thread(&self, thread_id: &str) -> Result<(), BackendError> {
        self.remove_thread(thread_id, 1).await
    }

    /// Deletes the conversation for the signed-in user. This cannot be undone.
    pub async fn delete_thread(&self, thread_id: &str) -> Result<(), BackendError> {
        self.remove_thread(thread_id, 2).await
    }

    async fn remove_thread(&self, thread_id: &str, remove_type: i64) -> Result<(), BackendError> {
        let path = format!("/v1/threads/{}", encode(thread_id));
        self.client.command("DELETE", path, &json!({ "removeType": remove_type })).await
    }

    pub async fn rename_thread(&self, thread_id: &str, name: &str) -> Result<(), BackendError> {
        self.client.command("PUT", thread_path(thread_id, "name"), &json!({ "name": name })).await
    }

    pub async fn accept_message_request(&self, thread_id: &str) -> Result<(), BackendError> {
        self.client.command("POST", thread_path(thread_id, "accept-request"), &Empty {}).await
    }

    /// User id of the other person in a direct chat.
    pub async fn direct_peer(&self, thread_id: &str) -> Result<UserId, BackendError> {
        #[derive(Deserialize)]
        struct Peer {
            #[serde(rename = "peerID")]
            peer_id: UserId,
        }
        self.client.get(thread_path(thread_id, "peer")).await.map(|peer: Peer| peer.peer_id)
    }

    /// Blocks or unblocks the other person in a direct chat.
    pub async fn set_blocked(&self, thread_id: &str, blocked: bool) -> Result<(), BackendError> {
        self.client.command("POST", thread_path(thread_id, "block"), &json!({ "blocked": blocked })).await
    }

    pub async fn set_user_block(&self, user_id: &str, block: bool) -> Result<(), BackendError> {
        self.client.command("POST", format!("/v1/users/{}/block", encode(user_id)), &json!({ "block": block })).await
    }

    pub async fn set_thread_emoji(&self, thread_id: &str, emoji: &str) -> Result<(), BackendError> {
        #[derive(Deserialize)]
        struct Updated {
            state: String,
            emoji: String,
        }
        let result: Updated =
            self.client.send("PUT", thread_path(thread_id, "emoji"), &json!({ "emoji": emoji })).await?;
        if result.state == "updated" && result.emoji == emoji { Ok(()) } else { Err(BackendError::InvalidResponse) }
    }

    pub async fn refresh_thread_emoji(&self, thread_id: &str) -> Result<ThreadEmoji, BackendError> {
        self.client.send("POST", thread_path(thread_id, "emoji/refresh"), &Empty {}).await
    }

    pub async fn thread_nicknames(&self, thread_id: &str) -> Result<ThreadNicknames, BackendError> {
        self.client.get(thread_path(thread_id, "nicknames")).await
    }

    /// Returns whether any nickname changed.
    pub async fn refresh_thread_nicknames(&self, thread_id: &str) -> Result<bool, BackendError> {
        #[derive(Deserialize)]
        struct Refreshed {
            changed: bool,
        }
        let path = thread_path(thread_id, "nicknames/refresh");
        self.client.send("POST", path, &Empty {}).await.map(|Refreshed { changed }| changed)
    }

    /// An empty nickname removes it.
    pub async fn set_thread_nickname(
        &self,
        thread_id: &str,
        contact_id: &str,
        nickname: &str,
    ) -> Result<(), BackendError> {
        #[derive(Deserialize)]
        struct Updated {
            state: String,
            nickname: String,
        }
        let path = thread_path(thread_id, &format!("nicknames/{}", encode(contact_id)));
        let result: Updated = self.client.send("PUT", path, &json!({ "nickname": nickname })).await?;
        if result.state == "updated" && result.nickname == nickname {
            Ok(())
        } else {
            Err(BackendError::InvalidResponse)
        }
    }

    // Groups

    /// Creates a group and returns its thread id.
    pub async fn create_group(&self, participant_ids: &[i64]) -> Result<ThreadId, BackendError> {
        let body = json!({ "participantIDs": participant_ids });
        self.client.send("POST", "/v1/groups", &body).await.map(|thread: NewThread| thread.thread_id)
    }

    pub async fn participants(&self, thread_id: &str) -> Result<Vec<ThreadParticipant>, BackendError> {
        #[derive(Deserialize)]
        struct List {
            #[serde(default, deserialize_with = "null_default")]
            participants: Vec<ThreadParticipant>,
        }
        self.client.get(thread_path(thread_id, "participants")).await.map(|List { participants }| participants)
    }

    pub async fn add_participants(&self, thread_id: &str, contact_ids: &[i64]) -> Result<(), BackendError> {
        self.client.command("POST", thread_path(thread_id, "participants"), &json!({ "contactIDs": contact_ids })).await
    }

    pub async fn remove_participant(&self, thread_id: &str, contact_id: i64) -> Result<(), BackendError> {
        self.client.command("DELETE", thread_path(thread_id, &format!("participants/{contact_id}")), &Empty {}).await
    }

    pub async fn set_participant_admin(
        &self,
        thread_id: &str,
        contact_id: i64,
        is_admin: bool,
    ) -> Result<(), BackendError> {
        let path = thread_path(thread_id, &format!("participants/{contact_id}/admin"));
        self.client.command("PUT", path, &json!({ "isAdmin": is_admin })).await
    }

    // Messages

    pub async fn messages(&self, thread_id: &str, query: &MessagesQuery) -> Result<MessagesPage, BackendError> {
        check_limit(query.limit, 100)?;
        let mut path = thread_path(thread_id, &format!("messages?limit={}", query.limit));
        if let Some(before) = query.before {
            path += &format!("&before={before}");
        }
        if let Some(id) = &query.before_message_id {
            path += &format!("&beforeID={}", encode(id));
        }
        if query.fetch_remote {
            path += "&fetchRemote=1";
        }
        self.client.get(path).await
    }

    /// Asks Messenger for messages before `before_message_id`, or for the newest ones, and
    /// stores them. Then load them with [`Self::messages`].
    pub async fn load_older_messages(
        &self,
        thread_id: &str,
        before_message_id: Option<&str>,
    ) -> Result<HistoryLoadResult, BackendError> {
        let body = json!({ "beforeMessageID": before_message_id.unwrap_or_default() });
        self.client.send("POST", thread_path(thread_id, "history"), &body).await
    }

    pub async fn send_text(&self, message: &SendText) -> Result<SendResult, BackendError> {
        self.client.send("POST", "/v1/messages", message).await
    }

    /// Sends a file through `staging_dir`, from [`crate::process::BackendProcess::staging_dir`].
    /// The staged copy is always deleted.
    pub async fn send_file(&self, file: SendFile, staging_dir: PathBuf) -> Result<SendResult, BackendError> {
        #[derive(Serialize)]
        #[serde(rename_all = "camelCase")]
        struct Request {
            #[serde(rename = "clientRequestID")]
            client_request_id: String,
            #[serde(rename = "threadID")]
            thread_id: ThreadId,
            staging_path: PathBuf,
            filename: String,
            mime_type: String,
        }
        // Owned by the request closure, so the copy outlives a dropped future.
        struct Staged(PathBuf);
        impl Drop for Staged {
            fn drop(&mut self) {
                let _ = std::fs::remove_file(&self.0);
            }
        }
        let extension = match &file.source {
            FileSource::Path(path) => path.extension().map(|extension| extension.to_owned()),
            FileSource::Data(_) => Path::new(&file.filename).extension().map(|extension| extension.to_owned()),
        };
        let mut staged = Staged(staging_dir.join(uuid::Uuid::new_v4().to_string()));
        if let Some(extension) = extension {
            staged.0.set_extension(extension);
        }
        let BackendClient { socket_path, account_id } = self.client.clone();
        let body = blocking::unblock(move || {
            stage(&file.source, &staged.0).map_err(|_| BackendError::StagingFailed)?;
            let body = super::encode_body(&Request {
                client_request_id: file.client_request_id,
                thread_id: file.thread_id,
                staging_path: staged.0.clone(),
                filename: file.filename,
                mime_type: file.mime_type,
            })?;
            crate::transport::UnixHttpTransport::new(socket_path).request(
                "POST",
                "/v1/messages/media",
                Some(&body),
                account_id.as_deref(),
            )
        })
        .await?;
        super::decode(&body)
    }

    /// `emoji` is empty to remove the user's reaction; see
    /// [`crate::usecase::reactions::reaction_to_send`].
    pub async fn react(&self, thread_id: &str, message_id: &str, emoji: &str) -> Result<(), BackendError> {
        let body = json!({ "threadID": thread_id, "messageID": message_id, "emoji": emoji });
        self.client.command("POST", "/v1/reactions", &body).await
    }

    pub async fn edit_message(&self, thread_id: &str, message_id: &str, text: &str) -> Result<(), BackendError> {
        let path = format!("/v1/messages/{}/edit", encode(message_id));
        self.client.command("POST", path, &json!({ "threadID": thread_id, "text": text })).await
    }

    /// Removes a message for everyone, or only for the signed-in user.
    pub async fn unsend_message(
        &self,
        thread_id: &str,
        message_id: &str,
        for_everyone: bool,
    ) -> Result<(), BackendError> {
        let scope = if for_everyone { "everyone" } else { "me" };
        let path = format!("/v1/messages/{}/unsend", encode(message_id));
        self.client.command("POST", path, &json!({ "threadID": thread_id, "scope": scope })).await
    }

    pub async fn forward_targets(&self, message_id: &str, query: &str) -> Result<Vec<ForwardTarget>, BackendError> {
        self.client.get(format!("/v1/messages/{}/forward-targets?q={}", encode(message_id), encode(query))).await
    }

    /// Forwards a message and returns the send state, such as `sent` or `uncertain`.
    pub async fn forward_message(
        &self,
        message_id: &str,
        target_thread_id: &str,
        client_request_id: &str,
    ) -> Result<String, BackendError> {
        let body = json!({ "clientRequestID": client_request_id, "targetThreadID": target_thread_id });
        let path = format!("/v1/messages/{}/forward", encode(message_id));
        self.client.send("POST", path, &body).await.map(|State { state }| state)
    }

    /// Who is currently typing in the thread.
    pub async fn typing_status(&self, thread_id: &str) -> Result<TypingStatus, BackendError> {
        self.client.get(thread_path(thread_id, "typing")).await
    }

    /// Whether the other person is typing.
    pub async fn is_typing(&self, thread_id: &str) -> Result<bool, BackendError> {
        self.typing_status(thread_id).await.map(|status| status.is_typing)
    }

    pub async fn send_typing(&self, thread_id: &str, typing: bool) -> Result<TypingAck, BackendError> {
        self.client.send("POST", thread_path(thread_id, "typing"), &json!({ "typing": typing })).await
    }

    /// The saved draft; empty when there is none.
    pub async fn draft(&self, thread_id: &str) -> Result<String, BackendError> {
        #[derive(Deserialize)]
        struct Draft {
            body: String,
        }
        self.client.get(thread_path(thread_id, "draft")).await.map(|Draft { body }| body)
    }

    pub async fn save_draft(&self, thread_id: &str, body: &str) -> Result<(), BackendError> {
        self.client.command("PUT", thread_path(thread_id, "draft"), &json!({ "body": body })).await
    }

    // Outbox

    /// State of an earlier send: `pending`, `sent`, `failed` or `uncertain`.
    pub async fn outbox_state(&self, client_request_id: &str) -> Result<String, BackendError> {
        self.client.get(format!("/v1/outbox/{}", encode(client_request_id))).await.map(|State { state }| state)
    }

    pub async fn uncertain_sends(&self) -> Result<Vec<UncertainSend>, BackendError> {
        self.client.get("/v1/outbox/uncertain").await
    }

    /// Records that the user saw an uncertain message arrive.
    pub async fn confirm_send_delivered(&self, client_request_id: &str) -> Result<(), BackendError> {
        self.client.command("POST", format!("/v1/outbox/{}/confirm-sent", encode(client_request_id)), &Empty {}).await
    }

    // Polls (groups only)

    pub async fn create_poll(&self, thread_id: &str, question: &str, options: &[String]) -> Result<(), BackendError> {
        let body = json!({ "question": question, "options": options });
        self.client.command("POST", thread_path(thread_id, "polls"), &body).await
    }

    /// Replaces the user's votes; an empty list removes them.
    pub async fn vote_poll(&self, poll_id: i64, option_ids: &[i64]) -> Result<(), BackendError> {
        self.client.command("POST", format!("/v1/polls/{poll_id}/vote"), &json!({ "optionIDs": option_ids })).await
    }

    pub async fn refresh_poll(&self, poll_id: i64) -> Result<(), BackendError> {
        self.client.command("POST", format!("/v1/polls/{poll_id}/refresh"), &Empty {}).await
    }

    // Media

    /// Attachment data. Get the id with [`crate::usecase::media_url::backend_attachment_id`].
    pub async fn media(&self, attachment_id: &str) -> Result<Vec<u8>, BackendError> {
        self.client.bytes(format!("/v1/media/{}", encode(attachment_id))).await
    }

    /// Preview image only for a video or media attachment (`?variant=preview`).
    pub async fn media_preview(&self, attachment_id: &str) -> Result<Vec<u8>, BackendError> {
        self.client.bytes(format!("/v1/media/{}?variant=preview", encode(attachment_id))).await
    }

    /// Size and count of clearable video blobs cached in the local SQLite database.
    pub async fn media_storage_stats(&self) -> Result<MediaStorageStats, BackendError> {
        self.client.get("/v1/media/storage-stats").await
    }

    /// Clears clearable video blobs from the local SQLite database and vacuums it.
    pub async fn clear_media_storage(&self) -> Result<MediaStorageClearResult, BackendError> {
        self.client.send("POST", "/v1/media/storage-clear", &Empty {}).await
    }

    /// Loads a Meta CDN URL through the backend.
    pub async fn media_url(&self, url: &str) -> Result<Vec<u8>, BackendError> {
        self.client.bytes(format!("/v1/media/proxy?url={}", encode(url))).await
    }

    /// Recently used stickers.
    pub async fn stickers(&self) -> Result<Vec<StickerItem>, BackendError> {
        self.client.get("/v1/stickers").await
    }

    pub async fn sticker_packs(&self) -> Result<Vec<StickerPack>, BackendError> {
        self.client.get("/v1/sticker-packs").await
    }

    pub async fn sticker_pack(&self, pack_id: &str) -> Result<Vec<PackSticker>, BackendError> {
        self.client.get(format!("/v1/sticker-packs/{}", encode(pack_id))).await
    }

    pub async fn search_stickers(&self, query: &str) -> Result<StickerSearchResult, BackendError> {
        self.client.get(format!("/v1/sticker-search?q={}", encode(query))).await
    }

    /// `pack_id` is needed for stickers from a pack that were never used.
    pub async fn send_sticker(
        &self,
        thread_id: &str,
        client_request_id: &str,
        sticker_id: &str,
        pack_id: Option<&str>,
    ) -> Result<SendResult, BackendError> {
        let body = json!({ "clientRequestID": client_request_id, "stickerID": sticker_id, "packID": pack_id });
        self.client.send("POST", thread_path(thread_id, "stickers"), &body).await
    }

    /// GIFs from the user's conversations.
    pub async fn gifs(&self) -> Result<Vec<RecentGif>, BackendError> {
        self.client.get("/v1/gifs").await
    }

    pub async fn send_gif(
        &self,
        thread_id: &str,
        client_request_id: &str,
        attachment_id: &str,
    ) -> Result<SendResult, BackendError> {
        let body = json!({ "clientRequestID": client_request_id, "attachmentID": attachment_id });
        self.client.send("POST", thread_path(thread_id, "gifs"), &body).await
    }

    /// Whether GIPHY search is configured.
    pub async fn giphy_enabled(&self) -> Result<bool, BackendError> {
        #[derive(Deserialize)]
        struct Status {
            enabled: bool,
        }
        self.client.get("/v1/giphy/status").await.map(|Status { enabled }| enabled)
    }

    pub async fn search_giphy(&self, query: &str) -> Result<Vec<RemoteGif>, BackendError> {
        self.client.get(format!("/v1/giphy/search?q={}", encode(query))).await
    }

    pub async fn giphy_preview(&self, id: &str) -> Result<Vec<u8>, BackendError> {
        self.client.bytes(format!("/v1/giphy/gifs/{}/preview", encode(id))).await
    }

    /// Backend runtime diagnostics (`GET /v1/diagnostics`).
    pub async fn diagnostics(&self) -> Result<MessengerDiagnostics, BackendError> {
        self.client.get("/v1/diagnostics").await
    }
}

/// Snapshot returned by `GET /v1/diagnostics`.
#[derive(Clone, Debug, Default, PartialEq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct MessengerDiagnostics {
    #[serde(default)]
    pub connection_status: String,
    #[serde(default)]
    pub total_threads: i64,
    #[serde(default)]
    pub e2ee_threads: i64,
    #[serde(default)]
    pub empty_title_threads: i64,
    #[serde(default)]
    pub empty_snippet_threads: i64,
    #[serde(rename = "zeroMessageE2EEThreads", default)]
    pub zero_message_e2ee_threads: i64,
    #[serde(default)]
    pub contacts_count: i64,
    #[serde(default)]
    pub hybrid_mappings_count: i64,
    #[serde(default)]
    pub cutovers_count: i64,
    #[serde(default)]
    pub wa_connected: bool,
    #[serde(default)]
    pub history_device_enrolled: bool,
    #[serde(default)]
    pub e2ee_backfill_state: String,
    #[serde(default)]
    pub thread_backfill: Option<ThreadBackfillSettings>,
    #[serde(default)]
    pub recent_errors: Vec<String>,
}

#[derive(Deserialize)]
struct NewThread {
    #[serde(rename = "threadID")]
    thread_id: ThreadId,
}

fn check_limit(limit: u32, max: u32) -> Result<(), BackendError> {
    if (1..=max).contains(&limit) { Ok(()) } else { Err(BackendError::InvalidRequest("limit out of range")) }
}

/// Copies only the content: attributes such as read-only would block deleting the copy.
fn stage(source: &FileSource, target: &Path) -> io::Result<()> {
    let mut staged = std::fs::File::create_new(target)?;
    match source {
        FileSource::Path(path) => io::copy(&mut std::fs::File::open(path)?, &mut staged).map(|_| ()),
        FileSource::Data(data) => staged.write_all(data),
    }
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct MediaStorageStats {
    #[serde(default)]
    pub db_video_blob_count: i64,
    #[serde(default)]
    pub db_video_blob_bytes: i64,
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct MediaStorageClearResult {
    #[serde(default)]
    pub cleared_count: i64,
    #[serde(default)]
    pub freed_bytes: i64,
}

#[cfg(test)]
mod tests {
    use super::super::testing::{client, wait};
    use super::*;
    use crate::process::testing::TempDir;

    fn step(json: &str) -> NativeLoginStep {
        serde_json::from_str(json).unwrap()
    }

    #[test]
    fn login_step_with_localized_fields_and_options() {
        let step = step(
            r#"{"type":"user_input","instructions":{"text":"Choose"},"user_input":{"can_cancel":true,"attachments":null,
            "fields":[{"id":"method","type":"select","name":{"text":"Method"},
                       "options":[{"value":"otp","label":{"text":"Authenticator"}},"sms",{"value":"x"}]}]}}"#,
        );
        assert_eq!(step.instructions.as_deref(), Some("Choose"));
        assert!(step.has_input_fields() && step.can_cancel() && step.attachments().is_empty());
        let field = &step.fields()[0];
        assert_eq!(field.name.as_deref(), Some("Method"));
        let options: Vec<_> = field.options.iter().map(|o| (o.value.as_str(), o.label.as_str())).collect();
        assert_eq!(options, [("otp", "Authenticator"), ("sms", "sms"), ("x", "x")]);
        assert_eq!(step.identity(), "user_input|||method|Choose");
    }

    #[test]
    fn login_step_kinds() {
        let wait = step(r#"{"type":"display_and_wait","display_and_wait":{"type":"nothing","can_cancel":true}}"#);
        assert!(!wait.has_input_fields() && wait.can_cancel());
        let web = step(r#"{"type":"cookies","instructions":"Use a browser","cookies":{"url":"https://example.invalid"}}"#);
        assert!(!web.has_input_fields() && !web.can_cancel());
        let captcha = step(
            r#"{"type":"user_input","user_input":{"fields":[{"type":"captcha_code","id":"captcha","name":"Captcha"}],
            "attachments":[{"type":"m.image","filename":"c.png","content":"AQID","info":{"mimetype":"image/png","w":240,"h":80,"size":3}}]}}"#,
        );
        let attachment = &captcha.attachments()[0];
        assert_eq!(attachment.content.as_deref(), Some(&[1, 2, 3][..]));
        assert_eq!(attachment.info.as_ref().unwrap().width, Some(240));
    }

    #[test]
    fn connected_login_hides_secrets_in_debug() {
        let json = r#"{"state":"connected","userID":999,"name":"Test","username":"t","platform":"messenger",
            "cookies":{"c_user":"999","xs":"hunter2"},"nativeSession":{"access_token":"hunter2","app_id":"1",
            "device_id":"d","family_device_id":"f","machine_id":"m"}}"#;
        let response: NativeLoginResponse = serde_json::from_str(json).unwrap();
        assert_eq!(response.cookies.as_ref().unwrap().get("xs"), Some("hunter2"));
        assert!(!format!("{response:?}").contains("hunter2"));
    }

    const PAGE: &str = r#"{"messages":[
        {"id":"m3","threadID":"t","senderID":"1","senderName":"Me","body":"[Attachment]","timestamp":1765700120000,"outgoing":true,
         "deliveryStatus":"delivered","reactions":[],"attachments":[{"id":"a","kind":"image","url":"messengernative-media://media/a","title":""}]},
        {"id":"m2","threadID":"t","senderID":"7","senderName":"7","senderAvatarURL":"","body":"@Ada hi","timestamp":1765700060000,"outgoing":false,
         "reactions":[{"emoji":"❤️","count":1,"actorIDs":["7"]}],"attachments":null,"isEdited":true,
         "mentions":[{"userID":"9","offset":0,"length":4,"type":"person"}],
         "reactionDetails":[{"id":"r","reactorName":"Ada","emoji":"❤️","canRemove":false}],
         "replyTo":{"senderName":"You","snippet":"x","targetID":"m0"}},
        {"id":"m1","threadID":"t","senderID":"8","senderName":" Ada ","body":"old","timestamp":0,"outgoing":false,"reactions":[],"attachments":[]}],
        "hasMoreCached":false,"historyState":"unknown","hasMoreBefore":null,"connectionStatus":"connected",
        "theme":null,"threadEmoji":{"customEmoji":"🍄","customEmojiImageURL":""}}"#;

    #[test]
    fn page_maps_to_messages_oldest_first() {
        let page: MessagesPage = serde_json::from_str(PAGE).unwrap();
        let now: ZonedDateTime = "2025-12-14T12:00:00[UTC]".parse().unwrap();
        let messages = page.to_messages_at(Some("Peer"), Language::En, &now);
        let ids: Vec<_> = messages.iter().map(|m| (m.id.as_str(), m.sender_name.as_str())).collect();
        assert_eq!(ids, [("m1", "Ada"), ("m2", "Peer"), ("m3", "You")]);
        assert_eq!((messages[0].timestamp_ms, messages[0].section_timestamp.clone()), (None, None));
        assert_eq!(messages[1].section_timestamp.as_deref(), Some("08:14"));
        assert_eq!(messages[1].mentions.as_ref().unwrap()[0].user_id, "9");
        assert_eq!(messages[1].reply_to.as_ref().unwrap().target_id.as_deref(), Some("m0"));
        assert_eq!(messages[1].sender_avatar_url, None);
        assert!(messages[1].is_edited);
        assert_eq!((messages[2].text.as_str(), messages[2].section_timestamp.clone()), ("", None));
        assert_eq!(page.to_messages_at(None, Language::En, &now)[1].sender_name, "7");
        assert_eq!(page.reaction_details()["m2"][0].reactor_name, "Ada");
        assert_eq!(page.thread_emoji.unwrap().custom_emoji, "🍄");
    }

    #[test]
    fn slightly_unordered_rows_share_a_section() {
        let row = |id: &str, timestamp| BackendMessage { id: id.into(), timestamp, ..Default::default() };
        let noon = 1_765_713_600_000;
        let page = MessagesPage { messages: vec![row("b", noon - 1000), row("a", noon)], ..Default::default() };
        let now: ZonedDateTime = "2025-12-14T12:00:00[UTC]".parse().unwrap();
        let messages = page.to_messages_at(None, Language::En, &now);
        assert!(messages[0].section_timestamp.is_some() && messages[1].section_timestamp.is_none());
    }

    #[test]
    fn thread_maps_to_conversation() {
        let json = r#"{"id":"42","title":"Group","snippet":"","updatedAt":0,"unread":true,"muted":false,"isGroup":true,
            "isE2EE":true,"customEmoji":"🍄","customEmojiImageURL":"https://example.com/e.png",
            "avatarMembers":[{"id":"1","name":"Alice","avatarURL":"https://example.com/a"}]}"#;
        let mut thread: BackendThread = serde_json::from_str(json).unwrap();
        let conversation = thread.to_conversation(Language::En);
        assert_eq!(conversation.href, "/t/42/");
        assert_eq!(conversation.avatar_members.unwrap()[0].id, "1");
        assert_eq!((conversation.avatar_url, conversation.last_activity_timestamp_ms), (None, None));
        assert_eq!(conversation.custom_emoji.as_deref(), Some("🍄"));
        assert!(conversation.is_e2ee && conversation.is_unread);
        thread.is_group = Some(false);
        assert_eq!(thread.to_conversation(Language::En).avatar_members, None);
    }

    #[test]
    fn requests_use_the_expected_paths_and_bodies() {
        let page = r#"{"threads":null,"nextCursor":{"updatedAt":5,"threadID":"9"},"hasMore":true,"unreadCount":2,"unreadMessageCount":null}"#;
        let sent = r#"{"clientRequestID":"r","state":"sent","messageID":"m"}"#;
        let (client, server) = client(&[page, PAGE, sent, r#"{"state":"noop"}"#, "[]", r#"{"state":"removed","removeType":2}"#]);
        let api = MessengerApi::new(client);

        let cursor = ThreadPageCursor { updated_at: 7, thread_id: "a/b".into() };
        let page = wait(api.thread_page(InboxFolder::Requests, Some(&cursor), true, 20)).unwrap();
        assert_eq!(page.next_cursor.unwrap().thread_id, "9");
        assert_eq!(server.next().0, "GET /v1/threads/page?folder=requests&limit=20&unreadOnly=true&beforeUpdatedAt=7&beforeID=a%2Fb");

        let query = MessagesQuery { before: Some(3), before_message_id: Some("mid.$x".into()), limit: 10, fetch_remote: true };
        assert_eq!(wait(api.messages("t", &query)).unwrap().messages.len(), 3);
        assert_eq!(server.next().0, "GET /v1/threads/t/messages?limit=10&before=3&beforeID=mid.%24x&fetchRemote=1");

        let text = SendText { client_request_id: "r".into(), thread_id: "t".into(), body: "hi".into(), ..Default::default() };
        assert_eq!(wait(api.send_text(&text)).unwrap().message_id.as_deref(), Some("m"));
        assert_eq!(server.next(), ("POST /v1/messages".into(), r#"{"clientRequestID":"r","threadID":"t","body":"hi"}"#.into()));

        assert!(!wait(api.mark_thread_read("t")).unwrap());
        assert_eq!(server.next(), ("POST /v1/threads/t/read".into(), "{}".into()));

        assert!(wait(api.search_threads("a&b=ế +")).unwrap().is_empty());
        assert_eq!(server.next().0, "GET /v1/search/threads?q=a%26b%3D%E1%BA%BF%20%2B");

        wait(api.delete_thread("t")).unwrap();
        assert_eq!(server.next(), ("DELETE /v1/threads/t".into(), r#"{"removeType":2}"#.into()));

        // Rejected without a request.
        assert!(wait(api.events(0, 0)).is_err());
        assert!(wait(api.threads(InboxFolder::Chats, &["1,2".into()])).unwrap().is_empty());
    }

    #[test]
    fn files_are_staged_and_removed() {
        let dir = TempDir::new();
        let source = dir.path().join("photo.PNG");
        std::fs::write(&source, "data").unwrap();
        let mut permissions = std::fs::metadata(&source).unwrap().permissions();
        permissions.set_readonly(true);
        std::fs::set_permissions(&source, permissions.clone()).unwrap();
        let staging = dir.path().join("Staging");
        std::fs::create_dir(&staging).unwrap();

        let sent = r#"{"clientRequestID":"r","state":"sent"}"#;
        let (client, server) = client(&[sent, sent]);
        let api = MessengerApi::new(client);
        let file = |source| SendFile {
            client_request_id: "r".into(),
            thread_id: "t".into(),
            source,
            filename: "ảnh.png".into(),
            mime_type: "image/png".into(),
        };
        for source in [FileSource::Path(source.clone()), FileSource::Data(vec![1, 2].into())] {
            assert_eq!(wait(api.send_file(file(source), staging.clone())).unwrap().state, "sent");
            let body: serde_json::Value = serde_json::from_str(&server.next().1).unwrap();
            let staged = Path::new(body["stagingPath"].as_str().unwrap());
            assert_eq!(staged.parent(), Some(staging.as_path()));
            assert!(staged.extension().unwrap().eq_ignore_ascii_case("png"));
            assert_eq!(body["filename"], "ảnh.png");
        }
        let missing = file(FileSource::Path(dir.path().join("missing")));
        assert_eq!(wait(api.send_file(missing, staging.clone())), Err(BackendError::StagingFailed));
        assert_eq!(std::fs::read_dir(&staging).unwrap().count(), 0);
        #[allow(clippy::permissions_set_readonly_false)]
        permissions.set_readonly(false);
        std::fs::set_permissions(&source, permissions).unwrap();
    }

    #[test]
    fn restore_result_keeps_the_attempt_count() {
        let json = r#"{"state":"invalid_pin","error":"incorrect_pin","attemptsRemaining":2}"#;
        let result: HistoryRestoreResult = serde_json::from_str(json).unwrap();
        assert_eq!((result.state.as_str(), result.attempts_remaining), ("invalid_pin", Some(2)));
    }

    #[test]
    fn participants_keep_an_unknown_role() {
        let (client, _server) = client(&[r#"{"threadID":"101","participants":[
            {"contactID":"8","name":"Betty","profileName":"Betty","nickname":"B","avatarURL":"","isAdmin":false,"isSelf":false},
            {"contactID":"9","name":"","profileName":"","nickname":"","avatarURL":"","isAdmin":null,"isSelf":false}]}"#]);
        let members = wait(MessengerApi::new(client).participants("101")).unwrap();
        assert_eq!((members[0].display_name(), members[0].is_admin), ("B", Some(false)));
        assert_eq!((members[1].display_name(), members[1].is_admin), ("9", None));
    }
}
