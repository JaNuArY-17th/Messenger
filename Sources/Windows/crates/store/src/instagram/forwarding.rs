//! Forwarding a message to other conversations.
use std::collections::HashSet;
use std::time::Duration;

use gpui_kit::*;
use messenger_core::api::BackendError;
use messenger_core::api::instagram::{InstagramApi, InstagramSend};
use messenger_core::model::*;

use super::inbox::{refresh_inbox, refresh_outbox};
use super::{api, live, live_mut, unsupported_text};
use crate::remote::{self, find_message, sleep};
use crate::{ForwardOutcome, Session};

/// Enough rows for the unfiltered list; a search looks through every page.
const UNFILTERED_ROWS: usize = 50;

pub(crate) fn load_forward_targets(s: &mut Session, message_id: String, query: String, cx: &mut Context<Session>) {
    cx.notify();
    if live(s).forward_message.as_ref() != Some(&message_id) {
        live_mut(s).forward_message = Some(message_id.clone());
        s.forward_outcomes.clear();
        s.forward_targets.clear();
    }
    s.forward_error = None;
    let source = s.selected_thread_id.clone();
    let Some(source) = source.filter(|_| find_message(s, &message_id).is_some_and(|m| m.can_forward)) else {
        s.is_loading_forward_targets = false;
        s.forward_error = Some(unsupported_text());
        return;
    };
    let query = query.trim().to_lowercase();
    let task = remote::spawn(s, cx, async move |job, cx| {
        if !query.is_empty() {
            sleep(cx, Duration::from_millis(300)).await;
        }
        let found = job.call(cx, |client| find_targets(api(client), source, query)).await;
        job.apply(cx, |s, _| {
            s.is_loading_forward_targets = false;
            match found {
                Ok(targets) => s.forward_targets = targets,
                Err(error) => s.forward_error = Some(error.to_string()),
            }
        })
    });
    s.is_loading_forward_targets = task.is_some();
    live_mut(s).forward_search = task;
}

async fn find_targets(api: InstagramApi, source: ThreadId, query: String) -> Result<Vec<ForwardTarget>, BackendError> {
    let (mut targets, mut cursor) = (Vec::new(), None::<String>);
    let (mut seen_threads, mut seen_cursors) = (HashSet::new(), HashSet::new());
    loop {
        let page = api.inbox(cursor.as_deref(), false).await?;
        for thread in page.threads {
            if thread.id != source
                && thread.folder != "pending"
                && seen_threads.insert(thread.id.clone())
                && thread.title.to_lowercase().contains(&query)
            {
                targets.push(ForwardTarget {
                    thread_id: thread.id,
                    title: thread.title,
                    snippet: thread.snippet,
                    avatar_url: Some(thread.avatar_url).filter(|url| !url.is_empty()),
                });
            }
        }
        let has_next = page.has_more && !page.next_cursor.is_empty() && seen_cursors.insert(page.next_cursor.clone());
        if !has_next || query.is_empty() && targets.len() >= UNFILTERED_ROWS {
            return Ok(targets);
        }
        cursor = Some(page.next_cursor);
    }
}

pub(crate) fn forward(s: &mut Session, message_id: String, thread_ids: Vec<String>, cx: &mut Context<Session>) {
    if s.is_forwarding {
        return;
    }
    s.forward_error = None;
    cx.notify();
    let message = find_message(s, &message_id).filter(|message| message.can_forward);
    let Some((message, source)) = message.zip(s.selected_thread_id.clone()) else {
        s.forward_error = Some(unsupported_text());
        return;
    };
    // Sending again after an unknown result could deliver the message twice.
    let can_send = |id: &ThreadId| {
        *id != source
            && !super::is_new(id)
            && !matches!(s.forward_outcomes.get(id), Some(ForwardOutcome::Sent | ForwardOutcome::Uncertain))
    };
    let targets: Vec<_> = thread_ids.into_iter().filter(can_send).collect();
    if targets.is_empty() {
        return;
    }
    s.is_forwarding = true;
    remote::run(s, cx, async move |job, cx| {
        for target in targets {
            let (message, source, thread) = (message.clone(), source.clone(), target.clone());
            let state = job.call(cx, |client| send_copy(api(client), message, source, thread)).await;
            let outcome = outcome(state);
            job.apply(cx, |s, _| {
                // The dialog may already be showing another message.
                if live(s).forward_message.as_ref() == Some(&message_id) {
                    s.forward_outcomes.insert(target, outcome);
                }
            })?;
        }
        job.apply(cx, |s, _| s.is_forwarding = false)?;
        refresh_outbox(job, cx).await?;
        refresh_inbox(job, cx).await
    });
}

/// Only a request that never left this computer can be retried safely.
fn outcome(state: Result<String, BackendError>) -> ForwardOutcome {
    match state {
        Ok(state) if state == "sent" => ForwardOutcome::Sent,
        Err(BackendError::ConnectionFailed | BackendError::InvalidRequest(_)) => ForwardOutcome::Failed,
        _ => ForwardOutcome::Uncertain,
    }
}

async fn send_copy(
    api: InstagramApi,
    message: Message,
    source: ThreadId,
    target: ThreadId,
) -> Result<String, BackendError> {
    let request_id = super::composer::request_id();
    if let Some(attachment) = message.attachments.first() {
        return api.forward_media(&source, &target, &attachment.id, message.is_outgoing, &request_id).await;
    }
    let copy = InstagramSend {
        request_id,
        body: message.text,
        forward_from: Some(source),
        forward_own: message.is_outgoing,
        ..Default::default()
    };
    api.send(&target, &copy).await.map(|result| result.state)
}

#[cfg(test)]
mod tests {
    // Not the `test` macro that `gpui_kit::*` brings in.
    use core::prelude::v1::test;

    use super::*;

    #[test]
    fn unknown_results_are_never_offered_for_retry() {
        assert_eq!(outcome(Ok("sent".into())), ForwardOutcome::Sent);
        assert_eq!(outcome(Ok("pending".into())), ForwardOutcome::Uncertain);
        assert_eq!(outcome(Err(BackendError::RequestFailed)), ForwardOutcome::Uncertain);
        assert_eq!(outcome(Err(BackendError::ConnectionFailed)), ForwardOutcome::Failed);
    }
}
