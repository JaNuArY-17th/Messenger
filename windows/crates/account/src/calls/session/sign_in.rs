//! Getting the page signed in as this account: saved cookies first, then the provider's sign-in page.
use std::time::{Instant, SystemTime, UNIX_EPOCH};

use gpui_kit::*;
use messenger_core::model::{AccountId, CallPhase};
use messenger_core::process::{data_root, provider_dir};
use messenger_core::secrets::SessionStore;

use super::CallSession;
use crate::calls::site;
use crate::web::Page;

impl CallSession {
    /// Signs the page in with the saved session when it is not already, then loads it.
    pub(super) async fn prepare(this: &Entity<Self>, page: &Page, cx: &mut AsyncApp) {
        let account = this.update(cx, |this, _| this.account.clone());
        if !account_matches(page, &account).await {
            restore_cookies(page, &account, cx).await;
        }
        this.update(cx, |this, cx| {
            if this.stopped {
                return;
            }
            if this.pending.is_some() {
                this.open_pending(cx);
            } else {
                let home = this.home();
                this.navigate(home);
            }
        });
    }

    pub(super) fn open_pending(&mut self, cx: &mut Context<Self>) {
        let Some(url) = self.pending.as_ref().map(|destination| destination.url.clone()) else { return };
        self.phase = CallPhase::Opening;
        self.requested_at = Instant::now();
        self.media_allowed = true;
        self.retried_navigation = false;
        self.navigate(&url);
        cx.notify();
    }

    /// Shows the provider's sign-in page in the call window.
    pub fn authenticate(&mut self, cx: &mut Context<Self>) {
        if !self.signing_in && self.page.is_some() {
            self.revoke();
            self.signing_in = true;
            self.showing_web = true;
            self.video_visible = false;
            self.pending = None;
            self.phase = CallPhase::SignIn;
            let home = self.home();
            self.navigate(home);
            self.apply_bounds();
            cx.notify();
        }
        self.show(cx);
    }

    pub(super) fn finish_sign_in(&mut self, cx: &mut Context<Self>) {
        self.signing_in = false;
        self.showing_web = false;
        match self.retry.clone() {
            Some(destination) => {
                self.title = destination.title.clone();
                self.pending = Some(destination);
                self.open_pending(cx);
            }
            None => self.phase = CallPhase::Listening,
        }
        self.apply_bounds();
        cx.notify();
    }

    pub(super) fn page_loaded(&mut self, cx: &mut Context<Self>) {
        self.loaded = true;
        self.has_loaded_once = true;
        let Some(page) = self.page.clone() else { return };
        if site::trusted(self.account.provider, &page.url()) {
            return;
        }
        // Off the provider, on Facebook's sign-in: go back once the right account is signed in.
        self.phase = CallPhase::SignIn;
        cx.notify();
        let account = self.account.clone();
        cx.spawn(async move |this, cx| {
            if account_matches(&page, &account).await {
                let _ = this.update(cx, |this, _| {
                    if !this.stopped {
                        let home = this.home();
                        this.navigate(home);
                    }
                });
            }
        })
        .detach();
    }
}

/// Whether the page is signed in as this account.
pub(super) async fn account_matches(page: &Page, account: &AccountId) -> bool {
    let name = site::account_cookie(account.provider);
    page.cookies().await.iter().any(|cookie| {
        cookie.name == name
            && cookie.value == account.value
            && site::accepts_cookie_domain(account.provider, &cookie.domain)
    })
}

/// Copies the saved session's cookies into the page. Returns whether that signed it in.
pub(super) async fn restore_cookies(page: &Page, account: &AccountId, cx: &mut AsyncApp) -> bool {
    let provider = account.provider;
    let saved = cx.background_spawn(async move {
        anyhow::Ok(SessionStore::new(provider_dir(&data_root()?, provider)).load(provider)?)
    });
    let session = match saved.await {
        Ok(Some(session)) => session,
        Ok(None) => return false,
        Err(error) => {
            log::warn!("could not read the saved {provider} session: {error:#}");
            return false;
        }
    };
    if session.account_id.as_deref() != Some(account.value.as_str())
        || !site::accepts_platform(provider, &session.platform)
    {
        return false;
    }
    let now = SystemTime::now().duration_since(UNIX_EPOCH).map_or(0, |elapsed| elapsed.as_secs());
    let expires = (now + 60 * 60 * 24 * 30) as f64;
    for domain in site::cookie_domains(provider) {
        for (name, value) in session.cookies.iter() {
            if !site::cookie_names(provider).contains(&name) || value.is_empty() {
                continue;
            }
            // Page scripts never need the two secrets that prove the sign-in.
            let http_only = matches!(name, "xs" | "sessionid");
            if page.set_cookie(name, value, domain, http_only, expires).is_err() {
                log::warn!("could not restore a {provider} cookie");
            }
        }
    }
    account_matches(page, account).await
}
