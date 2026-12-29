//! Instagram endpoints.
//!
//! Load media only from URLs that [`crate::usecase::media_url::accepts_instagram_cdn`] accepts.

use std::sync::Arc;

use serde::{Deserialize, Serialize};
use serde_json::json;

use super::{BackendClient, BackendError, Empty, State, encode, encode_body};
use crate::dates::{inbox_timestamp, message_time};
use crate::l10n::Language;
use crate::model::*;
use crate::secrets::Cookies;

/// Largest media file the backend accepts.
pub const MAX_MEDIA_SIZE: usize = 20 * 1024 * 1024;

#[derive(Clone, Debug, Default, PartialEq, Eq, Deserialize)]
pub struct InstagramLogin {
    #[serde(rename = "userID")]
    pub user_id: i64,
    pub name: String,
    pub username: String,
    #[serde(rename = "avatarURL")]
    pub avatar_url: String,
}

#[derive(Clone, Debug, Default, PartialEq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct InstagramThread {
    pub id: ThreadId,
    /// Id used in instagram.com links.
    #[serde(rename = "urlID")]
    pub url_id: String,
    pub title: String,
    pub snippet: String,
    pub last_message_kind: Option<String>,
    pub last_attachment_name: Option<String>,
    #[serde(rename = "avatarURL")]
    pub avatar_url: String,
    pub avatar_members: Option<Vec<ConversationAvatarMember>>,
    pub updated_at: i64,
    pub unread: bool,
    pub muted: bool,
    pub pinned: bool,
    pub is_group: bool,
    /// `pending` for message requests.
    #[serde(default)]
    pub folder: String,
    pub blocked: Option<bool>,
}

impl InstagramThread {
    pub fn to_conversation(&self, language: Language) -> Conversation {
        let filled = |text: &String| Some(text.clone()).filter(|text| !text.is_empty());
        Conversation {
            id: self.id.clone(),
            href: format!("https://www.instagram.com/direct/t/{}/", self.url_id),
            title: self.title.clone(),
            snippet: self.snippet.clone(),
            timestamp_text: inbox_timestamp(self.updated_at, language),
            last_message_kind: self.last_message_kind.clone(),
            last_attachment_name: self.last_attachment_name.clone(),
            avatar_url: filled(&self.avatar_url),
            avatar_members: self.avatar_members.clone().filter(|_| self.is_group),
            is_unread: self.unread,
            is_muted: self.muted,
            last_activity_timestamp_ms: Some(self.updated_at),
            folder: filled(&self.folder),
            ..Default::default()
        }
    }
}

#[derive(Clone, Debug, Default, PartialEq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct InstagramInboxPage {
    #[serde(default, deserialize_with = "null_default")]
    pub threads: Vec<InstagramThread>,
    pub next_cursor: String,
    pub has_more: bool,
}

#[derive(Clone, Debug, Default, PartialEq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct InstagramMessage {
    pub id: MessageId,
    #[serde(rename = "threadID")]
    pub thread_id: ThreadId,
    #[serde(rename = "senderID")]
    pub sender_id: UserId,
    pub sender_name: String,
    pub body: String,
    pub timestamp: i64,
    pub outgoing: bool,
    #[serde(default, deserialize_with = "null_default")]
    pub attachments: Vec<MessageAttachment>,
    #[serde(default, deserialize_with = "null_default")]
    pub reactions: Vec<MessageReaction>,
    pub reply_to: Option<ReplyPreview>,
    pub mentions: Option<Vec<MessageMention>>,
    #[serde(default)]
    pub edited: bool,
    /// Read-only: Instagram polls cannot be voted on from here.
    pub poll: Option<PollContent>,
    #[serde(default)]
    pub can_forward: bool,
}

impl InstagramMessage {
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
            reactions: self.reactions.clone(),
            reply_to: self.reply_to.clone(),
            is_edited: self.edited,
            can_forward: self.can_forward,
            poll: self.poll.clone(),
            mentions: self.mentions.clone(),
            ..Default::default()
        }
    }
}

/// A page of messages, newest first.
#[derive(Clone, Debug, Default, PartialEq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct InstagramMessagePage {
    #[serde(default, deserialize_with = "null_default")]
    pub messages: Vec<InstagramMessage>,
    pub next_cursor: String,
    pub has_more: bool,
}

impl InstagramMessagePage {
    /// Converts the page for display, oldest first.
    pub fn to_messages(&self, language: Language) -> Vec<Message> {
        let mut previous = None;
        let rows = self.messages.iter().rev();
        rows.map(|row| {
            let message = row.to_message(previous, language);
            previous = message.timestamp_ms.or(previous);
            message
        })
        .collect()
    }
}

/// Result of sending text. Anything but `sent` is uncertain.
#[derive(Clone, Debug, Default, PartialEq, Eq, Deserialize)]
pub struct InstagramSendResult {
    pub state: String,
    #[serde(rename = "messageID")]
    pub message_id: Option<MessageId>,
    /// The real thread, after the first message to a `new-<user>` thread.
    #[serde(rename = "threadID")]
    pub thread_id: Option<ThreadId>,
}

/// A text message to send. Reuse `request_id` when retrying the same message.
#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct InstagramSend {
    #[serde(rename = "requestID")]
    pub request_id: String,
    pub body: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub reply_to: Option<MessageId>,
    /// Thread the text is forwarded from.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub forward_from: Option<ThreadId>,
    /// The forwarded message was the user's own.
    pub forward_own: bool,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub mentions: Vec<MessageMention>,
}

/// A photo, video or audio message to send. Reuse `request_id` when retrying the same file.
#[derive(Clone, Debug)]
pub struct InstagramMedia {
    pub request_id: String,
    pub filename: String,
    /// `image/…`, `video/…` or `audio/…`.
    pub mime_type: String,
    /// At most [`MAX_MEDIA_SIZE`].
    pub data: Arc<[u8]>,
    pub reply_to: Option<MessageId>,
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Deserialize)]
pub struct InstagramUser {
    #[serde(rename = "userID")]
    pub user_id: UserId,
    pub title: String,
    #[serde(rename = "avatarURL")]
    pub avatar_url: String,
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Deserialize)]
pub struct InstagramStickerSection {
    pub id: String,
    pub name: String,
    #[serde(default, deserialize_with = "null_default")]
    pub items: Vec<PackSticker>,
}

/// Something done to a message.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum InstagramAction<'a> {
    React(&'a str),
    /// Needs the emoji being removed.
    Unreact(&'a str),
    Edit(&'a str),
    Unsend,
}

impl<'a> InstagramAction<'a> {
    fn parts(self) -> (&'static str, &'a str) {
        match self {
            Self::React(emoji) => ("react", emoji),
            Self::Unreact(emoji) => ("unreact", emoji),
            Self::Edit(text) => ("edit", text),
            Self::Unsend => ("unsend", ""),
        }
    }
}

/// Every Instagram endpoint the app uses.
#[derive(Clone, Debug)]
pub struct InstagramApi {
    pub client: BackendClient,
}

fn thread_path(thread_id: &str, rest: &str) -> String {
    format!("/v1/instagram/threads/{}/{rest}", encode(thread_id))
}

#[derive(Deserialize)]
struct NewThread {
    #[serde(rename = "threadID")]
    thread_id: ThreadId,
}

impl InstagramApi {
    pub fn new(client: BackendClient) -> Self {
        Self { client }
    }

    pub async fn login(&self, cookies: &Cookies) -> Result<InstagramLogin, BackendError> {
        self.client.send("POST", "/v1/login/cookies", &json!({ "cookies": cookies })).await
    }

    pub async fn logout(&self) -> Result<(), BackendError> {
        self.client.command("POST", "/v1/logout", &Empty {}).await
    }

    /// Current cookies, to be saved after they change.
    pub async fn cookies(&self) -> Result<Cookies, BackendError> {
        #[derive(Deserialize)]
        struct Session {
            #[serde(default, deserialize_with = "null_default")]
            cookies: Cookies,
        }
        self.client.get("/v1/instagram/session").await.map(|Session { cookies }| cookies)
    }

    /// Increases when anything changes; poll it and reload.
    pub async fn revision(&self) -> Result<i64, BackendError> {
        #[derive(Deserialize)]
        struct Revision {
            revision: i64,
        }
        self.client.get("/v1/instagram/revision").await.map(|Revision { revision }| revision)
    }

    /// `connecting`, `online`, `reconnecting`, `expired` or `verification_required`.
    pub async fn status(&self) -> Result<String, BackendError> {
        #[derive(Deserialize)]
        struct Status {
            status: String,
        }
        self.client.get("/v1/instagram/status").await.map(|Status { status }| status)
    }

    /// `requests` lists message requests instead of the inbox.
    pub async fn inbox(&self, cursor: Option<&str>, requests: bool) -> Result<InstagramInboxPage, BackendError> {
        let mut path = format!("/v1/instagram/inbox?folder={}", if requests { "PENDING" } else { "INBOX" });
        if let Some(cursor) = cursor.filter(|cursor| !cursor.is_empty()) {
            path += &format!("&cursor={}", encode(cursor));
        }
        self.client.get(path).await
    }

    pub async fn unread_count(&self) -> Result<i64, BackendError> {
        #[derive(Deserialize)]
        struct Unread {
            count: i64,
        }
        self.client.get("/v1/instagram/unread").await.map(|Unread { count }| count)
    }

    /// Without a cursor, `refresh` skips the locally stored page.
    pub async fn messages(
        &self,
        thread_id: &str,
        cursor: Option<&str>,
        refresh: bool,
    ) -> Result<InstagramMessagePage, BackendError> {
        let query = match cursor.filter(|cursor| !cursor.is_empty()) {
            Some(cursor) => format!("?cursor={}", encode(cursor)),
            None if refresh => "?refresh=1".to_owned(),
            None => String::new(),
        };
        self.client.get(thread_path(thread_id, &format!("messages{query}"))).await
    }

    pub async fn send(&self, thread_id: &str, message: &InstagramSend) -> Result<InstagramSendResult, BackendError> {
        self.client.send("POST", thread_path(thread_id, "send"), message).await
    }

    /// Sends a file and returns the send state. Anything but `sent` is uncertain.
    pub async fn send_media(&self, thread_id: &str, media: InstagramMedia) -> Result<String, BackendError> {
        if media.data.is_empty() || media.data.len() > MAX_MEDIA_SIZE {
            return Err(BackendError::InvalidRequest("media must be between 1 byte and 20 MB"));
        }
        let path = thread_path(thread_id, "media");
        let build = move || {
            use base64::Engine;
            let body = json!({
                "requestID": media.request_id,
                "filename": media.filename,
                "mime": media.mime_type,
                "data": base64::engine::general_purpose::STANDARD.encode(&media.data),
                "replyTo": media.reply_to,
            });
            Ok(("POST", path, Some(encode_body(&body)?)))
        };
        super::decode(&self.client.run(build).await?).map(|State { state }| state)
    }

    /// Forwards an attachment to another thread and returns the send state. `source` is the
    /// thread it is in; `own` is whether the message was the user's.
    pub async fn forward_media(
        &self,
        source: &str,
        target: &str,
        attachment_id: &str,
        own: bool,
        request_id: &str,
    ) -> Result<String, BackendError> {
        let body = json!({ "requestID": request_id, "source": source, "attachment": attachment_id, "own": own });
        self.client.send("POST", thread_path(target, "forward-media"), &body).await.map(|State { state }| state)
    }

    pub async fn stickers(&self) -> Result<Vec<InstagramStickerSection>, BackendError> {
        self.client.get("/v1/instagram/stickers").await
    }

    /// Sends a sticker and returns the send state.
    pub async fn send_sticker(
        &self,
        thread_id: &str,
        sticker_id: &str,
        request_id: &str,
    ) -> Result<String, BackendError> {
        let body = json!({ "stickerID": sticker_id, "requestID": request_id });
        self.client.send("POST", thread_path(thread_id, "sticker"), &body).await.map(|State { state }| state)
    }

    pub async fn message_action(
        &self,
        thread_id: &str,
        message_id: &str,
        action: InstagramAction<'_>,
    ) -> Result<(), BackendError> {
        let (action, text) = action.parts();
        let body = json!({ "action": action, "messageID": message_id, "text": text });
        self.client.command("POST", thread_path(thread_id, "action"), &body).await
    }

    /// Marks the thread read up to a message. Load the inbox first: the backend needs its ids.
    pub async fn mark_read(&self, thread_id: &str, message_id: &str, timestamp_ms: i64) -> Result<(), BackendError> {
        let body = json!({ "messageID": message_id, "timestamp": timestamp_ms });
        self.client.command("POST", thread_path(thread_id, "read"), &body).await
    }

    pub async fn set_muted(&self, thread_id: &str, muted: bool) -> Result<(), BackendError> {
        self.client.command("POST", thread_path(thread_id, "mute"), &json!({ "muted": muted })).await
    }

    pub async fn set_pinned(&self, thread_id: &str, pinned: bool) -> Result<(), BackendError> {
        self.client.command("POST", thread_path(thread_id, "pin"), &json!({ "pinned": pinned })).await
    }

    /// Whether someone is typing in the thread.
    pub async fn is_typing(&self, thread_id: &str) -> Result<bool, BackendError> {
        #[derive(Deserialize)]
        struct Typing {
            typing: bool,
        }
        self.client.get(thread_path(thread_id, "typing")).await.map(|Typing { typing }| typing)
    }

    pub async fn send_typing(&self, thread_id: &str, typing: bool) -> Result<(), BackendError> {
        self.client.command("POST", thread_path(thread_id, "typing"), &json!({ "typing": typing })).await
    }

    pub async fn members(&self, thread_id: &str) -> Result<Vec<ThreadParticipant>, BackendError> {
        self.client.get(thread_path(thread_id, "members")).await
    }

    /// Changes a group. `action` and `target` are passed to the backend's `manageGroup`; the
    /// target is a user id, or the new title when renaming.
    pub async fn manage_group(&self, thread_id: &str, action: &str, target: &str) -> Result<(), BackendError> {
        self.client.command("POST", thread_path(thread_id, "members"), &json!({ "action": action, "target": target })).await
    }

    pub async fn accept_message_request(&self, thread_id: &str) -> Result<(), BackendError> {
        self.client.command("POST", thread_path(thread_id, "accept"), &Empty {}).await
    }

    /// Deletes the conversation for the signed-in user. This cannot be undone.
    pub async fn delete_thread(&self, thread_id: &str) -> Result<(), BackendError> {
        self.client.command("POST", thread_path(thread_id, "delete"), &Empty {}).await
    }

    pub async fn set_blocked(&self, thread_id: &str, blocked: bool) -> Result<(), BackendError> {
        self.client.command("POST", thread_path(thread_id, "block"), &json!({ "blocked": blocked })).await
    }

    /// Web link to the other person's profile.
    pub async fn profile_url(&self, thread_id: &str) -> Result<String, BackendError> {
        #[derive(Deserialize)]
        struct Profile {
            url: String,
        }
        self.client.get(thread_path(thread_id, "profile")).await.map(|Profile { url }| url)
    }

    pub async fn search(&self, query: &str) -> Result<Vec<InstagramUser>, BackendError> {
        self.client.get(format!("/v1/instagram/search?q={}", encode(query))).await
    }

    /// Thread with a user, or `new-<user>` when there is none yet.
    pub async fn resolve_thread(&self, user_id: &str) -> Result<ThreadId, BackendError> {
        let path = format!("/v1/instagram/resolve/{}", encode(user_id));
        self.client.send("POST", path, &Empty {}).await.map(|thread: NewThread| thread.thread_id)
    }

    /// Creates a group and returns its thread id.
    pub async fn create_group(&self, user_ids: &[UserId]) -> Result<ThreadId, BackendError> {
        let body = json!({ "userIDs": user_ids });
        self.client.send("POST", "/v1/instagram/groups", &body).await.map(|thread: NewThread| thread.thread_id)
    }

    pub async fn uncertain_sends(&self) -> Result<Vec<UncertainSend>, BackendError> {
        self.client.get("/v1/instagram/outbox").await
    }

    /// Settles an uncertain send after the user checked the conversation.
    pub async fn resolve_send(&self, request_id: &str, delivered: bool) -> Result<(), BackendError> {
        let path = format!("/v1/instagram/outbox/{}/resolve", encode(request_id));
        self.client.command("POST", path, &json!({ "delivered": delivered })).await
    }
}

#[cfg(test)]
mod tests {
    use super::super::testing::{client, wait};
    use super::*;

    #[test]
    fn thread_maps_to_conversation() {
        let json = r#"{"id":"g","urlID":"u","title":"Group","snippet":"","avatarURL":"","updatedAt":0,"unread":false,
            "muted":true,"pinned":false,"isGroup":true,"folder":"","avatarMembers":[{"id":"2","name":"Bob","avatarURL":""}]}"#;
        let conversation = serde_json::from_str::<InstagramThread>(json).unwrap().to_conversation(Language::En);
        assert_eq!(conversation.href, "https://www.instagram.com/direct/t/u/");
        assert_eq!(conversation.avatar_members.unwrap()[0].name, "Bob");
        assert_eq!((conversation.avatar_url, conversation.folder), (None, None));
        assert!(conversation.is_muted);
    }

    #[test]
    fn page_maps_to_messages_oldest_first() {
        let json = r#"{"messages":[
            {"id":"m2","threadID":"t","senderID":"42","senderName":"Alice","body":"","timestamp":120000,"outgoing":true,
             "attachments":[],"reactions":[],"edited":false,"canForward":true,
             "poll":{"pollID":10,"question":"Which?","options":[{"optionID":1,"text":"A","voteCount":2,"voted":true}]}},
            {"id":"m1","threadID":"t","senderID":"42","senderName":"Alice","body":"hello","timestamp":60000,"outgoing":false,
             "attachments":null,"reactions":[{"emoji":"❤️","count":1,"actorIDs":null}],"edited":true,
             "mentions":[{"userID":"7","offset":0,"length":2,"type":"everyone"}],
             "replyTo":{"senderName":"Bob","snippet":"previous","targetID":"m0"}}],"nextCursor":"","hasMore":false}"#;
        let messages = serde_json::from_str::<InstagramMessagePage>(json).unwrap().to_messages(Language::En);
        assert_eq!((messages[0].id.as_str(), messages[1].id.as_str()), ("m1", "m2"));
        assert!(messages[0].is_edited && messages[0].section_timestamp.is_some());
        assert_eq!(messages[0].mentions.as_ref().unwrap()[0].kind, MentionKind::Everyone);
        assert_eq!(messages[0].reply_to.as_ref().unwrap().target_id.as_deref(), Some("m0"));
        assert_eq!((messages[1].sender_name.as_str(), messages[1].section_timestamp.clone()), ("You", None));
        assert!(messages[1].poll.as_ref().unwrap().options[0].voted && messages[1].can_forward);
        assert!(!Capabilities::INSTAGRAM.contains(Capabilities::POLLS));
    }

    #[test]
    fn requests_use_the_expected_paths_and_bodies() {
        let page = r#"{"threads":[],"nextCursor":"","hasMore":false}"#;
        let state = r#"{"state":"uncertain","messageID":""}"#;
        let (client, server) = client(&[page, state, state, state]);
        let api = InstagramApi::new(client);

        wait(api.inbox(Some("a=="), true)).unwrap();
        assert_eq!(server.next().0, "GET /v1/instagram/inbox?folder=PENDING&cursor=a%3D%3D");

        let text = InstagramSend { request_id: "r".into(), body: "hi".into(), ..Default::default() };
        assert_eq!(wait(api.send("new-5", &text)).unwrap().state, "uncertain");
        let expected = r#"{"requestID":"r","body":"hi","forwardOwn":false}"#;
        assert_eq!(server.next(), ("POST /v1/instagram/threads/new-5/send".into(), expected.into()));

        let media = |data: Vec<u8>| InstagramMedia {
            request_id: "r".into(),
            filename: "a.png".into(),
            mime_type: "image/png".into(),
            data: data.into(),
            reply_to: None,
        };
        assert_eq!(wait(api.send_media("t", media(vec![1, 2, 3]))).unwrap(), "uncertain");
        let body: serde_json::Value = serde_json::from_str(&server.next().1).unwrap();
        assert_eq!((&body["data"], &body["mime"]), (&json!("AQID"), &json!("image/png")));
        assert!(wait(api.send_media("t", media(vec![]))).is_err());

        wait(api.message_action("t", "m", InstagramAction::Unreact("❤"))).unwrap();
        let body: serde_json::Value = serde_json::from_str(&server.next().1).unwrap();
        assert_eq!(body, json!({ "action": "unreact", "messageID": "m", "text": "❤" }));
    }
}
