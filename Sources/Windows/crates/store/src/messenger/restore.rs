//! Restores encrypted history with the user's PIN or recovery code.

use std::time::Duration;

use gpui_kit::*;
use messenger_core::api::messenger::{HistoryRestoreResult, HistoryStatus};
use messenger_core::usecase::cookies::{history_restore_failure_message, is_six_digit_restore_pin};

use super::*;
use crate::{RestoreRequest, Session};

const POLL_INTERVAL: Duration = Duration::from_secs(2);

pub(crate) fn restore_history(s: &mut Session, request: RestoreRequest, cx: &mut Context<Session>) {
    match request {
        RestoreRequest::Open => open(s, cx),
        RestoreRequest::Pin(code) | RestoreRequest::RecoveryCode(code) => submit(s, &code, cx),
        RestoreRequest::Dismiss if s.restore.open => {
            s.restore.open = false;
            s.restore.error = None;
        }
        // Without the sheet, this is the banner's "not now", which is remembered.
        RestoreRequest::Dismiss => {
            s.restore.error = None;
            live_mut(s).history_deferred = true;
            if let Some(account) = &s.account_id {
                crate::prefs::save(&session::deferred_key(account), &true);
            }
            update_ui(s);
        }
        // Phone sync is Zalo's.
        RestoreRequest::StartPhoneSync | RestoreRequest::CancelPhoneSync => {}
    }
    cx.notify();
}

fn open(s: &mut Session, cx: &mut Context<Session>) {
    s.restore.open = true;
    s.restore.error = None;
    let task = spawn_job(s, cx, async move |job, cx| {
        let status = job.call(cx, |api| async move { api.history_status().await }).await;
        job.apply(cx, |s, cx| match status {
            Ok(status) => show_status(s, status, cx),
            Err(error) => s.restore.error = Some(error.to_string()),
        });
    });
    match task {
        Some(task) => live_mut(s).restore_task = Some(task),
        None => {
            s.restore.error = Some(text(
                "Hãy đăng nhập Messenger trước khi khôi phục lịch sử mã hóa.",
                "Sign in to Messenger before restoring encrypted history.",
            ));
        }
    }
}

fn submit(s: &mut Session, code: &str, cx: &mut Context<Session>) {
    let code = code.trim().to_uppercase();
    if code.is_empty() || s.restore.busy {
        return;
    }
    let is_pin = is_six_digit_restore_pin(&code);
    if !is_pin && code.chars().count() != 40 {
        s.restore.error = Some(text(
            "Nhập mã PIN 6 chữ số hoặc mã khôi phục 40 ký tự.",
            "Enter a six-digit PIN or a 40-character recovery code.",
        ));
        return;
    }
    s.restore.error = None;
    let task = spawn_job(s, cx, async move |job, cx| {
        let result = job
            .call(cx, move |api| async move {
                let (pin, recovery_code) = if is_pin { (Some(&*code), None) } else { (None, Some(&*code)) };
                api.restore_history(pin, recovery_code).await
            })
            .await;
        let open = job.apply(cx, |s, cx| {
            s.restore.busy = false;
            match result.map_err(|error| error.to_string()).and_then(check_result) {
                Ok(status) => {
                    // Threads that looked empty may have messages now.
                    let live = live_mut(s);
                    live.fetched_initial.clear();
                    live.history_state = "unknown".into();
                    live.has_more_remote = None;
                    conversation::update_history_flags(s);
                    show_status(s, status, cx);
                    s.selected_thread_id.clone()
                }
                Err(error) => {
                    s.restore.error = Some(error);
                    None
                }
            }
        });
        if let Some(open) = open.flatten() {
            conversation::load_latest(&job, &open, cx).await.ok();
        }
    });
    s.restore.busy = task.is_some();
    if task.is_none() {
        s.restore.error = Some(not_connected());
    }
    live_mut(s).restore_task = task;
}

pub(super) fn check_result(result: HistoryRestoreResult) -> Result<HistoryStatus, String> {
    if result.state == "invalid_pin" {
        let error = text("Messenger không xác minh được mã PIN đó.", "Messenger could not verify that PIN.");
        return Err(match result.attempts_remaining {
            Some(left) => format!("{error} {}", text(&format!("Còn {left} lần thử."), &format!("{left} attempts remain."))),
            None => error,
        });
    }
    if result.enrolled != Some(true) {
        return Err(history_restore_failure_message(&result.state, result.error.as_deref()));
    }
    Ok(HistoryStatus {
        available: true,
        enrolled: true,
        backfill_state: result.backfill_state.unwrap_or_else(|| "pending".into()),
        state: result.state,
    })
}

/// Loads the status after sign-in. The Messenger session can become ready after the inbox.
pub(super) fn watch_status(s: &mut Session, cx: &mut Context<Session>) {
    let task = spawn_job(s, cx, async move |job, cx| {
        for _ in 0..30 {
            if let Ok(status) = job.call(cx, |api| async move { api.history_status().await }).await {
                // This may replace the task that is running here, so it comes last.
                job.apply(cx, |s, cx| show_status(s, status, cx));
                return;
            }
            sleep(cx, POLL_INTERVAL).await;
        }
    });
    live_mut(s).history_task = task;
}

/// Follows the download of encrypted history for up to four minutes.
fn watch_backfill(s: &mut Session, cx: &mut Context<Session>) {
    let task = spawn_job(s, cx, async move |job, cx| {
        for _ in 0..120 {
            sleep(cx, POLL_INTERVAL).await;
            let status = job.call(cx, |api| async move { api.history_status().await }).await;
            let is_done = job.apply(cx, |s, _| match status {
                Ok(status) => {
                    let is_done = matches!(status.backfill_state.as_str(), "complete" | "failed");
                    live_mut(s).history = Some(status);
                    update_ui(s);
                    is_done
                }
                Err(error) => {
                    s.restore.error = Some(error.to_string());
                    true
                }
            });
            if is_done != Some(false) {
                return;
            }
        }
    });
    live_mut(s).history_task = task;
}

fn show_status(s: &mut Session, status: HistoryStatus, cx: &mut Context<Session>) {
    let is_syncing = status.enrolled && !matches!(status.backfill_state.as_str(), "complete" | "failed");
    live_mut(s).history = Some(status);
    update_ui(s);
    if is_syncing {
        watch_backfill(s, cx);
    }
}

/// Derives what the banner and the sheet show.
pub(super) fn update_ui(s: &mut Session) {
    let live = live(s);
    let history = live.history.clone();
    let asks_pin = history.as_ref().is_some_and(|status| status.state == "pin_required") && !live.history_deferred;
    // The open chat cannot show older messages without it, even after "not now".
    s.restore.needed = asks_pin || (s.selected_thread_id.is_some() && live.history_state == "restore_required");
    let Some(history) = history else { return };
    let backfill = history.backfill_state.as_str();
    s.restore.completed = history.enrolled && backfill == "complete";
    if s.restore.completed {
        s.restore.error = None;
    }
    s.restore.status = if !history.available {
        Some(text(
            "Tài khoản Messenger này không có bản sao lưu lịch sử an toàn.",
            "This Messenger account has no secure history backup.",
        ))
    } else if history.enrolled {
        Some(match backfill {
            "complete" => text("Lịch sử mã hóa đã được đồng bộ.", "Encrypted history is synchronized."),
            "failed" => text(
                "Một phần lịch sử mã hóa chưa đồng bộ được. Kiểm tra kết nối rồi thử đồng bộ lại.",
                "Some encrypted history could not be synchronized. Check your connection and retry sync.",
            ),
            "pending" => text(
                "Thiết bị đã được đăng ký. Lịch sử mã hóa đang chờ đồng bộ.",
                "Secure-history device enrolled. Encrypted history is waiting to sync.",
            ),
            _ => text(
                "Lịch sử mã hóa đang được đồng bộ trong nền.",
                "Encrypted history is syncing in the background.",
            ),
        })
    } else {
        None
    };
}
