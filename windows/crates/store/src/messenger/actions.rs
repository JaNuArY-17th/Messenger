//! Actions on a message: reactions, unsend, poll votes and forwarding.

use std::time::Duration;

use gpui_kit::*;
use messenger_core::l10n::{Key, tr};
use messenger_core::model::*;
use messenger_core::usecase::reactions::reaction_to_send;

use super::conversation::{edit_messages, is_local, load_latest};
use super::*;
use crate::{ForwardOutcome, Session};

const TARGET_SEARCH_DELAY: Duration = Duration::from_millis(220);

/// The open thread with one of its messages that Messenger knows.
fn sent_message<'a>(s: &'a Session, message_id: &str) -> Option<(ThreadId, &'a Message)> {
    let message = s.active_messages().iter().find(|message| message.id == message_id && !is_local(message))?;
    Some((s.selected_thread_id.clone()?, message))
}

pub(crate) fn react(s: &mut Session, message_id: String, emoji: String, cx: &mut Context<Session>) {
    let Some((thread_id, message)) = sent_message(s, &message_id) else { return };
    let emoji = reaction_to_send(&emoji, message, s.account_id.as_deref()).to_owned();
    run_command(s, cx, send_error, async move |job, cx| {
        let id = thread_id.clone();
        job.call(cx, move |api| async move { api.react(&id, &message_id, &emoji).await }).await?;
        load_latest(job, &thread_id, cx).await.ok();
        Ok(())
    });
}

/// Removes the message for everyone.
pub(crate) fn unsend(s: &mut Session, message_id: String, cx: &mut Context<Session>) {
    let Some((thread_id, _)) = sent_message(s, &message_id) else { return };
    run_command(s, cx, send_error, async move |job, cx| {
        let (thread, id) = (thread_id.clone(), message_id.clone());
        job.call(cx, move |api| async move { api.unsend_message(&thread, &id, true).await }).await?;
        job.apply(cx, |s, _| {
            edit_messages(s, &thread_id, |list| list.retain(|message| message.id != message_id));
        });
        Ok(())
    });
}

/// Votes for exactly one option, which replaces earlier votes.
pub(crate) fn vote(s: &mut Session, message_id: String, option_id: i64, cx: &mut Context<Session>) {
    let Some((thread_id, message)) = sent_message(s, &message_id) else { return };
    let Some(poll_id) = message.poll.as_ref().map(|poll| poll.poll_id) else { return };
    run_command(s, cx, send_error, async move |job, cx| {
        job.call(cx, move |api| async move { api.vote_poll(poll_id, &[option_id]).await }).await?;
        job.apply(cx, |s, _| {
            edit_messages(s, &thread_id, |list| {
                let message = list.iter_mut().find(|message| message.id == message_id);
                if let Some(poll) = message.and_then(|message| message.poll.as_mut()) {
                    apply_vote(poll, option_id);
                }
            });
        });
        Ok(())
    });
}

pub(super) fn apply_vote(poll: &mut PollContent, option_id: i64) {
    for option in &mut poll.options {
        let votes = option.option_id == option_id;
        option.vote_count = (option.vote_count + i64::from(votes) - i64::from(option.voted)).max(0);
        option.voted = votes;
    }
}

/// The details came with the message, so there is nothing to wait for.
pub(crate) fn load_reaction_details(s: &mut Session, message_id: String, cx: &mut Context<Session>) {
    s.reaction_details = live(s).reaction_details.get(&message_id).cloned().unwrap_or_default();
    s.is_loading_reactions = false;
    cx.notify();
}

// ---------------------------------------------------------------------------------------------
// Forwarding

pub(crate) fn load_forward_targets(s: &mut Session, message_id: String, query: String, cx: &mut Context<Session>) {
    if live(s).forward_message.as_ref() != Some(&message_id) {
        live_mut(s).forward_message = Some(message_id.clone());
        s.forward_targets.clear();
        s.forward_outcomes.clear();
    }
    s.forward_error = None;
    let task = spawn_job(s, cx, async move |job, cx| {
        sleep(cx, TARGET_SEARCH_DELAY).await;
        let targets = job.call(cx, move |api| async move { api.forward_targets(&message_id, &query).await }).await;
        job.apply(cx, |s, _| {
            s.is_loading_forward_targets = false;
            match targets {
                Ok(targets) => s.forward_targets = targets,
                Err(_) => {
                    s.forward_targets.clear();
                    s.forward_error = Some(tr(Key::ForwardSearchFailed).to_owned());
                }
            }
        });
    });
    s.is_loading_forward_targets = task.is_some();
    if task.is_none() {
        s.forward_error = Some(not_connected());
    }
    live_mut(s).forward_search = task;
    cx.notify();
}

/// Forwards to each thread in turn. Threads that got the message, or may have, are skipped.
pub(crate) fn forward(s: &mut Session, message_id: String, thread_ids: Vec<String>, cx: &mut Context<Session>) {
    if s.is_forwarding {
        return;
    }
    s.forward_error = None;
    let is_open = |id: &String| !matches!(s.forward_outcomes.get(id), Some(ForwardOutcome::Sent | ForwardOutcome::Uncertain));
    let targets: Vec<_> = thread_ids.into_iter().filter(is_open).collect();
    let task = spawn_job(s, cx, async move |job, cx| {
        for target in targets {
            let (message, to) = (message_id.clone(), target.clone());
            let request_id = uuid::Uuid::new_v4().to_string();
            let result =
                job.call(cx, move |api| async move { api.forward_message(&message, &to, &request_id).await }).await;
            let outcome = match result.as_deref() {
                Ok("sent") => ForwardOutcome::Sent,
                Ok("failed") => ForwardOutcome::Failed,
                Err(error) if !error.is_ambiguous() => ForwardOutcome::Failed,
                _ => ForwardOutcome::Uncertain,
            };
            job.apply(cx, |s, _| {
                // The window may show another message by now.
                if live(s).forward_message.as_ref() == Some(&message_id) {
                    s.forward_outcomes.insert(target, outcome);
                }
            });
        }
        job.apply(cx, |s, _| s.is_forwarding = false);
    });
    match task {
        Some(task) => {
            s.is_forwarding = true;
            task.detach();
        }
        None => s.forward_error = Some(not_connected()),
    }
    cx.notify();
}
