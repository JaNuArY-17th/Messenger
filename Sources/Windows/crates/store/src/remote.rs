//! What the Instagram and Zalo sessions share: the backend connection, jobs that go stale with
//! the account, and the state of the open conversation.
use std::collections::{HashMap, HashSet};
use std::time::Duration;

use gpui_kit::*;
use messenger_core::api::BackendClient;
use messenger_core::l10n::language;
use messenger_core::model::*;
use messenger_core::process::BackendProcess;
use messenger_core::usecase::grouping::groups_by_message_id;
use messenger_core::usecase::threads::replace_first_page;

use crate::driver::Driver;
use crate::{Session, SessionEvent, ThreadLoadState};

/// Interface text in the current language.
pub(crate) fn text(vi: &str, en: &str) -> String {
    language().pick(vi, en).to_owned()
}

/// Outlives sign-outs; everything that belongs to one account is in [`Live`].
pub(crate) struct Core {
    pub(crate) process: BackendProcess,
    /// Set once the backend runs. Not scoped to an account.
    pub(crate) client: Option<BackendClient>,
    /// Changes whenever the account does, which makes older jobs stale.
    epoch: u64,
    pub(crate) startup: Option<Task<()>>,
    pub(crate) login: Option<Task<()>>,
    /// Closes when the last sign-out has reached the backend; the next sign-in waits for it.
    pub(crate) logout: Option<async_channel::Receiver<()>>,
    pub(crate) live: Live,
}

/// Dropped when the account changes, which also cancels its tasks.
#[derive(Default)]
pub(crate) struct Live {
    pub(crate) events: Option<Task<()>>,
    pub(crate) network: Option<Task<()>>,
    pub(crate) load: Option<Task<()>>,
    pub(crate) older: Option<Task<()>>,
    pub(crate) participants: Option<Task<()>>,
    pub(crate) search: Option<Task<()>>,
    pub(crate) participant_search: Option<Task<()>>,
    pub(crate) new_chat_search: Option<Task<()>>,

    pub(crate) group_ids: HashSet<ThreadId>,
    /// Chats that exist only here until their first message is sent.
    pub(crate) unsent_threads: HashSet<ThreadId>,
    drafts: HashMap<ThreadId, (String, Vec<MessageMention>)>,
    /// Images waiting in the composers of conversations that are not open.
    pasted: HashMap<ThreadId, Vec<PastedChatImage>>,
    message_requests: HashMap<ThreadId, u64>,
    inbox_loaded: bool,
}

impl Core {
    pub(crate) fn new(provider: ProviderId) -> Self {
        Self {
            process: BackendProcess::new(provider),
            client: None,
            epoch: 0,
            startup: None,
            login: None,
            logout: None,
            live: Live::default(),
        }
    }
}

pub(crate) fn core(s: &Session) -> &Core {
    match &s.driver {
        Driver::Instagram(state) => &state.core,
        Driver::Zalo(state) => &state.core,
        Driver::Telegram(state) => &state.core,
        Driver::WhatsApp(state) => &state.core,
        Driver::Messenger(_) => unreachable!("Messenger has its own driver"),
    }
}

pub(crate) fn core_mut(s: &mut Session) -> &mut Core {
    match &mut s.driver {
        Driver::Instagram(state) => &mut state.core,
        Driver::Zalo(state) => &mut state.core,
        Driver::Telegram(state) => &mut state.core,
        Driver::WhatsApp(state) => &mut state.core,
        Driver::Messenger(_) => unreachable!("Messenger has its own driver"),
    }
}

pub(crate) fn live(s: &Session) -> &Live {
    &core(s).live
}

pub(crate) fn live_mut(s: &mut Session) -> &mut Live {
    &mut core_mut(s).live
}

// ---------------------------------------------------------------------------------------------
// Jobs

/// Work on behalf of the account that was signed in when it started.
#[derive(Clone)]
pub(crate) struct Job {
    this: WeakEntity<Session>,
    client: BackendClient,
    epoch: u64,
}

impl Job {
    pub(crate) fn new(s: &Session, cx: &Context<Session>) -> Option<Self> {
        let core = core(s);
        let client = core.client.as_ref()?.scoped(s.account_id.clone()?);
        Some(Self { this: cx.weak_entity(), client, epoch: core.epoch })
    }

    /// Runs `f` and redraws. `None` once the account signed out or the session is gone.
    pub(crate) fn apply<R>(
        &self,
        cx: &mut AsyncApp,
        f: impl FnOnce(&mut Session, &mut Context<Session>) -> R,
    ) -> Option<R> {
        self.this
            .update(cx, |s, cx| {
                (core(s).epoch == self.epoch).then(|| {
                    cx.notify();
                    f(s, cx)
                })
            })
            .ok()
            .flatten()
    }

    /// [`Self::apply`] while `thread_id` is the open conversation.
    pub(crate) fn apply_in<R>(
        &self,
        thread_id: &str,
        cx: &mut AsyncApp,
        f: impl FnOnce(&mut Session, &mut Context<Session>) -> R,
    ) -> Option<R> {
        self.apply(cx, |s, cx| is_open(s, thread_id).then(|| f(s, cx))).flatten()
    }

    /// Runs backend requests, and the decoding of their answers, off the main thread.
    pub(crate) async fn call<R, Fut>(&self, cx: &mut AsyncApp, f: impl FnOnce(BackendClient) -> Fut) -> R
    where
        R: Send + 'static,
        Fut: Future<Output = R> + Send + 'static,
    {
        cx.background_spawn(f(self.client.clone())).await
    }
}

/// Starts a job. `None` while signed out. Dropping the task cancels it.
pub(crate) fn spawn(
    s: &Session,
    cx: &mut Context<Session>,
    f: impl AsyncFnOnce(&Job, &mut AsyncApp) -> Option<()> + 'static,
) -> Option<Task<()>> {
    let job = Job::new(s, cx)?;
    Some(cx.spawn(async move |_, cx| {
        f(&job, cx).await;
    }))
}

/// Starts a job that nothing cancels; once the account is gone it can no longer change anything.
pub(crate) fn run(
    s: &Session,
    cx: &mut Context<Session>,
    f: impl AsyncFnOnce(&Job, &mut AsyncApp) -> Option<()> + 'static,
) {
    if let Some(task) = spawn(s, cx, f) {
        task.detach();
    }
}

pub(crate) async fn sleep(cx: &mut AsyncApp, duration: Duration) {
    cx.background_executor().timer(duration).await;
}

// ---------------------------------------------------------------------------------------------
// Account

/// Makes `account` the signed-in account. State is kept when the same account signs in again,
/// and dropped otherwise.
pub(crate) fn activate(s: &mut Session, account: String, profile: MessagingProfile, cx: &mut Context<Session>) {
    if s.account_id.as_ref() != Some(&account) {
        clear_account(s, cx);
    }
    let core = core_mut(s);
    core.epoch += 1;
    s.account_id = Some(account);
    s.profile = Some(profile);
    s.auth = AuthState::Ready;
    s.login = Default::default();
    cx.notify();
}

/// Forgets the account, its tasks and everything it loaded.
pub(crate) fn clear_account(s: &mut Session, cx: &mut Context<Session>) {
    s.reset_account_state();
    let core = core_mut(s);
    core.epoch += 1;
    core.live = Live::default();
    cx.emit(SessionEvent::DraftReplaced);
    cx.notify();
}

pub(crate) fn needs_auth(provider: ProviderId, title: String, message: String, error: Option<String>) -> AuthState {
    AuthState::NeedsAuth(AuthPromptInfo {
        stage: provider.as_str().into(),
        title,
        message,
        error_message: error,
        ..Default::default()
    })
}

// ---------------------------------------------------------------------------------------------
// Inbox

/// Shows a freshly loaded inbox and announces new messages. The first load announces nothing.
pub(crate) fn set_threads(s: &mut Session, threads: Vec<Conversation>, cx: &mut Context<Session>) {
    let fresh = replace_first_page(threads, &s.threads, false);
    s.threads = fresh.threads;
    if std::mem::replace(&mut live_mut(s).inbox_loaded, true) {
        for thread in fresh.unread_notification_candidates {
            if !is_open(s, &thread.id) {
                cx.emit(SessionEvent::Incoming { thread_id: thread.id, title: thread.title, body: thread.snippet });
            }
        }
    }
    sync_header(s);
}

pub(crate) fn sync_header(s: &mut Session) {
    let Some(thread) = s.active_thread().cloned() else { return };
    s.header = Some(ActiveThreadHeader {
        is_group: Some(s.is_group(&thread.id)),
        thread_id: thread.id,
        href: thread.href,
        title: thread.title,
        avatar_url: thread.avatar_url,
        ..Default::default()
    });
}

/// Numbers people found by a provider's search.
pub(crate) fn people(users: impl IntoIterator<Item = (UserId, String, String)>) -> Vec<RemoteSearchResult> {
    users
        .into_iter()
        .enumerate()
        .map(|(index, (id, title, avatar))| RemoteSearchResult {
            index,
            title,
            avatar_url: Some(avatar).filter(|url| !url.is_empty()),
            native_thread_id: None,
            native_user_id: Some(id),
        })
        .collect()
}

// ---------------------------------------------------------------------------------------------
// Conversation

pub(crate) fn is_open(s: &Session, thread_id: &str) -> bool {
    s.selected_thread_id.as_deref() == Some(thread_id)
}

pub(crate) fn has_uncertain_send(s: &Session, thread_id: &str) -> bool {
    s.uncertain_sends.iter().any(|send| send.thread_id == thread_id)
}

pub(crate) fn find_message(s: &Session, message_id: &str) -> Option<Message> {
    s.active_messages().iter().find(|message| message.id == message_id).cloned()
}

/// Switches the conversation state to `thread_id`; loading its messages is up to the caller.
pub(crate) fn open_thread(s: &mut Session, thread_id: String, cx: &mut Context<Session>) {
    close_thread(s, cx);
    let live = live_mut(s);
    let (draft, mentions) = live.drafts.remove(&thread_id).unwrap_or_default();
    let pasted = live.pasted.remove(&thread_id).unwrap_or_default();
    s.draft = draft;
    s.draft_mentions = mentions;
    s.pasted_images = pasted;
    s.selected_thread_id = Some(thread_id);
    update_grouping(s);
    sync_header(s);
    cx.emit(SessionEvent::FocusComposer);
}

/// Leaves the open conversation and keeps its draft.
pub(crate) fn close_thread(s: &mut Session, cx: &mut Context<Session>) {
    stash_draft(s);
    let pasted = std::mem::take(&mut s.pasted_images);
    let selected = s.selected_thread_id.take();
    let live = live_mut(s);
    if let Some(id) = selected
        && !pasted.is_empty()
    {
        live.pasted.insert(id, pasted);
    }
    live.load = None;
    live.older = None;
    live.participants = None;
    live.participant_search = None;
    s.header = None;
    s.grouping.clear();
    s.load_state = ThreadLoadState::Idle;
    s.is_loading_older = false;
    s.has_more_before = false;
    s.history_needs_retry = false;
    s.is_other_typing = false;
    s.typing_senders.clear();
    s.participants.clear();
    s.is_loading_participants = false;
    s.participant_results.clear();
    s.participant_error = None;
    s.draft.clear();
    s.draft_mentions.clear();
    s.editing = None;
    s.replying_to = None;
    s.send_error = None;
    s.reaction_details.clear();
    cx.emit(SessionEvent::DraftReplaced);
    cx.notify();
}

/// Remembers the draft of the open conversation. Text of an edit in progress is not a draft.
fn stash_draft(s: &mut Session) {
    let Some(id) = s.selected_thread_id.clone().filter(|_| s.editing.is_none()) else { return };
    let draft = (s.draft.clone(), s.draft_mentions.clone());
    if draft.0.is_empty() {
        live_mut(s).drafts.remove(&id);
    } else {
        live_mut(s).drafts.insert(id, draft);
    }
}

pub(crate) fn begin_edit(s: &mut Session, message: Message, cx: &mut Context<Session>) {
    stash_draft(s);
    s.replying_to = None;
    s.draft = message.text.clone();
    s.draft_mentions = message.mentions.clone().unwrap_or_default();
    s.editing = Some(message);
    cx.emit(SessionEvent::DraftReplaced);
    cx.emit(SessionEvent::FocusComposer);
}

/// Leaves reply or edit mode. Leaving an edit brings the earlier draft back.
pub(crate) fn cancel_compose_context(s: &mut Session, cx: &mut Context<Session>) {
    s.replying_to = None;
    if s.editing.take().is_some() {
        let id = s.selected_thread_id.clone().unwrap_or_default();
        (s.draft, s.draft_mentions) = live_mut(s).drafts.remove(&id).unwrap_or_default();
        cx.emit(SessionEvent::DraftReplaced);
    }
    cx.notify();
}

/// Empties the composer and returns what it held.
pub(crate) fn take_draft(s: &mut Session, cx: &mut Context<Session>) -> (String, Vec<MessageMention>) {
    if let Some(id) = s.selected_thread_id.clone() {
        live_mut(s).drafts.remove(&id);
    }
    cx.emit(SessionEvent::DraftReplaced);
    (std::mem::take(&mut s.draft), std::mem::take(&mut s.draft_mentions))
}

/// Puts text back into the composer of `thread_id` unless something was typed there since.
pub(crate) fn restore_draft(
    s: &mut Session,
    thread_id: &str,
    draft: (String, Vec<MessageMention>),
    cx: &mut Context<Session>,
) {
    if !is_open(s, thread_id) {
        live_mut(s).drafts.entry(thread_id.to_owned()).or_insert(draft);
    } else if s.draft.trim().is_empty() && s.editing.is_none() {
        (s.draft, s.draft_mentions) = draft;
        cx.emit(SessionEvent::DraftReplaced);
    }
}

/// Images waiting in the composer of a conversation, open or not.
pub(crate) fn pasted_images<'a>(s: &'a mut Session, thread_id: &str) -> &'a mut Vec<PastedChatImage> {
    if is_open(s, thread_id) {
        &mut s.pasted_images
    } else {
        live_mut(s).pasted.entry(thread_id.to_owned()).or_default()
    }
}

/// Numbers a request for messages. Only the answer to the newest one may be shown.
pub(crate) fn begin_load(s: &mut Session, thread_id: &str) -> u64 {
    let number = live_mut(s).message_requests.entry(thread_id.to_owned()).or_default();
    *number += 1;
    *number
}

pub(crate) fn is_latest_load(s: &Session, thread_id: &str, number: u64) -> bool {
    live(s).message_requests.get(thread_id) == Some(&number)
}

pub(crate) fn set_messages(s: &mut Session, thread_id: &str, messages: Vec<Message>) {
    if s.messages.get(thread_id) == Some(&messages) {
        return;
    }
    s.messages.insert(thread_id.to_owned(), messages);
    if is_open(s, thread_id) {
        update_grouping(s);
    }
}

fn update_grouping(s: &mut Session) {
    s.grouping = groups_by_message_id(s.active_messages());
}

/// Merges the newest page. Older loaded pages stay above it and local previews below it.
pub(crate) fn merge_newest(existing: &[Message], page: Vec<Message>) -> Vec<Message> {
    let ids: HashSet<&str> = page.iter().map(|message| message.id.as_str()).collect();
    let oldest = page.first().map_or(i64::MIN, |message| message.timestamp_ms.unwrap_or(i64::MIN));
    let is_older = |m: &&Message| {
        !m.is_optimistic && !ids.contains(m.id.as_str()) && m.timestamp_ms.unwrap_or(0) < oldest
    };
    let mut merged: Vec<Message> = existing.iter().filter(is_older).cloned().collect();
    let previews: Vec<Message> = existing.iter().filter(|m| m.is_optimistic).cloned().collect();
    merged.extend(page);
    merged.extend(previews);
    merged
}

#[cfg(test)]
mod tests {
    // Not the `test` macro that `gpui_kit::*` brings in.
    use core::prelude::v1::test;

    use super::*;

    fn message(id: &str, at: i64) -> Message {
        Message { id: id.into(), timestamp_ms: Some(at), ..Default::default() }
    }

    #[test]
    fn newest_page_keeps_history_and_previews() {
        let preview = Message { is_optimistic: true, ..message("opt_paste_1", 9) };
        let existing = [message("a", 1), message("b", 2), message("gone", 3), preview];
        let ids = |messages: Vec<Message>| messages.into_iter().map(|m| m.id).collect::<Vec<_>>().join(" ");
        assert_eq!(ids(merge_newest(&existing, vec![message("b", 2), message("c", 4)])), "a b c opt_paste_1");
        assert_eq!(ids(merge_newest(&existing, vec![])), "opt_paste_1");
    }

    #[gpui_kit::test]
    fn drafts_stay_with_their_conversation(cx: &mut TestAppContext) {
        let session = cx.new(|_| Session::new(ProviderId::Zalo));
        session.update(cx, |s, cx| {
            open_thread(s, "a".into(), cx);
            s.draft = "for a".into();
            s.replying_to = Some(message("m", 1));
            s.pasted_images = vec![PastedChatImage::new(vec![1], "image/png", "x.png")];
            open_thread(s, "b".into(), cx);
            assert_eq!((s.draft.as_str(), s.pasted_images.len()), ("", 0));
            assert!(s.replying_to.is_none());
            open_thread(s, "a".into(), cx);
            assert_eq!((s.draft.as_str(), s.pasted_images.len()), ("for a", 1));

            begin_edit(s, Message { text: "old".into(), ..message("m", 1) }, cx);
            assert_eq!(s.draft, "old");
            open_thread(s, "b".into(), cx);
            open_thread(s, "a".into(), cx);
            assert_eq!(s.draft, "for a");
            begin_edit(s, message("m", 1), cx);
            cancel_compose_context(s, cx);
            assert_eq!(s.draft, "for a");

            clear_account(s, cx);
            assert!(s.draft.is_empty() && s.selected_thread_id.is_none() && live(s).drafts.is_empty());
        });
    }

    #[gpui_kit::test]
    fn jobs_go_stale_with_the_account(cx: &mut TestAppContext) {
        let session = cx.new(|_| Session::new(ProviderId::Zalo));
        let job = session.update(cx, |s, cx| {
            core_mut(s).client = Some(BackendClient::new("x.sock", None));
            assert!(Job::new(s, cx).is_none());
            activate(s, "1".into(), Default::default(), cx);
            s.selected_thread_id = Some("a".into());
            Job::new(s, cx).unwrap()
        });
        let mut app = cx.to_async();
        assert_eq!(job.client.account_id.as_deref(), Some("1"));
        assert_eq!(job.apply_in("a", &mut app, |_, _| 1), Some(1));
        assert_eq!(job.apply_in("b", &mut app, |_, _| 1), None);
        session.update(cx, |s, cx| activate(s, "2".into(), Default::default(), cx));
        assert_eq!(job.apply(&mut app, |_, _| 1), None);
        session.read_with(cx, |s, _| assert_eq!(s.selected_thread_id, None));
    }
}
