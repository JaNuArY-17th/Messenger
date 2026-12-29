//! QR sign-in, the polling loop and the inbox. The backend keeps the saved Zalo session.
use std::sync::Arc;
use std::time::Duration;

use anyhow::{Context as _, bail};
use gpui_kit::*;
use messenger_core::api::BackendError;
use messenger_core::api::zalo::{ZaloConnectionStatus, ZaloLogin};
use messenger_core::l10n::language;
use messenger_core::model::*;
use messenger_core::usecase::backoff::RetryBackoff;

use super::conversation::load_messages;
use super::{Live, api, live_mut, phone_sync};
use crate::remote::{self, Job, core, core_mut, set_threads, sleep, text};
use crate::{ConnectionState, LoginRequest, Session, ThreadAction, network};

const PROVIDER: ProviderId = ProviderId::Zalo;
const POLL: Duration = Duration::from_secs(2);
/// Seconds a QR code is polled for; Zalo's codes expire earlier.
const QR_POLLS: u32 = 190;

fn sign_in_title() -> String {
    text("Đăng nhập Zalo", "Sign in to Zalo")
}

pub(crate) fn start(s: &mut Session, cx: &mut Context<Session>) {
    if s.auth == AuthState::Ready && core(s).process.is_running() {
        return;
    }
    s.auth = AuthState::Loading;
    cx.notify();
    let process = core(s).process.clone();
    let task = cx.spawn(async move |this, cx| {
        let started = async {
            process.start().await?;
            process.client(None).context("the backend is not running")
        };
        let client = match started.await {
            Ok(client) => client,
            Err(error) => {
                let auth = remote::needs_auth(
                    PROVIDER,
                    text("Zalo không khả dụng", "Zalo unavailable"),
                    text("Kiểm tra dịch vụ nền rồi thử lại.", "Check the local backend and try again."),
                    Some(error.to_string()),
                );
                return drop(this.update(cx, |s, cx| (s.auth = auth, cx.notify())));
            }
        };
        let _ = this.update(cx, |s, _| core_mut(s).client = Some(client.clone()));
        let mut result = restore(&client, cx).await;
        if result.is_err() {
            sleep(cx, Duration::from_millis(1500)).await;
            result = restore(&client, cx).await;
        }
        let _ = this.update(cx, |s, cx| {
            let (message, error) = match result {
                Ok(Some(login)) => return activate(s, login, cx),
                Ok(None) => (String::new(), None),
                Err(error) => (
                    text(
                        "Hiện không khôi phục được phiên Zalo đã lưu.",
                        "Could not restore your saved Zalo session right now.",
                    ),
                    Some(error.to_string()),
                ),
            };
            s.auth = remote::needs_auth(PROVIDER, sign_in_title(), message, error);
            cx.notify();
        });
    });
    core_mut(s).startup = Some(task);
}

/// Signs in with the backend's saved session. `None` when there is none or Zalo rejected it.
async fn restore(
    client: &messenger_core::api::BackendClient,
    cx: &mut AsyncApp,
) -> Result<Option<ZaloLogin>, BackendError> {
    let client = client.clone();
    match cx.background_spawn(async move { api(client).restore().await }).await {
        Ok(login) => Ok(Some(login).filter(|login| !login.user_id.is_empty())),
        Err(error) if error.status() == Some(401) => Ok(None),
        Err(error) => Err(error),
    }
}

fn activate(s: &mut Session, login: ZaloLogin, cx: &mut Context<Session>) {
    let profile = MessagingProfile {
        name: login.name,
        avatar_url: Some(login.avatar_url).filter(|url| !url.is_empty()),
        ..Default::default()
    };
    if s.account_id.as_ref() != Some(&login.user_id) {
        *live_mut(s) = Live::default();
    }
    remote::activate(s, login.user_id, profile, cx);
    s.connection = ConnectionState::Syncing;
    start_events(s, cx);
    remote::live_mut(s).network = Some(network::watch(cx, |s, online, cx| {
        if online {
            start_events(s, cx);
        } else {
            set_disconnected(s, ConnectionState::Offline);
            cx.notify();
        }
    }));
}

// ---------------------------------------------------------------------------------------------
// QR sign-in

pub(crate) fn sign_in(s: &mut Session, request: LoginRequest, cx: &mut Context<Session>) {
    if !matches!(request, LoginRequest::Qr) {
        return;
    }
    s.login = Default::default();
    s.login.busy = true;
    cx.notify();
    let task = cx.spawn(async move |this, cx| {
        let result = scan_qr(&this, cx).await;
        let _ = this.update(cx, |s, cx| {
            match result {
                Ok(login) => activate(s, login, cx),
                Err(error) => {
                    s.login = Default::default();
                    s.login.error = Some(error.to_string());
                }
            }
            cx.notify();
        });
    });
    core_mut(s).login = Some(task);
}

/// Shows QR codes until one is confirmed on the phone.
async fn scan_qr(this: &WeakEntity<Session>, cx: &mut AsyncApp) -> anyhow::Result<ZaloLogin> {
    let (client, logout) = this.update(cx, |s, _| (core(s).client.clone(), core_mut(s).logout.take()))?;
    if let Some(logout) = logout {
        let _ = logout.recv().await;
    }
    let client = client.context("the backend is not running")?;
    let starting = client.clone();
    cx.background_spawn(async move { api(starting).start_qr_login().await }).await?;
    let result = async {
        for _ in 0..QR_POLLS {
            let polled = client.clone();
            let login = cx.background_spawn(async move { api(polled).login_status().await }).await?;
            match login.state.as_str() {
                "connected" if !login.user_id.is_empty() => return Ok(login),
                "failed" | "expired" => break,
                _ => {}
            }
            this.update(cx, |s, cx| show_qr(s, &login, cx))?;
            sleep(cx, Duration::from_secs(1)).await;
        }
        bail!(text("Đăng nhập Zalo thất bại. Hãy thử lại.", "Zalo sign-in failed. Please try again."))
    }
    .await;
    if result.is_err() {
        cx.background_spawn(async move { api(client).cancel_login().await.ok() }).await;
    }
    result
}

fn show_qr(s: &mut Session, login: &ZaloLogin, cx: &mut Context<Session>) {
    let is_scanned = login.state == "scanned";
    let image = decode_image(&login.image).filter(|_| !is_scanned);
    if s.login.qr_image.as_deref() != image.as_ref() {
        s.login.qr_image = image.map(Arc::new);
    }
    s.login.scanned_name = is_scanned.then(|| login.name.clone());
    cx.notify();
}

/// The QR image arrives as base64, with or without a `data:` prefix.
fn decode_image(text: &str) -> Option<Vec<u8>> {
    use base64::Engine;
    let encoded = text.rsplit_once(',').map_or(text, |(_, data)| data).trim();
    if encoded.is_empty() {
        return None;
    }
    base64::engine::general_purpose::STANDARD.decode(encoded).ok()
}

pub(crate) fn cancel_sign_in(s: &mut Session, cx: &mut Context<Session>) {
    let was_running = core_mut(s).login.take().is_some() && s.login.busy;
    s.login = Default::default();
    cx.notify();
    if let Some(client) = core(s).client.clone().filter(|_| was_running) {
        cx.background_spawn(async move { api(client).cancel_login().await.ok() }).detach();
    }
}

// ---------------------------------------------------------------------------------------------
// Sign-out

fn clear(s: &mut Session, cx: &mut Context<Session>) {
    *live_mut(s) = Live::default();
    let core = core_mut(s);
    core.startup = None;
    core.login = None;
    remote::clear_account(s, cx);
}

pub(crate) fn stop(s: &mut Session, cx: &mut Context<Session>) {
    clear(s, cx);
    s.auth = AuthState::Loading;
    let core = core_mut(s);
    core.client = None;
    let process = core.process.clone();
    cx.background_spawn(async move { process.stop().await.ok() }).detach();
}

pub(crate) fn sign_out(s: &mut Session, cx: &mut Context<Session>) {
    let client = core(s).client.clone().zip(s.account_id.clone()).map(|(client, account)| client.scoped(account));
    clear(s, cx);
    crate::media::clear();
    super::conversation::clear_fallbacks(s);
    s.auth = remote::needs_auth(PROVIDER, sign_in_title(), String::new(), None);
    if let Some(client) = client {
        let (done, logout) = async_channel::bounded::<()>(1);
        core_mut(s).logout = Some(logout);
        cx.background_spawn(async move {
            let _ = api(client).logout().await;
            drop(done);
        })
        .detach();
    }
}

// ---------------------------------------------------------------------------------------------
// Polling

fn start_events(s: &mut Session, cx: &mut Context<Session>) {
    let task = remote::spawn(s, cx, async |job, cx| {
        refresh_inbox(job, cx).await?;
        refresh_outbox(job, cx).await?;
        let mut last = None;
        let mut backoff = RetryBackoff::new(POLL, Duration::from_secs(60));
        loop {
            let is_reachable = refresh_status(job, cx).await?;
            if !is_reachable {
                revive(job, cx, &mut backoff).await?;
            }
            let revision = job.call(cx, |client| async move { api(client).revision().await }).await.ok();
            if let Some(revision) = revision.filter(|revision| last != Some(*revision)) {
                backoff.reset();
                refresh_inbox(job, cx).await?;
                refresh_outbox(job, cx).await?;
                if let Some(id) = job.apply(cx, |s, _| s.selected_thread_id.clone())? {
                    load_messages(job, cx, &id, true).await?;
                }
                last = Some(revision);
            }
            sleep(cx, POLL).await;
        }
    });
    remote::live_mut(s).events = task;
}

/// Restarts a crashed backend and restores its saved session.
async fn revive(job: &Job, cx: &mut AsyncApp, backoff: &mut RetryBackoff) -> Option<()> {
    let (process, client) = job.apply(cx, |s, _| (core(s).process.clone(), core(s).client.clone()))?;
    if process.is_running() {
        return Some(());
    }
    sleep(cx, backoff.next_delay()).await;
    if process.start().await.is_err() {
        return Some(());
    }
    if let Ok(None) = restore(&client?, cx).await {
        job.apply(cx, |s, _| {
            s.connection = ConnectionState::Expired;
            s.auth = remote::needs_auth(
                PROVIDER,
                sign_in_title(),
                text("Phiên đăng nhập Zalo đã hết hạn.", "Your Zalo session has expired."),
                None,
            );
        });
        return None;
    }
    Some(())
}

fn set_disconnected(s: &mut Session, state: ConnectionState) {
    s.connection = state;
    let live = live_mut(s);
    live.is_online = false;
    // More history may be available after reconnecting.
    live.exhausted.clear();
}

fn show_status(s: &mut Session, status: &ZaloConnectionStatus) {
    phone_sync::show(s, status.phone_sync.as_ref());
    if status.state != "online" {
        return set_disconnected(s, ConnectionState::Reconnecting);
    }
    live_mut(s).is_online = true;
    s.connection = match status.sync_state.as_deref() {
        Some("ready") => ConnectionState::Online,
        Some("preload_error") => ConnectionState::Failed,
        _ => ConnectionState::Syncing,
    };
}

/// Returns whether the backend answered.
async fn refresh_status(job: &Job, cx: &mut AsyncApp) -> Option<bool> {
    let status = job.call(cx, |client| async move { api(client).connection_status().await }).await;
    job.apply(cx, |s, _| match &status {
        Ok(status) => show_status(s, status),
        Err(_) => set_disconnected(s, ConnectionState::Offline),
    })?;
    Some(status.is_ok())
}

pub(super) async fn refresh_inbox(job: &Job, cx: &mut AsyncApp) -> Option<()> {
    job.apply(cx, |s, _| s.is_loading_threads = s.threads.is_empty())?;
    let rows = job.call(cx, |client| async move { api(client).inbox().await }).await;
    job.apply(cx, |s, cx| {
        s.is_loading_threads = false;
        let Ok(rows) = rows else { return s.connection = ConnectionState::Offline };
        let mut threads: Vec<_> = rows.iter().map(|row| row.to_conversation(language())).collect();
        let unsent = &remote::live(s).unsent_threads;
        let is_listed = |id: &ThreadId| rows.iter().any(|row| row.id == *id);
        threads.extend(s.threads.iter().filter(|t| unsent.contains(&t.id) && !is_listed(&t.id)).cloned());
        remote::live_mut(s).group_ids = rows.iter().filter(|row| row.is_group).map(|row| row.id.clone()).collect();
        s.pinned_ids = rows.iter().filter(|row| row.pinned).map(|row| row.id.clone()).collect();
        s.unread_total = rows.iter().filter(|row| row.unread).count();
        set_threads(s, threads, cx);
    })
}

pub(super) async fn refresh_outbox(job: &Job, cx: &mut AsyncApp) -> Option<()> {
    let items = job.call(cx, |client| async move { api(client).uncertain_sends().await }).await;
    job.apply(cx, |s, _| {
        if let Ok(items) = items {
            s.uncertain_sends = items;
        }
    })
}

pub(crate) fn force_sync(s: &mut Session, cx: &mut Context<Session>) {
    if s.connection != ConnectionState::Offline {
        s.connection = ConnectionState::Syncing;
        cx.notify();
    }
    remote::run(s, cx, async |job, cx| {
        job.call(cx, |client| async move { api(client).sync().await.ok() }).await;
        sleep(cx, Duration::from_millis(350)).await;
        refresh_status(job, cx).await?;
        refresh_inbox(job, cx).await?;
        let id = job.apply(cx, |s, _| s.selected_thread_id.clone())??;
        load_messages(job, cx, &id, true).await
    });
}

pub(crate) fn thread_action(s: &mut Session, action: ThreadAction, thread_id: String, cx: &mut Context<Session>) {
    s.thread_action_error = None;
    cx.notify();
    match action {
        ThreadAction::OpenProfile => {
            if let Some(url) = profile_url(&thread_id) {
                cx.open_url(&url);
            }
            return;
        }
        ThreadAction::Archive | ThreadAction::Delete | ThreadAction::Block(_) => return,
        ThreadAction::MarkRead | ThreadAction::Mute(_) | ThreadAction::Pin(_) => {}
    }
    let target_id = thread_id.clone();
    remote::run(s, cx, async move |job, cx| {
        let result = job
            .call(cx, move |client| async move {
                let api = api(client);
                match action {
                    ThreadAction::Mute(on) => api.set_muted(&target_id, on).await,
                    ThreadAction::Pin(on) => api.set_pinned(&target_id, on).await,
                    _ => api.mark_read(&target_id).await,
                }
            })
            .await;
        match result {
            Err(error) => job.apply(cx, |s, _| s.thread_action_error = Some(error.to_string()))?,
            Ok(()) => {
                if let ThreadAction::Mute(on) = action {
                    job.apply(cx, |s, cx| {
                        if let Some(thread) = s.threads.iter_mut().find(|thread| thread.id == thread_id) {
                            thread.is_muted = on;
                        }
                        cx.notify();
                    })?;
                }
            }
        }
        refresh_inbox(job, cx).await
    });
}

/// Web profile of the other person in a direct chat (`u-<number>`).
fn profile_url(thread_id: &str) -> Option<String> {
    let user = thread_id.strip_prefix("u-").filter(|id| is_user_id(id))?;
    Some(format!("https://zalo.me/{user}"))
}

pub(super) fn is_user_id(id: &str) -> bool {
    !id.is_empty() && id.bytes().all(|byte| byte.is_ascii_digit())
}

#[cfg(test)]
mod unit_tests {
    // Not the `test` macro that `gpui_kit::*` brings in.
    use core::prelude::v1::test;

    use anyhow::anyhow;

    use super::*;

    #[test]
    fn qr_images_decode_with_and_without_prefix() {
        assert_eq!(decode_image("data:image/png;base64,AQI=").as_deref(), Some(&[1, 2][..]));
        assert_eq!(decode_image("AQI=").as_deref(), Some(&[1, 2][..]));
        assert_eq!(decode_image(""), None);
        assert_eq!(decode_image("%%"), None);
    }

    #[test]
    fn profile_links_need_a_direct_chat() {
        assert_eq!(profile_url("u-42").as_deref(), Some("https://zalo.me/42"));
        assert_eq!(profile_url("g-42"), None);
        assert_eq!(profile_url("u-4/../2"), None);
        assert_eq!(profile_url("u-"), None);
    }

    #[test]
    fn status_maps_to_connection_state() {
        let mut s = Session::new(PROVIDER);
        let mut show = |state: &str, sync: Option<&str>| {
            let status =
                ZaloConnectionStatus { state: state.into(), sync_state: sync.map(Into::into), ..Default::default() };
            show_status(&mut s, &status);
            s.connection
        };
        assert_eq!(show("online", Some("ready")), ConnectionState::Online);
        assert_eq!(show("online", Some("preload_error")), ConnectionState::Failed);
        assert_eq!(show("online", None), ConnectionState::Syncing);
        assert_eq!(show("offline", Some("ready")), ConnectionState::Reconnecting);
        let _ = anyhow!("");
    }
}
