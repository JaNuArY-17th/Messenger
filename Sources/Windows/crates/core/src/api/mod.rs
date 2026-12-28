//! Typed async clients for the backend's local HTTP API.
//!
//! Get a [`BackendClient`] from [`crate::process::BackendProcess::client`], then wrap it in the
//! provider's API: [`messenger::MessengerApi`], [`instagram::InstagramApi`], [`zalo::ZaloApi`],
//! [`telegram::TelegramApi`] or [`whatsapp::WhatsAppApi`].
//! Dropping a future does not cancel a request that is already running.

pub mod instagram;
pub mod messenger;
pub mod telegram;
pub mod whatsapp;
pub mod zalo;

use std::path::PathBuf;

use serde::de::{DeserializeOwned, IgnoredAny};
use serde::{Deserialize, Serialize};

pub use crate::transport::BackendError;
use crate::transport::UnixHttpTransport;

/// Connection to one provider's backend.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct BackendClient {
    pub socket_path: PathBuf,
    /// Signed-in account. The backend refuses requests for any other account with HTTP 409.
    pub account_id: Option<String>,
}

/// Answer of `GET /v1/health`.
#[derive(Clone, Debug, Default, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Health {
    /// `ready` once requests are served.
    pub status: String,
    /// Link to the provider, such as `connected`, `connecting` or `disconnected`.
    pub connection_status: String,
    pub protocol_version: i64,
}

/// Body of requests without parameters.
#[derive(Serialize)]
pub(crate) struct Empty {}

/// Answers that carry only a state.
#[derive(Deserialize)]
pub(crate) struct State {
    pub state: String,
}

impl BackendClient {
    pub fn new(socket_path: impl Into<PathBuf>, account_id: Option<String>) -> Self {
        Self { socket_path: socket_path.into(), account_id }
    }

    /// The same backend, for another account.
    pub fn scoped(&self, account_id: impl Into<String>) -> Self {
        Self { account_id: Some(account_id.into()), ..self.clone() }
    }

    pub async fn health(&self) -> Result<Health, BackendError> {
        self.get("/v1/health").await
    }

    /// Sends a request built on the blocking pool and returns the raw body.
    pub(crate) async fn run<F>(&self, build: F) -> Result<Vec<u8>, BackendError>
    where
        F: FnOnce() -> Result<(&'static str, String, Option<Vec<u8>>), BackendError> + Send + 'static,
    {
        let Self { socket_path, account_id } = self.clone();
        blocking::unblock(move || {
            let (method, path, body) = build()?;
            UnixHttpTransport::new(socket_path).request(method, &path, body.as_deref(), account_id.as_deref())
        })
        .await
    }

    /// Fetches binary data.
    pub(crate) async fn bytes(&self, path: String) -> Result<Vec<u8>, BackendError> {
        self.run(move || Ok(("GET", path, None))).await
    }

    pub(crate) async fn get<T: DeserializeOwned>(&self, path: impl Into<String>) -> Result<T, BackendError> {
        decode(&self.bytes(path.into()).await?)
    }

    pub(crate) async fn send<T: DeserializeOwned>(
        &self,
        method: &'static str,
        path: impl Into<String>,
        body: &impl Serialize,
    ) -> Result<T, BackendError> {
        let (path, body) = (path.into(), encode_body(body)?);
        decode(&self.run(move || Ok((method, path, Some(body)))).await?)
    }

    /// Sends a request whose answer has nothing to read beyond success.
    pub(crate) async fn command(
        &self,
        method: &'static str,
        path: impl Into<String>,
        body: &impl Serialize,
    ) -> Result<(), BackendError> {
        self.send::<IgnoredAny>(method, path, body).await.map(|_| ())
    }
}

pub(crate) fn encode_body(body: &impl Serialize) -> Result<Vec<u8>, BackendError> {
    serde_json::to_vec(body).map_err(|_| BackendError::InvalidRequest("cannot be encoded"))
}

/// Drops serde's message, which can quote values from the response.
pub(crate) fn decode<T: DeserializeOwned>(body: &[u8]) -> Result<T, BackendError> {
    serde_json::from_slice(body).map_err(|_| BackendError::InvalidResponse)
}

/// Percent-encodes text for a path segment or query value.
pub(crate) fn encode(text: &str) -> String {
    use std::fmt::Write;
    let mut encoded = String::with_capacity(text.len());
    for byte in text.bytes() {
        if byte.is_ascii_alphanumeric() || b"-._~".contains(&byte) {
            encoded.push(byte as char);
        } else {
            let _ = write!(encoded, "%{byte:02X}");
        }
    }
    encoded
}

#[cfg(test)]
pub(crate) mod testing {
    use super::*;
    use crate::transport::testing::{FakeServer, ok, serve};

    /// A client whose requests are answered with `responses`, in order.
    pub fn client(responses: &[&str]) -> (BackendClient, FakeServer) {
        let server = serve(responses.iter().map(|json| ok(json)).collect());
        (BackendClient::new(&server.path, Some("42".into())), server)
    }

    impl FakeServer {
        /// Request line without the protocol, and the body, of the next request.
        pub fn next(&self) -> (String, String) {
            let raw = self.requests.recv().unwrap();
            let (head, body) = raw.split_once("\r\n\r\n").unwrap();
            let line = head.lines().next().unwrap();
            (line.trim_end_matches(" HTTP/1.1").to_owned(), body.to_owned())
        }
    }

    pub fn wait<T>(future: impl Future<Output = T>) -> T {
        futures_lite::future::block_on(future)
    }
}

#[cfg(test)]
mod tests {
    use super::testing::{client, wait};
    use super::*;

    #[test]
    fn encodes_everything_outside_the_unreserved_set() {
        assert_eq!(encode("mid.$cA/ B+ế~"), "mid.%24cA%2F%20B%2B%E1%BA%BF~");
    }

    #[test]
    fn health_and_unexpected_shapes() {
        let (client, server) =
            client(&[r#"{"status":"ready","connectionStatus":"connected","protocolVersion":1}"#, r#"["secret"]"#]);
        let health = wait(client.health()).unwrap();
        assert_eq!((health.status.as_str(), health.protocol_version), ("ready", 1));
        assert_eq!(server.next(), ("GET /v1/health".into(), String::new()));
        assert_eq!(wait(client.health()), Err(BackendError::InvalidResponse));
        assert_eq!(client.scoped("7").account_id.as_deref(), Some("7"));
    }
}
