//! Zalo call signaling endpoints (native WASAPI/MediaFoundation/UDP media lives in the Windows app).
use serde_json::Value;

use super::super::BackendError;
use super::ZaloApi;

impl ZaloApi {
    pub async fn call_signal(&self, body: &Value) -> Result<Value, BackendError> {
        self.client.send("POST", "/v1/zalo/calls/signal", body).await
    }

    pub async fn call_group_session(&self, body: &Value) -> Result<Value, BackendError> {
        self.client.send("POST", "/v1/zalo/calls/group-session", body).await
    }

    pub async fn call_controls(&self, body: &Value) -> Result<Value, BackendError> {
        self.client.send("POST", "/v1/zalo/calls/controls", body).await
    }
}
