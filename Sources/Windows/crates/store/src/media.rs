//! Loads media bytes from the local backend or an allow-listed CDN.
use std::collections::{HashMap, VecDeque};
use std::sync::{Arc, LazyLock, Mutex, MutexGuard, PoisonError};
use std::time::Duration;

use anyhow::{Context as _, bail, ensure};
use messenger_core::api::BackendClient;
use messenger_core::api::messenger::MessengerApi;
use messenger_core::api::telegram::TelegramApi;
use messenger_core::api::whatsapp::WhatsAppApi;
use messenger_core::usecase::media_url::{
    accepts_instagram_cdn, accepts_zalo_cdn, backend_attachment_id, giphy_id,
};
use ureq::http::header::LOCATION;
use ureq::tls::{RootCerts, TlsConfig};

use crate::Session;
use crate::driver::Driver;

const MAX_BYTES: usize = 30 * 1024 * 1024;
const MAX_REDIRECTS: usize = 10;
const TIMEOUT: Duration = Duration::from_secs(60);

/// Lower-quality URLs to try when a full-size one fails, by full-size URL.
pub(crate) type Fallbacks = Arc<Mutex<HashMap<String, String>>>;

/// Cloneable, `Send` handle for one session's media.
#[derive(Clone)]
pub struct MediaFetcher {
    source: Source,
}

#[derive(Clone)]
enum Source {
    /// Messenger: the backend downloads with the account's session and checks the URL itself.
    Backend(Option<BackendClient>),
    /// WhatsApp: the backend serves relative `/v1/whatsapp/...` media routes scoped to the account.
    WhatsApp(Option<BackendClient>),
    /// Telegram: the backend serves relative `/v1/telegram/...` avatar/media routes scoped to the account.
    Telegram(Option<BackendClient>),
    /// Public URLs, loaded without cookies from the provider's own hosts only.
    Cdn { accepts: fn(&str) -> bool, fallbacks: Fallbacks },
}

impl MediaFetcher {
    /// Resolves backend media URLs over the socket and `https` URLs over the network.
    pub async fn fetch(&self, url: &str) -> anyhow::Result<Vec<u8>> {
        if let Some(bytes) = SEEDS.get(url) {
            return Ok(bytes.to_vec());
        }
        match &self.source {
            Source::Backend(client) => {
                let api = MessengerApi::new(client.clone().context("the backend is not running")?);
                Ok(if let Some(id) = giphy_id(url) {
                    api.giphy_preview(id).await?
                } else if let Some(id) = backend_attachment_id(url) {
                    api.media(&id).await?
                } else if url.starts_with("https://") || url.starts_with("http://") {
                    api.media_url(url).await?
                } else {
                    bail!("unsupported media URL")
                })
            }
            Source::WhatsApp(client) => {
                let api = WhatsAppApi::new(client.clone().context("the backend is not running")?);
                Ok(api.media_url(url).await?)
            }
            Source::Telegram(client) => {
                let api = TelegramApi::new(client.clone().context("the backend is not running")?);
                Ok(api.media_url(url).await?)
            }
            Source::Cdn { accepts, fallbacks } => {
                let (accepts, url) = (*accepts, url.to_owned());
                let fallback = lock(fallbacks).get(&url).cloned();
                blocking::unblock(move || {
                    download(&url, accepts, get).or_else(|error| match fallback {
                        Some(preview) => download(&preview, accepts, get),
                        None => Err(error),
                    })
                })
                .await
            }
        }
    }
}

pub(crate) fn fetcher(s: &Session) -> MediaFetcher {
    let source = match &s.driver {
        Driver::Messenger(state) => Source::Backend(state.client()),
        Driver::Instagram(_) => Source::Cdn { accepts: accepts_instagram_cdn, fallbacks: Fallbacks::default() },
        Driver::Zalo(state) => Source::Cdn { accepts: accepts_zalo_cdn, fallbacks: state.fallbacks.clone() },
        Driver::Telegram(state) => {
            Source::Telegram(state.core.client.clone().zip(s.account_id.clone()).map(|(c, a)| c.scoped(a)))
        }
        Driver::WhatsApp(state) => {
            Source::WhatsApp(state.core.client.clone().zip(s.account_id.clone()).map(|(c, a)| c.scoped(a)))
        }
    };
    MediaFetcher { source }
}

pub(crate) fn media_url(s: &Session, attachment_id: &str) -> Option<String> {
    match &s.driver {
        Driver::Messenger(_) => (!attachment_id.is_empty()).then(|| {
            // Percent-encode what would change the URL's meaning; ids such as `mid.$cAA:0` stay readable.
            let mut url = String::from("messengernative-media://media/");
            for byte in attachment_id.bytes() {
                if byte.is_ascii_alphanumeric() || b"-._~$:".contains(&byte) {
                    url.push(byte as char);
                } else {
                    url.push_str(&format!("%{byte:02X}"));
                }
            }
            url
        }),
        Driver::Instagram(_) => accepts_instagram_cdn(attachment_id).then(|| attachment_id.to_owned()),
        Driver::WhatsApp(_) => attachment_id.starts_with("/v1/whatsapp/").then(|| attachment_id.to_owned()),
        Driver::Telegram(_) => attachment_id.starts_with("/v1/telegram/").then(|| attachment_id.to_owned()),
        Driver::Zalo(_) => None,
    }
}

// ---------------------------------------------------------------------------------------------
// Seeded entries

static SEEDS: LazyLock<Seeds> = LazyLock::new(Seeds::default);

/// Makes `fetch` answer `url` with `bytes`, for previews of images that are still being sent.
/// Kept in memory; the oldest entries make room for new ones.
pub(crate) fn seed(url: &str, bytes: Arc<[u8]>) {
    SEEDS.insert(url, bytes);
}

/// Forgets seeded entries; call on sign-out.
pub(crate) fn clear() {
    lock(&SEEDS.0).clear();
}

#[derive(Default)]
struct Seeds(Mutex<VecDeque<(String, Arc<[u8]>)>>);

impl Seeds {
    const COUNT: usize = 32;
    const BYTES: usize = 64 * 1024 * 1024;

    fn get(&self, url: &str) -> Option<Arc<[u8]>> {
        lock(&self.0).iter().find(|(key, _)| key == url).map(|(_, bytes)| bytes.clone())
    }

    fn insert(&self, url: &str, bytes: Arc<[u8]>) {
        let mut entries = lock(&self.0);
        entries.retain(|(key, _)| key != url);
        entries.push_back((url.to_owned(), bytes));
        while entries.len() > Self::COUNT || entries.iter().map(|(_, bytes)| bytes.len()).sum::<usize>() > Self::BYTES {
            entries.pop_front();
        }
    }
}

fn lock<T>(mutex: &Mutex<T>) -> MutexGuard<'_, T> {
    mutex.lock().unwrap_or_else(PoisonError::into_inner)
}

// ---------------------------------------------------------------------------------------------
// Downloads

enum Hop {
    Body(Vec<u8>),
    Redirect(String),
}

/// Follows redirects itself so that every hop passes the allow-list before it is contacted.
fn download(url: &str, accepts: fn(&str) -> bool, get: impl Fn(&str) -> anyhow::Result<Hop>) -> anyhow::Result<Vec<u8>> {
    let mut url = url::Url::parse(url)?;
    for _ in 0..=MAX_REDIRECTS {
        ensure!(accepts(url.as_str()), "the media host is not allowed");
        match get(url.as_str())? {
            Hop::Body(bytes) => return Ok(bytes),
            Hop::Redirect(location) => url = url.join(&location)?,
        }
    }
    bail!("too many redirects")
}

// The provider that supports post-quantum key exchange needs CMake and NASM to build.
#[allow(deprecated)]
fn get(url: &str) -> anyhow::Result<Hop> {
    static AGENT: LazyLock<ureq::Agent> = LazyLock::new(|| {
        let tls = TlsConfig::builder()
            .root_certs(RootCerts::PlatformVerifier)
            .unversioned_rustls_crypto_provider(Arc::new(rustls::crypto::ring::default_provider()))
            .build();
        ureq::Agent::config_builder()
            .https_only(true)
            .max_redirects(0)
            .http_status_as_error(false)
            .timeout_global(Some(TIMEOUT))
            .tls_config(tls)
            .build()
            .into()
    });
    let mut response = AGENT.get(url).call()?;
    let status = response.status();
    if status.is_redirection()
        && let Some(location) = response.headers().get(LOCATION)
    {
        return Ok(Hop::Redirect(location.to_str()?.to_owned()));
    }
    ensure!(status.is_success(), "the media host answered HTTP {}", status.as_u16());
    Ok(Hop::Body(response.body_mut().with_config().limit(MAX_BYTES as u64).read_to_vec()?))
}

#[cfg(test)]
mod tests {
    use std::cell::RefCell;

    use messenger_core::model::ProviderId;

    use super::*;

    #[test]
    fn every_hop_must_be_allowed() {
        let visited = RefCell::new(Vec::new());
        let run = |start: &str, accepts: fn(&str) -> bool| {
            visited.borrow_mut().clear();
            download(start, accepts, |url| {
                visited.borrow_mut().push(url.to_owned());
                Ok(match url {
                    "https://a.fbcdn.net/ok" => Hop::Body(vec![1]),
                    "https://a.fbcdn.net/relative" => Hop::Redirect("/ok".into()),
                    "https://a.fbcdn.net/away" => Hop::Redirect("https://fbcdn.net.evil.test/x".into()),
                    "https://a.fbcdn.net/plain" => Hop::Redirect("http://a.fbcdn.net/ok".into()),
                    "https://a.fbcdn.net/slashes" => Hop::Redirect("//evil.test/ok".into()),
                    _ => Hop::Redirect(url.to_owned()),
                })
            })
        };
        assert_eq!(run("https://a.fbcdn.net/relative", accepts_instagram_cdn).unwrap(), [1]);
        for refused in ["away", "plain", "slashes"] {
            assert!(run(&format!("https://a.fbcdn.net/{refused}"), accepts_instagram_cdn).is_err());
            assert_eq!(visited.borrow().len(), 1, "{refused} was followed");
        }
        assert!(run("https://a.fbcdn.net/ok", accepts_zalo_cdn).is_err());
        assert!(run("http://a.fbcdn.net/ok", accepts_instagram_cdn).is_err());
        assert!(visited.borrow().is_empty());
        assert!(run("https://a.fbcdn.net/loop", accepts_instagram_cdn).is_err());
        assert_eq!(visited.borrow().len(), MAX_REDIRECTS + 1);
    }

    #[test]
    fn seeds_are_bounded() {
        let seeds = Seeds::default();
        for index in 0..40 {
            seeds.insert(&index.to_string(), Arc::new([index]));
        }
        assert!(seeds.get("7").is_none());
        assert_eq!(seeds.get("39").as_deref(), Some(&[39][..]));
        seeds.insert("big", vec![0; Seeds::BYTES].into());
        assert!(seeds.get("39").is_none() && seeds.get("big").is_some());
    }

    #[test]
    fn urls_for_attachment_ids() {
        let url = |provider, id: &str| media_url(&Session::new(provider), id);
        let messenger = url(ProviderId::Messenger, "mid.$cA/A:0").unwrap();
        assert_eq!(messenger, "messengernative-media://media/mid.$cA%2FA:0");
        assert_eq!(backend_attachment_id(&messenger).as_deref(), Some("mid.$cA/A:0"));
        assert_eq!(url(ProviderId::Messenger, ""), None);
        assert!(url(ProviderId::Instagram, "https://a.cdninstagram.com/x").is_some());
        assert_eq!(url(ProviderId::Instagram, "https://cdninstagram.com.evil.test/x"), None);
        assert_eq!(url(ProviderId::Zalo, "https://zadn.vn/x"), None);
    }
}
