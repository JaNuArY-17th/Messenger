//! Sign-in (QR code & 8-digit phone-number pairing), history sync, inbox refresh and polling for WhatsApp.
use std::sync::Arc;
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use anyhow::Context as _;
use gpui_kit::*;
use messenger_core::api::whatsapp::WhatsAppStatus;
use messenger_core::l10n::language;
use messenger_core::model::*;
use messenger_core::usecase::backoff::RetryBackoff;

use super::conversation::load_messages;
use super::{Live, api, live, live_mut, recompute_unread_total};
use crate::remote::{self, core, core_mut, set_threads, sleep, text};
use crate::{ConnectionState, LoginRequest, Session, ThreadAction, network};

const PROVIDER: ProviderId = ProviderId::WhatsApp;
const POLL: Duration = Duration::from_secs(2);
const QR_POLL: Duration = Duration::from_secs(2);
const QR_POLL_MAX_ERRORS: u32 = 5;
const FULL_REFRESH: u32 = 30;

fn sign_in_title() -> String {
    text("Đăng nhập WhatsApp", "Sign in to WhatsApp")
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
                    text("WhatsApp không khả dụng", "WhatsApp unavailable"),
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
    s.auth = AuthState::Loading;
    let core = core_mut(s);
    core.client = None;
    let process = core.process.clone();
    cx.background_spawn(async move { process.stop().await.ok() }).detach();
}

pub(crate) fn sign_out(s: &mut Session, cx: &mut Context<Session>) {
    let client = core(s).client.clone().zip(s.account_id.clone()).map(|(c, a)| c.scoped(a));
    clear(s, cx);
    crate::media::clear();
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
        let task = remote::spawn(s, cx, async move |job, cx| load_messages(job, cx, &thread_id, true).await);
        remote::live_mut(s).load = task;
    }
}

pub(crate) fn sign_in(s: &mut Session, request: LoginRequest, cx: &mut Context<Session>) {
    let Some(client) = core(s).client.clone() else {
        s.login.error = Some(text("Dịch vụ nền chưa sẵn sàng.", "Local backend is not ready."));
        cx.notify();
        return;
    };
    let logout = core_mut(s).logout.take();
    live_mut(s).qr_poll = None;
    s.login.busy = true;
    s.login.error = None;
    cx.notify();

    let task = match request {
        LoginRequest::Qr => cx.spawn(async move |this, cx| {
            if let Some(logout) = logout {
                let _ = logout.recv().await;
            }
            let mut backoff = RetryBackoff::new(QR_POLL, Duration::from_secs(15));
            let mut attempts = 0;
            let result = loop {
                let starting = client.clone();
                let result = cx.background_spawn(async move { api(starting).auth_qr_start().await }).await;
                attempts += 1;
                if result.is_ok() || attempts >= QR_POLL_MAX_ERRORS {
                    break result;
                }
                sleep(cx, backoff.next_delay()).await;
            };
            let _ = this.update(cx, |s, cx| {
                s.login.busy = false;
                match result {
                    Ok(qr) => {
                        s.login.auth_step = Some("awaiting_qr".into());
                        set_qr_code(s, Some(qr.qr_code));
                        s.login.pair_code = None;
                        s.login.pair_expires_at = qr.expires_at;
                        s.login.instructions = Some(text(
                            "Mở WhatsApp trên điện thoại → Thiết bị đã liên kết → Liên kết thiết bị.",
                            "Open WhatsApp on your phone → Linked devices → Link a device.",
                        ));
                        start_qr_poll(s, cx);
                    }
                    Err(error) => s.login.error = Some(error.to_string()),
                }
                cx.notify();
            });
        }),
        LoginRequest::WhatsAppPairPhone(phone) => cx.spawn(async move |this, cx| {
            if let Some(logout) = logout {
                let _ = logout.recv().await;
            }
            let result = cx
                .background_spawn(async move { api(client).auth_pair_phone(&phone, Some(true)).await })
                .await;
            let _ = this.update(cx, |s, cx| {
                s.login.busy = false;
                match result {
                    Ok(pair) => {
                        s.login.auth_step = Some("awaiting_pair_code".into());
                        s.login.pair_code = Some(pair.pair_code);
                        s.login.pair_expires_at = pair.expires_at;
                        set_qr_code(s, None);
                        s.login.instructions = Some(text(
                            "Mở WhatsApp trên điện thoại → Liên kết bằng số điện thoại → Nhập mã 8 ký tự.",
                            "Open WhatsApp on your phone → Link with phone number instead → Enter this 8-digit code.",
                        ));
                        start_qr_poll(s, cx);
                    }
                    Err(error) => s.login.error = Some(error.to_string()),
                }
                cx.notify();
            });
        }),
        _ => {
            core_mut(s).logout = logout;
            s.login.busy = false;
            return;
        }
    };
    core_mut(s).login = Some(task);
}

fn start_qr_poll(s: &mut Session, cx: &mut Context<Session>) {
    let Some(client) = core(s).client.clone() else { return };
    let is_qr = s.login.auth_step.as_deref() == Some("awaiting_qr");
    let task = cx.spawn(async move |this, cx| {
        let mut backoff = RetryBackoff::new(QR_POLL, Duration::from_secs(15));
        let mut consecutive_errors = 0u32;
        let mut empty_polls = 0u32;
        let mut restart = false;
        loop {
            if restart {
                sleep(cx, backoff.next_delay()).await;
                let starting = client.clone();
                let result = cx.background_spawn(async move { api(starting).auth_qr_start().await }).await;
                match result {
                    Ok(qr) => {
                        let _ = this.update(cx, |s, cx| {
                            s.login.auth_step = Some("awaiting_qr".into());
                            s.login.error = None;
                            s.login.pair_expires_at = qr.expires_at;
                            set_qr_code(s, Some(qr.qr_code));
                            cx.notify();
                        });
                        restart = false;
                    }
                    Err(error) => {
                        consecutive_errors += 1;
                        if consecutive_errors >= QR_POLL_MAX_ERRORS {
                            let _ = this.update(cx, |s, cx| {
                                set_qr_code(s, None);
                                s.login.auth_step = Some("idle".into());
                                s.login.error = Some(error.to_string());
                                cx.notify();
                            });
                            break;
                        }
                        continue;
                    }
                }
            }
            sleep(cx, QR_POLL).await;
            let polled = client.clone();
            let status = cx.background_spawn(async move { api(polled).auth_qr_poll().await }).await;
            let outcome = this
                .update(cx, |s, cx| match status {
                    Ok(status) => {
                        if is_qr && !status.authenticated && matches!(status.auth_step.as_str(), "timeout" | "error" | "idle") {
                            set_qr_code(s, None);
                            s.login.pair_expires_at = None;
                            cx.notify();
                            return Ok(2);
                        }
                        let keep = matches!(status.auth_step.as_str(), "awaiting_qr" | "awaiting_pair_code")
                            && !status.authenticated;
                        apply_history_sync(s, &status);
                        if !keep {
                            apply_status(s, status, cx);
                        } else {
                            s.login.error = None;
                            if is_qr {
                                let expired = status.expires_at.is_some_and(|expiry| {
                                    let seconds = if expiry > 10_000_000_000 { expiry / 1000 } else { expiry };
                                    SystemTime::now().duration_since(UNIX_EPOCH).is_ok_and(|now| now.as_secs() >= seconds.max(0) as u64)
                                });
                                set_qr_code(s, if expired { None } else { status.qr_code });
                                if status.auth_step == "awaiting_qr" && s.login.qr_url.is_none() {
                                    empty_polls += 1;
                                    if empty_polls >= 15 {
                                        empty_polls = 0;
                                        s.login.pair_expires_at = None;
                                        cx.notify();
                                        return Ok(2);
                                    }
                                } else {
                                    empty_polls = 0;
                                }
                            } else if let Some(qr) = status.qr_code {
                                set_qr_code(s, Some(qr));
                            }
                            if let Some(code) = status.pair_code {
                                s.login.pair_code = Some(code);
                            }
                            if status.expires_at.is_some() {
                                s.login.pair_expires_at = status.expires_at;
                            }
                        }
                        cx.notify();
                        if keep && is_qr && s.login.qr_url.is_none() {
                            return Ok(3);
                        }
                        Ok(if keep { 0 } else { 1 })
                    }
                    Err(error) => Err(error.to_string()),
                })
                .unwrap_or(Ok(1));
            match outcome {
                Ok(3) => {}
                Ok(2) => {
                    consecutive_errors += 1;
                    if consecutive_errors >= QR_POLL_MAX_ERRORS {
                        let _ = this.update(cx, |s, cx| {
                            s.login.auth_step = Some("idle".into());
                            s.login.error = Some(text("Không thể tạo mã QR.", "Unable to generate QR code."));
                            cx.notify();
                        });
                        break;
                    }
                    restart = true;
                }
                Ok(done) => {
                    backoff.reset();
                    consecutive_errors = 0;
                    if done == 1 {
                        break;
                    }
                }
                Err(message) => {
                    consecutive_errors += 1;
                    if consecutive_errors >= QR_POLL_MAX_ERRORS {
                        let _ = this.update(cx, |s, cx| {
                            if is_qr {
                                set_qr_code(s, None);
                                s.login.auth_step = Some("idle".into());
                            }
                            s.login.error = Some(message);
                            cx.notify();
                        });
                        break;
                    }
                    let delay = backoff.next_delay();
                    let _ = this.update(cx, |s, cx| {
                        // A failed poll does not invalidate an unexpired QR.
                        s.login.error = Some(message);
                        cx.notify();
                    });
                    sleep(cx, delay).await;
                }
            }
        }
    });
    live_mut(s).qr_poll = Some(task);
}

pub(crate) fn cancel_sign_in(s: &mut Session, cx: &mut Context<Session>) {
    core_mut(s).login = None;
    live_mut(s).qr_poll = None;
    let client = core(s).client.clone();
    s.login = Default::default();
    cx.notify();
    if let Some(client) = client {
        cx.background_spawn(async move {
            let _ = api(client).auth_cancel().await;
        })
        .detach();
    }
}

fn set_qr_code(s: &mut Session, payload: Option<String>) {
    let trimmed = payload.filter(|q| !q.trim().is_empty());
    if s.login.qr_url == trimmed {
        return;
    }
    let image = trimmed.as_deref().and_then(render_qr_image).map(Arc::new);
    s.login.qr_url = trimmed;
    s.login.qr_image = image;
}

fn apply_history_sync(s: &mut Session, status: &WhatsAppStatus) {
    if let Some(sync) = &status.history_sync {
        s.login.history_sync_progress = Some(sync.progress.clamp(0.0, 1.0));
        s.login.sync_status = (!sync.phase.is_empty()).then(|| sync.phase.clone());
        s.login.synced_chats = Some(sync.synced_chats.max(0));
        s.login.synced_messages = Some(sync.synced_messages.max(0));
    }
    live_mut(s).is_syncing_history = status.auth_step == "syncing";
}

fn apply_status(s: &mut Session, status: WhatsAppStatus, cx: &mut Context<Session>) {
    s.login.auth_step = Some(status.auth_step.clone());
    if let Some(qr) = status.qr_code.clone() {
        set_qr_code(s, Some(qr));
    }
    if let Some(code) = status.pair_code.clone() {
        s.login.pair_code = Some(code);
    }
    if status.expires_at.is_some() {
        s.login.pair_expires_at = status.expires_at;
    }
    apply_history_sync(s, &status);
    if let Some(err) = status.error.clone().filter(|e| !e.is_empty()) {
        s.login.error = Some(err);
    }
    if status.authenticated {
        live_mut(s).qr_poll = None;
        let account = status
            .account_id
            .clone()
            .or_else(|| status.jid.clone())
            .filter(|id| !id.is_empty())
            .unwrap_or_else(|| "whatsapp".into());
        let profile = status.profile();
        if s.account_id.as_ref() != Some(&account) {
            *live_mut(s) = Live::default();
        }
        let is_syncing = status.auth_step == "syncing";
        {
            let l = live_mut(s);
            l.revision = status.revision;
            l.is_syncing_history = is_syncing;
            l.self_ids.clear();
            for candidate in [&status.account_id, &status.jid, &status.lid] {
                if let Some(id) = candidate.as_deref().filter(|id| !id.is_empty())
                    && !l.self_ids.iter().any(|existing| existing == id)
                {
                    l.self_ids.push(id.to_owned());
                }
            }
        }
        remote::activate(s, account, profile, cx);
        s.connection = if is_syncing {
            ConnectionState::Syncing
        } else if status.connected {
            ConnectionState::Online
        } else {
            ConnectionState::Reconnecting
        };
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
        s.auth = remote::needs_auth(PROVIDER, sign_in_title(), String::new(), status.error);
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
    let task = remote::spawn(s, cx, async move |job, cx| {
        let mut backoff = RetryBackoff::default();
        let mut ticks = 0u32;
        loop {
            sleep(cx, POLL).await;
            let rev = job.call(cx, |client| async move { api(client).revision().await }).await;
            match rev {
                Ok(new_rev) => {
                    backoff.reset();
                    ticks = ticks.wrapping_add(1);
                    let syncing = job.apply(cx, |s, _| live(s).is_syncing_history)?;
                    if syncing
                        && let Ok(sync) =
                            job.call(cx, |client| async move { api(client).sync_status().await }).await
                    {
                        job.apply(cx, |s, _| {
                            s.login.history_sync_progress = Some(sync.progress.clamp(0.0, 1.0));
                            s.login.sync_status = (!sync.phase.is_empty()).then(|| sync.phase.clone());
                            s.login.synced_chats = Some(sync.synced_chats.max(0));
                            s.login.synced_messages = Some(sync.synced_messages.max(0));
                            if let Some(err) = sync.error.as_deref().filter(|e| !e.is_empty()) {
                                s.login.error = Some(err.to_owned());
                            }
                            let done = matches!(sync.phase.as_str(), "complete" | "idle" | "error" | "failed")
                                || sync.progress >= 1.0
                                || sync.error.as_deref().is_some_and(|e| !e.is_empty());
                            if done {
                                live_mut(s).is_syncing_history = false;
                                s.connection = ConnectionState::Online;
                            }
                        })?;
                    }
                    let open_thread = job.apply(cx, |s, cx| {
                        let changed = new_rev != live(s).revision;
                        if changed {
                            live_mut(s).revision = new_rev;
                        }
                        if !live(s).is_syncing_history {
                            s.connection = ConnectionState::Online;
                        }
                        if changed || ticks % FULL_REFRESH == 0 {
                            refresh_inbox(s, cx);
                            return s.selected_thread_id.clone();
                        }
                        None
                    })?;
                    if let Some(thread_id) = open_thread {
                        load_messages(job, cx, &thread_id, true).await?;
                    }
                }
                Err(_) => {
                    let delay = backoff.next_delay();
                    job.apply(cx, |s, _| {
                        s.connection = ConnectionState::Reconnecting;
                    })?;
                    sleep(cx, delay).await;
                }
            }
        }
    });
    remote::live_mut(s).events = task;
}

pub(crate) fn refresh_inbox(s: &mut Session, cx: &mut Context<Session>) {
    if s.selected_folder == InboxFolder::Requests {
        s.is_loading_threads = false;
        s.has_more_threads = false;
        s.threads.clear();
        s.unread_total = 0;
        cx.notify();
        return;
    }
    let filter = live(s).inbox_filter;
    let label_id = live(s).selected_label_id.clone();
    let request = {
        let l = live_mut(s);
        l.inbox_requests += 1;
        l.inbox_requests
    };
    s.is_loading_threads = s.threads.is_empty();
    remote::run(s, cx, async move |job, cx| {
        let result = job
            .call(cx, move |client| async move {
                api(client).inbox(filter, label_id.as_deref(), Some(40), None).await
            })
            .await;
        job.apply(cx, |s, cx| {
            if request != live(s).inbox_requests {
                return;
            }
            s.is_loading_threads = false;
            match result {
                Ok(page) => {
                    let lang = language();
                    let mut pinned = Vec::new();
                    let mut rows = Vec::with_capacity(page.threads.len());
                    for thread in &page.threads {
                        if thread.is_group() {
                            core_mut(s).live.group_ids.insert(thread.id.clone());
                        }
                        if thread.is_pinned {
                            pinned.push(thread.id.clone());
                        }
                        rows.push(thread.to_conversation(lang));
                    }
                    set_threads(s, rows, cx);
                    s.pinned_ids = pinned;
                    recompute_unread_total(s);
                    s.has_more_threads = page.has_more;
                    let l = live_mut(s);
                    l.labels = page.labels;
                    l.next_cursor = page.next_cursor;
                    l.revision = page.revision;
                }
                Err(error) => s.thread_action_error = Some(error.to_string()),
            }
        })
    });
}

pub(crate) fn switch_folder(s: &mut Session, folder: InboxFolder, cx: &mut Context<Session>) {
    s.selected_folder = folder;
    live_mut(s).next_cursor = None;
    live_mut(s).inbox_filter = match folder {
        InboxFolder::Archive => Some("archived"),
        InboxFolder::Requests => Some("requests"),
        _ => None,
    };
    if folder == InboxFolder::Requests {
        live_mut(s).inbox_requests += 1;
        s.is_loading_threads = false;
        s.has_more_threads = false;
        s.threads.clear();
        s.unread_total = 0;
        cx.notify();
        return;
    }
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
    let task = remote::spawn(s, cx, async move |job, cx| {
        let result = job.call(cx, move |client| async move { api(client).search(&trimmed, Some(20)).await }).await;
        job.apply(cx, |s, _| {
            s.is_searching_remote = false;
            match result {
                Ok(found) => {
                    s.remote_results = found
                        .threads
                        .into_iter()
                        .enumerate()
                        .map(|(index, thread)| RemoteSearchResult {
                            index,
                            title: thread.title,
                            avatar_url: thread.avatar_url.filter(|u| !u.is_empty()),
                            native_thread_id: Some(thread.id.clone()),
                            native_user_id: thread.lid.or(Some(thread.id)),
                        })
                        .collect();
                }
                Err(error) => {
                    s.remote_results.clear();
                    s.thread_action_error = Some(error.to_string());
                }
            }
        })
    });
    remote::live_mut(s).search = task;
}

pub(crate) fn thread_action(s: &mut Session, action: ThreadAction, thread_id: String, cx: &mut Context<Session>) {
    s.thread_action_error = None;
    let is_archived = s
        .threads
        .iter()
        .find(|t| t.id == thread_id)
        .is_some_and(|t| t.folder.as_deref() == Some("archive"));
    let target_id = thread_id.clone();
    remote::run(s, cx, async move |job, cx| {
        let result = job
            .call(cx, move |client| async move {
                let api = api(client);
                match action {
                    ThreadAction::MarkRead => api.mark_read(&target_id, None, None).await,
                    ThreadAction::Mute(muted) => api.mute(&target_id, muted, None).await,
                    ThreadAction::Pin(pinned) => api.pin_thread(&target_id, pinned).await,
                    ThreadAction::Archive => api.archive(&target_id, !is_archived).await,
                    ThreadAction::Delete => api.delete_thread(&target_id).await,
                    ThreadAction::Block(blocked) => {
                        api.update_blocklist(&target_id, if blocked { "block" } else { "unblock" }).await
                    }
                    ThreadAction::OpenProfile => Ok(()),
                }
            })
            .await;
        job.apply(cx, |s, cx| match result {
            Ok(()) => {
                match action {
                    ThreadAction::Block(blocked) => {
                        if blocked {
                            s.blocked_ids.insert(thread_id);
                        } else {
                            s.blocked_ids.remove(&thread_id);
                        }
                    }
                    ThreadAction::Mute(muted) => {
                        if let Some(thread) = s.threads.iter_mut().find(|thread| thread.id == thread_id) {
                            thread.is_muted = muted;
                        }
                        cx.notify();
                    }
                    _ => {}
                }
                refresh_inbox(s, cx);
            }
            Err(error) => s.thread_action_error = Some(error.to_string()),
        })
    });
}

// ---------------------------------------------------------------------------------------------
// QR code rendering (ISO/IEC 18004 byte mode, EC level L, Versions 1..=17 -> SVG)

const EC_PER_BLK_L: [usize; 18] = [0, 7, 10, 15, 20, 26, 18, 20, 24, 30, 18, 20, 24, 26, 30, 22, 24, 28];
const NUM_BLK_L: [usize; 18] = [0, 1, 1, 1, 1, 1, 2, 2, 2, 2, 4, 4, 4, 4, 4, 6, 6, 6];
const QUIET_ZONE: usize = 4;

/// Decodes a `data:` / base64 PNG image if provided, otherwise encodes raw QR text into crisp SVG bytes.
pub(crate) fn render_qr_image(payload: &str) -> Option<Vec<u8>> {
    let trimmed = payload.trim();
    if trimmed.is_empty() {
        return None;
    }
    if trimmed.starts_with("data:image/") {
        use base64::Engine as _;
        let (_, data) = trimmed.rsplit_once(',')?;
        return base64::engine::general_purpose::STANDARD.decode(data.trim()).ok();
    }
    encode_qr_svg(trimmed.as_bytes())
}

fn raw_data_modules(ver: usize) -> usize {
    let mut r = (16 * ver + 128) * ver + 64;
    if ver >= 2 {
        let n = ver / 7 + 2;
        r -= (25 * n - 10) * n - 55;
        if ver >= 7 {
            r -= 36;
        }
    }
    r
}

fn align_positions(ver: usize) -> Vec<usize> {
    if ver == 1 {
        return Vec::new();
    }
    let n = ver / 7 + 2;
    let step = (ver * 4 + 4).div_ceil(n * 2 - 2) * 2;
    let mut pos = vec![6];
    let mut curr = ver * 4 + 10;
    while pos.len() < n {
        pos.insert(1, curr);
        curr -= step;
    }
    pos
}

fn gf_mul(x: u8, y: u8) -> u8 {
    let mut z: u8 = 0;
    for i in (0..8).rev() {
        z = (z << 1) ^ ((z >> 7).wrapping_mul(0x1d));
        z ^= ((y >> i) & 1).wrapping_mul(x);
    }
    z
}

fn rs_divisor(degree: usize) -> Vec<u8> {
    let mut result = vec![0u8; degree];
    result[degree - 1] = 1;
    let mut root: u8 = 1;
    for _ in 0..degree {
        for j in 0..degree {
            result[j] = gf_mul(result[j], root);
            if j + 1 < degree {
                result[j] ^= result[j + 1];
            }
        }
        root = gf_mul(root, 0x02);
    }
    result
}

fn rs_remainder(data: &[u8], divisor: &[u8]) -> Vec<u8> {
    let mut rem = vec![0u8; divisor.len()];
    for &b in data {
        let factor = b ^ rem[0];
        rem.rotate_left(1);
        if let Some(last) = rem.last_mut() {
            *last = 0;
        }
        for (r, &d) in rem.iter_mut().zip(divisor) {
            *r ^= gf_mul(d, factor);
        }
    }
    rem
}

fn push_bits(buf: &mut Vec<u8>, bit_len: &mut usize, val: u32, count: usize) {
    for i in (0..count).rev() {
        let bit = ((val >> i) & 1) as u8;
        if *bit_len % 8 == 0 {
            buf.push(0);
        }
        let idx = *bit_len / 8;
        buf[idx] |= bit << (7 - (*bit_len % 8));
        *bit_len += 1;
    }
}

fn choose_version(byte_len: usize) -> Option<usize> {
    for ver in 1..=17 {
        let total_cw = raw_data_modules(ver) / 8;
        let data_cw = total_cw - EC_PER_BLK_L[ver] * NUM_BLK_L[ver];
        let count_bits = if ver <= 9 { 8 } else { 16 };
        if 4 + count_bits + byte_len * 8 <= data_cw * 8 {
            return Some(ver);
        }
    }
    None
}

fn build_codewords(bytes: &[u8], ver: usize) -> Vec<u8> {
    let total_cw = raw_data_modules(ver) / 8;
    let ec_len = EC_PER_BLK_L[ver];
    let num_blocks = NUM_BLK_L[ver];
    let data_cw = total_cw - ec_len * num_blocks;
    let count_bits = if ver <= 9 { 8 } else { 16 };

    let mut data = Vec::with_capacity(data_cw);
    let mut bit_len = 0usize;
    push_bits(&mut data, &mut bit_len, 0b0100, 4); // byte mode
    push_bits(&mut data, &mut bit_len, bytes.len() as u32, count_bits);
    for &b in bytes {
        push_bits(&mut data, &mut bit_len, u32::from(b), 8);
    }
    let terminator = (data_cw * 8 - bit_len).min(4);
    push_bits(&mut data, &mut bit_len, 0, terminator);
    let align = (8 - (bit_len % 8)) % 8;
    push_bits(&mut data, &mut bit_len, 0, align);
    let mut pad = 0xECu32;
    while data.len() < data_cw {
        push_bits(&mut data, &mut bit_len, pad, 8);
        pad = if pad == 0xEC { 0x11 } else { 0xEC };
    }

    let num_short_blocks = num_blocks - (total_cw % num_blocks);
    let short_block_len = total_cw / num_blocks;
    let divisor = rs_divisor(ec_len);
    let mut blocks: Vec<Vec<u8>> = Vec::with_capacity(num_blocks);
    let mut k = 0usize;
    for i in 0..num_blocks {
        let len = short_block_len - ec_len + usize::from(i >= num_short_blocks);
        let mut blk = data[k..k + len].to_vec();
        k += len;
        let ecc = rs_remainder(&blk, &divisor);
        if i < num_short_blocks && num_short_blocks < num_blocks {
            blk.push(0); // placeholder for interleaving alignment
        }
        blk.extend(ecc);
        blocks.push(blk);
    }

    let mut out = Vec::with_capacity(total_cw);
    let max_data_len = short_block_len - ec_len + usize::from(num_short_blocks < num_blocks);
    for i in 0..blocks[0].len() {
        for (j, blk) in blocks.iter().enumerate() {
            if num_short_blocks == num_blocks || i != max_data_len - 1 || j >= num_short_blocks {
                out.push(blk[i]);
            }
        }
    }
    out
}

fn draw_qr_matrix(ver: usize, codewords: &[u8]) -> Vec<Vec<bool>> {
    let size = ver * 4 + 17;
    let mut modules = vec![vec![false; size]; size];
    let mut is_fn = vec![vec![false; size]; size];

    let mut set_fn = |x: usize, y: usize, dark: bool| {
        modules[y][x] = dark;
        is_fn[y][x] = true;
    };

    // Timing patterns
    for i in 0..size {
        set_fn(6, i, i % 2 == 0);
        set_fn(i, 6, i % 2 == 0);
    }
    // Finder patterns + separators
    let finders = [(3usize, 3usize), (size - 4, 3), (3, size - 4)];
    for (cx, cy) in finders {
        for dy in -4isize..=4 {
            for dx in -4isize..=4 {
                let (x, y) = (cx as isize + dx, cy as isize + dy);
                if (0..size as isize).contains(&x) && (0..size as isize).contains(&y) {
                    let dist = dx.abs().max(dy.abs());
                    let dark = dist != 2 && dist != 4;
                    set_fn(x as usize, y as usize, dark);
                }
            }
        }
    }
    // Alignment patterns
    let aligns = align_positions(ver);
    for (i, &ay) in aligns.iter().enumerate() {
        for (j, &ax) in aligns.iter().enumerate() {
            let is_corner = (i == 0 && j == 0)
                || (i == 0 && j == aligns.len() - 1)
                || (i == aligns.len() - 1 && j == 0);
            if is_corner {
                continue;
            }
            for dy in -2isize..=2 {
                for dx in -2isize..=2 {
                    let dark = dx.abs().max(dy.abs()) != 1;
                    set_fn((ax as isize + dx) as usize, (ay as isize + dy) as usize, dark);
                }
            }
        }
    }
    // Reserve format info + dark module
    for i in 0..=5 {
        set_fn(8, i, false);
    }
    set_fn(8, 7, false);
    set_fn(8, 8, false);
    set_fn(7, 8, false);
    for i in 9..15 {
        set_fn(14 - i, 8, false);
    }
    for i in 0..8 {
        set_fn(size - 1 - i, 8, false);
    }
    for i in 8..15 {
        set_fn(8, size - 15 + i, false);
    }
    set_fn(8, size - 8, true);

    // Version info for versions >= 7
    if ver >= 7 {
        let mut rem = ver as u32;
        for _ in 0..12 {
            rem = (rem << 1) ^ ((rem >> 11) * 0x1F25);
        }
        let bits = ((ver as u32) << 12) | rem;
        for i in 0..18 {
            let dark = ((bits >> i) & 1) != 0;
            let a = size - 11 + i % 3;
            let b = i / 3;
            set_fn(a, b, dark);
            set_fn(b, a, dark);
        }
    }

    // Place data bits in zig-zag order
    let mut bit_idx = 0usize;
    let total_bits = codewords.len() * 8;
    let mut right = size as isize - 1;
    while right >= 1 {
        if right == 6 {
            right = 5;
        }
        for vert in 0..size {
            for j in 0..2isize {
                let x = (right - j) as usize;
                let upward = ((right + 1) & 2) == 0;
                let y = if upward { size - 1 - vert } else { vert };
                if !is_fn[y][x] && bit_idx < total_bits {
                    let dark = ((codewords[bit_idx >> 3] >> (7 - (bit_idx & 7))) & 1) != 0;
                    modules[y][x] = dark;
                    bit_idx += 1;
                }
            }
        }
        right -= 2;
    }

    // Apply mask 0..8, pick lowest penalty
    let mut best_mask = 0u32;
    let mut best_score = u32::MAX;
    for mask in 0u32..8 {
        let mut trial = modules.clone();
        apply_mask_and_format(&mut trial, &is_fn, mask);
        let score = penalty_score(&trial);
        if score < best_score {
            best_score = score;
            best_mask = mask;
        }
    }
    apply_mask_and_format(&mut modules, &is_fn, best_mask);
    modules
}

fn apply_mask_and_format(modules: &mut [Vec<bool>], is_fn: &[Vec<bool>], mask: u32) {
    let size = modules.len();
    for y in 0..size {
        for x in 0..size {
            if is_fn[y][x] {
                continue;
            }
            let invert = match mask {
                0 => (x + y) % 2 == 0,
                1 => y % 2 == 0,
                2 => x % 3 == 0,
                3 => (x + y) % 3 == 0,
                4 => (x / 3 + y / 2) % 2 == 0,
                5 => (x * y) % 2 + (x * y) % 3 == 0,
                6 => ((x * y) % 2 + (x * y) % 3) % 2 == 0,
                _ => ((x + y) % 2 + (x * y) % 3) % 2 == 0,
            };
            if invert {
                modules[y][x] = !modules[y][x];
            }
        }
    }
    // EC Level L format indicator = 0b01
    let data = (1u32 << 3) | mask;
    let mut rem = data;
    for _ in 0..10 {
        rem = (rem << 1) ^ ((rem >> 9) * 0x537);
    }
    let bits = ((data << 10) | rem) ^ 0x5412;
    for i in 0..=5 {
        modules[i][8] = ((bits >> i) & 1) != 0;
    }
    modules[7][8] = ((bits >> 6) & 1) != 0;
    modules[8][8] = ((bits >> 7) & 1) != 0;
    modules[8][7] = ((bits >> 8) & 1) != 0;
    for i in 9..15 {
        modules[8][14 - i] = ((bits >> i) & 1) != 0;
    }
    for i in 0..8 {
        modules[8][size - 1 - i] = ((bits >> i) & 1) != 0;
    }
    for i in 8..15 {
        modules[size - 15 + i][8] = ((bits >> i) & 1) != 0;
    }
    modules[size - 8][8] = true;
}

fn penalty_score(modules: &[Vec<bool>]) -> u32 {
    let size = modules.len();
    let mut score = 0u32;
    for y in 0..size {
        let mut run_color = false;
        let mut run_len = 0u32;
        for x in 0..size {
            if modules[y][x] == run_color {
                run_len += 1;
                if run_len == 5 {
                    score += 3;
                } else if run_len > 5 {
                    score += 1;
                }
            } else {
                run_color = modules[y][x];
                run_len = 1;
            }
        }
    }
    for x in 0..size {
        let mut run_color = false;
        let mut run_len = 0u32;
        for y in 0..size {
            if modules[y][x] == run_color {
                run_len += 1;
                if run_len == 5 {
                    score += 3;
                } else if run_len > 5 {
                    score += 1;
                }
            } else {
                run_color = modules[y][x];
                run_len = 1;
            }
        }
    }
    for y in 0..size.saturating_sub(1) {
        for x in 0..size.saturating_sub(1) {
            let c = modules[y][x];
            if c == modules[y][x + 1] && c == modules[y + 1][x] && c == modules[y + 1][x + 1] {
                score += 3;
            }
        }
    }
    let dark: usize = modules.iter().flat_map(|row| row.iter()).filter(|&&d| d).count();
    let total = size * size;
    let k = ((dark * 20).abs_diff(total * 10) / total) as u32;
    score + k * 10
}

fn encode_qr_svg(bytes: &[u8]) -> Option<Vec<u8>> {
    let ver = choose_version(bytes.len())?;
    let codewords = build_codewords(bytes, ver);
    let modules = draw_qr_matrix(ver, &codewords);
    let size = modules.len();
    let dim = size + QUIET_ZONE * 2;
    let mut path = String::new();
    for (y, row) in modules.iter().enumerate() {
        let mut x = 0usize;
        while x < size {
            if row[x] {
                let start = x;
                while x < size && row[x] {
                    x += 1;
                }
                use std::fmt::Write as _;
                let _ = write!(path, "M{},{}h{}v1h-{}z", start + QUIET_ZONE, y + QUIET_ZONE, x - start, x - start);
            } else {
                x += 1;
            }
        }
    }
    let svg = format!(
        r##"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {dim} {dim}" shape-rendering="crispEdges"><rect width="{dim}" height="{dim}" fill="#fff"/><path d="{path}" fill="#000"/></svg>"##
    );
    Some(svg.into_bytes())
}

#[cfg(test)]
mod tests {
    use core::prelude::v1::test;

    use super::*;

    #[test]
    fn encodes_short_and_whatsapp_length_qr_codes_to_svg() {
        let short = render_qr_image("hello").unwrap();
        let short_svg = std::str::from_utf8(&short).unwrap();
        assert!(short_svg.starts_with("<svg ") && short_svg.contains("viewBox=\"0 0 29 29\""));

        let wa_payload = format!("2@{}", "A".repeat(235));
        let wa = render_qr_image(&wa_payload).unwrap();
        let wa_svg = std::str::from_utf8(&wa).unwrap();
        assert!(wa_svg.starts_with("<svg ") && wa_svg.contains("viewBox=\"0 0 65 65\""));

        assert_eq!(render_qr_image("   "), None);
    }
}
