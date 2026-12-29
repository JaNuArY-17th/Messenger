//! Sign-in (API ID/Hash, phone+code+2FA, QR), inbox refresh and revision polling for Telegram.
use std::time::Duration;

use anyhow::Context as _;
use gpui_kit::*;
use messenger_core::api::telegram::TelegramStatus;
use messenger_core::l10n::language;
use messenger_core::model::*;
use messenger_core::usecase::backoff::RetryBackoff;

use super::conversation::load_messages;
use super::{Live, api, live, live_mut};
use crate::remote::{self, core, core_mut, run, sleep, spawn, text};
use crate::{ConnectionState, LoginRequest, Session, ThreadAction, network};

fn set_qr(s: &mut Session, url: Option<String>) {
    if s.login.qr_url == url { return; }
    s.login.qr_image = url.as_deref().and_then(crate::whatsapp::session::render_qr_image).map(std::sync::Arc::new);
    s.login.qr_url = url;
}

fn qr_expired(expires_at: Option<i64>, now_seconds: i64) -> bool {
    expires_at.is_some_and(|expiry| expiry > 0 && {
        let seconds = if expiry > 10_000_000_000 { expiry / 1000 } else { expiry };
        seconds <= now_seconds
    })
}

fn now_seconds() -> i64 {
    std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_secs() as i64).unwrap_or_default()
}

#[cfg(test)]
mod qr_tests {
    use super::qr_expired;

    #[test]
    fn expiry_accepts_seconds_and_milliseconds() {
        let now = 1_800_000_000;
        assert!(!qr_expired(None, now));
        assert!(!qr_expired(Some(0), now));
        assert!(!qr_expired(Some(now + 1), now));
        assert!(qr_expired(Some(now), now));
        assert!(qr_expired(Some(now * 1000), now));
        assert!(!qr_expired(Some((now + 1) * 1000), now));
    }
}

const PROVIDER: ProviderId = ProviderId::Telegram;
const POLL: Duration = Duration::from_secs(2);
const QR_POLL: Duration = Duration::from_secs(2);
const FULL_REFRESH: u32 = 30;

fn sign_in_title() -> String {
    text("Đăng nhập Telegram", "Sign in to Telegram")
}

pub(crate) fn start(s: &mut Session, cx: &mut Context<Session>) {
    if s.auth == AuthState::Ready && core(s).process.is_running() {
        return;
    }
    s.auth = AuthState::Loading;
    cx.notify();
    let process = core(s).process.clone();
    let task = cx.spawn(async move |this, cx| {
        let result = async {
            process.start().await?;
            let client = process.client(None).context("the backend is not running")?;
            this.update(cx, |s, _| core_mut(s).client = Some(client.clone()))?;
            cx.background_spawn(async move { api(client).status().await }).await.map_err(anyhow::Error::from)
        }
        .await;
        let _ = this.update(cx, |s, cx| match result {
            Ok(status) => apply_status(s, status, cx),
            Err(error) => {
                s.auth = remote::needs_auth(
                    PROVIDER,
                    text("Telegram không khả dụng", "Telegram unavailable"),
                    text("Kiểm tra dịch vụ nền rồi thử lại.", "Check the local backend and try again."),
                    Some(error.to_string()),
                );
                cx.notify();
            }
        });
    });
    core_mut(s).startup = Some(task);
}

pub(crate) fn stop(s: &mut Session, cx: &mut Context<Session>) {
    clear(s, cx);
    let process = core(s).process.clone();
    let _ = cx.background_spawn(async move { process.stop().await });
}

pub(crate) fn sign_out(s: &mut Session, cx: &mut Context<Session>) {
    let client = core(s).client.clone();
    clear(s, cx);
    s.auth = remote::needs_auth(PROVIDER, sign_in_title(), String::new(), None);
    cx.notify();
    if let Some(client) = client {
        let (tx, rx) = async_channel::bounded(1);
        core_mut(s).logout = Some(rx);
        cx.background_spawn(async move {
            let _ = api(client).logout().await;
            let _ = tx.send(()).await;
        })
        .detach();
    }
}

pub(crate) fn force_sync(s: &mut Session, cx: &mut Context<Session>) {
    refresh_inbox(s, cx);
    if let Some(thread_id) = s.selected_thread_id.clone() {
        load_messages(s, thread_id, cx);
    }
}

pub(crate) fn sign_in(s: &mut Session, request: LoginRequest, cx: &mut Context<Session>) {
    let Some(client) = core(s).client.clone() else {
        s.login.error = Some(text("Dịch vụ nền chưa sẵn sàng.", "Local backend is not ready."));
        cx.notify();
        return;
    };
    s.login.busy = true;
    s.login.error = None;
    cx.notify();

    let task = match request {
        LoginRequest::TelegramConfig { api_id, api_hash } => cx.spawn(async move |this, cx| {
            let result = cx.background_spawn(async move { api(client).configure_auth(api_id, &api_hash).await }).await;
            finish_auth_step(this, result, cx).await;
        }),
        LoginRequest::TelegramPhone { phone, api_id, api_hash } => cx.spawn(async move |this, cx| {
            let result = cx
                .background_spawn(async move { api(client).auth_phone(&phone, api_id, api_hash.as_deref()).await })
                .await;
            finish_auth_step(this, result, cx).await;
        }),
        LoginRequest::TelegramCode(code) => cx.spawn(async move |this, cx| {
            let result = cx.background_spawn(async move { api(client).auth_code(&code).await }).await;
            finish_auth_step(this, result, cx).await;
        }),
        LoginRequest::TelegramPassword(password) => cx.spawn(async move |this, cx| {
            let result = cx.background_spawn(async move { api(client).auth_password(&password).await }).await;
            finish_auth_step(this, result, cx).await;
        }),
        LoginRequest::Qr => cx.spawn(async move |this, cx| {
            let result = cx.background_spawn(async move { api(client).auth_qr_start().await }).await;
            let _ = this.update(cx, |s, cx| {
                s.login.busy = false;
                match result {
                    Ok(qr) => {
                        s.login.auth_step = Some("awaiting_qr".into());
                        set_qr(s, Some(qr.qr_url));
                        live_mut(s).qr_expires_at = qr.expires_at;
                        s.login.instructions = Some(text(
                            "Mở Telegram trên điện thoại → Thiết bị → Liên kết thiết bị.",
                            "Open Telegram on your phone → Devices → Link Desktop Device.",
                        ));
                        start_qr_poll(s, cx);
                    }
                    Err(error) => s.login.error = Some(error.to_string()),
                }
                cx.notify();
            });
        }),
        _ => {
            s.login.busy = false;
            return;
        }
    };
    core_mut(s).login = Some(task);
}

async fn finish_auth_step(
    this: WeakEntity<Session>,
    result: Result<TelegramStatus, messenger_core::api::BackendError>,
    cx: &mut AsyncApp,
) {
    let _ = this.update(cx, |s, cx| {
        s.login.busy = false;
        match result {
            Ok(status) => apply_status(s, status, cx),
            Err(error) => s.login.error = Some(error.to_string()),
        }
        cx.notify();
    });
}

fn start_qr_poll(s: &mut Session, cx: &mut Context<Session>) {
    let Some(client) = core(s).client.clone() else { return };
    let task = cx.spawn(async move |this, cx| loop {
        sleep(cx, QR_POLL).await;
        let result = cx
            .background_spawn({
                let client = client.clone();
                async move { api(client).auth_qr_poll().await }
            })
            .await;
        let done = this
            .update(cx, |s, cx| match result {
                Ok(status) => {
                    let keep = status.auth_step == "awaiting_qr" && !status.authenticated;
                    if !keep {
                        apply_status(s, status, cx);
                    } else {
                        live_mut(s).qr_expires_at = status.qr_expires_at;
                        let url = if qr_expired(status.qr_expires_at, now_seconds()) { None } else { status.qr_url };
                        set_qr(s, url);
                    }
                    cx.notify();
                    !keep
                }
                Err(error) => {
                    s.login.auth_step = Some("awaiting_qr".into());
                    set_qr(s, None);
                    s.login.error = Some(error.to_string());
                    cx.notify();
                    true
                }
            })
            .unwrap_or(true);
        if done {
            break;
        }
    });
    live_mut(s).qr_poll = Some(task);
}

pub(crate) fn cancel_sign_in(s: &mut Session, cx: &mut Context<Session>) {
    core_mut(s).login = None;
    live_mut(s).qr_poll = None;
    let client = core(s).client.clone();
    let configured = s.login.telegram_configured;
    s.login = Default::default();
    s.login.telegram_configured = configured;
    cx.notify();
    if let Some(client) = client {
        s.login.busy = true;
        let task = cx.spawn(async move |this, cx| {
            let result = cx.background_spawn(async move { api(client).auth_cancel().await }).await;
            let _ = this.update(cx, |s, cx| {
                s.login.busy = false;
                if let Err(error) = result { s.login.error = Some(error.to_string()); }
                cx.notify();
            });
        });
        core_mut(s).login = Some(task);
    }
}

fn apply_status(s: &mut Session, status: TelegramStatus, cx: &mut Context<Session>) {
    s.login.telegram_configured = Some(status.has_api_credentials);
    s.login.auth_step = Some(status.auth_step.clone());
    set_qr(s, status.qr_url.clone());
    live_mut(s).qr_expires_at = status.qr_expires_at;
    if let Some(err) = status.error.clone().filter(|e| !e.is_empty()) {
        s.login.error = Some(err);
    }
    if status.authenticated {
        live_mut(s).qr_poll = None;
        let account = status
            .account_id
            .clone()
            .filter(|id| !id.is_empty())
            .unwrap_or_else(|| "telegram".into());
        let scoped = core(s).client.as_ref().map(|client| client.scoped(account.clone()));
        if let Some(scoped) = scoped {
            core_mut(s).client = Some(scoped);
        }
        let profile = status.profile();
        if s.account_id.as_ref() != Some(&account) {
            *live_mut(s) = Live::default();
        }
        live_mut(s).revision = status.revision;
        remote::activate(s, account, profile, cx);
        s.connection = if status.connected { ConnectionState::Online } else { ConnectionState::Reconnecting };
        refresh_inbox(s, cx);
        start_events(s, cx);
        remote::live_mut(s).network = Some(network::watch(cx, |s, online, cx| {
            if online {
                start_events(s, cx);
            } else {
                s.connection = ConnectionState::Offline;
                cx.notify();
            }
        }));
    } else {
        let message = if !status.has_api_credentials {
            text(
                "Nhập API ID và API Hash từ my.telegram.org/apps để đăng nhập.",
                "Enter your API ID and API Hash from my.telegram.org/apps to sign in.",
            )
        } else {
            String::new()
        };
        s.auth = remote::needs_auth(PROVIDER, sign_in_title(), message, status.error);
    }
}

fn clear(s: &mut Session, cx: &mut Context<Session>) {
    *live_mut(s) = Live::default();
    let core = core_mut(s);
    core.startup = None;
    core.login = None;
    remote::clear_account(s, cx);
}

fn start_events(s: &mut Session, cx: &mut Context<Session>) {
    let task = spawn(s, cx, async move |job, cx| {
        let mut backoff = RetryBackoff::default();
        let mut ticks = 0u32;
        loop {
            sleep(cx, POLL).await;
            let running = job.apply(cx, |s, _| core(s).process.is_running()).unwrap_or(false);
            if !running {
                let _ = job.apply(cx, |s, _| {
                    s.connection = ConnectionState::Offline;
                });
                break;
            }
            let rev = job.call(cx, |client| async move { api(client).revision().await }).await;
            match rev {
                Ok(new_rev) => {
                    backoff.reset();
                    ticks = ticks.wrapping_add(1);
                    let alive = job
                        .apply(cx, |s, cx| {
                            s.connection = ConnectionState::Online;
                            let changed = new_rev != live(s).revision;
                            if changed {
                                live_mut(s).revision = new_rev;
                            }
                            if changed || ticks % FULL_REFRESH == 0 {
                                refresh_inbox(s, cx);
                                if let Some(thread_id) = s.selected_thread_id.clone() {
                                    load_messages(s, thread_id, cx);
                                }
                            }
                        })
                        .is_some();
                    if !alive {
                        break;
                    }
                }
                Err(_) => {
                    let delay = backoff.next_delay();
                    let alive = job
                        .apply(cx, |s, _| {
                            s.connection = ConnectionState::Reconnecting;
                        })
                        .is_some();
                    if !alive {
                        break;
                    }
                    sleep(cx, delay).await;
                }
            }
        }
        Some(())
    });
    remote::live_mut(s).events = task;
}

pub(crate) fn refresh_inbox(s: &mut Session, cx: &mut Context<Session>) {
    let folder_id = live(s).selected_folder_id;
    let want_archive = s.selected_folder == InboxFolder::Archive;
    let request = {
        let l = live_mut(s);
        l.inbox_requests += 1;
        l.inbox_requests
    };
    s.is_loading_threads = s.threads.is_empty();
    run(s, cx, async move |job, cx| {
        let result = job.call(cx, move |client| async move { api(client).inbox(folder_id, Some(40), None).await }).await;
        job.apply(cx, |s, cx| {
            if request != live(s).inbox_requests {
                return;
            }
            s.is_loading_threads = false;
            if let Ok(page) = result {
                let lang = language();
                let mut pinned = Vec::new();
                let mut unread_total = 0usize;
                let mut rows = Vec::with_capacity(page.threads.len());
                for thread in &page.threads {
                    if thread.is_group() {
                        core_mut(s).live.group_ids.insert(thread.id.clone());
                    }
                    if want_archive != thread.is_archived {
                        continue;
                    }
                    if thread.is_pinned {
                        pinned.push(thread.id.clone());
                    }
                    if thread.unread_count > 0 {
                        unread_total += thread.unread_count as usize;
                    }
                    rows.push(thread.to_conversation(lang));
                }
                remote::set_threads(s, rows, cx);
                s.pinned_ids = pinned;
                s.unread_total = unread_total;
                s.has_more_threads = page.has_more;
                let l = live_mut(s);
                l.folders = page.folders;
                l.next_cursor = page.next_cursor;
                l.revision = page.revision;
            }
        })
    });
}

pub(crate) fn switch_folder(s: &mut Session, folder: InboxFolder, cx: &mut Context<Session>) {
    s.selected_folder = folder;
    live_mut(s).selected_folder_id = None;
    refresh_inbox(s, cx);
}

pub(crate) fn set_unread_only(s: &mut Session, on: bool, cx: &mut Context<Session>) {
    s.unread_only = on;
    cx.notify();
}

pub(crate) fn set_search(s: &mut Session, query: String, cx: &mut Context<Session>) {
    s.search_query = query.clone();
    let trimmed = query.trim().to_owned();
    if trimmed.is_empty() {
        s.remote_results.clear();
        s.is_searching_remote = false;
        cx.notify();
        return;
    }
    s.is_searching_remote = true;
    cx.notify();
    let task = spawn(s, cx, async move |job, cx| {
        let result = job.call(cx, move |client| async move { api(client).search(&trimmed, Some(20)).await }).await;
        job.apply(cx, |s, _| {
            s.is_searching_remote = false;
            if let Ok(found) = result {
                s.remote_results = found
                    .threads
                    .into_iter()
                    .enumerate()
                    .map(|(index, thread)| RemoteSearchResult {
                        index,
                        title: thread.title,
                        avatar_url: thread.avatar_url,
                        native_thread_id: Some(thread.id),
                        native_user_id: None,
                    })
                    .collect();
            }
        })
    });
    remote::live_mut(s).search = task;
}

pub(crate) fn thread_action(s: &mut Session, action: ThreadAction, thread_id: String, cx: &mut Context<Session>) {
    s.thread_action_error = None;
    let target_id = thread_id.clone();
    run(s, cx, async move |job, cx| {
        let result = job
            .call(cx, move |client| async move {
                let api = api(client);
                match action {
                    ThreadAction::MarkRead => api.mark_read(&target_id, None, None).await,
                    ThreadAction::Mute(muted) => api.mute(&target_id, muted).await,
                    ThreadAction::Pin(pinned) => api.pin_thread(&target_id, pinned).await,
                    ThreadAction::Archive => api.archive(&target_id, true).await,
                    _ => Ok(()),
                }
            })
            .await;
        job.apply(cx, |s, cx| {
            if let Err(error) = result {
                s.thread_action_error = Some(error.to_string());
            } else {
                if let ThreadAction::Mute(muted) = action {
                    if let Some(thread) = s.threads.iter_mut().find(|thread| thread.id == thread_id) {
                        thread.is_muted = muted;
                    }
                    cx.notify();
                }
                refresh_inbox(s, cx);
            }
        })
    });
}
