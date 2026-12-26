//! The open conversation: selection, paging, read receipts and incoming typing.

use std::time::Duration;

use gpui_kit::*;
use messenger_core::api::messenger::{MessagesPage, MessagesQuery};
use messenger_core::l10n::language;
use messenger_core::model::*;
use messenger_core::transport::BackendError;
use messenger_core::usecase::grouping::{groups_by_message_id, prepended_page_updates};
use messenger_core::usecase::reconciler::{merge_latest_page, prepend_with_section_seam};

use super::*;
use crate::{Session, SessionEvent, SharedCursor, SharedPage, ThreadLoadState};

const OLDER_PAGE_SIZE: u32 = 60;
/// Lets scrolling settle before a message counts as read.
const READ_DELAY: Duration = Duration::from_millis(150);
const TYPING_POLL: Duration = Duration::from_secs(2);

/// Opens a conversation, also one that is not in the loaded thread list.
pub(crate) fn select_thread(s: &mut Session, thread_id: String, cx: &mut Context<Session>) {
    if state(s).client.is_none() {
        s.send_error = Some(not_connected());
        cx.notify();
        return;
    }
    if s.selected_thread_id.as_ref() != Some(&thread_id) {
        close(s, cx);
        s.selected_thread_id = Some(thread_id.clone());
        s.header = Some(header_for(s, &thread_id));
        s.grouping = s.messages.get(&thread_id).map(|list| groups_by_message_id(list)).unwrap_or_default();
        drafts::open(s, &thread_id, cx);
        pasted::show(s);
    }
    s.replying_to = None;
    cx.emit(SessionEvent::FocusComposer);
    cx.notify();

    let task = spawn_job(s, cx, async move |job, cx| {
        if let Err(error) = load_latest(&job, &thread_id, cx).await {
            job.apply_in(&thread_id, cx, |s, _| s.send_error = Some(error.to_string()));
        }
        refresh_typing(&job, &thread_id, cx).await.ok();
        inbox::load(&job, cx).await.ok();
        refresh_theme(&job, &thread_id, cx).await;
    });
    live_mut(s).load = task;
    groups::watch_nicknames(s, cx);
}

fn header_for(s: &Session, thread_id: &str) -> ActiveThreadHeader {
    let Some(thread) = s.active_thread() else {
        return ActiveThreadHeader {
            thread_id: thread_id.to_owned(),
            href: format!("/t/{thread_id}/"),
            title: "Messenger".into(),
            is_group: state(s).is_group(thread_id),
            ..Default::default()
        };
    };
    ActiveThreadHeader {
        thread_id: thread.id.clone(),
        href: thread.href.clone(),
        title: thread.title.clone(),
        avatar_url: thread.avatar_url.clone(),
        is_group: state(s).is_group(thread_id),
        is_e2ee: thread.is_e2ee,
        custom_emoji: thread.custom_emoji.clone(),
        custom_emoji_image_url: thread.custom_emoji_image_url.clone(),
        ..Default::default()
    }
}

/// Leaves the open conversation and cancels its tasks. Its messages and draft stay in memory.
pub(super) fn close(s: &mut Session, cx: &mut Context<Session>) {
    let Some(previous) = s.selected_thread_id.take() else { return };
    drafts::leave(s, &previous, cx);
    let live = live_mut(s);
    live.load = None;
    live.older = None;
    live.typing_poll = None;
    live.nicknames = None;
    live.participants = None;
    live.participant_search = None;
    live.read = None;
    live.visible = None;
    live.has_more_cached = false;
    live.has_more_remote = None;
    live.history_state = "unknown".into();
    s.header = None;
    s.grouping.clear();
    s.load_state = ThreadLoadState::Idle;
    s.is_loading_older = false;
    s.history_needs_retry = false;
    s.is_other_typing = false;
    s.typing_senders.clear();
    s.participants.clear();
    s.is_loading_participants = false;
    s.participant_results.clear();
    s.participant_error = None;
    s.reaction_details.clear();
    s.send_error = None;
    s.editing = None;
    s.replying_to = None;
    s.pasted_images.clear();
    update_history_flags(s);
    cx.notify();
}

pub(super) fn is_local(message: &Message) -> bool {
    message.is_optimistic || message.id.starts_with("failed_") || message.id.starts_with("uncertain_")
}

pub(super) fn set_messages(s: &mut Session, thread_id: &str, messages: Vec<Message>) {
    if s.selected_thread_id.as_deref() == Some(thread_id) {
        s.grouping = groups_by_message_id(&messages);
    }
    s.messages.insert(thread_id.to_owned(), messages);
}

/// Changes the loaded messages of a thread, if there are any.
pub(super) fn edit_messages(s: &mut Session, thread_id: &str, edit: impl FnOnce(&mut Vec<Message>)) {
    if let Some(mut messages) = s.messages.remove(thread_id) {
        edit(&mut messages);
        set_messages(s, thread_id, messages);
    }
}

// ---------------------------------------------------------------------------------------------
// Loading

/// Whether an empty page may only mean that this thread was never downloaded.
pub(super) fn may_have_remote_history(page: &MessagesPage) -> bool {
    page.messages.is_empty()
        && page.connection_status == "connected"
        && !matches!(page.history_state.as_str(), "exhausted" | "restore_required")
}

/// Loads the newest messages of the open conversation. Does nothing for any other.
pub(super) async fn load_latest(job: &Job, thread_id: &str, cx: &mut AsyncApp) -> Result<(), BackendError> {
    let request = job.apply_in(thread_id, cx, |s, _| {
        if s.active_messages().is_empty() && s.load_state != ThreadLoadState::Recovering {
            s.load_state = ThreadLoadState::Loading;
        }
        let live = live_mut(s);
        live.messages_requested += 1;
        live.messages_requested
    });
    let Some(request) = request else { return Ok(()) };
    let result = fetch_latest(job, thread_id, cx).await;
    job.apply_in(thread_id, cx, |s, cx| {
        let is_latest = live(s).messages_requested == request;
        let result = result.map(|page| {
            let applied = live_mut(s).messages_applied.entry(thread_id.to_owned()).or_default();
            if *applied < request {
                *applied = request;
                apply_latest(s, thread_id, page, cx);
            }
        });
        if result.is_err() && s.active_messages().is_empty() {
            s.load_state = ThreadLoadState::EmptyTimeout;
        } else if is_latest || !s.active_messages().is_empty() {
            s.load_state = ThreadLoadState::Idle;
        }
        result
    })
    .unwrap_or(Ok(()))
}

async fn fetch_latest(job: &Job, thread_id: &str, cx: &mut AsyncApp) -> Result<MessagesPage, BackendError> {
    let id = thread_id.to_owned();
    let page = job.call(cx, move |api| async move { api.messages(&id, &MessagesQuery::default()).await }).await?;
    if !may_have_remote_history(&page) {
        return Ok(page);
    }
    let is_first = job.apply_in(thread_id, cx, |s, _| {
        let is_first = live_mut(s).fetched_initial.insert(thread_id.to_owned());
        if is_first {
            s.load_state = ThreadLoadState::Recovering;
        }
        is_first
    });
    if is_first != Some(true) {
        return Ok(page);
    }
    let id = thread_id.to_owned();
    job.call(cx, move |api| async move {
        let fetched = api.load_older_messages(&id, None).await.is_ok_and(|result| result.messages_fetched > 0);
        // Without new messages this only refreshes the history state.
        match api.messages(&id, &MessagesQuery::default()).await {
            Err(error) if fetched => Err(error),
            result => Ok(result.unwrap_or(page)),
        }
    })
    .await
}

fn to_messages(s: &Session, page: &MessagesPage) -> Vec<Message> {
    let is_group = s.selected_thread_id.as_deref().and_then(|id| state(s).is_group(id)) == Some(true);
    let peer = s.active_thread().filter(|_| !is_group).map(|thread| thread.title.as_str());
    page.to_messages(peer, language())
}

fn apply_latest(s: &mut Session, thread_id: &str, page: MessagesPage, cx: &mut Context<Session>) {
    let merged = merge_latest_page(to_messages(s, &page), s.active_messages());
    set_messages(s, thread_id, merged);
    let has_older_loaded = page.messages.last().map(|row| row.id.as_str())
        != s.active_messages().iter().find(|message| !is_local(message)).map(|message| message.id.as_str());
    record_history(s, &page, !has_older_loaded);
    if let Some(header) = &mut s.header {
        if let Some(emoji) = page.thread_emoji {
            header.custom_emoji = Some(emoji.custom_emoji).filter(|emoji| !emoji.is_empty());
            header.custom_emoji_image_url = Some(emoji.custom_emoji_image_url).filter(|url| !url.is_empty());
        }
        header.theme = page.theme;
    }
    mark_visible_read(s, cx);
}

/// `is_oldest`: the page reaches back as far as the loaded messages, so its paging state counts.
fn record_history(s: &mut Session, page: &MessagesPage, is_oldest: bool) {
    let details = page.reaction_details();
    let live = live_mut(s);
    live.reaction_details.extend(details);
    live.history_link.clone_from(&page.connection_status);
    if is_oldest {
        live.has_more_cached = page.has_more_cached;
        live.has_more_remote = page.has_more_before;
        live.history_state.clone_from(&page.history_state);
    }
    update_history_flags(s);
}

pub(super) fn update_history_flags(s: &mut Session) {
    let live = live(s);
    let may_fetch =
        live.history_link == "connected" && live.has_more_remote != Some(false) && live.history_state != "restore_required";
    s.has_more_before = s.selected_thread_id.is_some() && (live.has_more_cached || may_fetch);
    restore::update_ui(s);
}

pub(crate) fn load_older(s: &mut Session, cx: &mut Context<Session>) {
    if s.is_loading_older || !s.has_more_before {
        return;
    }
    let Some(thread_id) = s.selected_thread_id.clone() else { return };
    let Some(oldest) = s.active_messages().iter().find(|message| !is_local(message)) else { return };
    let query = MessagesQuery {
        before: oldest.timestamp_ms,
        before_message_id: Some(oldest.id.clone()),
        limit: OLDER_PAGE_SIZE,
        fetch_remote: !live(s).has_more_cached,
    };
    if query.before.is_none() {
        s.history_needs_retry = true;
        cx.notify();
        return;
    }
    let task = spawn_job(s, cx, async move |job, cx| {
        let id = thread_id.clone();
        let result = job.call(cx, move |api| async move { api.messages(&id, &query).await }).await;
        job.apply_in(&thread_id, cx, |s, _| {
            s.is_loading_older = false;
            match result {
                Ok(page) => apply_older(s, &thread_id, &page),
                Err(_) => s.history_needs_retry = true,
            }
        });
    });
    s.is_loading_older = task.is_some();
    s.history_needs_retry = false;
    live_mut(s).older = task;
    cx.notify();
}

fn apply_older(s: &mut Session, thread_id: &str, page: &MessagesPage) {
    let older = to_messages(s, page);
    let existing = s.messages.remove(thread_id).unwrap_or_default();
    let first = existing.first().and_then(|message| s.grouping.get(&message.id).copied());
    let combined = prepend_with_section_seam(older.clone(), &existing);
    let is_disjoint = combined.len() == older.len() + existing.len();
    match prepended_page_updates(&older, &existing, first).filter(|_| is_disjoint) {
        Some(updates) => {
            s.grouping.extend(updates);
            s.messages.insert(thread_id.to_owned(), combined);
        }
        None => set_messages(s, thread_id, combined),
    }
    record_history(s, page, true);
}

pub(crate) fn retry_load(s: &mut Session, cx: &mut Context<Session>) {
    let Some(thread_id) = s.selected_thread_id.clone().filter(|_| state(s).client.is_some()) else {
        recovery::force_sync(s, cx);
        return;
    };
    live_mut(s).fetched_initial.remove(&thread_id);
    s.load_state = ThreadLoadState::Recovering;
    run_command(s, cx, send_error, async move |job, cx| load_latest(job, &thread_id, cx).await);
}

/// Older pages for the shared media browser. Needs no guard: nothing is written to the session.
pub(crate) fn shared_page(s: &Session, before: SharedCursor, cx: &App) -> Task<anyhow::Result<SharedPage>> {
    let (Some(client), Some(thread_id)) = (state(s).client.clone(), s.selected_thread_id.clone()) else {
        return Task::ready(Err(anyhow::anyhow!(not_connected())));
    };
    let api = MessengerApi::new(client);
    cx.background_spawn(async move {
        let query = MessagesQuery {
            before: before.timestamp,
            before_message_id: before.id,
            fetch_remote: true,
            ..Default::default()
        };
        let page = api.messages(&thread_id, &query).await?;
        let restore = !page.has_more_cached && page.history_state == "restore_required";
        let more = !restore && (page.has_more_cached || page.has_more_before != Some(false));
        Ok(SharedPage::new(page.to_messages(None, language()), more, None, restore))
    })
}

/// The quick emoji and theme are not part of the sync events.
pub(super) async fn refresh_theme(job: &Job, thread_id: &str, cx: &mut AsyncApp) {
    let id = thread_id.to_owned();
    let Ok(result) = job.call(cx, move |api| async move { api.refresh_thread_emoji(&id).await }).await else { return };
    job.apply_in(thread_id, cx, |s, _| {
        let Some(header) = &mut s.header else { return };
        header.custom_emoji = Some(result.custom_emoji).filter(|emoji| !emoji.is_empty());
        header.custom_emoji_image_url = Some(result.custom_emoji_image_url).filter(|url| !url.is_empty());
        if result.theme.is_some() {
            header.theme = result.theme;
        }
    });
}

// ---------------------------------------------------------------------------------------------
// Read receipts

pub(crate) fn set_visible_message(s: &mut Session, message_id: Option<String>, cx: &mut Context<Session>) {
    live_mut(s).visible = message_id;
    mark_visible_read(s, cx);
}

/// Marks the open conversation as read while its newest message is on screen.
pub(super) fn mark_visible_read(s: &mut Session, cx: &mut Context<Session>) {
    let target = readable_message(s);
    let live = live_mut(s);
    let Some(target) = target else {
        live.read = None;
        return;
    };
    if live.read_sent.as_ref() == Some(&target) || live.read.as_ref().is_some_and(|(pending, _)| *pending == target) {
        return;
    }
    let pending = target.clone();
    let task = spawn_job(s, cx, async move |job, cx| {
        sleep(cx, READ_DELAY).await;
        let id = target.0.clone();
        let result = job.call(cx, move |api| async move { api.mark_thread_read(&id).await }).await;
        job.apply(cx, |s, _| {
            live_mut(s).read = None;
            // After a failure, the next change of the list or the messages tries again.
            if let Ok(is_marked) = result {
                if is_marked {
                    inbox::set_read(s, &target.0);
                }
                live_mut(s).read_sent = Some(target);
            }
        });
    });
    live_mut(s).read = task.map(|task| (pending, task));
}

fn readable_message(s: &Session) -> Option<(ThreadId, MessageId)> {
    let thread = s.active_thread().filter(|thread| thread.is_unread)?;
    let newest = s.active_messages().iter().rfind(|message| !is_local(message) && message.timestamp_ms.is_some())?;
    (live(s).visible.as_ref() == Some(&newest.id)).then(|| (thread.id.clone(), newest.id.clone()))
}

// ---------------------------------------------------------------------------------------------
// Incoming typing

pub(super) async fn refresh_typing(job: &Job, thread_id: &str, cx: &mut AsyncApp) -> Result<(), BackendError> {
    let id = thread_id.to_owned();
    let status = job.call(cx, move |api| async move { api.typing_status(&id).await }).await?;
    job.apply_in(thread_id, cx, |s, cx| {
        s.is_other_typing = status.is_typing;
        s.typing_senders = if status.is_typing { status.senders } else { Vec::new() };
        if !status.is_typing {
            live_mut(s).typing_poll = None;
        } else if live(s).typing_poll.is_none() {
            poll_typing(s, thread_id.to_owned(), cx);
        }
    });
    Ok(())
}

/// No event says that someone stopped typing, so ask until they do.
fn poll_typing(s: &mut Session, thread_id: ThreadId, cx: &mut Context<Session>) {
    let task = spawn_job(s, cx, async move |job, cx| {
        loop {
            sleep(cx, TYPING_POLL).await;
            let id = thread_id.clone();
            let result = job.call(cx, move |api| async move { api.typing_status(&id).await }).await;
            let go_on = job.apply_in(&thread_id, cx, |s, _| {
                // An unanswered question must not leave the indicator on.
                match result {
                    Ok(status) => {
                        s.is_other_typing = status.is_typing;
                        s.typing_senders = if status.is_typing { status.senders } else { Vec::new() };
                    }
                    Err(_) => {
                        s.is_other_typing = false;
                        s.typing_senders.clear();
                    }
                }
                if !s.is_other_typing {
                    live_mut(s).typing_poll = None;
                }
                s.is_other_typing
            });
            if go_on != Some(true) {
                return;
            }
        }
    });
    live_mut(s).typing_poll = task;
}
