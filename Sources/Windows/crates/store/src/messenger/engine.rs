//! Local backend settings: thread backfill configuration, progress and health.

use super::*;
use crate::{EngineHealth, Session};

/// Same limits the backend applies when it saves the settings.
pub(crate) fn normalize(batch_count: i64, batch_delay_ms: i64) -> (i64, i64) {
    let batch_count = batch_count.max(-1);
    let delay = if batch_delay_ms <= 0 { 2000 } else { batch_delay_ms.clamp(500, 30_000) };
    (batch_count, delay)
}

pub(crate) fn load_engine_settings(s: &mut Session, cx: &mut Context<Session>) {
    if s.engine.is_busy() {
        return;
    }
    let task = spawn_job(s, cx, async move |job, cx| {
        let result = job.call(cx, |api| async move { api.thread_backfill_settings().await }).await;
        let storage = job.call(cx, |api| async move { api.media_storage_stats().await }).await;
        job.apply(cx, |s, _| {
            s.engine.is_loading = false;
            match result {
                Ok(settings) => {
                    s.engine.settings = Some(settings);
                    s.engine.error = None;
                }
                Err(error) => s.engine.error = Some(error.to_string()),
            }
            if let Ok(stats) = storage {
                s.engine.video_storage = Some(stats);
            }
        });
    });
    if let Some(task) = task {
        s.engine.is_loading = true;
        s.engine.error = None;
        live_mut(s).engine_task = Some(task);
        cx.notify();
    }
}

pub(crate) fn update_engine_settings(
    s: &mut Session,
    batch_count: i64,
    batch_delay_ms: i64,
    cx: &mut Context<Session>,
) {
    if s.engine.is_busy() {
        return;
    }
    let (batch_count, batch_delay_ms) = normalize(batch_count, batch_delay_ms);
    let task = spawn_job(s, cx, async move |job, cx| {
        let result = job
            .call(cx, move |api| async move { api.update_thread_backfill_settings(batch_count, batch_delay_ms).await })
            .await;
        job.apply(cx, |s, _| {
            s.engine.is_loading = false;
            match result {
                Ok(settings) => {
                    s.engine.settings = Some(settings);
                    s.engine.error = None;
                }
                Err(error) => s.engine.error = Some(error.to_string()),
            }
        });
    });
    match task {
        Some(task) => {
            s.engine.is_loading = true;
            s.engine.error = None;
            live_mut(s).engine_task = Some(task);
            cx.notify();
        }
        None => {
            s.engine.error = Some(not_connected());
            cx.notify();
        }
    }
}

pub(crate) fn check_backend_health(s: &mut Session, cx: &mut Context<Session>) {
    if s.engine.is_busy() {
        return;
    }
    let task = spawn_job(s, cx, async move |job, cx| {
        let health = job.call(cx, |api| async move { api.client.health().await }).await;
        let settings = job.call(cx, |api| async move { api.thread_backfill_settings().await }).await;
        let health = match health {
            Ok(health) => EngineHealth::Available(health),
            Err(_) => EngineHealth::Unavailable,
        };
        job.apply(cx, |s, _| {
            s.engine.is_checking = false;
            s.engine.health = Some(health);
            if let Ok(settings) = settings {
                s.engine.settings = Some(settings);
                s.engine.error = None;
            }
        });
    });
    match task {
        Some(task) => {
            s.engine.is_checking = true;
            live_mut(s).engine_task = Some(task);
            cx.notify();
        }
        None => {
            s.engine.health = Some(EngineHealth::Unavailable);
            cx.notify();
        }
    }
}

pub(crate) fn load_video_storage(s: &mut Session, cx: &mut Context<Session>) {
    if s.engine.is_busy() {
        return;
    }
    let task = spawn_job(s, cx, async move |job, cx| {
        let result = job.call(cx, |api| async move { api.media_storage_stats().await }).await;
        job.apply(cx, |s, _| {
            s.engine.is_loading = false;
            match result {
                Ok(stats) => {
                    s.engine.video_storage = Some(stats);
                    s.engine.video_storage_cleared = None;
                }
                Err(error) => s.engine.error = Some(error.to_string()),
            }
        });
    });
    if let Some(task) = task {
        s.engine.is_loading = true;
        live_mut(s).engine_task = Some(task);
        cx.notify();
    }
}

pub(crate) fn clear_video_storage(s: &mut Session, cx: &mut Context<Session>) {
    if s.engine.is_busy() {
        return;
    }
    let task = spawn_job(s, cx, async move |job, cx| {
        let result = job.call(cx, |api| async move { api.clear_media_storage().await }).await;
        let stats = job.call(cx, |api| async move { api.media_storage_stats().await }).await;
        job.apply(cx, |s, _| {
            s.engine.is_loading = false;
            match result {
                Ok(cleared) => {
                    let mb = cleared.freed_bytes as f64 / (1024.0 * 1024.0);
                    s.engine.video_storage_cleared = Some(language().pick(
                        format!("Đã dọn {} video ({mb:.1} MB)", cleared.cleared_count),
                        format!("Cleared {} videos ({mb:.1} MB)", cleared.cleared_count),
                    ));
                    s.engine.error = None;
                }
                Err(error) => s.engine.error = Some(error.to_string()),
            }
            if let Ok(stats) = stats {
                s.engine.video_storage = Some(stats);
            }
        });
    });
    if let Some(task) = task {
        s.engine.is_loading = true;
        live_mut(s).engine_task = Some(task);
        cx.notify();
    }
}

pub(crate) fn load_diagnostics(s: &mut Session, cx: &mut Context<Session>) {
    if s.engine.is_busy() {
        return;
    }
    let task = spawn_job(s, cx, async move |job, cx| {
        let result = job.call(cx, |api| async move { api.diagnostics().await }).await;
        job.apply(cx, |s, _| {
            s.engine.is_checking = false;
            match result {
                Ok(diag) => {
                    s.engine.diagnostics = Some(diag);
                    s.engine.error = None;
                }
                Err(error) => s.engine.error = Some(error.to_string()),
            }
        });
    });
    if let Some(task) = task {
        s.engine.is_checking = true;
        live_mut(s).engine_task = Some(task);
        cx.notify();
    }
}

#[cfg(test)]
mod tests {
    // Not the `test` macro that `gpui_kit::*` brings in.
    use core::prelude::v1::test;

    use super::*;
    use crate::{EngineHealth, backfill_status_text, engine_health_text};
    use messenger_core::api::Health;
    use messenger_core::api::messenger::ThreadBackfillSettings;
    use messenger_core::l10n::Language;

    fn snapshot(status: &str, regular: i64, e2ee: i64) -> ThreadBackfillSettings {
        ThreadBackfillSettings {
            batch_count: -1,
            batch_delay_ms: 2000,
            status: status.into(),
            regular_completed: false,
            e2ee_completed: false,
            regular_pages_loaded: regular,
            e2ee_pages_loaded: e2ee,
        }
    }

    #[test]
    fn clamps_like_the_backend() {
        assert_eq!(normalize(-4, 0), (-1, 2000));
        assert_eq!(normalize(10, 100), (10, 500));
        assert_eq!(normalize(10, 60_000), (10, 30_000));
        assert_eq!(normalize(5, 3000), (5, 3000));
    }

    #[test]
    fn status_text_shows_pages_when_loaded() {
        let idle = snapshot("idle", 0, 0);
        assert_eq!(backfill_status_text(&idle, Language::En), "Status: idle");
        let running = snapshot("running", 2, 3);
        assert_eq!(backfill_status_text(&running, Language::En), "Status: running (5 pages)");
        assert_eq!(backfill_status_text(&running, Language::Vi), "Trạng thái: running (5 trang)");
    }

    #[test]
    fn health_text_covers_each_state() {
        assert_eq!(engine_health_text(None, false, Language::En), "Not checked");
        assert_eq!(engine_health_text(None, true, Language::En), "Checking…");
        let unavailable = EngineHealth::Unavailable;
        assert_eq!(engine_health_text(Some(&unavailable), false, Language::En), "Backend unavailable");
        let ready = EngineHealth::Available(Health {
            status: "ready".into(),
            connection_status: "connected".into(),
            protocol_version: 1,
        });
        assert_eq!(engine_health_text(Some(&ready), false, Language::En), "API ready · Messenger connected · v1");
    }
}
