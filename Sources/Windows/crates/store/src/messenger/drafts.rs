//! One draft per thread, saved by the backend, and outgoing typing indicators.

use std::time::Duration;

use gpui_kit::*;
use messenger_core::model::*;
use messenger_core::usecase::typing::OutgoingTypingAction;

use super::*;
use crate::{Session, SessionEvent};

const SAVE_DELAY: Duration = Duration::from_millis(350);

#[derive(Default)]
pub(super) struct Draft {
    text: String,
    mentions: Vec<MessageMention>,
    /// Counts local changes; 0 means the text is not newer than the saved one.
    revision: u64,
    save: Option<Task<()>>,
    /// `save` has sent its request and must not be replaced, or two requests could swap places.
    is_saving: bool,
}

/// Records typing. While a message is being edited, the thread's own draft stays untouched.
pub(crate) fn set_draft(s: &mut Session, text: String, mentions: Vec<MessageMention>, cx: &mut Context<Session>) {
    let Some(thread_id) = s.selected_thread_id.clone() else { return };
    let is_composing = !text.trim().is_empty();
    s.draft = text;
    s.draft_mentions = mentions;
    if s.editing.is_none() {
        store(s, &thread_id, s.draft.clone(), s.draft_mentions.clone(), cx);
    }
    let now = cx.background_executor().now();
    if let Some(action) = live_mut(s).typing.draft_changed(is_composing, now) {
        send_typing(s, thread_id, action, cx);
    }
    cx.notify();
}

/// Shows the draft of a thread that was just opened, first from memory, then as saved.
pub(super) fn open(s: &mut Session, thread_id: &str, cx: &mut Context<Session>) {
    show(s, thread_id, cx);
    if live(s).drafts.get(thread_id).is_some_and(|draft| draft.revision > 0) {
        return;
    }
    let thread_id = thread_id.to_owned();
    let task = spawn_job(s, cx, async move |job, cx| {
        let id = thread_id.clone();
        // Restoring a draft is a convenience; a failure is not worth a message.
        let Ok(body) = job.call(cx, move |api| async move { api.draft(&id).await }).await else { return };
        job.apply_in(&thread_id, cx, |s, cx| {
            let draft = live_mut(s).drafts.entry(thread_id.clone()).or_default();
            if draft.revision == 0 && draft.text != body {
                draft.text = body;
                draft.mentions.clear();
                if s.editing.is_none() {
                    show(s, &thread_id, cx);
                }
            }
        });
    });
    if let Some(task) = task {
        task.detach();
    }
}

/// Puts the thread's stored draft into the composer.
pub(super) fn show(s: &mut Session, thread_id: &str, cx: &mut Context<Session>) {
    let (text, mentions) =
        live(s).drafts.get(thread_id).map(|draft| (draft.text.clone(), draft.mentions.clone())).unwrap_or_default();
    s.draft = text;
    s.draft_mentions = mentions;
    cx.emit(SessionEvent::DraftReplaced);
}

/// Empties the composer when its conversation closes. The draft is already stored.
pub(super) fn leave(s: &mut Session, thread_id: &str, cx: &mut Context<Session>) {
    stop_typing(s, thread_id, cx);
    s.draft.clear();
    s.draft_mentions.clear();
    cx.emit(SessionEvent::DraftReplaced);
}

/// Replaces a thread's draft from code, and the composer's text when that thread is open.
pub(super) fn replace(
    s: &mut Session,
    thread_id: &str,
    text: String,
    mentions: Vec<MessageMention>,
    cx: &mut Context<Session>,
) {
    store(s, thread_id, text, mentions, cx);
    if s.selected_thread_id.as_deref() == Some(thread_id) && s.editing.is_none() {
        show(s, thread_id, cx);
        if s.draft.is_empty() {
            stop_typing(s, thread_id, cx);
        }
    }
}

pub(super) fn is_empty(s: &Session, thread_id: &str) -> bool {
    live(s).drafts.get(thread_id).is_none_or(|draft| draft.text.trim().is_empty())
}

fn store(s: &mut Session, thread_id: &str, text: String, mentions: Vec<MessageMention>, cx: &mut Context<Session>) {
    let draft = live_mut(s).drafts.entry(thread_id.to_owned()).or_default();
    draft.mentions = mentions;
    if draft.text == text {
        return;
    }
    draft.text = text;
    draft.revision += 1;
    if draft.is_saving {
        return;
    }
    let id = thread_id.to_owned();
    // Replacing the task restarts the delay.
    let task = spawn_job(s, cx, async move |job, cx| save(&job, id, cx).await);
    if let Some(draft) = live_mut(s).drafts.get_mut(thread_id) {
        draft.save = task;
    }
}

/// Saves after a pause in typing, and again if the text changed during the request.
async fn save(job: &Job, thread_id: ThreadId, cx: &mut AsyncApp) {
    loop {
        sleep(cx, SAVE_DELAY).await;
        let snapshot = job.apply(cx, |s, _| {
            let draft = live_mut(s).drafts.get_mut(&thread_id)?;
            draft.is_saving = true;
            Some((draft.text.clone(), draft.revision))
        });
        let Some((body, revision)) = snapshot.flatten() else { return };
        let id = thread_id.clone();
        let is_saved = job.call(cx, move |api| async move { api.save_draft(&id, &body).await }).await.is_ok();
        let is_done = job.apply(cx, |s, _| {
            let Some(draft) = live_mut(s).drafts.get_mut(&thread_id) else { return true };
            draft.is_saving = false;
            let is_done = draft.revision == revision || !is_saved;
            if is_done && is_saved {
                draft.save = None;
            }
            is_done
        });
        if is_done != Some(false) {
            return;
        }
    }
}

/// Drafts whose latest text the backend may not have.
pub(super) fn unsaved(s: &Session) -> Vec<(ThreadId, String)> {
    let drafts = live(s).drafts.iter().filter(|(_, draft)| draft.save.is_some());
    drafts.map(|(id, draft)| (id.clone(), draft.text.clone())).collect()
}

// ---------------------------------------------------------------------------------------------
// Outgoing typing

pub(super) fn stop_typing(s: &mut Session, thread_id: &str, cx: &mut Context<Session>) {
    if let Some(action) = live_mut(s).typing.forced_stop() {
        send_typing(s, thread_id.to_owned(), action, cx);
    }
}

/// Sends in order, one request at a time, so a stop cannot overtake its start. Failures are
/// ignored: the indicator disappears by itself.
fn send_typing(s: &mut Session, thread_id: ThreadId, action: OutgoingTypingAction, cx: &mut Context<Session>) {
    let previous = live_mut(s).typing_send.take();
    let task = spawn_job(s, cx, async move |job, cx| {
        if let Some(previous) = previous {
            previous.await;
        }
        let is_typing = action == OutgoingTypingAction::Start;
        job.call(cx, move |api| async move { api.send_typing(&thread_id, is_typing).await }).await.ok();
    });
    live_mut(s).typing_send = task;
}
