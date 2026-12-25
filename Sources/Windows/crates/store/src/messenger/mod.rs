//! Messenger provider.
//!
//! [`State`] outlives sign-outs; everything that belongs to one account is in [`Live`], so
//! replacing it cancels the account's tasks. Async work runs as a [`Job`], whose [`Job::apply`]
//! refuses to touch the session once its account is gone.

mod actions;
mod auth;
mod composer;
mod conversation;
mod drafts;
mod engine;
mod files;
mod groups;
mod inbox;
mod media;
mod pasted;
mod recovery;
mod restore;
mod search;
mod session;
#[cfg(test)]
mod tests;

use std::collections::{HashMap, HashSet, VecDeque};

use gpui_kit::*;
use messenger_core::api::messenger::{HistoryStatus, MessengerApi, NativeLoginStep, ThreadPageCursor};
use messenger_core::api::{BackendClient, BackendError};
use messenger_core::l10n::language;
use messenger_core::model::*;
use messenger_core::process::BackendProcess;
use messenger_core::usecase::typing::OutgoingTypingCoordinator;

use crate::{Session, driver::Driver};

pub(crate) use actions::{forward, load_forward_targets, load_reaction_details, react, unsend, vote};
pub(crate) use auth::{cancel_sign_in, sign_in};
pub(crate) use composer::{
    cancel_compose_context, delete_failed, resolve_uncertain, retry_failed, send, send_quick_reaction, start_edit,
    start_reply,
};
pub(crate) use conversation::{load_older, retry_load, select_thread, set_visible_message, shared_page};
pub(crate) use drafts::set_draft;
pub(crate) use engine::{
    check_backend_health, clear_video_storage, load_diagnostics, load_engine_settings, load_video_storage,
    update_engine_settings,
};
pub(crate) use files::send_files;
pub(crate) use groups::{
    create_group, create_poll, group_action, load_participants, set_nickname, set_thread_emoji, toggle_group_member,
};
pub(crate) use inbox::{accept_request, load_more_threads, set_unread_only, switch_folder, thread_action};
pub(crate) use media::{load_gifs, load_sticker_pack, load_stickers, search_gifs, search_stickers, send_media};
pub(crate) use pasted::{add_pasted_images, remove_pasted_image};
pub(crate) use recovery::force_sync;
pub(crate) use restore::restore_history;
pub(crate) use search::{open_chat_with, search_new_chat, search_participants, set_search};
pub(crate) use session::{sign_out, start, stop};

pub(crate) struct State {
    pub(crate) process: BackendProcess,
    /// Scoped to the signed-in account; `None` while signed out.
    client: Option<BackendClient>,
    /// Changes whenever the account does, which makes older jobs stale.
    epoch: u64,
    startup: Option<Task<()>>,
    login: Option<Task<()>>,
    login_step: Option<NativeLoginStep>,
    live: Live,
}

impl Default for State {
    fn default() -> Self {
        Self {
            process: BackendProcess::new(ProviderId::Messenger),
            client: None,
            epoch: 0,
            startup: None,
            login: None,
            login_step: None,
            live: Live::default(),
        }
    }
}

impl State {
    pub(crate) fn client(&self) -> Option<BackendClient> {
        self.client.clone()
    }

    pub(crate) fn is_group(&self, thread_id: &str) -> Option<bool> {
        self.live.is_group.get(thread_id).copied()
    }
    /// Rows of the Chats folder, even while another folder is open.
    pub(crate) fn inbox_threads(&self) -> &[Conversation] {
        &self.live.inbox
    }
}

/// Everything that is dropped when the account changes.
#[derive(Default)]
struct Live {
    // Connection
    events: Option<Task<()>>,
    persistence: Option<Task<()>>,
    profile: Option<Task<()>>,
    network: Option<Task<()>>,
    recovery: Option<Task<()>>,
    /// `None` until the monitor has reported.
    network_available: Option<bool>,
    /// The backend's own link to Messenger, such as `connected`.
    link: String,
    /// The same from the latest events or messages; decides whether history can be fetched.
    history_link: String,
    needs_recovery: bool,

    // Encrypted history
    history: Option<HistoryStatus>,
    history_deferred: bool,
    history_task: Option<Task<()>>,
    restore_task: Option<Task<()>>,

    // Local backend settings and health
    engine_task: Option<Task<()>>,

    // Inbox
    is_group: HashMap<ThreadId, bool>,
    inbox: Vec<Conversation>,
    loaded_folder: Option<InboxFolder>,
    cursor: Option<ThreadPageCursor>,
    /// Pages after the first are loaded, so refreshing the first must not rewind `cursor`.
    has_later_pages: bool,
    /// Messenger has no conversations beyond the local database.
    remote_exhausted: bool,
    more: Option<Task<()>>,
    search: Option<Task<()>>,
    /// Request counters: a response older than the one already shown is dropped.
    threads_requested: u64,
    threads_applied: u64,

    // Conversation
    load: Option<Task<()>>,
    older: Option<Task<()>>,
    typing_poll: Option<Task<()>>,
    nicknames: Option<Task<()>>,
    /// Pending read receipt with the thread and message it is for.
    read: Option<((ThreadId, MessageId), Task<()>)>,
    read_sent: Option<(ThreadId, MessageId)>,
    visible: Option<MessageId>,
    messages_requested: u64,
    messages_applied: HashMap<ThreadId, u64>,
    /// Threads whose empty cache was already filled from Messenger once.
    fetched_initial: HashSet<ThreadId>,
    has_more_cached: bool,
    has_more_remote: Option<bool>,
    history_state: String,
    reaction_details: HashMap<MessageId, Vec<MessageReactionDetail>>,

    // Composer
    typing: OutgoingTypingCoordinator,
    typing_send: Option<Task<()>>,
    drafts: HashMap<ThreadId, drafts::Draft>,
    pasted: HashMap<ThreadId, Vec<PastedChatImage>>,
    pasted_sends: HashMap<ThreadId, Task<()>>,
    /// Uncertain sends the user discarded; the backend keeps listing them.
    discarded_sends: HashSet<String>,
    files: VecDeque<files::PendingFile>,
    file_send: Option<Task<()>>,
    is_sending_pick: bool,

    // Pickers, groups and forwarding
    sticker_catalog: Option<Task<()>>,
    gif_catalog: Option<Task<()>>,
    picker_query: Option<Task<()>>,
    participants: Option<Task<()>>,
    participant_search: Option<Task<()>>,
    new_chat_search: Option<Task<()>>,
    forward_search: Option<Task<()>>,
    forward_message: Option<MessageId>,
    is_action_running: bool,
}

fn state(s: &Session) -> &State {
    match &s.driver {
        Driver::Messenger(state) => state,
        _ => unreachable!("a Messenger session always has the Messenger driver"),
    }
}

fn state_mut(s: &mut Session) -> &mut State {
    match &mut s.driver {
        Driver::Messenger(state) => state,
        _ => unreachable!("a Messenger session always has the Messenger driver"),
    }
}

fn live(s: &Session) -> &Live {
    &state(s).live
}

fn live_mut(s: &mut Session) -> &mut Live {
    &mut state_mut(s).live
}

/// Work on behalf of the account that was signed in when it started.
#[derive(Clone)]
struct Job {
    this: WeakEntity<Session>,
    api: MessengerApi,
    account: String,
    epoch: u64,
}

impl Job {
    fn new(s: &Session, cx: &Context<Session>) -> Option<Self> {
        let state = state(s);
        Some(Self {
            this: cx.weak_entity(),
            api: MessengerApi::new(state.client.clone()?),
            account: s.account_id.clone()?,
            epoch: state.epoch,
        })
    }

    /// Runs `f` and redraws. `None` once the account signed out or the session is gone.
    fn apply<R>(&self, cx: &mut AsyncApp, f: impl FnOnce(&mut Session, &mut Context<Session>) -> R) -> Option<R> {
        self.this
            .update(cx, |s, cx| {
                (state(s).epoch == self.epoch).then(|| {
                    cx.notify();
                    f(s, cx)
                })
            })
            .ok()
            .flatten()
    }

    /// [`Self::apply`] while `thread_id` is the open conversation.
    fn apply_in<R>(
        &self,
        thread_id: &str,
        cx: &mut AsyncApp,
        f: impl FnOnce(&mut Session, &mut Context<Session>) -> R,
    ) -> Option<R> {
        self.apply(cx, |s, cx| (s.selected_thread_id.as_deref() == Some(thread_id)).then(|| f(s, cx))).flatten()
    }

    /// Runs backend requests, and the decoding of their answers, off the main thread.
    async fn call<R, Fut>(&self, cx: &mut AsyncApp, f: impl FnOnce(MessengerApi) -> Fut) -> R
    where
        R: Send + 'static,
        Fut: Future<Output = R> + Send + 'static,
    {
        cx.background_spawn(f(self.api.clone())).await
    }
}

/// Starts a job. `None` while signed out. Dropping the task cancels it.
fn spawn_job(
    s: &Session,
    cx: &mut Context<Session>,
    f: impl AsyncFnOnce(Job, &mut AsyncApp) + 'static,
) -> Option<Task<()>> {
    let job = Job::new(s, cx)?;
    Some(cx.spawn(async move |_, cx| f(job, cx).await))
}

type ErrorSlot = fn(&mut Session) -> &mut Option<String>;

fn send_error(s: &mut Session) -> &mut Option<String> {
    &mut s.send_error
}

fn thread_error(s: &mut Session) -> &mut Option<String> {
    &mut s.thread_action_error
}

/// Runs one short command and shows its failure in `slot`.
fn run_command(
    s: &mut Session,
    cx: &mut Context<Session>,
    slot: ErrorSlot,
    f: impl AsyncFnOnce(&Job, &mut AsyncApp) -> Result<(), BackendError> + 'static,
) {
    *slot(s) = None;
    let task = spawn_job(s, cx, async move |job, cx| {
        if let Err(error) = f(&job, cx).await {
            job.apply(cx, |s, _| *slot(s) = Some(error.to_string()));
        }
    });
    match task {
        Some(task) => task.detach(),
        None => *slot(s) = Some(not_connected()),
    }
    cx.notify();
}

fn text(vi: &str, en: &str) -> String {
    language().pick(vi, en).to_owned()
}

fn not_connected() -> String {
    text("Chưa kết nối với Messenger.", "The local Messenger backend is not connected.")
}

async fn sleep(cx: &mut AsyncApp, duration: std::time::Duration) {
    cx.background_executor().timer(duration).await;
}
