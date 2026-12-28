//! Telegram provider. Shared machinery is in [`crate::remote`].
mod conversation;
mod session;

use std::collections::{HashMap, HashSet};
use std::path::PathBuf;

use gpui_kit::*;
use messenger_core::api::BackendClient;
use messenger_core::api::telegram::{TelegramApi, TelegramFolder, TelegramTopic};
use messenger_core::model::*;

use crate::driver::Driver;
use crate::remote::{Core, run, text};
use crate::{GroupAction, MediaPick, RestoreRequest, Session, ThreadAction};

pub(crate) use crate::remote::cancel_compose_context;
pub(crate) use conversation::{
    create_poll, load_older, load_participants, react, retry_load, select_thread, send, set_draft,
    set_visible_message, shared_page, start_edit, start_reply, unsend, vote,
};
pub(crate) use session::{
    cancel_sign_in, force_sync, refresh_inbox, set_search, set_unread_only, sign_in, sign_out, start, stop,
    switch_folder, thread_action,
};

pub(crate) struct State {
    pub(crate) core: Core,
    live: Live,
}

impl Default for State {
    fn default() -> Self {
        Self { core: Core::new(ProviderId::Telegram), live: Live::default() }
    }
}

impl State {
    pub(crate) fn is_group(&self, thread_id: &str) -> bool {
        self.core.live.group_ids.contains(thread_id)
    }
}

/// Dropped when the account changes.
#[derive(Default)]
struct Live {
    revision: i64,
    folders: Vec<TelegramFolder>,
    selected_folder_id: Option<i64>,
    topics: HashMap<ThreadId, Vec<TelegramTopic>>,
    active_topic_id: Option<i64>,
    next_cursor: Option<String>,
    before_cursors: HashMap<ThreadId, String>,
    exhausted: HashSet<ThreadId>,
    reads_running: HashSet<ThreadId>,
    qr_poll: Option<Task<()>>,
    qr_expires_at: Option<i64>,
    last_typing_at: Option<(ThreadId, std::time::Instant)>,
    inbox_requests: u64,
}

fn live(s: &Session) -> &Live {
    match &s.driver {
        Driver::Telegram(state) => &state.live,
        _ => unreachable!("a Telegram session always has the Telegram driver"),
    }
}

fn live_mut(s: &mut Session) -> &mut Live {
    match &mut s.driver {
        Driver::Telegram(state) => &mut state.live,
        _ => unreachable!("a Telegram session always has the Telegram driver"),
    }
}

fn api(client: BackendClient) -> TelegramApi {
    TelegramApi::new(client)
}

fn unsupported_text() -> String {
    text("Telegram không hỗ trợ thao tác này.", "This action is unavailable for Telegram.")
}

pub(crate) fn load_more_threads(s: &mut Session, cx: &mut Context<Session>) {
    if s.is_loading_more_threads || !s.has_more_threads {
        return;
    }
    let Some(cursor) = live(s).next_cursor.clone().filter(|c| !c.is_empty()) else {
        s.has_more_threads = false;
        return;
    };
    let folder_id = live(s).selected_folder_id;
    let want_archive = s.selected_folder == InboxFolder::Archive;
    s.is_loading_more_threads = true;
    cx.notify();
    run(s, cx, async move |job, cx| {
        let result = job
            .call(cx, move |client| async move { api(client).inbox(folder_id, Some(40), Some(&cursor)).await })
            .await;
        job.apply(cx, |s, _| {
            s.is_loading_more_threads = false;
            if let Ok(page) = result {
                let lang = messenger_core::l10n::language();
                for thread in &page.threads {
                    if thread.is_group() {
                        crate::remote::core_mut(s).live.group_ids.insert(thread.id.clone());
                    }
                    if want_archive != thread.is_archived {
                        continue;
                    }
                    if !s.threads.iter().any(|existing| existing.id == thread.id) {
                        s.threads.push(thread.to_conversation(lang));
                    }
                }
                live_mut(s).next_cursor = page.next_cursor;
                s.has_more_threads = page.has_more;
            }
        })
    });
}

pub(crate) fn accept_request(_: &mut Session, _: String, _: &mut Context<Session>) {}
pub(crate) fn restore_history(_: &mut Session, _: RestoreRequest, _: &mut Context<Session>) {}
pub(crate) fn load_reaction_details(_: &mut Session, _: String, _: &mut Context<Session>) {}
pub(crate) fn load_forward_targets(_: &mut Session, _: String, _: String, _: &mut Context<Session>) {}
pub(crate) fn forward(s: &mut Session, message_id: String, thread_ids: Vec<String>, cx: &mut Context<Session>) {
    let Some(from_thread_id) = s.selected_thread_id.clone() else { return };
    let ids = vec![message_id];
    s.is_forwarding = true;
    s.forward_error = None;
    cx.notify();
    run(s, cx, async move |job, cx| {
        let mut outcomes = HashMap::new();
        for target in thread_ids {
            let from_thread_id = from_thread_id.clone();
            let ids = ids.clone();
            let target_copy = target.clone();
            let result = job
                .call(cx, move |client| async move {
                    api(client).forward(&target_copy, &from_thread_id, &ids, false, false).await
                })
                .await;
            let outcome = match result {
                Ok(()) => crate::ForwardOutcome::Sent,
                Err(_) => crate::ForwardOutcome::Failed,
            };
            outcomes.insert(target, outcome);
        }
        job.apply(cx, |s, _| {
            s.is_forwarding = false;
            s.forward_outcomes = outcomes;
        })
    });
}
pub(crate) fn send_quick_reaction(_: &mut Session, _: &mut Context<Session>) {}
pub(crate) fn add_pasted_images(_: &mut Session, _: Vec<PastedChatImage>, _: &mut Context<Session>) {}
pub(crate) fn remove_pasted_image(_: &mut Session, _: uuid::Uuid, _: &mut Context<Session>) {}
pub(crate) fn send_files(s: &mut Session, _: Vec<PathBuf>, cx: &mut Context<Session>) {
    s.send_error = Some(unsupported_text());
    cx.notify();
}
pub(crate) fn retry_failed(_: &mut Session, _: String, _: &mut Context<Session>) {}
pub(crate) fn delete_failed(_: &mut Session, _: String, _: &mut Context<Session>) {}
pub(crate) fn resolve_uncertain(_: &mut Session, _: String, _: bool, _: &mut Context<Session>) {}
pub(crate) fn load_stickers(s: &mut Session, cx: &mut Context<Session>) {
    s.is_loading_media = true;
    s.media_error = None;
    cx.notify();
    run(s, cx, async move |job, cx| {
        let result = job.call(cx, |client| async move { api(client).stickers().await }).await;
        job.apply(cx, |s, _| {
            s.is_loading_media = false;
            match result {
                Ok(packs) => {
                    s.sticker_packs = packs
                        .iter()
                        .map(|pack| StickerPack { id: pack.id.clone(), name: pack.title.clone() })
                        .collect();
                    s.pack_stickers = packs
                        .into_iter()
                        .flat_map(|pack| {
                            let pack_id = pack.id;
                            pack.stickers.into_iter().map(move |sticker| PackSticker {
                                pack_id: pack_id.clone(),
                                sticker_id: sticker.id,
                                label: sticker.emoji,
                                url: sticker.url.unwrap_or_default(),
                                ..Default::default()
                            })
                        })
                        .collect();
                }
                Err(error) => s.media_error = Some(error.to_string()),
            }
        })
    });
}
pub(crate) fn load_sticker_pack(_: &mut Session, _: String, _: &mut Context<Session>) {}
pub(crate) fn search_stickers(_: &mut Session, _: String, _: &mut Context<Session>) {}
pub(crate) fn load_gifs(_: &mut Session, _: &mut Context<Session>) {}
pub(crate) fn search_gifs(_: &mut Session, _: String, _: &mut Context<Session>) {}
pub(crate) fn send_media(_: &mut Session, _: MediaPick, _: &mut Context<Session>) {}
pub(crate) fn search_participants(_: &mut Session, _: String, _: &mut Context<Session>) {}
pub(crate) fn group_action(_: &mut Session, _: GroupAction, _: &mut Context<Session>) {}
pub(crate) fn set_nickname(_: &mut Session, _: String, _: String, _: &mut Context<Session>) {}
pub(crate) fn set_thread_emoji(_: &mut Session, _: String, _: &mut Context<Session>) {}
pub(crate) fn search_new_chat(_: &mut Session, _: String, _: &mut Context<Session>) {}
pub(crate) fn toggle_group_member(_: &mut Session, _: RemoteSearchResult, _: &mut Context<Session>) {}
pub(crate) fn open_chat_with(_: &mut Session, _: RemoteSearchResult, _: &mut Context<Session>) {}
pub(crate) fn create_group(_: &mut Session, _: &mut Context<Session>) {}
