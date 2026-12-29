//! WhatsApp endpoints (`/v1/whatsapp/*`).

use std::collections::BTreeMap;

use serde::{Deserialize, Serialize};
use serde_json::json;

use super::{BackendClient, BackendError, Empty, encode};
use crate::dates::{inbox_timestamp, message_time};
use crate::l10n::Language;
use crate::model::*;

/// Normalizes Unix seconds timestamps to milliseconds.
fn normalize_timestamp_ms(ts: i64) -> i64 {
    if ts > 0 && ts < 10_000_000_000 { ts.saturating_mul(1000) } else { ts }
}

fn thread_path(thread_id: &str, suffix: &str) -> String {
    format!("/v1/whatsapp/threads/{}/{suffix}", encode(thread_id))
}

fn group_path(group_id: &str, suffix: &str) -> String {
    format!("/v1/whatsapp/groups/{}/{suffix}", encode(group_id))
}

fn newsletter_path(newsletter_id: &str, suffix: &str) -> String {
    format!("/v1/whatsapp/newsletters/{}/{suffix}", encode(newsletter_id))
}

// ---------------------------------------------------------------------------------------------
// Auth and status

/// Progress of multi-device history sync after pairing.
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WhatsAppHistorySync {
    #[serde(default)]
    pub phase: String,
    #[serde(default)]
    pub progress: f32,
    #[serde(default)]
    pub synced_chats: i64,
    #[serde(default)]
    pub synced_messages: i64,
}

/// Answer of `GET /v1/whatsapp/status` and `POST /v1/whatsapp/auth/qr/poll`.
#[derive(Clone, Debug, Default, PartialEq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WhatsAppStatus {
    #[serde(default)]
    pub authenticated: bool,
    #[serde(default)]
    pub connected: bool,
    #[serde(default)]
    pub connection_state: String,
    #[serde(default)]
    pub account_id: Option<String>,
    #[serde(default)]
    pub jid: Option<String>,
    #[serde(default)]
    pub lid: Option<String>,
    #[serde(default)]
    pub phone: Option<String>,
    #[serde(default)]
    pub display_name: Option<String>,
    #[serde(default)]
    pub push_name: Option<String>,
    /// One of `"idle"`, `"awaiting_qr"`, `"awaiting_pair_code"`, `"syncing"`, `"connected"`.
    #[serde(default)]
    pub auth_step: String,
    #[serde(default)]
    pub qr_code: Option<String>,
    #[serde(default)]
    pub pair_code: Option<String>,
    #[serde(default)]
    pub expires_at: Option<i64>,
    #[serde(default)]
    pub history_sync: Option<WhatsAppHistorySync>,
    #[serde(default)]
    pub error: Option<String>,
    #[serde(default)]
    pub revision: i64,
}

impl WhatsAppStatus {
    pub fn profile(&self) -> MessagingProfile {
        MessagingProfile {
            name: self
                .display_name
                .clone()
                .filter(|s| !s.is_empty())
                .or_else(|| self.push_name.clone().filter(|s| !s.is_empty()))
                .or_else(|| self.phone.clone().filter(|s| !s.is_empty()))
                .or_else(|| self.jid.clone().filter(|s| !s.is_empty()))
                .unwrap_or_else(|| "WhatsApp".into()),
            avatar_url: None,
            username: self.phone.clone().filter(|s| !s.is_empty()),
            nickname: self.push_name.clone().filter(|s| !s.is_empty()),
        }
    }
}

/// Answer of `POST /v1/whatsapp/auth/qr/start`.
#[derive(Clone, Debug, Default, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WhatsAppQrStart {
    #[serde(default)]
    pub qr_code: String,
    #[serde(default)]
    pub expires_at: Option<i64>,
    #[serde(default)]
    pub status: String,
}

/// Answer of `POST /v1/whatsapp/auth/pair-phone`.
#[derive(Clone, Debug, Default, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WhatsAppPairPhone {
    #[serde(default)]
    pub pair_code: String,
    #[serde(default)]
    pub expires_at: Option<i64>,
    #[serde(default)]
    pub status: String,
}

/// Answer of `GET /v1/whatsapp/revision`.
#[derive(Clone, Debug, Default, PartialEq, Eq, Deserialize)]
pub struct WhatsAppRevision {
    #[serde(default)]
    pub revision: i64,
}

/// Answer of `GET /v1/whatsapp/sync-status`.
#[derive(Clone, Debug, Default, PartialEq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WhatsAppSyncStatus {
    #[serde(default)]
    pub phase: String,
    #[serde(default)]
    pub progress: f32,
    #[serde(default)]
    pub synced_chats: i64,
    #[serde(default)]
    pub synced_messages: i64,
    #[serde(default)]
    pub error: Option<String>,
}

// ---------------------------------------------------------------------------------------------
// Inbox, labels and threads

/// A WhatsApp Business/chat label synced via App State.
#[derive(Clone, Debug, Default, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WhatsAppLabel {
    pub id: String,
    pub name: String,
    #[serde(default)]
    pub color: Option<i32>,
    #[serde(default)]
    pub deleted: bool,
    #[serde(default)]
    pub order_index: i32,
}

/// A WhatsApp conversation (DM, group, community, newsletter, broadcast, or status).
#[derive(Clone, Debug, Default, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WhatsAppThread {
    pub id: ThreadId,
    #[serde(default)]
    pub lid: Option<String>,
    #[serde(default)]
    pub phone: Option<String>,
    #[serde(default)]
    pub title: String,
    /// One of `"dm"`, `"group"`, `"community"`, `"newsletter"`, `"broadcast"`, `"status"`.
    #[serde(rename = "type", default)]
    pub kind: String,
    #[serde(default)]
    pub avatar_url: Option<String>,
    #[serde(default)]
    pub is_pinned: bool,
    #[serde(default)]
    pub is_muted: bool,
    #[serde(default)]
    pub mute_until: Option<i64>,
    #[serde(default)]
    pub is_archived: bool,
    #[serde(default)]
    pub is_unread: bool,
    #[serde(default)]
    pub unread_count: i64,
    #[serde(default)]
    pub member_count: Option<i64>,
    #[serde(default)]
    pub ephemeral_seconds: Option<i64>,
    #[serde(default)]
    pub is_parent_community: bool,
    #[serde(default)]
    pub linked_parent_id: Option<String>,
    #[serde(default)]
    pub is_default_sub_group: bool,
    #[serde(default)]
    pub is_announce: bool,
    #[serde(default)]
    pub is_locked: bool,
    #[serde(default)]
    pub is_join_approval: bool,
    #[serde(default)]
    pub member_add_mode: Option<String>,
    #[serde(default)]
    pub topic: Option<String>,
    #[serde(default)]
    pub last_message_id: Option<String>,
    #[serde(default)]
    pub last_message_preview: String,
    #[serde(default)]
    pub last_message_timestamp: i64,
    #[serde(default)]
    pub last_message_from_me: bool,
    #[serde(default, deserialize_with = "null_default")]
    pub label_ids: Vec<String>,
}

impl WhatsAppThread {
    pub fn is_group(&self) -> bool {
        matches!(self.kind.as_str(), "group" | "community" | "newsletter")
    }

    pub fn to_conversation(&self, language: Language) -> Conversation {
        let normalized = normalize_timestamp_ms(self.last_message_timestamp);
        let timestamp_ms = (normalized > 0).then_some(normalized);
        Conversation {
            id: self.id.clone(),
            href: String::new(),
            title: self.title.clone(),
            snippet: self.last_message_preview.clone(),
            timestamp_text: timestamp_ms.map(|ms| inbox_timestamp(ms, language)).unwrap_or_default(),
            avatar_url: self.avatar_url.clone().filter(|u| !u.is_empty()),
            is_unread: self.is_unread || self.unread_count > 0,
            is_muted: self.is_muted,
            mute_expire_time_ms: self.mute_until.map(normalize_timestamp_ms).filter(|&ms| ms > 0),
            last_activity_timestamp_ms: timestamp_ms,
            unread_count: self.unread_count.max(0),
            folder: self.is_archived.then(|| "archive".into()),
            ..Default::default()
        }
    }
}

/// Answer of `GET /v1/whatsapp/inbox`.
#[derive(Clone, Debug, Default, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WhatsAppInboxPage {
    #[serde(default, deserialize_with = "null_default")]
    pub threads: Vec<WhatsAppThread>,
    #[serde(default, deserialize_with = "null_default")]
    pub labels: Vec<WhatsAppLabel>,
    #[serde(default)]
    pub has_more: bool,
    #[serde(default)]
    pub next_cursor: Option<String>,
    #[serde(default)]
    pub revision: i64,
}

/// Answer of `GET /v1/whatsapp/search`.
#[derive(Clone, Debug, Default, PartialEq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WhatsAppSearchResult {
    #[serde(default, deserialize_with = "null_default")]
    pub threads: Vec<WhatsAppThread>,
    #[serde(default, deserialize_with = "null_default")]
    pub messages: Vec<WhatsAppMessage>,
}

// ---------------------------------------------------------------------------------------------
// Messages, attachments, polls and receipts

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WhatsAppLocation {
    pub latitude: f64,
    pub longitude: f64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub name: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub address: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub url: Option<String>,
    #[serde(default)]
    pub is_live: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub comment: Option<String>,
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WhatsAppContactCard {
    #[serde(default)]
    pub display_name: String,
    #[serde(default)]
    pub vcard: String,
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WhatsAppEvent {
    #[serde(default)]
    pub name: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub description: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub start_time: Option<i64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub end_time: Option<i64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub join_link: Option<String>,
    #[serde(default)]
    pub is_canceled: bool,
}

/// Reaction payload matching Go `whatsapp.Reaction`.
#[derive(Clone, Debug, Default, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WhatsAppReaction {
    #[serde(default)]
    pub sender_id: String,
    pub emoji: String,
    #[serde(default)]
    pub timestamp: i64,
}

/// Poll option payload matching Go `whatsapp.PollOption`.
#[derive(Clone, Debug, Default, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WhatsAppPollOption {
    #[serde(default)]
    pub name: String,
    #[serde(default)]
    pub votes: i64,
    #[serde(default, deserialize_with = "null_default")]
    pub voters: Vec<String>,
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WhatsAppPoll {
    #[serde(default)]
    pub question: String,
    #[serde(default)]
    pub selectable_count: i64,
    #[serde(default, deserialize_with = "null_default")]
    pub options: Vec<WhatsAppPollOption>,
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WhatsAppReceipt {
    #[serde(default)]
    pub user_id: String,
    #[serde(default)]
    pub user_name: Option<String>,
    /// One of `"delivered"`, `"read"`, `"played"`.
    #[serde(default)]
    pub status: String,
    #[serde(default)]
    pub timestamp: i64,
}

/// Message payload matching Go `whatsapp.Message`.
#[derive(Clone, Debug, Default, PartialEq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WhatsAppMessage {
    pub id: MessageId,
    #[serde(default)]
    pub thread_id: ThreadId,
    #[serde(default)]
    pub server_id: Option<i64>,
    #[serde(default)]
    pub sender_id: Option<String>,
    #[serde(default)]
    pub sender_lid: Option<String>,
    #[serde(default)]
    pub sender_name: String,
    #[serde(default)]
    pub is_outgoing: bool,
    #[serde(default)]
    pub timestamp: i64,
    #[serde(default)]
    pub text: String,
    #[serde(default)]
    pub message_type: String,
    #[serde(default)]
    pub reply_to_id: Option<String>,
    #[serde(default, deserialize_with = "null_default")]
    pub mentions: Vec<String>,
    #[serde(default)]
    pub is_edited: bool,
    #[serde(default)]
    pub is_revoked: bool,
    #[serde(default)]
    pub is_starred: bool,
    #[serde(default)]
    pub is_kept: bool,
    #[serde(default)]
    pub is_view_once: bool,
    #[serde(default)]
    pub view_once_unavailable: bool,
    #[serde(default)]
    pub ephemeral_seconds: Option<i64>,
    #[serde(default)]
    pub media_type: Option<String>,
    #[serde(default)]
    pub mime_type: Option<String>,
    #[serde(default)]
    pub file_name: Option<String>,
    #[serde(default)]
    pub media_size: Option<i64>,
    #[serde(default)]
    pub media_duration: Option<i64>,
    #[serde(default)]
    pub media_url: Option<String>,
    #[serde(default)]
    pub is_voice_note: bool,
    #[serde(default)]
    pub is_video_note: bool,
    #[serde(default)]
    pub caption: Option<String>,
    #[serde(default, deserialize_with = "null_default")]
    pub reactions: Vec<WhatsAppReaction>,
    #[serde(default, deserialize_with = "null_default")]
    pub label_ids: Vec<String>,
    #[serde(default)]
    pub location: Option<WhatsAppLocation>,
    #[serde(default, deserialize_with = "null_default")]
    pub contacts: Vec<WhatsAppContactCard>,
    #[serde(default)]
    pub event: Option<WhatsAppEvent>,
    #[serde(default)]
    pub poll: Option<WhatsAppPoll>,
    /// One of `"sent"`, `"delivered"`, `"read"`, `"played"`.
    #[serde(default)]
    pub status: Option<String>,
    #[serde(default)]
    pub views_count: Option<i64>,
    #[serde(default)]
    pub forwards_count: Option<i64>,
    #[serde(default)]
    pub reaction_counts: Option<BTreeMap<String, i64>>,
}

fn same_whatsapp_id(a: &str, b: &str) -> bool {
    let a = a.trim();
    let b = b.trim();
    if a.is_empty() || b.is_empty() {
        return false;
    }
    if a == b {
        return true;
    }
    fn bare(id: &str) -> &str {
        let Some((user, _)) = id.split_once('@') else {
            return id;
        };
        user.split_once(':').map_or(user, |(base, _)| base)
    }
    match (a.split_once('@'), b.split_once('@')) {
        (Some((_, server_a)), Some((_, server_b))) if server_a == server_b => bare(a) == bare(b),
        _ => false,
    }
}

fn is_strictly_percent_encoded(segment: &str) -> bool {
    let bytes = segment.as_bytes();
    let mut i = 0;
    let mut saw_percent = false;
    while i < bytes.len() {
        match bytes[i] {
            b'%' => {
                if i + 2 >= bytes.len()
                    || !bytes[i + 1].is_ascii_hexdigit()
                    || !bytes[i + 2].is_ascii_hexdigit()
                {
                    return false;
                }
                saw_percent = true;
                i += 3;
            }
            b if b.is_ascii_alphanumeric() || b"-._~".contains(&b) => i += 1,
            _ => return false,
        }
    }
    saw_percent
}

fn is_dot_or_dotdot_segment(segment: &str) -> bool {
    let lowered = segment.to_ascii_lowercase();
    let collapsed = lowered.replace("%2e", ".");
    collapsed == "." || collapsed == ".."
}

fn has_unsafe_path_chars(value: &str) -> bool {
    value.contains('\\') || value.chars().any(|c| c.is_control())
}

fn normalize_media_path(path: &str) -> Option<String> {
    let trimmed = path.trim();
    if trimmed.is_empty() || has_unsafe_path_chars(trimmed) {
        return None;
    }
    let (base, query) = match trimmed.split_once('?') {
        Some((b, q)) => (b, Some(q)),
        None => (trimmed, None),
    };
    if let Some(q) = query
        && (q.contains("..") || has_unsafe_path_chars(q))
    {
        return None;
    }
    let rest = base.strip_prefix("/v1/whatsapp/threads/")?;
    let (thread_id, msg_id) = rest.split_once("/media/")?;
    if thread_id.is_empty()
        || msg_id.is_empty()
        || thread_id.contains('/')
        || msg_id.contains('/')
        || is_dot_or_dotdot_segment(thread_id)
        || is_dot_or_dotdot_segment(msg_id)
    {
        return None;
    }
    let enc_thread = if is_strictly_percent_encoded(thread_id) {
        thread_id.to_owned()
    } else {
        encode(thread_id)
    };
    let enc_msg = if is_strictly_percent_encoded(msg_id) {
        msg_id.to_owned()
    } else {
        encode(msg_id)
    };
    let normalized = format!("/v1/whatsapp/threads/{enc_thread}/media/{enc_msg}");
    Some(match query {
        Some(q) => format!("{normalized}?{q}"),
        None => normalized,
    })
}

fn message_snippet(message: &WhatsAppMessage, language: Language) -> String {
    if message.is_revoked {
        return language.pick("Tin nhắn đã bị thu hồi", "This message was deleted").to_owned();
    }
    if !message.text.is_empty() {
        return message.text.clone();
    }
    if let Some(caption) = message.caption.as_deref().filter(|s| !s.is_empty()) {
        return caption.to_owned();
    }
    if let Some(loc) = &message.location {
        let label = loc.name.as_deref().or(loc.address.as_deref()).unwrap_or("Location");
        return language.pick(&format!("[Vị trí] {label}"), &format!("[Location] {label}")).to_owned();
    }
    if !message.contacts.is_empty() {
        let names = message
            .contacts
            .iter()
            .map(|c| if c.display_name.is_empty() { "Contact" } else { c.display_name.as_str() })
            .collect::<Vec<_>>()
            .join(", ");
        return language.pick(&format!("[Danh bạ] {names}"), &format!("[Contact] {names}")).to_owned();
    }
    if let Some(event) = &message.event {
        let name = if event.name.is_empty() { "Event" } else { event.name.as_str() };
        return language.pick(&format!("[Sự kiện] {name}"), &format!("[Event] {name}")).to_owned();
    }
    if let Some(poll) = &message.poll {
        return language
            .pick(&format!("[Bình chọn] {}", poll.question), &format!("[Poll] {}", poll.question))
            .to_owned();
    }
    if message.is_voice_note {
        return language.pick("[Tin nhắn thoại]", "[Voice message]").to_owned();
    }
    if message.is_video_note {
        return language.pick("[Tin nhắn video]", "[Video note]").to_owned();
    }
    match message.media_type.as_deref() {
        Some("image") => language.pick("[Ảnh]", "[Photo]").to_owned(),
        Some("video") => language.pick("[Video]", "[Video]").to_owned(),
        Some("audio") => language.pick("[Âm thanh]", "[Audio]").to_owned(),
        Some("sticker") => language.pick("[Nhãn dán]", "[Sticker]").to_owned(),
        Some("document") => language.pick("[Tệp]", "[File]").to_owned(),
        _ => String::new(),
    }
}

impl WhatsAppMessage {
    pub fn to_message(&self, previous_ms: Option<i64>, language: Language) -> Message {
        self.to_message_for(previous_ms, language, &[])
    }

    pub fn to_message_for(&self, previous_ms: Option<i64>, language: Language, self_ids: &[&str]) -> Message {
        let normalized = normalize_timestamp_ms(self.timestamp);
        let timestamp_ms = (normalized > 0).then_some(normalized);
        let time = timestamp_ms.map(|ms| message_time(ms, previous_ms, language)).unwrap_or_default();

        if self.is_revoked {
            return Message {
                id: self.id.clone(),
                sender_name: self.sender_name.clone(),
                sender_id: self.sender_id.clone(),
                sender_avatar_url: None,
                is_outgoing: self.is_outgoing,
                text: language.pick("Tin nhắn đã bị thu hồi", "This message was deleted").to_owned(),
                timestamp_text: time.time,
                timestamp_ms,
                section_timestamp: time.section,
                delivery_status: self.status.clone().filter(|s| !s.is_empty()),
                is_edited: self.is_edited,
                is_pinned: false,
                can_forward: false,
                ..Default::default()
            };
        }

        let mut attachments = Vec::new();
        if !self.view_once_unavailable
            && let Some(media_type) = self.media_type.as_deref().filter(|s| !s.is_empty())
        {
            let kind = match media_type {
                "document" => "file",
                other => other,
            };
            let title = self.file_name.clone().or_else(|| {
                if self.is_voice_note {
                    Some(language.pick("Tin nhắn thoại", "Voice message").to_owned())
                } else if self.is_video_note {
                    Some(language.pick("Tin nhắn video", "Video note").to_owned())
                } else {
                    None
                }
            });
            attachments.push(MessageAttachment {
                id: self.id.clone(),
                kind: kind.to_owned(),
                url: self.media_url.clone().unwrap_or_default(),
                title,
                mime_type: self.mime_type.clone(),
                file_size: self.media_size,
                duration_ms: self.media_duration.map(|secs| secs.saturating_mul(1000)),
                ..Default::default()
            });
        }

        if let Some(loc) = &self.location {
            let url = loc
                .url
                .clone()
                .filter(|u| !u.is_empty())
                .unwrap_or_else(|| format!("https://maps.google.com/?q={},{}", loc.latitude, loc.longitude));
            let title = loc.name.clone().filter(|s| !s.is_empty()).or_else(|| {
                Some(
                    language
                        .pick(
                            if loc.is_live { "Vị trí trực tiếp" } else { "Vị trí" },
                            if loc.is_live { "Live location" } else { "Location" },
                        )
                        .to_owned(),
                )
            });
            attachments.push(MessageAttachment {
                id: format!("{}:location", self.id),
                kind: "link".to_owned(),
                url,
                title,
                preview_description: loc.address.clone().filter(|s| !s.is_empty()),
                ..Default::default()
            });
        }

        let mut reactions: Vec<MessageReaction> = Vec::new();
        for reaction in &self.reactions {
            if let Some(existing) = reactions.iter_mut().find(|r| r.emoji == reaction.emoji) {
                existing.count += 1;
                if !reaction.sender_id.is_empty() && !existing.actor_ids.contains(&reaction.sender_id) {
                    existing.actor_ids.push(reaction.sender_id.clone());
                }
            } else {
                let actor_ids = if reaction.sender_id.is_empty() {
                    Vec::new()
                } else {
                    vec![reaction.sender_id.clone()]
                };
                reactions.push(MessageReaction {
                    emoji: reaction.emoji.clone(),
                    count: 1,
                    actor_ids,
                });
            }
        }

        let reply_to = self.reply_to_id.as_ref().filter(|id| !id.is_empty()).map(|target_id| ReplyPreview {
            sender_name: String::new(),
            target_id: Some(target_id.clone()),
            snippet: String::new(),
        });

        let poll = self.poll.as_ref().map(|p| PollContent {
            poll_id: 0,
            question: p.question.clone(),
            options: p
                .options
                .iter()
                .enumerate()
                .map(|(index, opt)| {
                    let voted = !self_ids.is_empty()
                        && opt
                            .voters
                            .iter()
                            .any(|voter| self_ids.iter().any(|me| same_whatsapp_id(voter, me)));
                    PollOptionContent {
                        option_id: index as i64,
                        text: opt.name.clone(),
                        vote_count: opt.votes,
                        voted,
                    }
                })
                .collect(),
        });

        let mut parts: Vec<String> = Vec::new();
        if !self.text.is_empty() {
            parts.push(self.text.clone());
        } else if let Some(caption) = self.caption.as_deref().filter(|s| !s.is_empty()) {
            parts.push(caption.to_owned());
        }
        if self.view_once_unavailable {
            parts.push(
                language
                    .pick("Tin nhắn xem một lần không còn khả dụng", "View-once message is no longer available")
                    .to_owned(),
            );
        } else if self.is_view_once && parts.is_empty() {
            parts.push(language.pick("[Xem một lần]", "[View once]").to_owned());
        }
        if let Some(loc) = &self.location {
            let mut loc_bits = Vec::new();
            if let Some(name) = loc.name.as_deref().filter(|s| !s.is_empty()) {
                loc_bits.push(name.to_owned());
            }
            if let Some(addr) = loc.address.as_deref().filter(|s| !s.is_empty()) {
                loc_bits.push(addr.to_owned());
            }
            if loc_bits.is_empty() {
                loc_bits.push(format!("{:.5}, {:.5}", loc.latitude, loc.longitude));
            }
            if let Some(comment) = loc.comment.as_deref().filter(|s| !s.is_empty()) {
                loc_bits.push(comment.to_owned());
            }
            let prefix = if loc.is_live {
                language.pick("[Vị trí trực tiếp]", "[Live location]")
            } else {
                language.pick("[Vị trí]", "[Location]")
            };
            parts.push(format!("{prefix} {}", loc_bits.join(" · ")));
        }
        if !self.contacts.is_empty() {
            let names = self
                .contacts
                .iter()
                .map(|c| {
                    let trimmed = c.display_name.trim();
                    if trimmed.is_empty() {
                        language.pick("Liên hệ", "Contact")
                    } else {
                        trimmed
                    }
                })
                .collect::<Vec<_>>()
                .join(", ");
            parts.push(format!("{} {names}", language.pick("[Danh bạ]", "[Contact]")));
        }
        if let Some(event) = &self.event {
            let mut ev_bits = Vec::new();
            let title = if event.name.trim().is_empty() {
                language.pick("Sự kiện", "Event")
            } else {
                event.name.trim()
            };
            ev_bits.push(title.to_owned());
            if event.is_canceled {
                ev_bits.push(language.pick("(Đã hủy)", "(Canceled)").to_owned());
            }
            if let Some(desc) = event.description.as_deref().filter(|s| !s.trim().is_empty()) {
                ev_bits.push(desc.trim().to_owned());
            }
            if let Some(link) = event.join_link.as_deref().filter(|s| !s.trim().is_empty()) {
                ev_bits.push(link.trim().to_owned());
            }
            parts.push(format!("{} {}", language.pick("[Sự kiện]", "[Event]"), ev_bits.join(" · ")));
        }
        let body = parts.join("\n");

        let mut tags = Vec::new();
        if self.is_starred {
            tags.push("starred");
        }
        if self.is_kept {
            tags.push("kept");
        }
        if self.is_view_once {
            tags.push("view_once");
        }
        if self.is_voice_note {
            tags.push("voice_note");
        }
        if self.is_video_note {
            tags.push("video_note");
        }
        let data_source = (!tags.is_empty()).then(|| format!("whatsapp:{}", tags.join(",")));

        Message {
            id: self.id.clone(),
            sender_name: self.sender_name.clone(),
            sender_id: self.sender_id.clone(),
            sender_avatar_url: None,
            is_outgoing: self.is_outgoing,
            text: crate::model::trim_trailing_empty_lines(&body),
            timestamp_text: time.time,
            timestamp_ms,
            section_timestamp: time.section,
            attachments,
            reactions,
            reply_to,
            delivery_status: self.status.clone().filter(|s| !s.is_empty()),
            data_source,
            is_edited: self.is_edited,
            is_pinned: false,
            can_forward: !self.is_view_once,
            poll,
            ..Default::default()
        }
    }
}

/// Answer of `GET /v1/whatsapp/threads/{id}/messages`.
#[derive(Clone, Debug, Default, PartialEq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WhatsAppMessagePage {
    #[serde(default, deserialize_with = "null_default")]
    pub messages: Vec<WhatsAppMessage>,
    #[serde(default)]
    pub has_more: bool,
    #[serde(default)]
    pub revision: i64,
}

impl WhatsAppMessagePage {
    pub fn to_messages(&self, language: Language) -> Vec<Message> {
        self.to_messages_for(language, &[])
    }

    pub fn to_messages_for(&self, language: Language, self_ids: &[&str]) -> Vec<Message> {
        let mut previous_ms = None;
        let by_id: BTreeMap<&str, &WhatsAppMessage> =
            self.messages.iter().map(|m| (m.id.as_str(), m)).collect();
        self.messages
            .iter()
            .map(|item| {
                let mut message = item.to_message_for(previous_ms, language, self_ids);
                if let Some(reply) = message.reply_to.as_mut()
                    && let Some(target_id) = reply.target_id.as_deref()
                    && let Some(target) = by_id.get(target_id)
                {
                    if reply.sender_name.is_empty() {
                        reply.sender_name = target.sender_name.clone();
                    }
                    if reply.snippet.is_empty() {
                        reply.snippet = message_snippet(target, language);
                    }
                }
                if message.timestamp_ms.is_some() {
                    previous_ms = message.timestamp_ms;
                }
                message
            })
            .collect()
    }
}

/// Body of `POST /v1/whatsapp/threads/{id}/send`.
#[derive(Clone, Debug, Default, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct WhatsAppSendRequest {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub text: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub reply_to_id: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub mentions: Option<Vec<String>>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub view_once: Option<bool>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub ephemeral_seconds: Option<i64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub media_type: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub media_base64: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub mime_type: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub file_name: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub caption: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub is_voice_note: Option<bool>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub is_video_note: Option<bool>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub location: Option<WhatsAppLocation>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub contacts: Option<Vec<WhatsAppContactCard>>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub event: Option<WhatsAppEvent>,
}

/// Body of `POST /v1/whatsapp/history/request`.
#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct WhatsAppHistoryRequest {
    pub thread_id: ThreadId,
    pub oldest_message_id: String,
    pub oldest_message_timestamp: i64,
    pub from_me: bool,
    pub count: i64,
}

/// Answer of `POST /v1/whatsapp/threads/{id}/messages/{msgId}/view-once/reveal`.
#[derive(Clone, Debug, Default, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WhatsAppViewOnceReveal {
    #[serde(default)]
    pub revealed: bool,
    #[serde(default)]
    pub media_url: Option<String>,
    #[serde(default)]
    pub unavailable: bool,
}

/// Body of `POST /v1/whatsapp/threads/{id}/polls`.
#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct WhatsAppPollRequest {
    pub question: String,
    pub options: Vec<String>,
    #[serde(default)]
    pub selectable_count: i64,
}

// ---------------------------------------------------------------------------------------------
// Members, groups, communities, newsletters and status

/// Group/chat participant matching Go `whatsapp.Member`.
#[derive(Clone, Debug, Default, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WhatsAppMember {
    pub id: String,
    #[serde(default)]
    pub lid: Option<String>,
    #[serde(default)]
    pub phone: Option<String>,
    #[serde(default)]
    pub display_name: String,
    #[serde(default)]
    pub is_admin: bool,
    #[serde(default)]
    pub is_super_admin: bool,
    #[serde(default)]
    pub avatar_url: Option<String>,
}

/// Profile info matching Go `whatsapp.ProfileInfo`.
#[derive(Clone, Debug, Default, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WhatsAppProfile {
    #[serde(default)]
    pub id: String,
    #[serde(default)]
    pub lid: Option<String>,
    #[serde(default)]
    pub phone: Option<String>,
    #[serde(default)]
    pub display_name: String,
    #[serde(default)]
    pub push_name: Option<String>,
    #[serde(default)]
    pub business_name: Option<String>,
    #[serde(default)]
    pub about: Option<String>,
    #[serde(default)]
    pub avatar_url: Option<String>,
    #[serde(default)]
    pub is_group: bool,
    #[serde(default)]
    pub topic: Option<String>,
    #[serde(default)]
    pub member_count: Option<i64>,
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WhatsAppGroupSettings {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub announce: Option<bool>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub locked: Option<bool>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub join_approval: Option<bool>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub member_add_mode: Option<String>,
}

/// Group invite link matching Go `whatsapp.InviteLinkResponse`.
#[derive(Clone, Debug, Default, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WhatsAppInviteLink {
    #[serde(default)]
    pub invite_link: String,
}

/// Pending group join request matching Go `whatsapp.GroupJoinRequestItem`.
#[derive(Clone, Debug, Default, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WhatsAppJoinRequest {
    #[serde(default)]
    pub jid: String,
    #[serde(default)]
    pub requested_at: i64,
}

/// Community parent group matching Go `whatsapp.Community`.
#[derive(Clone, Debug, Default, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WhatsAppCommunity {
    pub id: String,
    #[serde(default)]
    pub name: String,
    #[serde(default)]
    pub topic: Option<String>,
    #[serde(default)]
    pub subgroup_count: i64,
    #[serde(default)]
    pub member_count: i64,
}

/// Linked subgroup inside a Community matching Go `whatsapp.CommunitySubgroup`.
#[derive(Clone, Debug, Default, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WhatsAppCommunitySubgroup {
    pub id: String,
    #[serde(default)]
    pub name: String,
    #[serde(default)]
    pub is_default_sub_group: bool,
}

/// Newsletter / channel matching Go `whatsapp.Newsletter`.
#[derive(Clone, Debug, Default, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WhatsAppNewsletter {
    pub id: String,
    #[serde(default)]
    pub name: String,
    #[serde(default)]
    pub description: Option<String>,
    #[serde(default)]
    pub invite_code: Option<String>,
    #[serde(default)]
    pub subscriber_count: i64,
    #[serde(default)]
    pub verification_state: Option<String>,
    #[serde(default)]
    pub role: Option<String>,
    #[serde(default)]
    pub muted: bool,
    #[serde(default)]
    pub picture_url: Option<String>,
}

/// Status / story item matching Go `whatsapp.StatusUpdate`.
#[derive(Clone, Debug, Default, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WhatsAppStatusUpdate {
    pub id: String,
    #[serde(default)]
    pub sender_id: String,
    #[serde(default)]
    pub sender_name: Option<String>,
    #[serde(default)]
    pub text: Option<String>,
    #[serde(default)]
    pub background_hex: Option<String>,
    #[serde(default)]
    pub media_type: Option<String>,
    #[serde(default)]
    pub mime_type: Option<String>,
    #[serde(default)]
    pub timestamp: i64,
    #[serde(default)]
    pub expires_at: i64,
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct WhatsAppPostStatusRequest {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub text: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub background_hex: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub media_base64: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub mime_type: Option<String>,
}

// ---------------------------------------------------------------------------------------------
// Privacy, blocklist, lookup and identity

/// All 10 privacy keys matching Go `whatsapp.PrivacySettings`.
#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WhatsAppPrivacySettings {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub group_add: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub last_seen: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub status: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub profile: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub read_receipts: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub online: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub call_add: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub messages: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub defense: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub stickers: Option<String>,
}

/// Answer of `POST /v1/whatsapp/check-numbers` entry matching Go `whatsapp.NumberCheckResult`.
#[derive(Clone, Debug, Default, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WhatsAppNumberCheck {
    #[serde(default)]
    pub query: String,
    #[serde(default)]
    pub jid: Option<String>,
    #[serde(default)]
    pub is_in: bool,
    #[serde(default)]
    pub phone_number: Option<String>,
}

/// Answer of `GET /v1/whatsapp/identity/resolve` matching Go `whatsapp.IdentityResolveResponse`.
#[derive(Clone, Debug, Default, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WhatsAppIdentity {
    #[serde(default)]
    pub input: String,
    #[serde(default)]
    pub jid: String,
    #[serde(default)]
    pub lid: Option<String>,
    #[serde(default)]
    pub phone: Option<String>,
}

/// Linked companion device matching Go `whatsapp.LinkedDevice`.
#[derive(Clone, Debug, Default, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WhatsAppDevice {
    #[serde(default)]
    pub jid: String,
    #[serde(default)]
    pub device_id: u16,
    #[serde(default)]
    pub user: String,
    #[serde(default)]
    pub server: String,
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WhatsAppDisappearingSetting {
    pub seconds: i64,
}

// ---------------------------------------------------------------------------------------------
// HTTP client

/// Typed client for `/v1/whatsapp/*` endpoints.
#[derive(Clone, Debug)]
pub struct WhatsAppApi {
    client: BackendClient,
}

impl WhatsAppApi {
    pub fn new(client: BackendClient) -> Self {
        Self { client }
    }

    // -----------------------------------------------------------------
    // Public auth endpoints

    pub async fn status(&self) -> Result<WhatsAppStatus, BackendError> {
        self.client.get("/v1/whatsapp/status").await
    }

    pub async fn auth_qr_start(&self) -> Result<WhatsAppQrStart, BackendError> {
        self.client.send("POST", "/v1/whatsapp/auth/qr/start", &Empty {}).await
    }

    pub async fn auth_qr_poll(&self) -> Result<WhatsAppStatus, BackendError> {
        self.client.send("POST", "/v1/whatsapp/auth/qr/poll", &Empty {}).await
    }

    pub async fn auth_pair_phone(
        &self,
        phone: &str,
        show_push_notification: Option<bool>,
    ) -> Result<WhatsAppPairPhone, BackendError> {
        let mut body = json!({ "phone": phone });
        if let Some(show) = show_push_notification {
            body["showPushNotification"] = json!(show);
        }
        self.client.send("POST", "/v1/whatsapp/auth/pair-phone", &body).await
    }

    pub async fn auth_cancel(&self) -> Result<(), BackendError> {
        self.client.command("POST", "/v1/whatsapp/auth/cancel", &Empty {}).await
    }

    // -----------------------------------------------------------------
    // Session, inbox and search

    pub async fn logout(&self) -> Result<(), BackendError> {
        self.client.command("POST", "/v1/logout", &Empty {}).await
    }

    pub async fn revision(&self) -> Result<i64, BackendError> {
        let res: WhatsAppRevision = self.client.get("/v1/whatsapp/revision").await?;
        Ok(res.revision)
    }

    pub async fn inbox(
        &self,
        filter: Option<&str>,
        label_id: Option<&str>,
        limit: Option<i64>,
        cursor: Option<&str>,
    ) -> Result<WhatsAppInboxPage, BackendError> {
        let mut query = Vec::new();
        if let Some(f) = filter.filter(|s| !s.is_empty()) {
            query.push(format!("filter={}", encode(f)));
        }
        if let Some(id) = label_id.filter(|s| !s.is_empty()) {
            query.push(format!("labelId={}", encode(id)));
        }
        if let Some(lim) = limit {
            query.push(format!("limit={lim}"));
        }
        if let Some(c) = cursor.filter(|s| !s.is_empty()) {
            query.push(format!("cursor={}", encode(c)));
        }
        let path = if query.is_empty() {
            "/v1/whatsapp/inbox".to_owned()
        } else {
            format!("/v1/whatsapp/inbox?{}", query.join("&"))
        };
        self.client.get(path).await
    }

    pub async fn search(&self, query: &str, limit: Option<i64>) -> Result<WhatsAppSearchResult, BackendError> {
        let mut params = vec![format!("q={}", encode(query))];
        if let Some(lim) = limit {
            params.push(format!("limit={lim}"));
        }
        self.client.get(format!("/v1/whatsapp/search?{}", params.join("&"))).await
    }

    pub async fn sync_status(&self) -> Result<WhatsAppSyncStatus, BackendError> {
        self.client.get("/v1/whatsapp/sync-status").await
    }

    pub async fn request_history(&self, request: &WhatsAppHistoryRequest) -> Result<(), BackendError> {
        self.client.command("POST", "/v1/whatsapp/history/request", request).await
    }

    // -----------------------------------------------------------------
    // Messages

    pub async fn messages(
        &self,
        thread_id: &str,
        limit: Option<i64>,
        before_id: Option<&str>,
        before_ts: Option<i64>,
        after_id: Option<&str>,
    ) -> Result<WhatsAppMessagePage, BackendError> {
        let mut params = Vec::new();
        if let Some(lim) = limit {
            params.push(format!("limit={lim}"));
        }
        if let Some(id) = before_id.filter(|s| !s.is_empty()) {
            params.push(format!("beforeId={}", encode(id)));
        }
        if let Some(ts) = before_ts {
            params.push(format!("beforeTs={ts}"));
        }
        if let Some(id) = after_id.filter(|s| !s.is_empty()) {
            params.push(format!("afterId={}", encode(id)));
        }
        let suffix = if params.is_empty() {
            "messages".to_owned()
        } else {
            format!("messages?{}", params.join("&"))
        };
        self.client.get(thread_path(thread_id, &suffix)).await
    }

    pub async fn send(
        &self,
        thread_id: &str,
        request: &WhatsAppSendRequest,
    ) -> Result<WhatsAppMessage, BackendError> {
        self.client.send("POST", thread_path(thread_id, "send"), request).await
    }

    pub async fn edit_message(
        &self,
        thread_id: &str,
        message_id: &str,
        text: &str,
    ) -> Result<WhatsAppMessage, BackendError> {
        self.client
            .send(
                "POST",
                thread_path(thread_id, &format!("messages/{}/edit", encode(message_id))),
                &json!({ "text": text }),
            )
            .await
    }

    pub async fn delete_message(
        &self,
        thread_id: &str,
        message_id: &str,
        for_everyone: bool,
    ) -> Result<(), BackendError> {
        let path = thread_path(
            thread_id,
            &format!("messages/{}?forEveryone={for_everyone}", encode(message_id)),
        );
        self.client.run(move || Ok(("DELETE", path, None))).await.map(|_| ())
    }

    pub async fn react(
        &self,
        thread_id: &str,
        message_id: &str,
        emoji: &str,
    ) -> Result<(), BackendError> {
        self.client
            .command(
                "POST",
                thread_path(thread_id, &format!("messages/{}/react", encode(message_id))),
                &json!({ "emoji": emoji }),
            )
            .await
    }

    pub async fn star(&self, thread_id: &str, message_id: &str, starred: bool) -> Result<(), BackendError> {
        self.client
            .command(
                "POST",
                thread_path(thread_id, &format!("messages/{}/star", encode(message_id))),
                &json!({ "starred": starred }),
            )
            .await
    }

    pub async fn keep(&self, thread_id: &str, message_id: &str, keep: bool) -> Result<(), BackendError> {
        self.client
            .command(
                "POST",
                thread_path(thread_id, &format!("messages/{}/keep", encode(message_id))),
                &json!({ "keep": keep }),
            )
            .await
    }

    pub async fn reveal_view_once(
        &self,
        thread_id: &str,
        message_id: &str,
    ) -> Result<WhatsAppViewOnceReveal, BackendError> {
        self.client
            .send(
                "POST",
                thread_path(thread_id, &format!("messages/{}/view-once/reveal", encode(message_id))),
                &Empty {},
            )
            .await
    }

    pub async fn receipts(
        &self,
        thread_id: &str,
        message_id: &str,
    ) -> Result<Vec<WhatsAppReceipt>, BackendError> {
        #[derive(Deserialize)]
        struct Wrapper {
            #[serde(default, deserialize_with = "null_default")]
            receipts: Vec<WhatsAppReceipt>,
        }
        let res: Wrapper = self
            .client
            .get(thread_path(thread_id, &format!("messages/{}/receipts", encode(message_id))))
            .await?;
        Ok(res.receipts)
    }

    pub async fn forward(
        &self,
        thread_id: &str,
        from_thread_id: &str,
        message_ids: &[String],
    ) -> Result<(), BackendError> {
        self.client
            .command(
                "POST",
                thread_path(thread_id, "forward"),
                &json!({
                    "fromThreadId": from_thread_id,
                    "messageIds": message_ids,
                }),
            )
            .await
    }

    pub async fn mark_read(
        &self,
        thread_id: &str,
        message_ids: Option<&[String]>,
        played: Option<bool>,
    ) -> Result<(), BackendError> {
        let mut body = json!({});
        if let Some(ids) = message_ids {
            body["messageIds"] = json!(ids);
        }
        if let Some(played) = played {
            body["played"] = json!(played);
        }
        self.client.command("POST", thread_path(thread_id, "read"), &body).await
    }

    pub async fn typing(&self, thread_id: &str, typing: bool, media: Option<&str>) -> Result<(), BackendError> {
        let mut body = json!({ "typing": typing });
        if let Some(m) = media.filter(|s| !s.is_empty()) {
            body["media"] = json!(m);
        }
        self.client.command("POST", thread_path(thread_id, "typing"), &body).await
    }

    pub async fn media(&self, thread_id: &str, message_id: &str) -> Result<Vec<u8>, BackendError> {
        self.client.bytes(thread_path(thread_id, &format!("media/{}", encode(message_id)))).await
    }

    pub async fn media_url(&self, path: &str) -> Result<Vec<u8>, BackendError> {
        let normalized = normalize_media_path(path).ok_or(BackendError::InvalidRequest("unsupported media URL"))?;
        self.client.bytes(normalized).await
    }

    // -----------------------------------------------------------------
    // Thread management

    pub async fn mute(
        &self,
        thread_id: &str,
        muted: bool,
        duration_seconds: Option<i64>,
    ) -> Result<(), BackendError> {
        let mut body = json!({ "muted": muted });
        if let Some(seconds) = duration_seconds {
            body["durationSeconds"] = json!(seconds);
        }
        self.client.command("POST", thread_path(thread_id, "mute"), &body).await
    }

    pub async fn pin_thread(&self, thread_id: &str, pinned: bool) -> Result<(), BackendError> {
        self.client.command("POST", thread_path(thread_id, "pin"), &json!({ "pinned": pinned })).await
    }

    pub async fn archive(&self, thread_id: &str, archived: bool) -> Result<(), BackendError> {
        self.client.command("POST", thread_path(thread_id, "archive"), &json!({ "archived": archived })).await
    }

    pub async fn mark_unread(&self, thread_id: &str, unread: bool) -> Result<(), BackendError> {
        self.client.command("POST", thread_path(thread_id, "unread"), &json!({ "unread": unread })).await
    }

    pub async fn delete_thread(&self, thread_id: &str) -> Result<(), BackendError> {
        self.client.command("POST", thread_path(thread_id, "delete"), &Empty {}).await
    }

    pub async fn label_thread(
        &self,
        thread_id: &str,
        label_id: &str,
        labeled: bool,
    ) -> Result<(), BackendError> {
        self.client
            .command(
                "POST",
                thread_path(thread_id, "label"),
                &json!({ "labelId": label_id, "labeled": labeled }),
            )
            .await
    }

    pub async fn members(&self, thread_id: &str) -> Result<Vec<WhatsAppMember>, BackendError> {
        #[derive(Deserialize)]
        struct Wrapper {
            #[serde(default, deserialize_with = "null_default")]
            members: Vec<WhatsAppMember>,
        }
        let res: Wrapper = self.client.get(thread_path(thread_id, "members")).await?;
        Ok(res.members)
    }

    pub async fn profile(&self, thread_id: &str) -> Result<WhatsAppProfile, BackendError> {
        self.client.get(thread_path(thread_id, "profile")).await
    }

    // -----------------------------------------------------------------
    // Disappearing messages, starred and polls

    pub async fn set_disappearing(&self, thread_id: &str, seconds: i64) -> Result<(), BackendError> {
        self.client
            .command("PUT", thread_path(thread_id, "disappearing"), &WhatsAppDisappearingSetting { seconds })
            .await
    }

    pub async fn default_disappearing(&self) -> Result<i64, BackendError> {
        let res: WhatsAppDisappearingSetting = self.client.get("/v1/whatsapp/settings/disappearing").await?;
        Ok(res.seconds)
    }

    pub async fn set_default_disappearing(&self, seconds: i64) -> Result<(), BackendError> {
        self.client
            .command("PUT", "/v1/whatsapp/settings/disappearing", &WhatsAppDisappearingSetting { seconds })
            .await
    }

    pub async fn starred_messages(&self, limit: Option<i64>) -> Result<Vec<WhatsAppMessage>, BackendError> {
        #[derive(Deserialize)]
        struct Wrapper {
            #[serde(default, deserialize_with = "null_default")]
            messages: Vec<WhatsAppMessage>,
        }
        let path = match limit {
            Some(lim) => format!("/v1/whatsapp/starred?limit={lim}"),
            None => "/v1/whatsapp/starred".to_owned(),
        };
        let res: Wrapper = self.client.get(path).await?;
        Ok(res.messages)
    }

    pub async fn create_poll(
        &self,
        thread_id: &str,
        request: &WhatsAppPollRequest,
    ) -> Result<WhatsAppMessage, BackendError> {
        self.client.send("POST", thread_path(thread_id, "polls"), request).await
    }

    pub async fn vote_poll(
        &self,
        thread_id: &str,
        message_id: &str,
        selected_options: &[String],
    ) -> Result<(), BackendError> {
        self.client
            .command(
                "POST",
                thread_path(thread_id, &format!("messages/{}/poll-vote", encode(message_id))),
                &json!({ "selectedOptions": selected_options }),
            )
            .await
    }

    // -----------------------------------------------------------------
    // Group admin and safety controls

    pub async fn create_group(
        &self,
        name: &str,
        participants: &[String],
    ) -> Result<WhatsAppThread, BackendError> {
        self.client
            .send("POST", "/v1/whatsapp/groups", &json!({ "name": name, "participants": participants }))
            .await
    }

    pub async fn set_group_topic(&self, group_id: &str, topic: &str) -> Result<(), BackendError> {
        self.client.command("PUT", group_path(group_id, "topic"), &json!({ "topic": topic })).await
    }

    pub async fn update_group_settings(
        &self,
        group_id: &str,
        settings: &WhatsAppGroupSettings,
    ) -> Result<(), BackendError> {
        self.client.command("PUT", group_path(group_id, "settings"), settings).await
    }

    pub async fn group_invite_link(&self, group_id: &str) -> Result<WhatsAppInviteLink, BackendError> {
        self.client.get(group_path(group_id, "invite-link")).await
    }

    pub async fn revoke_group_invite_link(&self, group_id: &str) -> Result<WhatsAppInviteLink, BackendError> {
        self.client.send("POST", group_path(group_id, "invite-link/revoke"), &Empty {}).await
    }

    pub async fn join_group(&self, invite_link_or_code: &str) -> Result<WhatsAppThread, BackendError> {
        self.client
            .send("POST", "/v1/whatsapp/groups/join", &json!({ "inviteLinkOrCode": invite_link_or_code }))
            .await
    }

    pub async fn group_requests(&self, group_id: &str) -> Result<Vec<WhatsAppJoinRequest>, BackendError> {
        #[derive(Deserialize)]
        struct Wrapper {
            #[serde(default, deserialize_with = "null_default")]
            requests: Vec<WhatsAppJoinRequest>,
        }
        let res: Wrapper = self.client.get(group_path(group_id, "requests")).await?;
        Ok(res.requests)
    }

    pub async fn decide_group_requests(
        &self,
        group_id: &str,
        participants: &[String],
        action: &str,
    ) -> Result<(), BackendError> {
        self.client
            .command(
                "POST",
                group_path(group_id, "requests/decision"),
                &json!({ "participants": participants, "action": action }),
            )
            .await
    }

    pub async fn update_group_participants(
        &self,
        group_id: &str,
        participants: &[String],
        action: &str,
    ) -> Result<(), BackendError> {
        self.client
            .command(
                "POST",
                group_path(group_id, "participants"),
                &json!({ "participants": participants, "action": action }),
            )
            .await
    }

    pub async fn leave_group(&self, group_id: &str) -> Result<(), BackendError> {
        self.client.command("POST", group_path(group_id, "leave"), &Empty {}).await
    }

    // -----------------------------------------------------------------
    // Communities, newsletters, status updates and broadcasts

    pub async fn communities(&self) -> Result<Vec<WhatsAppCommunity>, BackendError> {
        #[derive(Deserialize)]
        struct Wrapper {
            #[serde(default, deserialize_with = "null_default")]
            communities: Vec<WhatsAppCommunity>,
        }
        let res: Wrapper = self.client.get("/v1/whatsapp/communities").await?;
        Ok(res.communities)
    }

    pub async fn community_subgroups(
        &self,
        community_id: &str,
    ) -> Result<Vec<WhatsAppCommunitySubgroup>, BackendError> {
        #[derive(Deserialize)]
        struct Wrapper {
            #[serde(default, deserialize_with = "null_default")]
            subgroups: Vec<WhatsAppCommunitySubgroup>,
        }
        let res: Wrapper =
            self.client.get(format!("/v1/whatsapp/communities/{}/subgroups", encode(community_id))).await?;
        Ok(res.subgroups)
    }

    pub async fn newsletters(&self) -> Result<Vec<WhatsAppNewsletter>, BackendError> {
        #[derive(Deserialize)]
        struct Wrapper {
            #[serde(default, deserialize_with = "null_default")]
            newsletters: Vec<WhatsAppNewsletter>,
        }
        let res: Wrapper = self.client.get("/v1/whatsapp/newsletters").await?;
        Ok(res.newsletters)
    }

    pub async fn follow_newsletter(&self, newsletter_id: &str) -> Result<(), BackendError> {
        self.client.command("POST", newsletter_path(newsletter_id, "follow"), &Empty {}).await
    }

    pub async fn unfollow_newsletter(&self, newsletter_id: &str) -> Result<(), BackendError> {
        self.client.command("POST", newsletter_path(newsletter_id, "unfollow"), &Empty {}).await
    }

    pub async fn mute_newsletter(&self, newsletter_id: &str, muted: bool) -> Result<(), BackendError> {
        self.client.command("POST", newsletter_path(newsletter_id, "mute"), &json!({ "muted": muted })).await
    }

    pub async fn newsletter_messages(
        &self,
        newsletter_id: &str,
        limit: Option<i64>,
        before_server_id: Option<&str>,
    ) -> Result<WhatsAppMessagePage, BackendError> {
        let mut params = Vec::new();
        if let Some(lim) = limit {
            params.push(format!("limit={lim}"));
        }
        if let Some(id) = before_server_id.filter(|s| !s.is_empty()) {
            params.push(format!("beforeServerId={}", encode(id)));
        }
        let suffix = if params.is_empty() {
            "messages".to_owned()
        } else {
            format!("messages?{}", params.join("&"))
        };
        self.client.get(newsletter_path(newsletter_id, &suffix)).await
    }

    pub async fn react_newsletter_message(
        &self,
        newsletter_id: &str,
        message_id: &str,
        emoji: &str,
        server_id: i64,
    ) -> Result<(), BackendError> {
        self.client
            .command(
                "POST",
                newsletter_path(newsletter_id, &format!("messages/{}/react", encode(message_id))),
                &json!({ "emoji": emoji, "serverId": server_id }),
            )
            .await
    }

    pub async fn status_updates(&self) -> Result<Vec<WhatsAppStatusUpdate>, BackendError> {
        #[derive(Deserialize)]
        struct Wrapper {
            #[serde(default, deserialize_with = "null_default")]
            updates: Vec<WhatsAppStatusUpdate>,
        }
        let res: Wrapper = self.client.get("/v1/whatsapp/status-updates").await?;
        Ok(res.updates)
    }

    pub async fn post_status_update(
        &self,
        request: &WhatsAppPostStatusRequest,
    ) -> Result<WhatsAppStatusUpdate, BackendError> {
        self.client.send("POST", "/v1/whatsapp/status-updates", request).await
    }

    pub async fn broadcasts(&self) -> Result<Vec<WhatsAppThread>, BackendError> {
        #[derive(Deserialize)]
        struct Wrapper {
            #[serde(default, deserialize_with = "null_default")]
            broadcasts: Vec<WhatsAppThread>,
        }
        let res: Wrapper = self.client.get("/v1/whatsapp/broadcasts").await?;
        Ok(res.broadcasts)
    }

    // -----------------------------------------------------------------
    // Privacy, blocklist, presence, lookup, identity and labels

    pub async fn privacy(&self) -> Result<WhatsAppPrivacySettings, BackendError> {
        self.client.get("/v1/whatsapp/privacy").await
    }

    pub async fn update_privacy(&self, settings: &WhatsAppPrivacySettings) -> Result<(), BackendError> {
        self.client.command("PUT", "/v1/whatsapp/privacy", settings).await
    }

    pub async fn blocklist(&self) -> Result<Vec<String>, BackendError> {
        #[derive(Deserialize)]
        struct Wrapper {
            #[serde(default, deserialize_with = "null_default")]
            jids: Vec<String>,
        }
        let res: Wrapper = self.client.get("/v1/whatsapp/blocklist").await?;
        Ok(res.jids)
    }

    pub async fn update_blocklist(&self, jid: &str, action: &str) -> Result<(), BackendError> {
        self.client
            .command("POST", "/v1/whatsapp/blocklist", &json!({ "jid": jid, "action": action }))
            .await
    }

    pub async fn set_presence(&self, available: bool) -> Result<(), BackendError> {
        self.client.command("POST", "/v1/whatsapp/presence", &json!({ "available": available })).await
    }

    pub async fn subscribe_presence(&self, jid: &str) -> Result<(), BackendError> {
        self.client.command("POST", "/v1/whatsapp/presence/subscribe", &json!({ "jid": jid })).await
    }

    pub async fn check_numbers(&self, phones: &[String]) -> Result<Vec<WhatsAppNumberCheck>, BackendError> {
        #[derive(Deserialize)]
        struct Wrapper {
            #[serde(default, deserialize_with = "null_default")]
            results: Vec<WhatsAppNumberCheck>,
        }
        let res: Wrapper = self.client.send("POST", "/v1/whatsapp/check-numbers", &json!({ "phones": phones })).await?;
        Ok(res.results)
    }

    pub async fn resolve_identity(&self, jid: &str) -> Result<WhatsAppIdentity, BackendError> {
        self.client.get(format!("/v1/whatsapp/identity/resolve?jid={}", encode(jid))).await
    }

    pub async fn identity_devices(&self) -> Result<Vec<WhatsAppDevice>, BackendError> {
        #[derive(Deserialize)]
        struct Wrapper {
            #[serde(default, deserialize_with = "null_default")]
            devices: Vec<WhatsAppDevice>,
        }
        let res: Wrapper = self.client.get("/v1/whatsapp/identity/devices").await?;
        Ok(res.devices)
    }

    pub async fn labels(&self) -> Result<Vec<WhatsAppLabel>, BackendError> {
        #[derive(Deserialize)]
        struct Wrapper {
            #[serde(default, deserialize_with = "null_default")]
            labels: Vec<WhatsAppLabel>,
        }
        let res: Wrapper = self.client.get("/v1/whatsapp/labels").await?;
        Ok(res.labels)
    }
}

#[cfg(test)]
mod tests {
    use super::super::testing::{client, wait};
    use super::*;

    #[test]
    fn decodes_status_pair_phone_and_inbox() {
        let status_json = r#"{
            "authenticated": true,
            "connected": true,
            "connectionState": "ready",
            "accountId": "15551234567@s.whatsapp.net",
            "jid": "15551234567@s.whatsapp.net",
            "lid": "12345@lid",
            "phone": "+15551234567",
            "displayName": "Alice",
            "pushName": "Ali",
            "authStep": "syncing",
            "historySync": {
                "phase": "recent",
                "progress": 0.5,
                "syncedChats": 12,
                "syncedMessages": 340
            },
            "revision": 9
        }"#;
        let pair_json = r#"{
            "pairCode": "ABCD-EFGH",
            "expiresAt": 1700000300,
            "status": "awaiting_pair_code"
        }"#;
        let inbox_json = r#"{
            "threads": [{
                "id": "120363000@g.us",
                "title": "Product Team",
                "type": "group",
                "isAnnounce": true,
                "unreadCount": 2,
                "lastMessagePreview": "Ship it",
                "lastMessageTimestamp": 1700000000,
                "ephemeralSeconds": 604800,
                "linkedParentId": "120363999@g.us",
                "labelIds": ["lbl1"]
            }],
            "labels": [{"id": "lbl1", "name": "Work", "color": 3, "orderIndex": 1}],
            "hasMore": true,
            "nextCursor": "cur-2",
            "revision": 9
        }"#;
        let (client, server) = client(&[status_json, pair_json, inbox_json]);
        let api = WhatsAppApi::new(client);

        let status = wait(api.status()).unwrap();
        assert!(status.authenticated && status.connected);
        assert_eq!(status.auth_step, "syncing");
        let sync = status.history_sync.as_ref().unwrap();
        assert_eq!((sync.phase.as_str(), sync.synced_chats, sync.synced_messages), ("recent", 12, 340));
        assert_eq!(server.next(), ("GET /v1/whatsapp/status".into(), String::new()));

        let pair = wait(api.auth_pair_phone("+15551234567", Some(true))).unwrap();
        assert_eq!(pair.pair_code, "ABCD-EFGH");
        let (line, body) = server.next();
        assert_eq!(line, "POST /v1/whatsapp/auth/pair-phone");
        let parsed: serde_json::Value = serde_json::from_str(&body).unwrap();
        assert_eq!(parsed["phone"], "+15551234567");
        assert_eq!(parsed["showPushNotification"], true);

        let inbox = wait(api.inbox(Some("communities"), Some("lbl1"), Some(25), Some("cur-1"))).unwrap();
        assert_eq!(inbox.threads.len(), 1);
        assert!(inbox.threads[0].is_group() && inbox.threads[0].is_announce);
        assert_eq!(inbox.threads[0].ephemeral_seconds, Some(604800));
        assert_eq!(inbox.threads[0].linked_parent_id.as_deref(), Some("120363999@g.us"));
        assert_eq!(inbox.labels[0].color, Some(3));
        assert!(inbox.has_more);
        assert_eq!(inbox.next_cursor.as_deref(), Some("cur-2"));
        assert_eq!(
            server.next(),
            ("GET /v1/whatsapp/inbox?filter=communities&labelId=lbl1&limit=25&cursor=cur-1".into(), String::new())
        );

        let conv = inbox.threads[0].to_conversation(Language::En);
        assert_eq!(conv.unread_count, 2);
        assert_eq!(conv.last_activity_timestamp_ms, Some(1_700_000_000_000));
        assert_eq!(conv.mute_expire_time_ms, None);
    }

    #[test]
    fn maps_rich_revoked_document_poll_votes_and_replies() {
        let page = WhatsAppMessagePage {
            messages: vec![
                WhatsAppMessage {
                    id: "m1".into(),
                    sender_id: Some("alice@s.whatsapp.net".into()),
                    sender_name: "Alice".into(),
                    timestamp: 1_700_000_000,
                    text: "Original".into(),
                    media_type: Some("document".into()),
                    file_name: Some("spec.pdf".into()),
                    is_kept: true,
                    is_starred: true,
                    is_voice_note: true,
                    poll: Some(WhatsAppPoll {
                        question: "Lunch?".into(),
                        selectable_count: 1,
                        options: vec![
                            WhatsAppPollOption {
                                name: "Pho".into(),
                                votes: 1,
                                voters: vec!["me:1@s.whatsapp.net".into()],
                            },
                            WhatsAppPollOption {
                                name: "Banh mi".into(),
                                votes: 0,
                                voters: vec![],
                            },
                        ],
                    }),
                    ..Default::default()
                },
                WhatsAppMessage {
                    id: "m2".into(),
                    sender_name: "Bob".into(),
                    timestamp: 1_700_000_010,
                    text: "Secret".into(),
                    is_revoked: true,
                    media_type: Some("image".into()),
                    media_url: Some("/v1/whatsapp/threads/t1%40g.us/media/m2".into()),
                    ..Default::default()
                },
                WhatsAppMessage {
                    id: "m3".into(),
                    sender_name: "Carol".into(),
                    timestamp: 1_700_000_020,
                    reply_to_id: Some("m1".into()),
                    location: Some(WhatsAppLocation {
                        latitude: 10.77,
                        longitude: 106.70,
                        name: Some("Saigon".into()),
                        ..Default::default()
                    }),
                    ..Default::default()
                },
                WhatsAppMessage {
                    id: "m4".into(),
                    sender_name: "Dan".into(),
                    timestamp: 1_700_000_030,
                    is_view_once: true,
                    view_once_unavailable: true,
                    media_type: Some("image".into()),
                    contacts: vec![WhatsAppContactCard { display_name: "Eve".into(), vcard: String::new() }],
                    event: Some(WhatsAppEvent { name: "Standup".into(), is_canceled: true, ..Default::default() }),
                    ..Default::default()
                },
            ],
            has_more: false,
            revision: 1,
        };
        let mapped = page.to_messages_for(Language::En, &["me@s.whatsapp.net"]);
        assert_eq!(mapped[0].attachments[0].kind, "file");
        assert!(!mapped[0].is_pinned);
        assert!(mapped[0].poll.as_ref().unwrap().options[0].voted);
        assert!(!mapped[0].poll.as_ref().unwrap().options[1].voted);
        assert_eq!(mapped[0].data_source.as_deref(), Some("whatsapp:starred,kept,voice_note"));

        assert_eq!(mapped[1].text, "This message was deleted");
        assert!(mapped[1].attachments.is_empty());
        assert!(!mapped[1].can_forward);

        let reply = mapped[2].reply_to.as_ref().unwrap();
        assert_eq!(reply.sender_name, "Alice");
        assert_eq!(reply.snippet, "Original");
        assert!(mapped[2].text.contains("Saigon"));
        assert_eq!(mapped[2].attachments[0].kind, "link");

        assert!(mapped[3].attachments.is_empty());
        assert!(mapped[3].text.contains("View-once"));
        assert!(mapped[3].text.contains("Eve"));
        assert!(mapped[3].text.contains("Standup"));

        assert_eq!(
            normalize_media_path("/v1/whatsapp/threads/123@s.whatsapp.net/media/M1"),
            Some("/v1/whatsapp/threads/123%40s.whatsapp.net/media/M1".into())
        );
        assert_eq!(
            normalize_media_path("/v1/whatsapp/threads/123%40s.whatsapp.net/media/M1"),
            Some("/v1/whatsapp/threads/123%40s.whatsapp.net/media/M1".into())
        );
        assert_eq!(
            normalize_media_path("/v1/whatsapp/threads/100%@s.whatsapp.net/media/M1"),
            Some("/v1/whatsapp/threads/100%25%40s.whatsapp.net/media/M1".into())
        );
        assert_eq!(normalize_media_path("/v1/whatsapp/threads/../media/M1"), None);
        assert_eq!(normalize_media_path("/v1/whatsapp/threads/%2e%2e/media/M1"), None);
        assert_eq!(normalize_media_path("/v1/whatsapp/threads/t1/media/../../logout"), None);
        assert_eq!(normalize_media_path("/v1/whatsapp/threads/t1\\x/media/M1"), None);
        assert_eq!(normalize_media_path("/v1/whatsapp/status"), None);
        assert_eq!(normalize_media_path("https://evil.example/a.png"), None);

        let muted = WhatsAppThread { mute_until: Some(1_700_000_000), ..Default::default() }
            .to_conversation(Language::En);
        assert_eq!(muted.mute_expire_time_ms, Some(1_700_000_000_000));
    }

    #[test]
    fn encodes_messages_receipts_and_go_exclusive_schemas() {
        let messages_json = r#"{
            "messages": [{
                "id": "m1",
                "threadId": "t1@g.us",
                "senderId": "u1@s.whatsapp.net",
                "senderName": "Bob",
                "isOutgoing": true,
                "text": "Voice note",
                "timestamp": 1700000010,
                "messageType": "voice",
                "status": "played",
                "isStarred": true,
                "isKept": true,
                "isVoiceNote": true,
                "viewOnceUnavailable": true,
                "mediaType": "audio",
                "mediaSize": 2048,
                "mediaDuration": 5,
                "reactions": [
                    {"senderId": "u2@lid", "emoji": "👍", "timestamp": 1700000011},
                    {"senderId": "u3@lid", "emoji": "👍", "timestamp": 1700000012}
                ],
                "poll": {
                    "question": "Lunch?",
                    "selectableCount": 1,
                    "options": [{"name": "Pho", "votes": 2, "voters": ["u2@lid"]}]
                }
            }],
            "hasMore": false,
            "revision": 10
        }"#;
        let subgroups_json = r#"{"subgroups": [{"id": "sg1@g.us", "name": "Announcements", "isDefaultSubGroup": true}]}"#;
        let members_json = r#"{"members": [{"id": "u1@s.whatsapp.net", "displayName": "Bob", "isAdmin": true, "isSuperAdmin": false}]}"#;
        let profile_json = r#"{"id": "u1@s.whatsapp.net", "displayName": "Bob", "isGroup": false, "businessName": "Acme"}"#;
        let invite_json = r#"{"inviteLink": "https://chat.whatsapp.com/ABC"}"#;
        let community_json = r#"{"communities": [{"id": "c1@g.us", "name": "Devs", "topic": "Rust", "subgroupCount": 2, "memberCount": 50}]}"#;
        let newsletter_json = r#"{"newsletters": [{"id": "n1@newsletter", "name": "News", "subscriberCount": 10, "muted": true, "pictureUrl": "https://example.com/p.jpg"}]}"#;
        let status_updates_json = r#"{"updates": [{"id": "s1", "senderId": "u1@s.whatsapp.net", "senderName": "Bob", "mediaType": "image", "timestamp": 1, "expiresAt": 2}]}"#;
        let broadcasts_json = r#"{"broadcasts": [{"id": "b1@broadcast", "title": "List", "type": "broadcast", "memberCount": 5, "lastMessageTimestamp": 1700000000}]}"#;
        let privacy_json = r#"{"groupAdd": "all", "lastSeen": "contacts", "status": "contacts", "profile": "contacts", "readReceipts": "all", "online": "all", "callAdd": "all", "messages": "all", "defense": "off", "stickers": "all"}"#;
        let numbers_json = r#"{"results": [{"query": "+15551234567", "isIn": true, "jid": "15551234567@s.whatsapp.net", "phoneNumber": "+15551234567"}]}"#;
        let devices_json = r#"{"devices": [{"jid": "15551234567:1@s.whatsapp.net", "deviceId": 1, "user": "15551234567", "server": "s.whatsapp.net"}]}"#;
        let (client, server) = client(&[
            messages_json,
            subgroups_json,
            members_json,
            profile_json,
            invite_json,
            community_json,
            newsletter_json,
            status_updates_json,
            broadcasts_json,
            privacy_json,
            numbers_json,
            devices_json,
        ]);
        let api = WhatsAppApi::new(client);

        let page = wait(api.messages("t1@g.us", Some(40), Some("m0"), Some(1700000000), None)).unwrap();
        assert_eq!(page.messages[0].status.as_deref(), Some("played"));
        assert!(page.messages[0].view_once_unavailable);
        let mapped = page.to_messages(Language::En);
        assert_eq!(mapped[0].delivery_status.as_deref(), Some("played"));
        assert_eq!(mapped[0].attachments[0].file_size, Some(2048));
        assert_eq!(mapped[0].attachments[0].duration_ms, Some(5000));
        assert_eq!(mapped[0].reactions.len(), 1);
        assert_eq!(mapped[0].reactions[0].count, 2);
        assert_eq!(mapped[0].poll.as_ref().unwrap().options[0].text, "Pho");
        let _ = server.next();

        let sg = wait(api.community_subgroups("c1@g.us")).unwrap();
        assert!(sg[0].is_default_sub_group);
        let _ = server.next();

        let members = wait(api.members("t1@g.us")).unwrap();
        assert_eq!(members[0].display_name, "Bob");
        assert!(members[0].is_admin);
        let _ = server.next();

        let profile = wait(api.profile("u1@s.whatsapp.net")).unwrap();
        assert_eq!(profile.display_name, "Bob");
        let _ = server.next();

        let invite = wait(api.group_invite_link("g1@g.us")).unwrap();
        assert_eq!(invite.invite_link, "https://chat.whatsapp.com/ABC");
        let _ = server.next();

        let communities = wait(api.communities()).unwrap();
        assert_eq!(communities[0].topic.as_deref(), Some("Rust"));
        let _ = server.next();

        let newsletters = wait(api.newsletters()).unwrap();
        assert!(newsletters[0].muted);
        assert_eq!(newsletters[0].picture_url.as_deref(), Some("https://example.com/p.jpg"));
        let _ = server.next();

        let updates = wait(api.status_updates()).unwrap();
        assert_eq!(updates[0].sender_id, "u1@s.whatsapp.net");
        let _ = server.next();

        let broadcasts = wait(api.broadcasts()).unwrap();
        assert_eq!(broadcasts[0].title, "List");
        let _ = server.next();

        let privacy = wait(api.privacy()).unwrap();
        assert_eq!(privacy.profile.as_deref(), Some("contacts"));
        assert_eq!(privacy.call_add.as_deref(), Some("all"));
        let _ = server.next();

        let checks = wait(api.check_numbers(&["+15551234567".into()])).unwrap();
        assert_eq!(checks[0].phone_number.as_deref(), Some("+15551234567"));
        let _ = server.next();

        let devices = wait(api.identity_devices()).unwrap();
        assert_eq!(devices[0].device_id, 1);
        let _ = server.next();
    }

    #[test]
    fn encodes_vote_poll_and_newsletter_react_as_go_expects() {
        let (client, server) = client(&[r#"{"ok":true,"revision":11}"#, r#"{"ok":true,"revision":12}"#]);
        let api = WhatsAppApi::new(client);

        wait(api.vote_poll("t1@g.us", "m1", &["Pho".into()])).unwrap();
        let (line, body) = server.next();
        assert_eq!(line, "POST /v1/whatsapp/threads/t1%40g.us/messages/m1/poll-vote");
        assert_eq!(body, r#"{"selectedOptions":["Pho"]}"#);

        wait(api.react_newsletter_message("n1@newsletter", "m2", "🔥", 42)).unwrap();
        let (line, body) = server.next();
        assert_eq!(line, "POST /v1/whatsapp/newsletters/n1%40newsletter/messages/m2/react");
        let parsed: serde_json::Value = serde_json::from_str(&body).unwrap();
        assert_eq!(parsed["serverId"], 42);
        assert_eq!(parsed["emoji"], "🔥");
    }
}
