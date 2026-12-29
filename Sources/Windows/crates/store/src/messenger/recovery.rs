//! Catches up after the network or the backend's link to Messenger was lost.

use std::time::Duration;

use gpui_kit::*;
use messenger_core::transport::BackendError;
use messenger_core::usecase::backoff::RetryBackoff;

use super::*;
use crate::{ConnectionState, Session};

pub(crate) fn force_sync(s: &mut Session, cx: &mut Context<Session>) {
    schedule(s, cx);
}

pub(super) fn start(s: &mut Session, cx: &mut Context<Session>) {
    stop(s);
    live_mut(s).link = "connected".into();
    s.connection = ConnectionState::Online;
    let task = crate::network::watch(cx, on_network);
    live_mut(s).network = Some(task);
}

pub(super) fn stop(s: &mut Session) {
    let live = live_mut(s);
    live.network = None;
    live.recovery = None;
    live.needs_recovery = false;
    live.network_available = None;
}

fn on_network(s: &mut Session, available: bool, cx: &mut Context<Session>) {
    let previous = live_mut(s).network_available.replace(available);
    if !available && previous != Some(false) {
        let live = live_mut(s);
        live.needs_recovery = true;
        live.recovery = None;
        s.is_loading_threads = false;
        s.connection = ConnectionState::Offline;
    } else if available && previous == Some(false) {
        schedule(s, cx);
    }
    cx.notify();
}

/// Handles the backend's link status from an event batch.
pub(super) fn observe_link(s: &mut Session, link: &str, cx: &mut Context<Session>) {
    let state = live_mut(s);
    let previous = std::mem::replace(&mut state.link, link.to_owned());
    link.clone_into(&mut state.history_link);
    let (offline, idle) = (state.network_available == Some(false), state.recovery.is_none());
    conversation::update_history_flags(s);
    if offline || !idle {
        return;
    }
    let is_failed = matches!(s.connection, ConnectionState::Failed | ConnectionState::Expired);
    match link {
        "connected" if live(s).needs_recovery => {
            live_mut(s).needs_recovery = false;
            if !is_failed {
                s.connection = ConnectionState::Online;
                refresh_after_transient_reconnect(s, cx);
            }
        }
        "connected" if !is_failed => s.connection = ConnectionState::Online,
        "connected" => {}
        "disconnected" | "error" => {
            if previous != link && !is_failed {
                schedule(s, cx);
            } else if !is_failed {
                s.connection = ConnectionState::Reconnecting;
            }
        }
        "reconnecting" | "connecting" => {
            if previous == "connected" {
                live_mut(s).needs_recovery = true;
            }
            if !is_failed {
                s.connection = ConnectionState::Reconnecting;
            }
        }
        _ => {
            if !is_failed {
                s.connection = ConnectionState::Reconnecting;
            }
        }
    }
}

fn refresh_after_transient_reconnect(s: &mut Session, cx: &mut Context<Session>) {
    if state(s).client.is_none() {
        return;
    }
    let _ = spawn_job(s, cx, async move |job, cx| {
        let _ = inbox::load(&job, cx).await;
        if let Some(open) = job.apply(cx, |s, _| s.selected_thread_id.clone()).flatten() {
            let _ = conversation::load_latest(&job, &open, cx).await;
        }
    });
}

fn schedule(s: &mut Session, cx: &mut Context<Session>) {
    if state(s).client.is_none() {
        return;
    }
    let live = live_mut(s);
    live.needs_recovery = true;
    if live.network_available == Some(false) {
        s.connection = ConnectionState::Offline;
        return;
    }
    if live.recovery.is_some() {
        return;
    }
    s.connection = ConnectionState::Syncing;
    let task = spawn_job(s, cx, async move |job, cx| {
        let mut backoff = RetryBackoff::default();
        let mut is_synced = false;
        loop {
            let result = catch_up(&job, &mut is_synced, cx).await;
            let retry = job.apply(cx, |s, _| settle(s, result)).unwrap_or(false);
            if !retry {
                return;
            }
            let jitter = f64::from(uuid::Uuid::new_v4().as_bytes()[0]) / 255.;
            sleep(cx, recovery_delay(backoff.next_delay(), jitter)).await;
            job.apply(cx, |s, _| {
                if !is_synced {
                    s.connection = ConnectionState::Syncing;
                }
            });
        }
    });
    live_mut(s).recovery = task;
    cx.notify();
}

async fn catch_up(job: &Job, is_synced: &mut bool, cx: &mut AsyncApp) -> Result<(), BackendError> {
    if !*is_synced {
        job.call(cx, |api| async move { api.force_sync().await }).await?;
        *is_synced = true;
    }
    inbox::load(job, cx).await?;
    if let Some(open) = job.apply(cx, |s, _| s.selected_thread_id.clone()).flatten() {
        conversation::load_latest(job, &open, cx).await?;
    }
    Ok(())
}

/// Records the outcome of one attempt. Returns whether to try again.
fn settle(s: &mut Session, result: Result<(), BackendError>) -> bool {
    let live = live_mut(s);
    let is_linked = live.link == "connected";
    let retry = result.as_ref().is_err_and(is_transient);
    if !retry {
        live.needs_recovery = false;
        live.recovery = None;
    }
    s.connection = match result {
        Ok(()) if is_linked => ConnectionState::Online,
        Err(error) if is_expired(&error) => ConnectionState::Expired,
        Err(_) if !retry => ConnectionState::Failed,
        _ => ConnectionState::Reconnecting,
    };
    retry
}

pub(super) fn is_expired(error: &BackendError) -> bool {
    matches!(error, BackendError::Http { status: 401, message, .. } if message.contains("Messenger session expired"))
}

pub(super) fn is_transient(error: &BackendError) -> bool {
    match error {
        BackendError::ConnectionFailed | BackendError::RequestFailed => true,
        BackendError::Http { status, .. } => matches!(status, 429 | 502 | 503 | 504),
        _ => false,
    }
}

/// Spreads retries by up to 20%, within 30 seconds.
pub(super) fn recovery_delay(delay: Duration, jitter: f64) -> Duration {
    delay.mul_f64(1. + 0.2 * jitter.clamp(0., 1.)).min(Duration::from_secs(30))
}
