//! Sticker and GIF pickers.

use std::path::PathBuf;
use std::time::Duration;

use gpui_kit::*;
use messenger_core::api::messenger::SendResult;
use messenger_core::model::*;
use messenger_core::transport::BackendError;

use super::conversation::load_latest;
use super::files::{add_pending, media_delivery, media_url, remove_pending, report};
use super::*;
use crate::{MediaPick, Session};

const SEARCH_DELAY: Duration = Duration::from_millis(500);
/// GIPHY rejects longer queries.
const MAX_GIF_QUERY: usize = 50;

fn update_loading(s: &mut Session) {
    let live = live(s);
    s.is_loading_media = live.sticker_catalog.is_some() || live.gif_catalog.is_some() || live.picker_query.is_some();
}

/// Loads recent stickers and the list of packs.
pub(crate) fn load_stickers(s: &mut Session, cx: &mut Context<Session>) {
    s.media_error = None;
    let task = spawn_job(s, cx, async move |job, cx| {
        let recent = job.call(cx, |api| async move { api.stickers().await }).await;
        let packs = job.call(cx, |api| async move { api.sticker_packs().await }).await;
        job.apply(cx, |s, _| {
            live_mut(s).sticker_catalog = None;
            match recent {
                Ok(recent) => s.stickers = recent,
                Err(error) => s.media_error = Some(error.to_string()),
            }
            match packs {
                Ok(packs) => s.sticker_packs = packs,
                Err(error) => s.media_error = Some(error.to_string()),
            }
            update_loading(s);
        });
    });
    live_mut(s).sticker_catalog = task;
    update_loading(s);
    cx.notify();
}

/// Runs a picker request whose result replaces that of any earlier one.
fn query(
    s: &mut Session,
    cx: &mut Context<Session>,
    f: impl AsyncFnOnce(&Job, &mut AsyncApp) -> Result<(), BackendError> + 'static,
) {
    let task = spawn_job(s, cx, async move |job, cx| {
        let result = f(&job, cx).await;
        job.apply(cx, |s, _| {
            live_mut(s).picker_query = None;
            if let Err(error) = result {
                s.media_error = Some(error.to_string());
            }
            update_loading(s);
        });
    });
    live_mut(s).picker_query = task;
}

fn reset_query(s: &mut Session, cx: &mut Context<Session>) {
    live_mut(s).picker_query = None;
    s.pack_stickers.clear();
    s.remote_gifs.clear();
    s.media_partial = false;
    s.media_error = None;
    cx.notify();
}

/// Opens a pack; an empty id goes back to the list of packs.
pub(crate) fn load_sticker_pack(s: &mut Session, pack_id: String, cx: &mut Context<Session>) {
    reset_query(s, cx);
    if !pack_id.is_empty() {
        query(s, cx, async move |job, cx| {
            let stickers = job.call(cx, move |api| async move { api.sticker_pack(&pack_id).await }).await?;
            job.apply(cx, |s, _| s.pack_stickers = stickers);
            Ok(())
        });
    }
    update_loading(s);
}

pub(crate) fn search_stickers(s: &mut Session, text: String, cx: &mut Context<Session>) {
    reset_query(s, cx);
    let text = text.trim().to_owned();
    if text.chars().count() >= 2 {
        query(s, cx, async move |job, cx| {
            sleep(cx, SEARCH_DELAY).await;
            let found = job.call(cx, move |api| async move { api.search_stickers(&text).await }).await?;
            job.apply(cx, |s, _| {
                s.pack_stickers = found.items;
                s.media_partial = found.partial;
            });
            Ok(())
        });
    }
    update_loading(s);
}

/// Loads GIFs from the user's chats and asks whether GIPHY can be searched.
pub(crate) fn load_gifs(s: &mut Session, cx: &mut Context<Session>) {
    s.media_error = None;
    let task = spawn_job(s, cx, async move |job, cx| {
        let recent = job.call(cx, |api| async move { api.gifs().await }).await;
        let is_enabled = job.call(cx, |api| async move { api.giphy_enabled().await }).await;
        job.apply(cx, |s, _| {
            live_mut(s).gif_catalog = None;
            s.giphy_enabled = is_enabled.unwrap_or(false);
            match recent {
                Ok(recent) => s.recent_gifs = recent,
                Err(error) => s.media_error = Some(error.to_string()),
            }
            update_loading(s);
        });
    });
    live_mut(s).gif_catalog = task;
    update_loading(s);
    cx.notify();
}

pub(crate) fn search_gifs(s: &mut Session, text: String, cx: &mut Context<Session>) {
    reset_query(s, cx);
    let text: String = text.trim().chars().take(MAX_GIF_QUERY).collect();
    if text.chars().count() >= 2 {
        query(s, cx, async move |job, cx| {
            sleep(cx, SEARCH_DELAY).await;
            let found = job.call(cx, move |api| async move { api.search_giphy(&text).await }).await?;
            job.apply(cx, |s, _| s.remote_gifs = found);
            Ok(())
        });
    }
    update_loading(s);
}

async fn request(
    api: MessengerApi,
    thread_id: ThreadId,
    request_id: String,
    item: MediaPick,
    staging: Option<PathBuf>,
) -> Result<SendResult, BackendError> {
    match item {
        MediaPick::Sticker(item) => api.send_sticker(&thread_id, &request_id, &item.sticker_id, None).await,
        MediaPick::PackSticker(item) => {
            api.send_sticker(&thread_id, &request_id, &item.sticker_id, Some(&item.pack_id)).await
        }
        MediaPick::RecentGif(item) => api.send_gif(&thread_id, &request_id, &item.attachment_id).await,
        MediaPick::RemoteGif(item) => api.send_gif(&thread_id, &request_id, &format!("giphy:{}", item.id)).await,
        MediaPick::CustomSticker(item) => {
            let path = messenger_core::custom_stickers::CustomStickerStore::default_location().asset_path(&item);
            let staging = staging.ok_or(BackendError::StagingFailed)?;
            let filename = path.file_name().unwrap_or_default().to_string_lossy().into_owned();
            let mime_type = super::files::mime_type(&path).to_owned();
            let file = messenger_core::api::messenger::SendFile {
                client_request_id: request_id,
                thread_id,
                source: messenger_core::api::messenger::FileSource::Path(path),
                filename,
                mime_type,
            };
            api.send_file(file, staging).await
        }
    }
}

/// How the pick looks until the sent message arrives.
pub(super) fn preview(item: &MediaPick) -> MessageAttachment {
    let (id, kind, url, aspect_ratio, title, mime_type) = match item {
        MediaPick::Sticker(item) => (
            item.attachment_id.clone(),
            "sticker",
            media_url(&item.attachment_id),
            item.aspect_ratio(),
            "Sticker".to_owned(),
            item.mime_type.as_deref().unwrap_or("image/webp"),
        ),
        MediaPick::PackSticker(item) => (
            item.sticker_id.clone(),
            "sticker",
            item.url.clone(),
            item.aspect_ratio(),
            item.label.clone(),
            "image/webp",
        ),
        MediaPick::RecentGif(item) => (
            item.attachment_id.clone(),
            "image",
            media_url(&item.attachment_id),
            item.aspect_ratio(),
            item.filename.clone().unwrap_or_else(|| "GIF".to_owned()),
            "image/gif",
        ),
        MediaPick::RemoteGif(item) => (
            format!("giphy:{}", item.id),
            "image",
            item.preview_url(),
            item.aspect_ratio(),
            item.title.clone(),
            "image/gif",
        ),
        MediaPick::CustomSticker(item) => (
            item.id.to_string(),
            "sticker",
            String::new(),
            if item.height > 0 { Some(item.width as f64 / item.height as f64) } else { Some(1.0) },
            item.name.clone(),
            "image/png",
        ),
    };
    MessageAttachment {
        id,
        kind: kind.into(),
        url,
        aspect_ratio,
        title: Some(title),
        mime_type: Some(mime_type.to_owned()),
        ..Default::default()
    }
}

pub(crate) fn send_media(s: &mut Session, item: MediaPick, cx: &mut Context<Session>) {
    let Some(thread_id) = s.selected_thread_id.clone() else { return };
    if s.is_sending_file || live(s).is_sending_pick {
        return;
    }
    let staging = if matches!(item, MediaPick::CustomSticker(_)) { state(s).process.staging_dir().ok() } else { None };
    let is_sticker = matches!(item, MediaPick::Sticker(_) | MediaPick::PackSticker(_));
    let attachment = preview(&item);
    let request_id = uuid::Uuid::new_v4().to_string();
    let local_id = format!("opt_picker_{request_id}");
    let (thread, local) = (thread_id.clone(), local_id.clone());
    let task = spawn_job(s, cx, async move |job, cx| {
        let (to, id) = (thread_id.clone(), request_id.clone());
        let result = job.call(cx, move |api| request(api, to, id, item, staging)).await;
        let delivery = media_delivery(&job, &request_id, result, cx).await;
        job.apply(cx, |s, _| {
            live_mut(s).is_sending_pick = false;
            remove_pending(s, &thread_id, &local_id);
        });
        let result = report(&job, delivery, cx).await;
        if result.is_ok() {
            load_latest(&job, &thread_id, cx).await.ok();
        }
        job.apply(cx, |s, cx| match result {
            // The sticker is now among the recent ones.
            Ok(()) if is_sticker => load_stickers(s, cx),
            Ok(()) => {}
            Err(error) => s.send_error = Some(error),
        });
    });
    match task {
        Some(task) => {
            s.send_error = None;
            live_mut(s).is_sending_pick = true;
            add_pending(s, &thread, &local, attachment);
            task.detach();
        }
        None => s.send_error = Some(not_connected()),
    }
    cx.notify();
}
