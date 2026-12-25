//! Instagram provider. Shared machinery is in [`crate::remote`].
mod actions;
mod composer;
mod conversation;
mod forwarding;
mod groups;
mod inbox;
mod pasted;
mod session;
mod stickers;
#[cfg(test)]
mod tests;

use std::collections::HashSet;

use gpui_kit::*;
use messenger_core::api::BackendClient;
use messenger_core::api::instagram::{InstagramApi, InstagramStickerSection};
use messenger_core::model::*;
use messenger_core::secrets::Cookies;

use crate::driver::Driver;
use crate::remote::{Core, is_open, text};
use crate::{RestoreRequest, Session};

pub(crate) use crate::remote::cancel_compose_context;
pub(crate) use actions::{load_reaction_details, react, start_edit, start_reply, unsend};
pub(crate) use composer::{resolve_uncertain, send, send_files, send_quick_reaction, set_draft};
pub(crate) use conversation::{load_older, retry_load, select_thread, set_visible_message, shared_page};
pub(crate) use forwarding::{forward, load_forward_targets};
pub(crate) use groups::{
    create_group, group_action, load_participants, open_chat_with, search_new_chat, search_participants, set_search,
    toggle_group_member,
};
pub(crate) use inbox::{
    accept_request, force_sync, load_more_threads, load_unread, set_unread_only, switch_folder, thread_action,
};
pub(crate) use pasted::{add_pasted_images, remove_pasted_image};
pub(crate) use session::{cancel_sign_in, sign_in, sign_out, start, stop};
pub(crate) use stickers::{load_sticker_pack, load_stickers, search_stickers, send_media};

pub(crate) struct State {
    pub(crate) core: Core,
    live: Live,
}

impl Default for State {
    fn default() -> Self {
        Self { core: Core::new(ProviderId::Instagram), live: Live::default() }
    }
}

impl State {
    pub(crate) fn is_group(&self, thread_id: &str) -> bool {
        self.core.live.group_ids.contains(thread_id)
    }

    /// The Chats folder while message requests are open.
    pub(crate) fn chat_threads(&self) -> &[Conversation] {
        &self.live.chats.threads
    }
}

/// Dropped when the account changes.
#[derive(Default)]
struct Live {
    /// Newest cookies written to disk.
    saved_cookies: Cookies,
    /// Paging of the open folder.
    paging: Paging,
    /// The Chats folder as it was when another folder was opened.
    chats: Chats,
    inbox_requests: u64,
    unread_scan: Option<Task<()>>,
    unread_count: Option<Task<()>>,

    cursors: std::collections::HashMap<ThreadId, String>,
    visible: Option<ReadTarget>,
    reads_running: HashSet<ReadTarget>,
    reads_done: HashSet<ReadTarget>,

    typing: Option<Task<()>>,
    /// Thread that was told the user is typing.
    typing_thread: Option<ThreadId>,
    /// Thread whose pasted images are being sent.
    pasting_thread: Option<ThreadId>,
    sections: Vec<InstagramStickerSection>,
    picker: Option<Task<()>>,
    forward_search: Option<Task<()>>,
    forward_message: Option<MessageId>,
    is_action_running: bool,
}

#[derive(Clone, Default)]
struct Paging {
    cursor: Option<String>,
    /// Pages after the first are loaded, so refreshing the first must not rewind `cursor`.
    has_later_pages: bool,
}

#[derive(Default)]
struct Chats {
    threads: Vec<Conversation>,
    paging: Paging,
}

/// A message the user can see, which marks its thread as read.
#[derive(Clone, Debug, PartialEq, Eq, Hash)]
struct ReadTarget {
    thread_id: ThreadId,
    message_id: MessageId,
    timestamp: i64,
}

fn live(s: &Session) -> &Live {
    match &s.driver {
        Driver::Instagram(state) => &state.live,
        _ => unreachable!("an Instagram session always has the Instagram driver"),
    }
}

fn live_mut(s: &mut Session) -> &mut Live {
    match &mut s.driver {
        Driver::Instagram(state) => &mut state.live,
        _ => unreachable!("an Instagram session always has the Instagram driver"),
    }
}

fn api(client: BackendClient) -> InstagramApi {
    InstagramApi::new(client)
}

/// A chat with someone who has not been written to yet.
fn is_new(thread_id: &str) -> bool {
    thread_id.starts_with("new-")
}

/// The open conversation, when messages can be sent to it.
fn accepted_thread(s: &Session) -> Option<ThreadId> {
    let id = s.selected_thread_id.clone().filter(|id| !is_new(id))?;
    (!is_request(s, &id)).then_some(id)
}

fn is_request(s: &Session, thread_id: &str) -> bool {
    s.threads.iter().any(|thread| thread.id == thread_id && thread.folder.as_deref() == Some("pending"))
}

fn uncertain_text() -> String {
    text(
        "Instagram không xác nhận được việc gửi. Hãy kiểm tra cuộc trò chuyện trước khi gửi lại.",
        "Instagram could not confirm delivery. Check the conversation before sending again.",
    )
}

fn unsupported_text() -> String {
    text("Instagram không hỗ trợ thao tác này.", "This action is unavailable for Instagram.")
}

/// Leaves a conversation that is gone from the open folder.
fn close_if_open(s: &mut Session, thread_id: &str, cx: &mut Context<Session>) {
    if is_open(s, thread_id) {
        composer::stop_typing(s, cx);
        live_mut(s).visible = None;
        crate::remote::close_thread(s, cx);
    }
}

// Not offered by Instagram; hidden through `Capabilities`.
pub(crate) fn restore_history(_: &mut Session, _: RestoreRequest, _: &mut Context<Session>) {}
pub(crate) fn vote(_: &mut Session, _: String, _: i64, _: &mut Context<Session>) {}
pub(crate) fn create_poll(_: &mut Session, _: String, _: Vec<String>, _: &mut Context<Session>) {}
pub(crate) fn retry_failed(_: &mut Session, _: String, _: &mut Context<Session>) {}
pub(crate) fn delete_failed(_: &mut Session, _: String, _: &mut Context<Session>) {}
pub(crate) fn load_gifs(_: &mut Session, _: &mut Context<Session>) {}
pub(crate) fn search_gifs(_: &mut Session, _: String, _: &mut Context<Session>) {}
pub(crate) fn set_nickname(_: &mut Session, _: String, _: String, _: &mut Context<Session>) {}
pub(crate) fn set_thread_emoji(_: &mut Session, _: String, _: &mut Context<Session>) {}
