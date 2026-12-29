//! Zalo endpoints.
//!
//! Load media only from URLs that [`crate::usecase::media_url::accepts_zalo_cdn`] accepts, and
//! fall back to an attachment's `preview_url` when its `url` fails.

pub mod actions;
pub mod calls;
pub mod data;
pub mod groups;
pub mod people;
pub mod stickers;
pub mod tools;

use serde::{Deserialize, Serialize};
use serde_json::json;

use super::{BackendClient, BackendError, Empty, State, encode};
use crate::dates::{inbox_timestamp, message_time};
use crate::l10n::Language;
use crate::model::*;

/// Progress and result of signing in.
#[derive(Clone, Debug, Default, PartialEq, Eq, Deserialize)]
pub struct ZaloLogin {
    pub state: String,
    /// Empty until signed in.
    #[serde(rename = "userID", default)]
    pub user_id: UserId,
    #[serde(default)]
    pub name: String,
    #[serde(rename = "avatarURL", default)]
    pub avatar_url: String,
    /// QR code to scan, as the backend sends it.
    #[serde(default)]
    pub image: String,
}

#[derive(Clone, Debug, Default, PartialEq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ZaloThread {
    pub members: Option<Vec<ConversationAvatarMember>>,
    pub id: ThreadId,
    pub title: String,
    #[serde(rename = "avatarURL")]
    pub avatar_url: String,
    pub snippet: String,
    pub last_message_kind: Option<String>,
    pub last_attachment_name: Option<String>,
    pub updated_at: i64,
    pub unread: bool,
    pub is_group: bool,
    pub muted: bool,
    pub pinned: bool,
}

impl ZaloThread {
    pub fn to_conversation(&self, language: Language) -> Conversation {
        Conversation {
            id: self.id.clone(),
            title: self.title.clone(),
            snippet: self.snippet.clone(),
            timestamp_text: inbox_timestamp(self.updated_at, language),
            last_message_kind: self.last_message_kind.clone(),
            last_attachment_name: self.last_attachment_name.clone(),
            avatar_url: Some(self.avatar_url.clone()).filter(|url| !url.is_empty()),
            avatar_members: self.members.clone().filter(|_| self.is_group),
            is_unread: self.unread,
            is_muted: self.muted,
            last_activity_timestamp_ms: Some(self.updated_at),
            ..Default::default()
        }
    }
}

#[derive(Clone, Debug, Default, PartialEq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ZaloMessage {
    pub id: MessageId,
    #[serde(rename = "senderID")]
    pub sender_id: UserId,
    pub sender_name: String,
    pub body: String,
    pub timestamp: i64,
    pub outgoing: bool,
    #[serde(default, deserialize_with = "null_default")]
    pub attachments: Vec<MessageAttachment>,
    pub reply_to: Option<ReplyPreview>,
    pub mentions: Option<Vec<MessageMention>>,
}

impl ZaloMessage {
    /// `previous_ms` is the timestamp of the message above.
    pub fn to_message(&self, previous_ms: Option<i64>, language: Language) -> Message {
        let time = message_time(self.timestamp, previous_ms, language);
        Message {
            id: self.id.clone(),
            sender_name: if self.outgoing { "You".into() } else { self.sender_name.clone() },
            sender_id: Some(self.sender_id.clone()),
            is_outgoing: self.outgoing,
            text: crate::model::trim_trailing_empty_lines(&self.body),
            timestamp_text: time.time,
            timestamp_ms: Some(self.timestamp).filter(|ms| *ms > 0),
            section_timestamp: time.section,
            attachments: self.attachments.clone(),
            reply_to: self.reply_to.clone(),
            mentions: self.mentions.clone(),
            ..Default::default()
        }
    }
}

/// A page of messages, newest first.
#[derive(Clone, Debug, Default, PartialEq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ZaloPage {
    #[serde(default, deserialize_with = "null_default")]
    pub messages: Vec<ZaloMessage>,
    /// Older messages are stored locally.
    pub has_more: bool,
    pub has_more_remote: Option<bool>,
    /// `more`, `loaded`, `exhausted` or `unavailable`.
    pub history_state: Option<String>,
}

impl ZaloPage {
    /// Converts the page for display, oldest first.
    pub fn to_messages(&self, language: Language) -> Vec<Message> {
        let mut previous = None;
        let rows = self.messages.iter().rev();
        rows.map(|row| {
            let message = row.to_message(previous, language);
            previous = Some(row.timestamp);
            message
        })
        .collect()
    }
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Deserialize)]
pub struct ZaloUser {
    #[serde(rename = "userID")]
    pub user_id: UserId,
    pub title: String,
    #[serde(rename = "avatarURL")]
    pub avatar_url: String,
}

/// A text message to send. Reuse `request_id` when retrying the same message.
#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ZaloSend {
    #[serde(rename = "requestID")]
    pub request_id: String,
    pub body: String,
    /// Text messages only.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub reply_to: Option<MessageId>,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub mentions: Vec<MessageMention>,
}

/// Result of sending. Anything but `sent` is uncertain.
#[derive(Clone, Debug, Default, PartialEq, Eq, Deserialize)]
pub struct ZaloSendResult {
    pub state: String,
    #[serde(rename = "messageID", default)]
    pub message_id: MessageId,
}

/// Progress of copying history from the user's phone.
#[derive(Clone, Debug, Default, PartialEq, Eq, Deserialize)]
pub struct ZaloPhoneSyncStatus {
    pub state: String,
    pub imported: Option<i64>,
    pub skipped: Option<i64>,
}

impl ZaloPhoneSyncStatus {
    pub fn is_active(&self) -> bool {
        matches!(self.state.as_str(), "requesting" | "awaiting_confirmation" | "transferring")
    }
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ZaloConnectionStatus {
    pub state: String,
    pub sync_state: Option<String>,
    pub phone_sync: Option<ZaloPhoneSyncStatus>,
}

/// Every Zalo endpoint the app uses. The backend saves the session in its own database.
#[derive(Clone, Debug)]
pub struct ZaloApi {
    pub client: BackendClient,
}

impl ZaloApi {
    pub fn new(client: BackendClient) -> Self {
        Self { client }
    }

    /// Starts QR sign-in. Then poll [`Self::login_status`].
    pub async fn start_qr_login(&self) -> Result<(), BackendError> {
        self.client.command("POST", "/v1/login/qr", &Empty {}).await
    }

    pub async fn cancel_login(&self) -> Result<(), BackendError> {
        self.client.command("POST", "/v1/login/cancel", &Empty {}).await
    }

    pub async fn login_status(&self) -> Result<ZaloLogin, BackendError> {
        self.client.get("/v1/login/status").await
    }

    /// Signs in with the saved session. `user_id` stays empty when there is none.
    pub async fn restore(&self) -> Result<ZaloLogin, BackendError> {
        self.client.send("POST", "/v1/login/restore", &Empty {}).await
    }

    pub async fn logout(&self) -> Result<(), BackendError> {
        self.client.command("POST", "/v1/logout", &Empty {}).await
    }

    pub async fn connection_status(&self) -> Result<ZaloConnectionStatus, BackendError> {
        self.client.get("/v1/zalo/status").await
    }

    /// Increases when anything changes; poll it and reload.
    pub async fn revision(&self) -> Result<i64, BackendError> {
        #[derive(Deserialize)]
        struct Revision {
            revision: i64,
        }
        self.client.get("/v1/zalo/revision").await.map(|Revision { revision }| revision)
    }

    pub async fn sync(&self) -> Result<(), BackendError> {
        self.client.command("POST", "/v1/zalo/sync", &Empty {}).await
    }

    /// Asks the user's phone for its history. The user confirms on the phone.
    pub async fn start_phone_sync(&self) -> Result<ZaloPhoneSyncStatus, BackendError> {
        self.client.send("POST", "/v1/zalo/phone-sync", &Empty {}).await
    }

    pub async fn cancel_phone_sync(&self) -> Result<(), BackendError> {
        self.client.command("POST", "/v1/zalo/phone-sync/cancel", &Empty {}).await
    }

    /// The whole inbox.
    pub async fn inbox(&self) -> Result<Vec<ZaloThread>, BackendError> {
        self.client.get("/v1/zalo/inbox").await
    }

    /// `before` is the timestamp and id of the oldest loaded message.
    pub async fn messages(
        &self,
        thread_id: &str,
        before: Option<(i64, &str)>,
        fetch_remote: bool,
    ) -> Result<ZaloPage, BackendError> {
        let mut query = Vec::new();
        if let Some((timestamp, id)) = before {
            query.push(format!("before={timestamp}&beforeID={}", encode(id)));
        }
        if fetch_remote {
            query.push("fetchRemote=1".to_owned());
        }
        let separator = if query.is_empty() { "" } else { "?" };
        let path = format!("/v1/zalo/messages/{}{separator}{}", encode(thread_id), query.join("&"));
        self.client.get(path).await
    }

    /// Fetches older messages from Zalo and returns the history state. Pass `None` for the
    /// newest ones.
    pub async fn load_history(&self, thread_id: &str, before: Option<(i64, &str)>) -> Result<String, BackendError> {
        let (timestamp, id) = before.unwrap_or_default();
        let body = json!({ "before": timestamp, "beforeID": id });
        let path = format!("/v1/zalo/history/{}", encode(thread_id));
        self.client.send("POST", path, &body).await.map(|State { state }| state)
    }

    pub async fn send(&self, thread_id: &str, message: &ZaloSend) -> Result<ZaloSendResult, BackendError> {
        self.client.send("POST", format!("/v1/zalo/send/{}", encode(thread_id)), message).await
    }

    pub async fn mark_read(&self, thread_id: &str) -> Result<(), BackendError> {
        self.client.command("POST", format!("/v1/zalo/read/{}", encode(thread_id)), &Empty {}).await
    }

    pub async fn set_muted(&self, thread_id: &str, muted: bool) -> Result<(), BackendError> {
        self.client.command("POST", format!("/v1/zalo/flags/{}", encode(thread_id)), &json!({ "muted": muted })).await
    }

    pub async fn set_pinned(&self, thread_id: &str, pinned: bool) -> Result<(), BackendError> {
        self.client.command("POST", format!("/v1/zalo/flags/{}", encode(thread_id)), &json!({ "pinned": pinned })).await
    }

    /// Members of a group; empty for a direct chat.
    pub async fn members(&self, thread_id: &str) -> Result<Vec<ThreadParticipant>, BackendError> {
        self.client.get(format!("/v1/zalo/threads/{}/members", encode(thread_id))).await
    }

    /// Sets the user's private name for a contact. An empty alias removes it.
    pub async fn set_alias(&self, thread_id: &str, contact_id: &str, alias: &str) -> Result<(), BackendError> {
        let path = format!("/v1/zalo/threads/{}/aliases/{}", encode(thread_id), encode(contact_id));
        self.client.command("PUT", path, &json!({ "alias": alias })).await
    }

    /// Searches contacts. Queries shorter than two bytes find nothing.
    pub async fn search(&self, query: &str) -> Result<Vec<ZaloUser>, BackendError> {
        self.client.get(format!("/v1/zalo/search?q={}", encode(query))).await
    }

    pub async fn uncertain_sends(&self) -> Result<Vec<UncertainSend>, BackendError> {
        self.client.get("/v1/zalo/outbox").await
    }

    /// Settles an uncertain send after the user checked the conversation.
    pub async fn resolve_send(&self, request_id: &str, delivered: bool) -> Result<(), BackendError> {
        let path = format!("/v1/zalo/outbox/{}", encode(request_id));
        self.client.command("POST", path, &json!({ "delivered": delivered })).await
    }

    /// Remote quick messages (Zalo Business / saved shortcuts).
    pub async fn quick_messages(&self) -> Result<Vec<ZaloQuickMessage>, BackendError> {
        self.client.get("/v1/zalo/quick-messages").await
    }

    /// Local slash-command quick replies saved in the backend database.
    pub async fn quick_replies(&self) -> Result<Vec<ZaloLocalQuickReply>, BackendError> {
        self.client.get("/v1/zalo/quick-replies").await
    }

    /// Creates or updates a local slash-command quick reply.
    pub async fn save_quick_reply(&self, reply: &ZaloLocalQuickReply) -> Result<ZaloLocalQuickReply, BackendError> {
        self.client.send("PUT", "/v1/zalo/quick-replies", reply).await
    }

    /// Deletes a local slash-command quick reply by id.
    pub async fn delete_quick_reply(&self, id: &str) -> Result<(), BackendError> {
        self.client.command("DELETE", format!("/v1/zalo/quick-replies/{}", encode(id)), &Empty {}).await
    }
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Deserialize, Serialize)]
pub struct ZaloQuickMessageContent {
    #[serde(default)]
    pub title: String,
    #[serde(default)]
    pub params: Option<String>,
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Deserialize, Serialize)]
pub struct ZaloQuickMessage {
    pub id: i64,
    #[serde(default)]
    pub keyword: String,
    #[serde(rename = "type", default)]
    pub message_type: i64,
    #[serde(default)]
    pub message: ZaloQuickMessageContent,
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Deserialize, Serialize)]
pub struct ZaloLocalQuickReply {
    #[serde(default)]
    pub id: String,
    #[serde(default)]
    pub shortcut: String,
    #[serde(default)]
    pub text: String,
}

#[cfg(test)]
mod tests {
    use super::super::testing::{client, wait};
    use super::*;

    #[test]
    fn group_members_survive_mapping() {
        let json = r#"{"id":"g-1","title":"Team","avatarURL":"","snippet":"Hi","updatedAt":1700000000000,"unread":false,
            "isGroup":true,"muted":false,"pinned":false,"members":[{"id":"1","name":"An","avatarURL":""},{"id":"2","name":"Bình","avatarURL":""}]}"#;
        let conversation = serde_json::from_str::<ZaloThread>(json).unwrap().to_conversation(Language::Vi);
        assert_eq!(conversation.avatar_url, None);
        let copy: Conversation = serde_json::from_str(&serde_json::to_string(&conversation).unwrap()).unwrap();
        assert_eq!(copy, conversation);
        assert_eq!(copy.avatar_members.unwrap()[1].name, "Bình");
    }

    #[test]
    fn page_maps_to_messages_oldest_first() {
        let json = r#"{"messages":[
            {"id":"2","senderID":"42","senderName":"Me","body":"Hi","timestamp":2000,"outgoing":true,"attachments":[]},
            {"id":"1","senderID":"7","senderName":"Alice","body":"@A","timestamp":1000,"outgoing":false,"attachments":null,
             "mentions":[{"userID":"42","offset":0,"length":2,"type":"person"}]}],"hasMore":false}"#;
        let messages = serde_json::from_str::<ZaloPage>(json).unwrap().to_messages(Language::Vi);
        assert_eq!((messages[0].id.as_str(), messages[1].id.as_str()), ("1", "2"));
        assert!(messages[1].is_outgoing && messages[1].section_timestamp.is_none());
        assert_eq!(messages[0].mentions.as_ref().unwrap().len(), 1);
    }

    #[test]
    fn requests_use_the_expected_paths_and_bodies() {
        let page = r#"{"messages":[],"hasMore":false}"#;
        let outbox = r#"[{"clientRequestID":"r","threadID":"u-1","body":"hi"}]"#;
        let (client, server) = client(&[page, page, r#"{"state":"loaded"}"#, r#"{"state":"ok"}"#, outbox]);
        let api = ZaloApi::new(client);
        wait(api.messages("u-1", None, false)).unwrap();
        assert_eq!(server.next().0, "GET /v1/zalo/messages/u-1");
        wait(api.messages("u-1", Some((5, "a b")), true)).unwrap();
        assert_eq!(server.next().0, "GET /v1/zalo/messages/u-1?before=5&beforeID=a%20b&fetchRemote=1");
        assert_eq!(wait(api.load_history("u-1", None)).unwrap(), "loaded");
        assert_eq!(server.next().1, r#"{"before":0,"beforeID":""}"#);
        wait(api.set_alias("g-1", "9", "Bé")).unwrap();
        assert_eq!(server.next(), ("PUT /v1/zalo/threads/g-1/aliases/9".into(), r#"{"alias":"Bé"}"#.into()));
        // The backend does not report when an uncertain send was created.
        assert_eq!(wait(api.uncertain_sends()).unwrap()[0].created_at, 0);
    }

    #[test]
    fn phone_sync_activity() {
        let status = |state: &str| ZaloPhoneSyncStatus { state: state.into(), ..Default::default() };
        assert!(status("transferring").is_active());
        assert!(!status("idle").is_active());
    }
}
