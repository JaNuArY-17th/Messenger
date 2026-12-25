//! Zalo categories, reminders, scheduled messages, auto-replies, assistant, and account settings.
use serde_json::{Value, json};

use super::super::{BackendError, Empty, encode};
use super::ZaloApi;

impl ZaloApi {
    // Categories
    pub async fn categories(&self) -> Result<Value, BackendError> {
        self.client.get("/v1/zalo/categories").await
    }

    pub async fn save_category(&self, id: Option<&str>, body: &Value) -> Result<Value, BackendError> {
        match id.filter(|s| !s.is_empty()) {
            Some(id) => self.client.send("PUT", format!("/v1/zalo/categories/{}", encode(id)), body).await,
            None => self.client.send("POST", "/v1/zalo/categories", body).await,
        }
    }

    pub async fn delete_category(&self, id: &str) -> Result<(), BackendError> {
        self.client.command("DELETE", format!("/v1/zalo/categories/{}", encode(id)), &Empty {}).await
    }

    pub async fn thread_categories(&self, thread_id: &str) -> Result<Value, BackendError> {
        self.client.get(format!("/v1/zalo/threads/{}/categories", encode(thread_id))).await
    }

    pub async fn set_thread_categories(&self, thread_id: &str, category_ids: &[String]) -> Result<Value, BackendError> {
        self.client
            .send(
                "PUT",
                format!("/v1/zalo/threads/{}/categories", encode(thread_id)),
                &json!({ "categoryIDs": category_ids }),
            )
            .await
    }

    // Remote reminders
    pub async fn reminders(&self, thread_id: &str) -> Result<Value, BackendError> {
        self.client.get(format!("/v1/zalo/threads/{}/reminders", encode(thread_id))).await
    }

    pub async fn create_reminder(&self, thread_id: &str, body: &Value) -> Result<Value, BackendError> {
        self.client.send("POST", format!("/v1/zalo/threads/{}/reminders", encode(thread_id)), body).await
    }

    pub async fn delete_reminder(&self, thread_id: &str, reminder_id: &str) -> Result<(), BackendError> {
        let path = format!("/v1/zalo/threads/{}/reminders/{}", encode(thread_id), encode(reminder_id));
        self.client.command("DELETE", path, &Empty {}).await
    }

    // Local reminders
    pub async fn local_reminders(&self, thread_id: Option<&str>) -> Result<Value, BackendError> {
        let path = match thread_id.filter(|s| !s.is_empty()) {
            Some(id) => format!("/v1/zalo/threads/{}/local-reminders", encode(id)),
            None => "/v1/zalo/local-reminders".into(),
        };
        self.client.get(path).await
    }

    pub async fn save_local_reminder(&self, body: &Value) -> Result<Value, BackendError> {
        self.client.send("PUT", "/v1/zalo/local-reminders", body).await
    }

    pub async fn delete_local_reminder(&self, thread_id: &str, reminder_id: &str) -> Result<(), BackendError> {
        let path = format!("/v1/zalo/threads/{}/local-reminders/{}", encode(thread_id), encode(reminder_id));
        self.client.command("DELETE", path, &Empty {}).await
    }

    // Scheduled messages
    pub async fn scheduled_messages(&self) -> Result<Value, BackendError> {
        self.client.get("/v1/zalo/scheduled").await
    }

    pub async fn create_scheduled_message(&self, body: &Value) -> Result<Value, BackendError> {
        self.client.send("POST", "/v1/zalo/scheduled", body).await
    }

    pub async fn delete_scheduled_message(&self, id: &str) -> Result<(), BackendError> {
        self.client.command("DELETE", format!("/v1/zalo/scheduled/{}", encode(id)), &Empty {}).await
    }

    // Keyword & business auto-replies
    pub async fn keyword_replies(&self) -> Result<Value, BackendError> {
        self.client.get("/v1/zalo/keyword-replies").await
    }

    pub async fn save_keyword_replies(&self, body: &Value) -> Result<Value, BackendError> {
        self.client.send("PUT", "/v1/zalo/keyword-replies", body).await
    }

    pub async fn keyword_reply_status(&self) -> Result<Value, BackendError> {
        self.client.get("/v1/zalo/keyword-replies/status").await
    }

    pub async fn keyword_rules(&self) -> Result<Value, BackendError> {
        self.client.get("/v1/zalo/keyword-rules").await
    }

    pub async fn save_keyword_rule(&self, body: &Value) -> Result<Value, BackendError> {
        self.client.send("POST", "/v1/zalo/keyword-rules", body).await
    }

    pub async fn delete_keyword_rule(&self, rule_id: &str) -> Result<(), BackendError> {
        self.client.command("DELETE", format!("/v1/zalo/keyword-rules/{}", encode(rule_id)), &Empty {}).await
    }

    pub async fn business_auto_replies(&self) -> Result<Value, BackendError> {
        self.client.get("/v1/zalo/business-auto-replies").await
    }

    pub async fn save_business_auto_reply(&self, body: &Value) -> Result<Value, BackendError> {
        self.client.send("PUT", "/v1/zalo/business-auto-replies", body).await
    }

    pub async fn delete_business_auto_reply(&self, id: &str) -> Result<(), BackendError> {
        self.client.command("DELETE", format!("/v1/zalo/business-auto-replies/{}", encode(id)), &Empty {}).await
    }

    // Assistant
    pub async fn assistant_settings(&self) -> Result<Value, BackendError> {
        self.client.get("/v1/zalo/assistant/settings").await
    }

    pub async fn save_assistant_settings(&self, body: &Value) -> Result<Value, BackendError> {
        self.client.send("PUT", "/v1/zalo/assistant/settings", body).await
    }

    pub async fn assistant_read(&self) -> Result<Value, BackendError> {
        self.client.get("/v1/zalo/assistant/read").await
    }

    // Account settings & 2FA
    pub async fn account_settings(&self) -> Result<Value, BackendError> {
        self.client.get("/v1/zalo/settings").await
    }

    pub async fn update_account_settings(&self, body: &Value) -> Result<Value, BackendError> {
        self.client.send("PUT", "/v1/zalo/settings", body).await
    }

    pub async fn update_two_factor(&self, body: &Value) -> Result<Value, BackendError> {
        self.client.send("POST", "/v1/zalo/settings/2fa", body).await
    }
}
