//! Zalo groups, invitations, links, pending members, boards, notes, and polls.
use serde_json::{Value, json};

use super::super::{BackendError, Empty, encode};
use super::ZaloApi;

impl ZaloApi {
    pub async fn groups(&self) -> Result<Value, BackendError> {
        self.client.get("/v1/zalo/groups").await
    }

    pub async fn create_group(&self, body: &Value) -> Result<Value, BackendError> {
        self.client.send("POST", "/v1/zalo/groups", body).await
    }

    pub async fn manage_group_members(&self, group_id: &str, body: &Value) -> Result<Value, BackendError> {
        self.client.send("POST", format!("/v1/zalo/groups/{}/members", encode(group_id)), body).await
    }

    pub async fn rename_group(&self, group_id: &str, name: &str) -> Result<Value, BackendError> {
        self.client
            .send("PUT", format!("/v1/zalo/groups/{}/name", encode(group_id)), &json!({ "name": name }))
            .await
    }

    pub async fn leave_group(&self, group_id: &str) -> Result<Value, BackendError> {
        self.client.send("POST", format!("/v1/zalo/groups/{}/leave", encode(group_id)), &Empty {}).await
    }

    pub async fn disband_group(&self, group_id: &str) -> Result<(), BackendError> {
        self.client.command("DELETE", format!("/v1/zalo/groups/{}", encode(group_id)), &Empty {}).await
    }

    pub async fn group_invitations(&self) -> Result<Value, BackendError> {
        self.client.get("/v1/zalo/group-invitations").await
    }

    pub async fn join_group_invitation(&self, invitation_id: &str) -> Result<Value, BackendError> {
        self.client
            .send("POST", format!("/v1/zalo/group-invitations/{}/join", encode(invitation_id)), &Empty {})
            .await
    }

    pub async fn reject_group_invitation(&self, invitation_id: &str) -> Result<(), BackendError> {
        self.client
            .command("DELETE", format!("/v1/zalo/group-invitations/{}", encode(invitation_id)), &Empty {})
            .await
    }

    pub async fn group_invites(&self) -> Result<Value, BackendError> {
        self.client.get("/v1/zalo/groups/invites").await
    }

    pub async fn join_group_invite(&self, invite_id: &str) -> Result<Value, BackendError> {
        self.client
            .send("POST", format!("/v1/zalo/groups/invites/{}/join", encode(invite_id)), &Empty {})
            .await
    }

    pub async fn group_board(&self, group_id: &str) -> Result<Value, BackendError> {
        self.client.get(format!("/v1/zalo/groups/{}/board", encode(group_id))).await
    }

    pub async fn group_link(&self, group_id: &str) -> Result<Value, BackendError> {
        self.client.get(format!("/v1/zalo/groups/{}/link", encode(group_id))).await
    }

    pub async fn enable_group_link(&self, group_id: &str) -> Result<Value, BackendError> {
        self.client.send("POST", format!("/v1/zalo/groups/{}/link", encode(group_id)), &Empty {}).await
    }

    pub async fn disable_group_link(&self, group_id: &str) -> Result<(), BackendError> {
        self.client.command("DELETE", format!("/v1/zalo/groups/{}/link", encode(group_id)), &Empty {}).await
    }

    pub async fn group_pending_members(&self, group_id: &str) -> Result<Value, BackendError> {
        self.client.get(format!("/v1/zalo/groups/{}/pending", encode(group_id))).await
    }

    pub async fn create_group_note(&self, group_id: &str, body: &Value) -> Result<Value, BackendError> {
        self.client.send("POST", format!("/v1/zalo/groups/{}/notes", encode(group_id)), body).await
    }

    pub async fn create_poll(&self, group_id: &str, body: &Value) -> Result<Value, BackendError> {
        self.client.send("POST", format!("/v1/zalo/groups/{}/polls", encode(group_id)), body).await
    }

    pub async fn poll_detail(&self, poll_id: &str) -> Result<Value, BackendError> {
        self.client.get(format!("/v1/zalo/polls/{}", encode(poll_id))).await
    }

    pub async fn vote_poll(&self, poll_id: &str, option_ids: &[i64]) -> Result<Value, BackendError> {
        self.client
            .send("POST", format!("/v1/zalo/polls/{}/vote", encode(poll_id)), &json!({ "optionIDs": option_ids }))
            .await
    }

    pub async fn lock_poll(&self, poll_id: &str) -> Result<Value, BackendError> {
        self.client.send("POST", format!("/v1/zalo/polls/{}/lock", encode(poll_id)), &Empty {}).await
    }
}
