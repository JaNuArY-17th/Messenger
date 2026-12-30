//! Sticker packs and sending stickers.
use gpui_kit::*;
use messenger_core::model::*;

use super::{accepted_thread, api, live, live_mut, session::reload, uncertain_text};
use crate::remote::{self, text};
use crate::{MediaPick, Session};

const CATALOG_SIZE: usize = 24;

/// Loads the sticker sections once per account, then runs `show`.
fn with_sections(s: &mut Session, cx: &mut Context<Session>, show: impl FnOnce(&mut Session) + 'static) {
    s.media_error = None;
    cx.notify();
    if !live(s).sections.is_empty() {
        s.is_loading_media = false;
        live_mut(s).picker = None;
        return show(s);
    }
    let task = remote::spawn(s, cx, async move |job, cx| {
        let sections = job.call(cx, |client| async move { api(client).stickers().await }).await;
        job.apply(cx, |s, _| {
            s.is_loading_media = false;
            match sections {
                Ok(sections) => {
                    live_mut(s).sections = sections;
                    show(s);
                }
                Err(error) => s.media_error = Some(error.to_string()),
            }
        })
    });
    s.is_loading_media = task.is_some();
    live_mut(s).picker = task;
}

/// Fills the pack list and the first page of stickers.
fn show_catalog(s: &mut Session) {
    let sections = &live(s).sections;
    let packs = sections.iter().map(|section| StickerPack { id: section.id.clone(), name: section.name.clone() });
    let packs = packs.collect();
    let stickers = sections.iter().flat_map(|section| &section.items).take(CATALOG_SIZE);
    let stickers = stickers
        .map(|item| StickerItem {
            sticker_id: item.sticker_id.clone(),
            attachment_id: item.url.clone(),
            mime_type: Some("image/webp".into()),
            width: Some(item.width),
            height: Some(item.height),
            updated_at: None,
        })
        .collect();
    s.sticker_packs = packs;
    s.stickers = stickers;
}

pub(crate) fn load_stickers(s: &mut Session, cx: &mut Context<Session>) {
    with_sections(s, cx, show_catalog);
}

pub(crate) fn load_sticker_pack(s: &mut Session, pack_id: String, cx: &mut Context<Session>) {
    s.pack_stickers.clear();
    with_sections(s, cx, move |s| {
        show_catalog(s);
        let pack = live(s).sections.iter().find(|section| section.id == pack_id);
        s.pack_stickers = pack.map(|section| section.items.clone()).unwrap_or_default();
    });
}

pub(crate) fn search_stickers(s: &mut Session, query: String, cx: &mut Context<Session>) {
    s.media_partial = false;
    with_sections(s, cx, move |s| {
        show_catalog(s);
        let query = query.trim().to_lowercase();
        let matches = |item: &&PackSticker| {
            item.label.to_lowercase().contains(&query) || item.pack_id.to_lowercase().contains(&query)
        };
        let items = live(s).sections.iter().flat_map(|section| &section.items);
        s.pack_stickers = if query.is_empty() { Vec::new() } else { items.filter(matches).cloned().collect() };
    });
}

pub(crate) fn send_media(s: &mut Session, item: MediaPick, cx: &mut Context<Session>) {
    let sticker = match item {
        MediaPick::Sticker(item) => item.sticker_id,
        MediaPick::PackSticker(item) => item.sticker_id,
        MediaPick::CustomSticker(item) => {
            let path = messenger_core::custom_stickers::CustomStickerStore::default_location().asset_path(&item);
            super::composer::send_files(s, vec![path], cx);
            return;
        }
        MediaPick::RecentGif(_) | MediaPick::RemoteGif(_) => return,
    };
    cx.notify();
    let Some(id) = accepted_thread(s) else {
        s.send_error = Some(text(
            "Mở một đoạn chat đã được chấp nhận trước khi gửi nhãn dán.",
            "Open an accepted conversation before sending a sticker.",
        ));
        return;
    };
    s.send_error = None;
    remote::run(s, cx, async move |job, cx| {
        let (thread, request) = (id.clone(), super::composer::request_id());
        let state = job.call(cx, |client| async move { api(client).send_sticker(&thread, &sticker, &request).await });
        if state.await.as_deref() != Ok("sent") {
            job.apply(cx, |s, _| s.send_error = Some(uncertain_text()))?;
            return super::inbox::refresh_outbox(job, cx).await;
        }
        job.apply(cx, |s, _| s.send_revision += 1)?;
        reload(job, cx, &id).await
    });
}
