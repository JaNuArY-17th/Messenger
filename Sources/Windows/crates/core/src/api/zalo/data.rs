//! Zalo backup import/export, SQLite backup, data storage stats, and Phone Sync v2.
use serde_json::Value;

use super::super::{BackendError, Empty, encode};
use super::ZaloApi;

impl ZaloApi {
    // Backup import
    pub async fn start_backup_import(&self, body: &Value) -> Result<Value, BackendError> {
        self.client.send("POST", "/v1/zalo/backup/import", body).await
    }

    pub async fn start_legacy_backup_import(&self, body: &Value) -> Result<Value, BackendError> {
        self.client.send("POST", "/v1/zalo/backup/import-legacy", body).await
    }

    pub async fn current_backup_import(&self) -> Result<Value, BackendError> {
        self.client.get("/v1/zalo/backup/import").await
    }

    pub async fn backup_import_status(&self, job_id: &str) -> Result<Value, BackendError> {
        self.client.get(format!("/v1/zalo/backup/import/{}", encode(job_id))).await
    }

    pub async fn cancel_backup_import(&self, job_id: &str) -> Result<(), BackendError> {
        self.client
            .command("POST", format!("/v1/zalo/backup/import/{}/cancel", encode(job_id)), &Empty {})
            .await
    }

    // Data storage & export
    pub async fn sqlite_backup(&self, body: &Value) -> Result<Value, BackendError> {
        self.client.send("POST", "/v1/zalo/data/sqlite-backup", body).await
    }

    pub async fn restore_sqlite_backup(&self, body: &Value) -> Result<Value, BackendError> {
        self.client.send("PUT", "/v1/zalo/data/sqlite-backup", body).await
    }

    pub async fn data_storage_stats(&self) -> Result<Value, BackendError> {
        self.client.get("/v1/zalo/data/storage").await
    }

    pub async fn export_data(&self, body: &Value) -> Result<Value, BackendError> {
        self.client.send("POST", "/v1/zalo/data/export", body).await
    }

    // Phone Sync v2
    pub async fn phone_sync_v2_plan(&self) -> Result<Value, BackendError> {
        self.client.get("/v1/zalo/phone-sync/v2/plan").await
    }

    pub async fn phone_sync_v2_start(&self, body: &Value) -> Result<Value, BackendError> {
        self.client.send("POST", "/v1/zalo/phone-sync/v2/start", body).await
    }

    pub async fn phone_sync_v2_status(&self) -> Result<Value, BackendError> {
        self.client.get("/v1/zalo/phone-sync/v2/status").await
    }

    pub async fn phone_sync_v2_cancel(&self) -> Result<(), BackendError> {
        self.client.command("POST", "/v1/zalo/phone-sync/v2/cancel", &Empty {}).await
    }
}
