//! Zalo sticker search, packs, recent stickers, sending, and custom sticker packs.
use serde_json::Value;

use super::super::{BackendError, encode};
use super::{ZaloApi, ZaloSendResult};

impl ZaloApi {
    pub async fn search_stickers(&self, query: &str) -> Result<Value, BackendError> {
        self.client.get(format!("/v1/zalo/stickers?q={}", encode(query))).await
    }

    pub async fn sticker_packs(&self) -> Result<Value, BackendError> {
        self.client.get("/v1/zalo/stickers/packs").await
    }

    pub async fn sticker_pack(&self, pack_id: &str) -> Result<Value, BackendError> {
        self.client.get(format!("/v1/zalo/stickers/packs/{}", encode(pack_id))).await
    }

    pub async fn recent_stickers(&self) -> Result<Value, BackendError> {
        self.client.get("/v1/zalo/stickers/recent").await
    }

    pub async fn send_sticker(&self, thread_id: &str, body: &Value) -> Result<ZaloSendResult, BackendError> {
        self.client.send("POST", format!("/v1/zalo/stickers/send/{}", encode(thread_id)), body).await
    }

    pub async fn custom_sticker_packs(&self) -> Result<Value, BackendError> {
        self.client.get("/v1/zalo/custom-sticker-packs").await
    }

    pub async fn save_custom_sticker_packs(&self, packs: &Value) -> Result<Value, BackendError> {
        self.client.send("PUT", "/v1/zalo/custom-sticker-packs", packs).await
    }
}
