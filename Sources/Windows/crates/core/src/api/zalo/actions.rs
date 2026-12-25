//! Zalo message actions, thread prefs, library, uploads, rich cards, and moderation endpoints.
use serde_json::{Value, json};

use super::super::{BackendError, Empty, encode};
use super::{ZaloApi, ZaloMessage, ZaloSendResult};

impl ZaloApi {
    pub async fn react_message(
        &self,
        thread_id: &str,
        message_id: &str,
        reaction: &str,
        is_group: bool,
    ) -> Result<Value, BackendError> {
        let body = json!({ "messageID": message_id, "reaction": reaction, "isGroup": is_group });
        self.client.send("POST", format!("/v1/zalo/react/{}", encode(thread_id)), &body).await
    }

    pub async fn unsend_message(
        &self,
        thread_id: &str,
        message_id: &str,
        cli_msg_id: &str,
        is_group: bool,
    ) -> Result<Value, BackendError> {
        let body = json!({ "messageID": message_id, "cliMsgID": cli_msg_id, "isGroup": is_group });
        self.client.send("POST", format!("/v1/zalo/unsend/{}", encode(thread_id)), &body).await
    }

    pub async fn delete_message_for_me(
        &self,
        thread_id: &str,
        message_id: &str,
        cli_msg_id: &str,
        is_group: bool,
    ) -> Result<Value, BackendError> {
        let body = json!({ "messageID": message_id, "cliMsgID": cli_msg_id, "isGroup": is_group });
        self.client.send("POST", format!("/v1/zalo/delete/{}", encode(thread_id)), &body).await
    }

    pub async fn send_typing(&self, thread_id: &str, is_group: bool) -> Result<(), BackendError> {
        let body = json!({ "isGroup": is_group });
        self.client.command("POST", format!("/v1/zalo/typing/{}", encode(thread_id)), &body).await
    }

    pub async fn forward_message(&self, body: &Value) -> Result<Value, BackendError> {
        self.client.send("POST", "/v1/zalo/forward", body).await
    }

    pub async fn search_messages(&self, query: &str, thread_id: Option<&str>) -> Result<Vec<ZaloMessage>, BackendError> {
        let mut path = format!("/v1/zalo/messages/search?q={}", encode(query));
        if let Some(id) = thread_id.filter(|s| !s.is_empty()) {
            path.push_str("&threadID=");
            path.push_str(&encode(id));
        }
        self.client.get(path).await
    }

    pub async fn toggle_message_flag(&self, thread_id: &str, body: &Value) -> Result<Value, BackendError> {
        self.client.send("POST", format!("/v1/zalo/threads/{}/flags/message", encode(thread_id)), body).await
    }

    pub async fn saved_messages(&self, thread_id: &str) -> Result<Value, BackendError> {
        self.client.get(format!("/v1/zalo/threads/{}/saved", encode(thread_id))).await
    }

    pub async fn thread_library(&self, thread_id: &str, kind: Option<&str>) -> Result<Value, BackendError> {
        let mut path = format!("/v1/zalo/threads/{}/library", encode(thread_id));
        if let Some(k) = kind.filter(|s| !s.is_empty()) {
            path.push_str("?kind=");
            path.push_str(&encode(k));
        }
        self.client.get(path).await
    }

    pub async fn thread_prefs(&self, thread_id: &str) -> Result<Value, BackendError> {
        self.client.get(format!("/v1/zalo/threads/{}/prefs", encode(thread_id))).await
    }

    pub async fn update_thread_prefs(&self, thread_id: &str, prefs: &Value) -> Result<Value, BackendError> {
        self.client.send("PUT", format!("/v1/zalo/threads/{}/prefs", encode(thread_id)), prefs).await
    }

    pub async fn set_thread_unread(&self, thread_id: &str, unread: bool) -> Result<(), BackendError> {
        let body = json!({ "unread": unread });
        self.client.command("POST", format!("/v1/zalo/threads/{}/unread", encode(thread_id)), &body).await
    }

    pub async fn delete_thread(&self, thread_id: &str) -> Result<(), BackendError> {
        self.client.command("DELETE", format!("/v1/zalo/threads/{}", encode(thread_id)), &Empty {}).await
    }

    pub async fn moderation(&self, thread_id: &str) -> Result<Value, BackendError> {
        self.client.get(format!("/v1/zalo/threads/{}/moderation", encode(thread_id))).await
    }

    pub async fn update_moderation(&self, thread_id: &str, body: &Value) -> Result<Value, BackendError> {
        self.client.send("POST", format!("/v1/zalo/threads/{}/moderation", encode(thread_id)), body).await
    }

    pub async fn upload_attachment(&self, thread_id: &str, body: &Value) -> Result<Value, BackendError> {
        self.client.send("POST", format!("/v1/zalo/upload/{}", encode(thread_id)), body).await
    }

    pub async fn send_photo(&self, thread_id: &str, body: &Value) -> Result<ZaloSendResult, BackendError> {
        self.client.send("POST", format!("/v1/zalo/threads/{}/photos", encode(thread_id)), body).await
    }

    pub async fn send_file(&self, thread_id: &str, body: &Value) -> Result<ZaloSendResult, BackendError> {
        self.client.send("POST", format!("/v1/zalo/threads/{}/files", encode(thread_id)), body).await
    }

    pub async fn send_quick_media(&self, thread_id: &str, body: &Value) -> Result<ZaloSendResult, BackendError> {
        self.client.send("POST", format!("/v1/zalo/threads/{}/quick-media", encode(thread_id)), body).await
    }

    pub async fn send_contact_card(&self, thread_id: &str, body: &Value) -> Result<ZaloSendResult, BackendError> {
        self.client.send("POST", format!("/v1/zalo/threads/{}/contact", encode(thread_id)), body).await
    }

    pub async fn send_card(&self, thread_id: &str, body: &Value) -> Result<ZaloSendResult, BackendError> {
        self.client.send("POST", format!("/v1/zalo/card/send/{}", encode(thread_id)), body).await
    }

    pub async fn fetch_zinstant(&self, url: &str) -> Result<Value, BackendError> {
        self.client.get(format!("/v1/zalo/zinstant?url={}", encode(url))).await
    }
}
