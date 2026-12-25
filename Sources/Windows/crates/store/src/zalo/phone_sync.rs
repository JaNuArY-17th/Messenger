//! Copying older messages from the phone, shown through [`RestoreUi`].
use gpui_kit::*;
use messenger_core::api::zalo::ZaloPhoneSyncStatus;

use super::{api, live};
use crate::remote::{self, text};
use crate::{RestoreRequest, RestoreUi, Session};

pub(crate) fn restore_history(s: &mut Session, request: RestoreRequest, cx: &mut Context<Session>) {
    match request {
        RestoreRequest::Open => s.restore.open = true,
        RestoreRequest::Dismiss => {
            s.restore.open = false;
            s.restore.error = None;
        }
        RestoreRequest::StartPhoneSync => start(s, cx),
        RestoreRequest::CancelPhoneSync => cancel(s, cx),
        RestoreRequest::Pin(_) | RestoreRequest::RecoveryCode(_) => {}
    }
    cx.notify();
}

/// Shows the backend's report. An error of this app's own request stays until the next request.
pub(super) fn show(s: &mut Session, status: Option<&ZaloPhoneSyncStatus>) {
    let next = describe(status);
    let RestoreUi { open, error, .. } = std::mem::take(&mut s.restore);
    let error = if next.busy { None } else { error };
    s.restore = RestoreUi { open, error, ..next };
}

fn describe(status: Option<&ZaloPhoneSyncStatus>) -> RestoreUi {
    let Some(status) = status.filter(|status| !matches!(status.state.as_str(), "" | "idle")) else {
        return RestoreUi::default();
    };
    let count = status.imported.unwrap_or(0);
    let message = if status.is_active() {
        if status.state == "transferring" {
            text("Đang đồng bộ tin nhắn từ điện thoại…", "Syncing messages from your phone…")
        } else {
            text(
                "Hãy xác nhận đồng bộ trong ứng dụng Zalo trên điện thoại.",
                "Confirm sync in the Zalo app on your phone.",
            )
        }
    } else {
        match status.state.as_str() {
            "completed" => text("Đã đồng bộ xong. Đã nhập {} tin nhắn.", "Sync finished. Imported {} messages."),
            "partial" => text(
                "Đồng bộ một phần. Đã nhập {} tin nhắn. Một số dữ liệu không đọc được.",
                "Partial sync. Imported {} messages. Some data could not be read.",
            ),
            "declined" => text("Điện thoại đã từ chối đồng bộ.", "Sync declined on phone."),
            "expired" => text("Yêu cầu đồng bộ đã hết hạn.", "Sync request expired."),
            "canceled" => text("Đã hủy đồng bộ.", "Sync canceled."),
            "interrupted" => text("Mất kết nối làm gián đoạn đồng bộ.", "Connection interrupted the sync."),
            _ => text("Đồng bộ thất bại. Hãy thử lại.", "Sync failed. Please try again."),
        }
    };
    RestoreUi {
        busy: status.is_active(),
        status: Some(message.replace("{}", &count.to_string())),
        completed: status.state == "completed",
        ..Default::default()
    }
}

fn start(s: &mut Session, cx: &mut Context<Session>) {
    let failure = || {
        text(
            "Không gửi được yêu cầu đồng bộ. Hãy kiểm tra kết nối Zalo rồi thử lại.",
            "Could not request phone sync. Check the Zalo connection and try again.",
        )
    };
    if s.restore.busy {
        return;
    }
    if !live(s).is_online {
        s.restore.error = Some(failure());
        return;
    }
    s.restore.busy = true;
    s.restore.error = None;
    remote::run(s, cx, async move |job, cx| {
        let status = job.call(cx, |client| async move { api(client).start_phone_sync().await }).await;
        job.apply(cx, |s, _| match status {
            Ok(status) => show(s, Some(&status)),
            Err(_) => {
                s.restore.busy = false;
                s.restore.error = Some(failure());
            }
        })
    });
}

fn cancel(s: &mut Session, cx: &mut Context<Session>) {
    if !s.restore.busy {
        return;
    }
    remote::run(s, cx, async |job, cx| {
        let result = job.call(cx, |client| async move { api(client).cancel_phone_sync().await }).await;
        job.apply(cx, |s, _| match result {
            Ok(()) => show(s, Some(&ZaloPhoneSyncStatus { state: "canceled".into(), ..Default::default() })),
            Err(_) => {
                s.restore.error = Some(text("Không hủy được đồng bộ.", "Could not cancel phone sync."));
            }
        })
    });
}
