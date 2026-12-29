//! Telegram endpoints (`/v1/telegram/*`).

use serde::{Deserialize, Deserializer, Serialize, Serializer};
use serde_json::json;

use super::{BackendClient, BackendError, Empty, encode};
use crate::dates::{inbox_timestamp, message_time};
use crate::l10n::Language;
use crate::model::*;

/// Normalizes Unix seconds timestamps to milliseconds.
fn normalize_timestamp_ms(ts: i64) -> i64 {
    if ts > 0 && ts < 10_000_000_000 { ts.saturating_mul(1000) } else { ts }
}

/// Decodes an integer or string ID as a `String`.
fn id_string<'de, D>(deserializer: D) -> Result<String, D::Error>
where
    D: Deserializer<'de>,
{
    #[derive(Deserialize)]
    #[serde(untagged)]
    enum IdValue {
        Int(i64),
        Str(String),
    }
    Ok(match Option::<IdValue>::deserialize(deserializer)? {
        Some(IdValue::Int(n)) => n.to_string(),
        Some(IdValue::Str(s)) => s,
        None => String::new(),
    })
}

/// Decodes an optional integer or string ID as `Option<String>`.
fn opt_id_string<'de, D>(deserializer: D) -> Result<Option<String>, D::Error>
where
    D: Deserializer<'de>,
{
    #[derive(Deserialize)]
    #[serde(untagged)]
    enum IdValue {
        Int(i64),
        Str(String),
    }
    Ok(match Option::<IdValue>::deserialize(deserializer)? {
        Some(IdValue::Int(n)) if n != 0 => Some(n.to_string()),
        Some(IdValue::Str(s)) if !s.is_empty() => Some(s),
        _ => None,
    })
}

/// Serializes `Option<String>` as a JSON integer when numeric.
fn serialize_opt_id<S>(value: &Option<String>, serializer: S) -> Result<S::Ok, S::Error>
where
    S: Serializer,
{
    match value.as_deref() {
        Some(s) => match s.parse::<i64>() {
            Ok(n) => serializer.serialize_i64(n),
            Err(_) => serializer.serialize_str(s),
        },
        None => serializer.serialize_none(),
    }
}

/// Answer of `GET /v1/telegram/status` and auth steps.
#[derive(Clone, Debug, Default, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TelegramStatus {
    #[serde(default)]
    pub authenticated: bool,
    #[serde(default)]
    pub connected: bool,
    #[serde(default)]
    pub connection_state: String,
    #[serde(default)]
    pub account_id: Option<String>,
    #[serde(default)]
    pub username: Option<String>,
    #[serde(default)]
    pub display_name: Option<String>,
    #[serde(default)]
    pub phone: Option<String>,
    #[serde(default)]
    pub avatar_url: Option<String>,
    #[serde(default)]
    pub is_premium: bool,
    #[serde(default)]
    pub has_api_credentials: bool,
    /// One of `"idle"`, `"awaiting_code"`, `"awaiting_password"`, `"awaiting_qr"`, `"connected"`.
    #[serde(default)]
    pub auth_step: String,
    #[serde(default)]
    pub qr_url: Option<String>,
    #[serde(default)]
    pub qr_expires_at: Option<i64>,
    #[serde(default)]
    pub error: Option<String>,
    #[serde(default)]
    pub revision: i64,
}

impl TelegramStatus {
    pub fn profile(&self) -> MessagingProfile {
        MessagingProfile {
            name: self
                .display_name
                .clone()
                .filter(|s| !s.is_empty())
                .or_else(|| self.username.clone().filter(|s| !s.is_empty()))
                .or_else(|| self.phone.clone().filter(|s| !s.is_empty()))
                .unwrap_or_else(|| "Telegram".into()),
            avatar_url: self.avatar_url.clone().filter(|s| !s.is_empty()),
            username: self.username.clone().filter(|s| !s.is_empty()),
            nickname: None,
        }
    }
}

/// Answer of `POST /v1/telegram/auth/qr/start`.
#[derive(Clone, Debug, Default, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TelegramQrStart {
    #[serde(default)]
    pub qr_url: String,
    #[serde(default)]
    pub expires_at: Option<i64>,
    #[serde(default)]
    pub status: String,
}

/// Answer of `GET /v1/telegram/revision`.
#[derive(Clone, Debug, Default, PartialEq, Eq, Deserialize)]
pub struct TelegramRevision {
    #[serde(default)]
    pub revision: i64,
}

/// Chat folder / dialog filter.
#[derive(Clone, Debug, Default, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TelegramFolder {
    pub id: i64,
    pub title: String,
    #[serde(default)]
    pub emoji: Option<String>,
    #[serde(default)]
    pub unread_count: i64,
    #[serde(default)]
    pub include_pinned: bool,
}

/// A Telegram dialog (DM, group, supergroup, channel, or Saved Messages).
#[derive(Clone, Debug, Default, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TelegramThread {
    pub id: ThreadId,
    pub title: String,
    /// One of `"dm"`, `"group"`, `"supergroup"`, `"channel"`, `"saved"`.
    #[serde(rename = "type", default)]
    pub kind: String,
    #[serde(default)]
    pub username: Option<String>,
    #[serde(default)]
    pub avatar_url: Option<String>,
    #[serde(default)]
    pub is_verified: bool,
    #[serde(default)]
    pub is_forum: bool,
    #[serde(default)]
    pub is_broadcast: bool,
    #[serde(default)]
    pub is_pinned: bool,
    #[serde(default)]
    pub is_muted: bool,
    #[serde(default)]
    pub is_archived: bool,
    #[serde(default)]
    pub unread_count: i64,
    #[serde(default)]
    pub member_count: Option<i64>,
    #[serde(default)]
    pub last_message_preview: String,
    #[serde(default)]
    pub last_message_timestamp: i64,
    #[serde(default)]
    pub auto_delete_seconds: Option<i64>,
    #[serde(default, deserialize_with = "null_default")]
    pub folder_ids: Vec<i64>,
    #[serde(default)]
    pub last_seen_text: Option<String>,
}

impl TelegramThread {
    pub fn is_group(&self) -> bool {
        matches!(self.kind.as_str(), "group" | "supergroup")
    }

    pub fn to_conversation(&self, language: Language) -> Conversation {
        let normalized = normalize_timestamp_ms(self.last_message_timestamp);
        let timestamp_ms = (normalized > 0).then_some(normalized);
        let href = self
            .username
            .as_deref()
            .filter(|name| !name.is_empty())
            .map(|name| format!("https://t.me/{name}"))
            .unwrap_or_default();
        Conversation {
            id: self.id.clone(),
            href,
            title: self.title.clone(),
            snippet: self.last_message_preview.clone(),
            timestamp_text: timestamp_ms.map(|ms| inbox_timestamp(ms, language)).unwrap_or_default(),
            avatar_url: self.avatar_url.clone().filter(|u| !u.is_empty()),
            is_unread: self.unread_count > 0,
            is_muted: self.is_muted,
            last_activity_timestamp_ms: timestamp_ms,
            unread_count: self.unread_count.max(0),
            folder: self.is_archived.then(|| "archive".into()),
            ..Default::default()
        }
    }
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TelegramInboxPage {
    #[serde(default, deserialize_with = "null_default")]
    pub threads: Vec<TelegramThread>,
    #[serde(default, deserialize_with = "null_default")]
    pub folders: Vec<TelegramFolder>,
    #[serde(default)]
    pub has_more: bool,
    #[serde(default)]
    pub next_cursor: Option<String>,
    #[serde(default)]
    pub revision: i64,
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TelegramEntity {
    #[serde(rename = "type", default)]
    pub kind: String,
    #[serde(default)]
    pub offset: i64,
    #[serde(default)]
    pub length: i64,
    #[serde(default)]
    pub url: Option<String>,
    #[serde(default)]
    pub language: Option<String>,
    #[serde(default)]
    pub custom_emoji_id: Option<String>,
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TelegramMedia {
    /// One of `"photo"`, `"video"`, `"voice"`, `"video_note"`, `"document"`, `"sticker"`, `"gif"`.
    #[serde(default)]
    pub kind: String,
    #[serde(default)]
    pub mime_type: String,
    #[serde(default)]
    pub file_name: Option<String>,
    #[serde(default)]
    pub size: Option<i64>,
    #[serde(default)]
    pub width: Option<i64>,
    #[serde(default)]
    pub height: Option<i64>,
    #[serde(default)]
    pub duration: Option<i64>,
    #[serde(default)]
    pub waveform: Option<Vec<u8>>,
    #[serde(default)]
    pub is_animated_sticker: bool,
    #[serde(default)]
    pub is_video_sticker: bool,
    #[serde(default)]
    pub has_spoiler: bool,
    #[serde(default)]
    pub url: Option<String>,
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TelegramReaction {
    #[serde(default)]
    pub emoji: String,
    #[serde(default)]
    pub count: i64,
    #[serde(default)]
    pub is_custom: bool,
    #[serde(default)]
    pub chosen: bool,
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TelegramPollOption {
    #[serde(default)]
    pub index: i64,
    #[serde(default)]
    pub text: String,
    #[serde(default)]
    pub voters: i64,
    #[serde(default)]
    pub chosen: bool,
    #[serde(default)]
    pub correct: bool,
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TelegramPoll {
    #[serde(default)]
    pub id: String,
    #[serde(default)]
    pub question: String,
    #[serde(default, deserialize_with = "null_default")]
    pub options: Vec<TelegramPollOption>,
    #[serde(default)]
    pub is_quiz: bool,
    #[serde(default)]
    pub is_multiple: bool,
    #[serde(default)]
    pub is_anonymous: bool,
    #[serde(default)]
    pub is_closed: bool,
    #[serde(default)]
    pub total_voters: i64,
    #[serde(default)]
    pub explanation: Option<String>,
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TelegramInlineButton {
    #[serde(default)]
    pub text: String,
    #[serde(default)]
    pub data: Option<String>,
    #[serde(default)]
    pub url: Option<String>,
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TelegramScheduledMessage {
    #[serde(default, deserialize_with = "id_string")]
    pub id: MessageId,
    #[serde(default)]
    pub thread_id: ThreadId,
    #[serde(default)]
    pub text: String,
    #[serde(default)]
    pub schedule_date: i64,
    #[serde(default)]
    pub is_silent: bool,
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TelegramMessage {
    #[serde(default, deserialize_with = "id_string")]
    pub id: MessageId,
    pub thread_id: ThreadId,
    #[serde(default)]
    pub sender_id: UserId,
    #[serde(default)]
    pub sender_name: String,
    #[serde(default)]
    pub sender_avatar_url: Option<String>,
    #[serde(default)]
    pub is_outgoing: bool,
    #[serde(default)]
    pub timestamp: i64,
    #[serde(default)]
    pub text: String,
    #[serde(default, deserialize_with = "null_default")]
    pub entities: Vec<TelegramEntity>,
    #[serde(default, deserialize_with = "opt_id_string")]
    pub reply_to_id: Option<MessageId>,
    #[serde(default)]
    pub topic_id: Option<i64>,
    #[serde(default)]
    pub edit_timestamp: Option<i64>,
    #[serde(default)]
    pub is_pinned: bool,
    #[serde(default)]
    pub is_silent: bool,
    #[serde(default)]
    pub has_spoiler: bool,
    #[serde(default)]
    pub view_count: Option<i64>,
    #[serde(default)]
    pub forward_from: Option<String>,
    #[serde(default)]
    pub media: Option<TelegramMedia>,
    #[serde(default, deserialize_with = "null_default")]
    pub reactions: Vec<TelegramReaction>,
    #[serde(default)]
    pub poll: Option<TelegramPoll>,
    #[serde(default, deserialize_with = "null_default")]
    pub buttons: Vec<Vec<TelegramInlineButton>>,
}

impl TelegramMessage {
    pub fn to_message(&self, previous_ms: Option<i64>, language: Language) -> Message {
        let timestamp_ms = normalize_timestamp_ms(self.timestamp);
        let time = message_time(timestamp_ms, previous_ms, language);
        let attachments = self
            .media
            .as_ref()
            .map(|media| {
                let kind = match media.kind.as_str() {
                    "photo" => "image",
                    "video" | "video_note" => "video",
                    "voice" => "audio",
                    "sticker" => "sticker",
                    "gif" => "gif",
                    _ => "file",
                };
                vec![MessageAttachment {
                    id: self.id.clone(),
                    kind: kind.into(),
                    url: media.url.clone().unwrap_or_default(),
                    aspect_ratio: media
                        .width
                        .zip(media.height)
                        .filter(|(w, h)| *w > 0 && *h > 0)
                        .map(|(w, h)| w as f64 / h as f64),
                    title: media.file_name.clone(),
                    mime_type: (!media.mime_type.is_empty()).then(|| media.mime_type.clone()),
                    file_size: media.size,
                    duration_ms: media.duration.map(|secs| secs.saturating_mul(1000)),
                    ..Default::default()
                }]
            })
            .unwrap_or_default();
        let reactions = self
            .reactions
            .iter()
            .map(|reaction| MessageReaction {
                emoji: reaction.emoji.clone(),
                count: reaction.count.max(0),
                actor_ids: Vec::new(),
            })
            .collect();
        let poll = self.poll.as_ref().map(|poll| PollContent {
            poll_id: poll.id.parse::<i64>().unwrap_or_default(),
            question: poll.question.clone(),
            options: poll
                .options
                .iter()
                .map(|option| PollOptionContent {
                    option_id: option.index,
                    text: option.text.clone(),
                    vote_count: option.voters.max(0),
                    voted: option.chosen,
                })
                .collect(),
        });
        Message {
            id: self.id.clone(),
            sender_name: if self.is_outgoing { "You".into() } else { self.sender_name.clone() },
            sender_id: (!self.sender_id.is_empty()).then(|| self.sender_id.clone()),
            sender_avatar_url: self.sender_avatar_url.clone().filter(|s| !s.is_empty()),
            is_outgoing: self.is_outgoing,
            text: crate::model::trim_trailing_empty_lines(&self.text),
            timestamp_text: time.time,
            timestamp_ms: (timestamp_ms > 0).then_some(timestamp_ms),
            section_timestamp: time.section,
            attachments,
            reactions,
            is_edited: self.edit_timestamp.is_some(),
            is_pinned: self.is_pinned,
            poll,
            can_forward: true,
            ..Default::default()
        }
    }
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TelegramMessagePage {
    #[serde(default, deserialize_with = "null_default")]
    pub messages: Vec<TelegramMessage>,
    #[serde(default)]
    pub has_more: bool,
    #[serde(default, deserialize_with = "opt_id_string")]
    pub next_before_id: Option<MessageId>,
}

impl TelegramMessagePage {
    /// Converts the page for display, oldest first.
    pub fn to_messages(&self, language: Language) -> Vec<Message> {
        let mut previous = None;
        self.messages
            .iter()
            .rev()
            .map(|row| {
                let message = row.to_message(previous, language);
                previous = message.timestamp_ms.or(previous);
                message
            })
            .collect()
    }
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct TelegramSendRequest {
    pub text: String,
    #[serde(skip_serializing_if = "Option::is_none", serialize_with = "serialize_opt_id")]
    pub reply_to_id: Option<MessageId>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub topic_id: Option<i64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub silent: Option<bool>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub spoiler: Option<bool>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub schedule_date: Option<i64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub parse_mode: Option<String>,
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct TelegramPollRequest {
    pub question: String,
    pub options: Vec<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub is_quiz: Option<bool>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub is_multiple: Option<bool>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub is_anonymous: Option<bool>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub correct_option_index: Option<i64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub explanation: Option<String>,
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TelegramTopic {
    pub id: i64,
    pub title: String,
    #[serde(default)]
    pub icon_emoji: Option<String>,
    #[serde(default)]
    pub is_closed: bool,
    #[serde(default)]
    pub is_pinned: bool,
    #[serde(default)]
    pub unread_count: i64,
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TelegramMember {
    pub id: UserId,
    pub name: String,
    #[serde(default)]
    pub username: Option<String>,
    #[serde(default)]
    pub avatar_url: Option<String>,
    #[serde(default)]
    pub role: Option<String>,
    #[serde(default)]
    pub is_bot: bool,
    #[serde(default)]
    pub is_self: bool,
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TelegramSticker {
    #[serde(default, deserialize_with = "id_string")]
    pub id: String,
    #[serde(default)]
    pub emoji: String,
    #[serde(default)]
    pub is_animated: bool,
    #[serde(default)]
    pub is_video: bool,
    #[serde(default)]
    pub mime_type: String,
    #[serde(default)]
    pub url: Option<String>,
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TelegramStickerPack {
    pub id: String,
    pub title: String,
    #[serde(default)]
    pub short_name: Option<String>,
    #[serde(default)]
    pub is_animated: bool,
    #[serde(default)]
    pub is_video: bool,
    #[serde(default)]
    pub is_emoji: bool,
    #[serde(default, deserialize_with = "null_default")]
    pub stickers: Vec<TelegramSticker>,
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TelegramBotCommand {
    pub command: String,
    #[serde(default)]
    pub description: String,
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TelegramSearchResult {
    #[serde(default, deserialize_with = "null_default")]
    pub threads: Vec<TelegramThread>,
    #[serde(default, deserialize_with = "null_default")]
    pub messages: Vec<TelegramMessage>,
}

/// Every Telegram endpoint (`/v1/telegram/*`).
#[derive(Clone, Debug)]
pub struct TelegramApi {
    pub client: BackendClient,
}

fn thread_path(thread_id: &str, rest: &str) -> String {
    format!("/v1/telegram/threads/{}/{rest}", encode(thread_id))
}

impl TelegramApi {
    pub fn new(client: BackendClient) -> Self {
        Self { client }
    }

    // -----------------------------------------------------------------
    // Auth & session (public routes except logout)

    pub async fn status(&self) -> Result<TelegramStatus, BackendError> {
        self.client.get("/v1/telegram/status").await
    }

    pub async fn configure_auth(&self, api_id: i64, api_hash: &str) -> Result<TelegramStatus, BackendError> {
        self.client
            .send("POST", "/v1/telegram/auth/config", &json!({ "apiId": api_id, "apiHash": api_hash }))
            .await
    }

    pub async fn auth_phone(
        &self,
        phone: &str,
        api_id: Option<i64>,
        api_hash: Option<&str>,
    ) -> Result<TelegramStatus, BackendError> {
        let mut body = json!({ "phone": phone });
        if let Some(id) = api_id {
            body["apiId"] = json!(id);
        }
        if let Some(hash) = api_hash {
            body["apiHash"] = json!(hash);
        }
        self.client.send("POST", "/v1/telegram/auth/phone", &body).await
    }

    pub async fn auth_code(&self, code: &str) -> Result<TelegramStatus, BackendError> {
        self.client.send("POST", "/v1/telegram/auth/code", &json!({ "code": code })).await
    }

    pub async fn auth_password(&self, password: &str) -> Result<TelegramStatus, BackendError> {
        self.client.send("POST", "/v1/telegram/auth/password", &json!({ "password": password })).await
    }

    pub async fn auth_qr_start(&self) -> Result<TelegramQrStart, BackendError> {
        self.client.send("POST", "/v1/telegram/auth/qr/start", &Empty {}).await
    }

    pub async fn auth_qr_poll(&self) -> Result<TelegramStatus, BackendError> {
        self.client.send("POST", "/v1/telegram/auth/qr/poll", &Empty {}).await
    }

    pub async fn auth_cancel(&self) -> Result<(), BackendError> {
        self.client.command("POST", "/v1/telegram/auth/cancel", &Empty {}).await
    }

    pub async fn logout(&self) -> Result<(), BackendError> {
        self.client.command("POST", "/v1/logout", &Empty {}).await
    }

    // -----------------------------------------------------------------
    // Core messaging

    pub async fn revision(&self) -> Result<i64, BackendError> {
        let result: TelegramRevision = self.client.get("/v1/telegram/revision").await?;
        Ok(result.revision)
    }

    pub async fn inbox(
        &self,
        folder_id: Option<i64>,
        limit: Option<usize>,
        cursor: Option<&str>,
    ) -> Result<TelegramInboxPage, BackendError> {
        let mut params = Vec::new();
        if let Some(id) = folder_id {
            params.push(format!("folderId={id}"));
        }
        if let Some(limit) = limit {
            params.push(format!("limit={limit}"));
        }
        if let Some(cursor) = cursor.filter(|c| !c.is_empty()) {
            params.push(format!("cursor={}", encode(cursor)));
        }
        let query = if params.is_empty() { String::new() } else { format!("?{}", params.join("&")) };
        self.client.get(format!("/v1/telegram/inbox{query}")).await
    }

    pub async fn search(&self, query: &str, limit: Option<usize>) -> Result<TelegramSearchResult, BackendError> {
        let mut path = format!("/v1/telegram/search?q={}", encode(query));
        if let Some(limit) = limit {
            path.push_str(&format!("&limit={limit}"));
        }
        self.client.get(path).await
    }

    pub async fn resolve(&self, username: &str) -> Result<TelegramThread, BackendError> {
        let clean = username.trim().trim_start_matches('@');
        self.client.get(format!("/v1/telegram/resolve?username={}", encode(clean))).await
    }

    pub async fn messages(
        &self,
        thread_id: &str,
        topic_id: Option<i64>,
        limit: Option<usize>,
        before_id: Option<&str>,
        after_id: Option<&str>,
    ) -> Result<TelegramMessagePage, BackendError> {
        let mut params = Vec::new();
        if let Some(topic) = topic_id {
            params.push(format!("topicId={topic}"));
        }
        if let Some(limit) = limit {
            params.push(format!("limit={limit}"));
        }
        if let Some(before) = before_id.filter(|s| !s.is_empty()) {
            params.push(format!("beforeId={}", encode(before)));
        }
        if let Some(after) = after_id.filter(|s| !s.is_empty()) {
            params.push(format!("afterId={}", encode(after)));
        }
        let query = if params.is_empty() { String::new() } else { format!("?{}", params.join("&")) };
        self.client.get(thread_path(thread_id, &format!("messages{query}"))).await
    }

    pub async fn send(&self, thread_id: &str, request: &TelegramSendRequest) -> Result<TelegramMessage, BackendError> {
        self.client.send("POST", thread_path(thread_id, "send"), request).await
    }

    pub async fn edit_message(
        &self,
        thread_id: &str,
        message_id: &str,
        text: &str,
        spoiler: Option<bool>,
    ) -> Result<TelegramMessage, BackendError> {
        let mut body = json!({ "text": text });
        if let Some(spoiler) = spoiler {
            body["spoiler"] = json!(spoiler);
        }
        self.client
            .send("POST", thread_path(thread_id, &format!("messages/{}/edit", encode(message_id))), &body)
            .await
    }

    pub async fn delete_message(&self, thread_id: &str, message_id: &str, revoke: bool) -> Result<(), BackendError> {
        let path = thread_path(thread_id, &format!("messages/{}?revoke={revoke}", encode(message_id)));
        self.client.run(move || Ok(("DELETE", path, None))).await.map(|_| ())
    }

    pub async fn react(
        &self,
        thread_id: &str,
        message_id: &str,
        emoji: &str,
        is_custom: Option<bool>,
    ) -> Result<(), BackendError> {
        let mut body = json!({ "emoji": emoji });
        if let Some(is_custom) = is_custom {
            body["isCustom"] = json!(is_custom);
        }
        self.client
            .command("POST", thread_path(thread_id, &format!("messages/{}/react", encode(message_id))), &body)
            .await
    }

    pub async fn pin_message(
        &self,
        thread_id: &str,
        message_id: &str,
        unpin: bool,
        silent: bool,
    ) -> Result<(), BackendError> {
        self.client
            .command(
                "POST",
                thread_path(thread_id, &format!("messages/{}/pin", encode(message_id))),
                &json!({ "unpin": unpin, "silent": silent }),
            )
            .await
    }

    pub async fn forward(
        &self,
        thread_id: &str,
        from_thread_id: &str,
        message_ids: &[String],
        drop_author: bool,
        silent: bool,
    ) -> Result<(), BackendError> {
        let numeric_ids: Vec<i64> = message_ids.iter().filter_map(|id| id.parse::<i64>().ok()).collect();
        self.client
            .command(
                "POST",
                thread_path(thread_id, "forward"),
                &json!({
                    "fromThreadId": from_thread_id,
                    "messageIds": numeric_ids,
                    "dropAuthor": drop_author,
                    "silent": silent,
                }),
            )
            .await
    }

    pub async fn mark_read(
        &self,
        thread_id: &str,
        max_message_id: Option<&str>,
        topic_id: Option<i64>,
    ) -> Result<(), BackendError> {
        let mut body = json!({});
        if let Some(id) = max_message_id.and_then(|s| s.parse::<i64>().ok()) {
            body["maxMessageId"] = json!(id);
        }
        if let Some(topic) = topic_id {
            body["topicId"] = json!(topic);
        }
        self.client.command("POST", thread_path(thread_id, "read"), &body).await
    }

    pub async fn typing(
        &self,
        thread_id: &str,
        action: Option<&str>,
        topic_id: Option<i64>,
    ) -> Result<(), BackendError> {
        let mut body = json!({});
        if let Some(action) = action {
            body["action"] = json!(action);
        }
        if let Some(topic) = topic_id {
            body["topicId"] = json!(topic);
        }
        self.client.command("POST", thread_path(thread_id, "typing"), &body).await
    }

    pub async fn media(&self, thread_id: &str, message_id: &str) -> Result<Vec<u8>, BackendError> {
        self.client.bytes(thread_path(thread_id, &format!("media/{}", encode(message_id)))).await
    }

    /// Downloads a relative `/v1/telegram/...` media or avatar path scoped to the active account.
    pub async fn media_url(&self, path: &str) -> Result<Vec<u8>, BackendError> {
        if !path.starts_with("/v1/telegram/") {
            return Err(BackendError::InvalidResponse("unsupported Telegram media URL".into()));
        }
        self.client.bytes(path.to_owned()).await
    }

    pub async fn mute(&self, thread_id: &str, muted: bool) -> Result<(), BackendError> {
        self.client.command("POST", thread_path(thread_id, "mute"), &json!({ "muted": muted })).await
    }

    pub async fn pin_thread(&self, thread_id: &str, pinned: bool) -> Result<(), BackendError> {
        self.client.command("POST", thread_path(thread_id, "pin"), &json!({ "pinned": pinned })).await
    }

    pub async fn archive(&self, thread_id: &str, archived: bool) -> Result<(), BackendError> {
        self.client.command("POST", thread_path(thread_id, "archive"), &json!({ "archived": archived })).await
    }

    pub async fn members(&self, thread_id: &str) -> Result<Vec<TelegramMember>, BackendError> {
        #[derive(Deserialize)]
        struct Wrapper {
            #[serde(default, deserialize_with = "null_default")]
            members: Vec<TelegramMember>,
        }
        let res: Wrapper = self.client.get(thread_path(thread_id, "members")).await?;
        Ok(res.members)
    }

    pub async fn stickers(&self) -> Result<Vec<TelegramStickerPack>, BackendError> {
        #[derive(Deserialize)]
        struct Wrapper {
            #[serde(default, deserialize_with = "null_default")]
            packs: Vec<TelegramStickerPack>,
        }
        let res: Wrapper = self.client.get("/v1/telegram/stickers").await?;
        Ok(res.packs)
    }

    // -----------------------------------------------------------------
    // Telegram-exclusive endpoints

    pub async fn saved_messages(&self) -> Result<TelegramThread, BackendError> {
        self.client.get("/v1/telegram/saved").await
    }

    pub async fn folders(&self) -> Result<Vec<TelegramFolder>, BackendError> {
        #[derive(Deserialize)]
        struct Wrapper {
            #[serde(default, deserialize_with = "null_default")]
            folders: Vec<TelegramFolder>,
        }
        let res: Wrapper = self.client.get("/v1/telegram/folders").await?;
        Ok(res.folders)
    }

    pub async fn topics(&self, thread_id: &str) -> Result<Vec<TelegramTopic>, BackendError> {
        #[derive(Deserialize)]
        struct Wrapper {
            #[serde(default, deserialize_with = "null_default")]
            topics: Vec<TelegramTopic>,
        }
        let res: Wrapper = self.client.get(thread_path(thread_id, "topics")).await?;
        Ok(res.topics)
    }

    pub async fn create_topic(
        &self,
        thread_id: &str,
        title: &str,
        icon_emoji: Option<&str>,
    ) -> Result<TelegramTopic, BackendError> {
        let mut body = json!({ "title": title });
        if let Some(icon) = icon_emoji {
            body["iconEmoji"] = json!(icon);
        }
        self.client.send("POST", thread_path(thread_id, "topics"), &body).await
    }

    pub async fn close_topic(&self, thread_id: &str, topic_id: i64, closed: bool) -> Result<(), BackendError> {
        self.client
            .command("POST", thread_path(thread_id, &format!("topics/{topic_id}/close")), &json!({ "closed": closed }))
            .await
    }

    pub async fn scheduled_messages(&self, thread_id: &str) -> Result<Vec<TelegramScheduledMessage>, BackendError> {
        #[derive(Deserialize)]
        struct Wrapper {
            #[serde(default, deserialize_with = "null_default")]
            messages: Vec<TelegramScheduledMessage>,
        }
        let res: Wrapper = self.client.get(thread_path(thread_id, "scheduled")).await?;
        Ok(res.messages)
    }

    pub async fn delete_scheduled(&self, thread_id: &str, message_id: &str) -> Result<(), BackendError> {
        let path = thread_path(thread_id, &format!("scheduled/{}", encode(message_id)));
        self.client.run(move || Ok(("DELETE", path, None))).await.map(|_| ())
    }

    pub async fn send_scheduled_now(&self, thread_id: &str, message_id: &str) -> Result<TelegramMessage, BackendError> {
        self.client
            .send("POST", thread_path(thread_id, &format!("scheduled/{}/send-now", encode(message_id))), &Empty {})
            .await
    }

    pub async fn set_ttl(&self, thread_id: &str, seconds: i64) -> Result<(), BackendError> {
        self.client.command("PUT", thread_path(thread_id, "ttl"), &json!({ "seconds": seconds })).await
    }

    pub async fn create_poll(
        &self,
        thread_id: &str,
        request: &TelegramPollRequest,
    ) -> Result<TelegramMessage, BackendError> {
        self.client.send("POST", thread_path(thread_id, "polls"), request).await
    }

    pub async fn vote_poll(
        &self,
        thread_id: &str,
        message_id: &str,
        option_indices: &[i64],
    ) -> Result<TelegramPoll, BackendError> {
        self.client
            .send(
                "POST",
                thread_path(thread_id, &format!("messages/{}/poll-vote", encode(message_id))),
                &json!({ "optionIndices": option_indices }),
            )
            .await
    }

    pub async fn channel_comments(
        &self,
        thread_id: &str,
        message_id: &str,
    ) -> Result<TelegramMessagePage, BackendError> {
        self.client
            .get(thread_path(thread_id, &format!("messages/{}/comments", encode(message_id))))
            .await
    }

    pub async fn bot_commands(&self, thread_id: &str) -> Result<Vec<TelegramBotCommand>, BackendError> {
        #[derive(Deserialize)]
        struct Wrapper {
            #[serde(default, deserialize_with = "null_default")]
            commands: Vec<TelegramBotCommand>,
        }
        let res: Wrapper = self.client.get(thread_path(thread_id, "bot-commands")).await?;
        Ok(res.commands)
    }

    pub async fn bot_callback(
        &self,
        thread_id: &str,
        message_id: &str,
        data: &str,
    ) -> Result<(), BackendError> {
        self.client
            .command(
                "POST",
                thread_path(thread_id, &format!("messages/{}/callback", encode(message_id))),
                &json!({ "data": data }),
            )
            .await
    }
}

#[cfg(test)]
mod tests {
    use super::super::testing::{client, wait};
    use super::*;

    #[test]
    fn decodes_status_and_inbox() {
        let status_json = r#"{
            "authenticated": true,
            "connected": true,
            "connectionState": "ready",
            "accountId": "123456",
            "username": "alice",
            "displayName": "Alice",
            "phone": "+15551234567",
            "isPremium": true,
            "hasApiCredentials": true,
            "authStep": "connected",
            "revision": 7
        }"#;
        let inbox_json = r#"{
            "threads": [{
                "id": "99",
                "title": "Dev Forum",
                "type": "supergroup",
                "isForum": true,
                "unreadCount": 3,
                "lastMessagePreview": "hi",
                "lastMessageTimestamp": 1700000000000
            }],
            "folders": [{"id": 1, "title": "Work", "unreadCount": 3}],
            "hasMore": false,
            "revision": 7
        }"#;
        let (client, server) = client(&[status_json, inbox_json]);
        let api = TelegramApi::new(client);

        let status = wait(api.status()).unwrap();
        assert!(status.authenticated && status.is_premium);
        assert_eq!(status.auth_step, "connected");
        assert_eq!(server.next(), ("GET /v1/telegram/status".into(), String::new()));

        let inbox = wait(api.inbox(Some(1), Some(20), None)).unwrap();
        assert_eq!(inbox.threads.len(), 1);
        assert!(inbox.threads[0].is_forum);
        assert_eq!(inbox.folders[0].title, "Work");
        assert_eq!(server.next(), ("GET /v1/telegram/inbox?folderId=1&limit=20".into(), String::new()));
    }
}
