//! Zalo contacts, friends, online status, requests, blocklist, phone lookup, profile, and aliases.
use serde_json::Value;

use super::super::{BackendError, Empty, encode};
use super::ZaloApi;

impl ZaloApi {
    pub async fn profile(&self, user_id: &str) -> Result<Value, BackendError> {
        self.client.get(format!("/v1/zalo/profile/{}", encode(user_id))).await
    }

    pub async fn friends(&self) -> Result<Value, BackendError> {
        self.client.get("/v1/zalo/friends").await
    }

    pub async fn friends_online(&self) -> Result<Value, BackendError> {
        self.client.get("/v1/zalo/friends/online").await
    }

    pub async fn lookup_phone(&self, phone: &str) -> Result<Value, BackendError> {
        self.client.get(format!("/v1/zalo/lookup-phone?phone={}", encode(phone))).await
    }

    pub async fn friend_requests(&self) -> Result<Value, BackendError> {
        self.client.get("/v1/zalo/friend-requests").await
    }

    /// Actions supported by backend: `accept`, `reject`, `undo`, `send`, `remove`, `block`, `unblock`.
    pub async fn friend_action(&self, user_id: &str, action: &str, body: Option<&Value>) -> Result<Value, BackendError> {
        let path = format!("/v1/zalo/friends/{}/{}", encode(user_id), encode(action));
        match body {
            Some(payload) => self.client.send("POST", path, payload).await,
            None => self.client.send("POST", path, &Empty {}).await,
        }
    }

    pub async fn blocklist(&self) -> Result<Value, BackendError> {
        self.client.get("/v1/zalo/blocklist").await
    }

    pub async fn aliases(&self) -> Result<Value, BackendError> {
        self.client.get("/v1/zalo/aliases").await
    }
}
