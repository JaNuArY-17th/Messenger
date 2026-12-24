//! Zalo provider. Shared machinery is in [`crate::remote`].
mod conversation;
mod people;
mod phone_sync;
mod session;
#[cfg(test)]
mod tests;

use std::collections::HashSet;
use std::path::PathBuf;

use gpui_kit::*;
use messenger_core::api::BackendClient;
use messenger_core::api::zalo::ZaloApi;
use messenger_core::model::*;

use crate::driver::Driver;
use crate::media::Fallbacks;
use crate::remote::{Core, text};
use crate::{GroupAction, MediaPick, Session};

pub(crate) use crate::remote::cancel_compose_context;
pub(crate) use conversation::{
    load_older, resolve_uncertain, retry_load, select_thread, send, set_draft, set_visible_message, shared_page,
    start_reply,
};
pub(crate) use people::{load_participants, open_chat_with, search_new_chat, set_nickname, set_search};
pub(crate) use phone_sync::restore_history;
pub(crate) use session::{cancel_sign_in, force_sync, sign_in, sign_out, start, stop, thread_action};

pub(crate) struct State {
    pub(crate) core: Core,
    /// Preview URLs to try when a full-size photo fails to load.
    pub(crate) fallbacks: Fallbacks,
    live: Live,
}

impl Default for State {
    fn default() -> Self {
        Self { core: Core::new(ProviderId::Zalo), fallbacks: Fallbacks::default(), live: Live::default() }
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
    /// Threads whose whole history is loaded. Forgotten when the connection drops.
    exhausted: HashSet<ThreadId>,
    reads_running: HashSet<ThreadId>,
    is_online: bool,
    is_nickname_saving: bool,
}

fn live(s: &Session) -> &Live {
    match &s.driver {
        Driver::Zalo(state) => &state.live,
        _ => unreachable!("a Zalo session always has the Zalo driver"),
    }
}

fn live_mut(s: &mut Session) -> &mut Live {
    match &mut s.driver {
        Driver::Zalo(state) => &mut state.live,
        _ => unreachable!("a Zalo session always has the Zalo driver"),
    }
}

fn api(client: BackendClient) -> ZaloApi {
    ZaloApi::new(client)
}

fn uncertain_text() -> String {
    text(
        "Không xác nhận được việc gửi. Hãy kiểm tra cuộc trò chuyện trước khi gửi lại.",
        "Delivery could not be confirmed. Check the conversation before sending again.",
    )
}

fn unsupported_text() -> String {
    text("Zalo không hỗ trợ thao tác này.", "This action is unavailable for Zalo.")
}

pub(crate) fn set_unread_only(s: &mut Session, on: bool, cx: &mut Context<Session>) {
    s.unread_only = on;
    cx.notify();
}

pub(crate) fn add_pasted_images(s: &mut Session, _: Vec<PastedChatImage>, cx: &mut Context<Session>) {
    s.send_error = Some(unsupported_text());
    cx.notify();
}

pub(crate) fn send_files(s: &mut Session, _: Vec<PathBuf>, cx: &mut Context<Session>) {
    s.send_error = Some(unsupported_text());
    cx.notify();
}

// Not offered by Zalo; hidden through `Capabilities`. Its inbox has one folder and one page.
pub(crate) fn switch_folder(_: &mut Session, _: InboxFolder, _: &mut Context<Session>) {}
pub(crate) fn load_more_threads(_: &mut Session, _: &mut Context<Session>) {}
pub(crate) fn accept_request(_: &mut Session, _: String, _: &mut Context<Session>) {}
pub(crate) fn react(_: &mut Session, _: String, _: String, _: &mut Context<Session>) {}
pub(crate) fn unsend(_: &mut Session, _: String, _: &mut Context<Session>) {}
pub(crate) fn vote(_: &mut Session, _: String, _: i64, _: &mut Context<Session>) {}
pub(crate) fn load_reaction_details(_: &mut Session, _: String, _: &mut Context<Session>) {}
pub(crate) fn load_forward_targets(_: &mut Session, _: String, _: String, _: &mut Context<Session>) {}
pub(crate) fn forward(_: &mut Session, _: String, _: Vec<String>, _: &mut Context<Session>) {}
pub(crate) fn send_quick_reaction(_: &mut Session, _: &mut Context<Session>) {}
pub(crate) fn start_edit(_: &mut Session, _: String, _: &mut Context<Session>) {}
pub(crate) fn remove_pasted_image(_: &mut Session, _: uuid::Uuid, _: &mut Context<Session>) {}
pub(crate) fn retry_failed(_: &mut Session, _: String, _: &mut Context<Session>) {}
pub(crate) fn delete_failed(_: &mut Session, _: String, _: &mut Context<Session>) {}
pub(crate) fn create_poll(_: &mut Session, _: String, _: Vec<String>, _: &mut Context<Session>) {}
pub(crate) fn load_stickers(_: &mut Session, _: &mut Context<Session>) {}
pub(crate) fn load_sticker_pack(_: &mut Session, _: String, _: &mut Context<Session>) {}
pub(crate) fn search_stickers(_: &mut Session, _: String, _: &mut Context<Session>) {}
pub(crate) fn load_gifs(_: &mut Session, _: &mut Context<Session>) {}
pub(crate) fn search_gifs(_: &mut Session, _: String, _: &mut Context<Session>) {}
pub(crate) fn send_media(_: &mut Session, _: MediaPick, _: &mut Context<Session>) {}
pub(crate) fn search_participants(_: &mut Session, _: String, _: &mut Context<Session>) {}
pub(crate) fn group_action(_: &mut Session, _: GroupAction, _: &mut Context<Session>) {}
pub(crate) fn set_thread_emoji(_: &mut Session, _: String, _: &mut Context<Session>) {}
pub(crate) fn toggle_group_member(_: &mut Session, _: RemoteSearchResult, _: &mut Context<Session>) {}
pub(crate) fn create_group(_: &mut Session, _: &mut Context<Session>) {}
