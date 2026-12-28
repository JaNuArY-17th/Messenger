//! Text sends, replies, edits and sends with an unknown result.

use std::time::{Duration, SystemTime};

use gpui_kit::*;
use messenger_core::api::messenger::{SendResult, SendText};
use messenger_core::model::*;
use messenger_core::transport::BackendError;
use messenger_core::usecase::mentions::utf16_len;
use messenger_core::usecase::quick_emoji;
use messenger_core::usecase::reconciler::{confirm_text, mark_failed, mark_uncertain};

use super::conversation::{edit_messages, is_local, load_latest};
use super::*;
use crate::{Session, SessionEvent};

/// A send without an answer after this long is shown as uncertain; a late answer still counts.
const SEND_DEADLINE: Duration = Duration::from_secs(35);

/// Sends the edit in progress, the pasted images, or the draft.
pub(crate) fn send(s: &mut Session, cx: &mut Context<Session>) {
    let Some(thread_id) = s.selected_thread_id.clone() else { return };
    if s.editing.is_none() && !s.pasted_images.is_empty() {
        pasted::send(s, thread_id, cx);
        return;
    }
    let (body, mentions) = trimmed(&s.draft, &s.draft_mentions);
    if body.is_empty() {
        return;
    }
    if let Some(message) = s.editing.take() {
        send_edit(s, thread_id, message, body, cx);
        return;
    }
    let reply = take_reply(s);
    drafts::replace(s, &thread_id, String::new(), Vec::new(), cx);
    send_text(s, Outgoing { thread_id, body, mentions, reply }, cx);
}

/// Trims a draft and moves its mentions along.
pub(super) fn trimmed(draft: &str, mentions: &[MessageMention]) -> (String, Vec<MessageMention>) {
    let body = draft.trim();
    let start = utf16_len(&draft[..draft.len() - draft.trim_start().len()]) as i64;
    let end = utf16_len(body) as i64;
    let moved = mentions.iter().map(|mention| MessageMention { offset: mention.offset - start, ..mention.clone() });
    let is_inside = |mention: &MessageMention| mention.offset >= 0 && mention.offset + mention.length <= end;
    (body.to_owned(), moved.filter(is_inside).collect())
}

/// Leaves reply mode and returns the quote for the message about to be sent.
pub(super) fn take_reply(s: &mut Session) -> Option<ReplyPreview> {
    s.replying_to.take().map(|message| ReplyPreview {
        sender_name: if message.is_outgoing { "You".into() } else { message.sender_name.clone() },
        snippet: message.reply_quote_snippet().to_owned(),
        target_id: Some(message.id),
    })
}

pub(super) struct Outgoing {
    pub thread_id: ThreadId,
    pub body: String,
    pub mentions: Vec<MessageMention>,
    pub reply: Option<ReplyPreview>,
}

/// Shows the message at once and settles it by its request id when the answer arrives.
pub(super) fn send_text(s: &mut Session, outgoing: Outgoing, cx: &mut Context<Session>) {
    let Outgoing { thread_id, body, mentions, reply } = outgoing;
    let request_id = uuid::Uuid::new_v4().to_string();
    let local_id = format!("opt_text_{request_id}");
    let pending = Message {
        id: local_id.clone(),
        sender_name: "You".into(),
        is_outgoing: true,
        text: body.clone(),
        timestamp_text: text("Bây giờ", "Now"),
        reply_to: reply.clone(),
        delivery_status: Some("Sending".into()),
        is_optimistic: true,
        mentions: (!mentions.is_empty()).then(|| mentions.clone()),
        optimistic_created_at: Some(SystemTime::now()),
        ..Default::default()
    };
    s.messages.entry(thread_id.clone()).or_default();
    edit_messages(s, &thread_id, |list| list.push(pending));
    s.send_revision += 1;
    cx.notify();

    let message = SendText {
        client_request_id: request_id.clone(),
        thread_id: thread_id.clone(),
        body,
        reply_to_message_id: reply.and_then(|reply| reply.target_id),
        mentions,
    };
    let (thread, local) = (thread_id.clone(), local_id.clone());
    let task = spawn_job(s, cx, async move |job, cx| {
        let deadline = {
            let (job, thread_id, local_id) = (job.clone(), thread_id.clone(), local_id.clone());
            cx.spawn(async move |cx| {
                sleep(cx, SEND_DEADLINE).await;
                job.apply(cx, |s, _| settle(s, &thread_id, &local_id, &Delivery::Uncertain));
            })
        };
        let result = job.call(cx, move |api| async move { api.send_text(&message).await }).await;
        drop(deadline);
        let delivery = Delivery::of_text(result, &request_id);
        job.apply(cx, |s, _| settle(s, &thread_id, &local_id, &delivery));
        match delivery {
            // The confirmed message already shows, so a failed reload changes nothing.
            Delivery::Sent(_) => drop(load_latest(&job, &thread_id, cx).await),
            Delivery::Uncertain => reload_uncertain(&job, cx).await,
            Delivery::Failed(_) => {}
        }
    });
    match task {
        Some(task) => task.detach(),
        None => {
            settle(s, &thread, &local, &Delivery::Failed(None));
            s.send_error = Some(not_connected());
        }
    }
}

/// What is known about a send.
#[derive(Debug, PartialEq)]
pub(super) enum Delivery {
    /// With the server's message id, for text.
    Sent(MessageId),
    /// Certainly not sent, so it can be repeated.
    Failed(Option<BackendError>),
    Uncertain,
}

impl Delivery {
    pub fn of_text(result: Result<SendResult, BackendError>, request_id: &str) -> Self {
        match result {
            Ok(result) if result.client_request_id != request_id => Self::Uncertain,
            Ok(result) if result.state == "failed" => Self::Failed(None),
            Ok(SendResult { state, message_id: Some(id), .. }) if state == "sent" && !id.is_empty() => Self::Sent(id),
            Ok(_) => Self::Uncertain,
            Err(error) if error.is_ambiguous() => Self::Uncertain,
            Err(error) => Self::Failed(Some(error)),
        }
    }
}

fn settle(s: &mut Session, thread_id: &str, local_id: &str, delivery: &Delivery) {
    edit_messages(s, thread_id, |list| match delivery {
        Delivery::Sent(id) => *list = confirm_text(list, local_id, id),
        Delivery::Failed(_) => {
            mark_failed(list, local_id);
        }
        Delivery::Uncertain => {
            mark_uncertain(list, local_id);
        }
    });
    if let Delivery::Failed(Some(error)) = delivery {
        s.send_error = Some(error.to_string());
    }
}

fn send_edit(s: &mut Session, thread_id: ThreadId, message: Message, body: String, cx: &mut Context<Session>) {
    drafts::stop_typing(s, &thread_id, cx);
    drafts::show(s, &thread_id, cx);
    run_command(s, cx, send_error, async move |job, cx| {
        let (thread, id, edited) = (thread_id.clone(), message.id.clone(), body.clone());
        let result = job.call(cx, move |api| async move { api.edit_message(&thread, &id, &edited).await }).await;
        job.apply(cx, |s, cx| {
            if result.is_ok() {
                edit_messages(s, &thread_id, |list| {
                    if let Some(message) = list.iter_mut().find(|row| row.id == message.id) {
                        message.text = body;
                        message.is_edited = true;
                        message.mentions = None;
                    }
                });
            } else if s.selected_thread_id.as_ref() == Some(&thread_id) && s.editing.is_none() {
                // Give the text back for another try. The thread's own draft is stored separately.
                s.editing = Some(message);
                s.draft = body;
                s.draft_mentions.clear();
                cx.emit(SessionEvent::DraftReplaced);
            }
        });
        result
    });
}

pub(crate) fn send_quick_reaction(s: &mut Session, cx: &mut Context<Session>) {
    let Some(thread_id) = s.selected_thread_id.clone() else { return };
    let body = quick_emoji(s.header.as_ref().and_then(|header| header.custom_emoji.as_deref())).to_owned();
    let reply = take_reply(s);
    send_text(s, Outgoing { thread_id, body, mentions: Vec::new(), reply }, cx);
}

fn find_message(s: &Session, message_id: &str) -> Option<Message> {
    s.active_messages().iter().find(|message| message.id == message_id).cloned()
}

pub(crate) fn start_reply(s: &mut Session, message_id: String, cx: &mut Context<Session>) {
    let Some(message) = find_message(s, &message_id).filter(|message| !is_local(message)) else { return };
    leave_edit(s, cx);
    s.replying_to = Some(message);
    cx.emit(SessionEvent::FocusComposer);
    cx.notify();
}

pub(crate) fn start_edit(s: &mut Session, message_id: String, cx: &mut Context<Session>) {
    let Some(message) = find_message(s, &message_id).filter(|row| row.is_outgoing && !is_local(row)) else { return };
    s.replying_to = None;
    s.draft.clone_from(&message.text);
    s.draft_mentions = message.mentions.clone().unwrap_or_default();
    s.editing = Some(message);
    cx.emit(SessionEvent::DraftReplaced);
    cx.emit(SessionEvent::FocusComposer);
    cx.notify();
}

pub(crate) fn cancel_compose_context(s: &mut Session, cx: &mut Context<Session>) {
    s.replying_to = None;
    leave_edit(s, cx);
    cx.notify();
}

/// Brings back the draft from before the edit.
fn leave_edit(s: &mut Session, cx: &mut Context<Session>) {
    if s.editing.take().is_some()
        && let Some(thread_id) = s.selected_thread_id.clone()
    {
        drafts::show(s, &thread_id, cx);
    }
}

pub(crate) fn retry_failed(s: &mut Session, message_id: String, cx: &mut Context<Session>) {
    let (Some(thread_id), Some(message)) = (s.selected_thread_id.clone(), find_message(s, &message_id)) else { return };
    if !message.id.starts_with("failed_") {
        return;
    }
    delete_failed(s, message_id, cx);
    let mentions = message.mentions.unwrap_or_default();
    send_text(s, Outgoing { thread_id, body: message.text, mentions, reply: message.reply_to }, cx);
}

pub(crate) fn delete_failed(s: &mut Session, message_id: String, cx: &mut Context<Session>) {
    let Some(thread_id) = s.selected_thread_id.clone() else { return };
    edit_messages(s, &thread_id, |list| list.retain(|message| message.id != message_id || !is_local(message)));
    cx.notify();
}

// ---------------------------------------------------------------------------------------------
// Sends with an unknown result

/// Keeps the known list when it cannot be loaded.
pub(super) async fn reload_uncertain(job: &Job, cx: &mut AsyncApp) {
    let Ok(sends) = job.call(cx, |api| async move { api.uncertain_sends().await }).await else { return };
    job.apply(cx, |s, _| {
        let discarded = &live(s).discarded_sends;
        s.uncertain_sends = sends.into_iter().filter(|send| !discarded.contains(&send.client_request_id)).collect();
    });
}

/// `delivered`: the user saw the message arrive. Otherwise the send is discarded, which only
/// this app remembers, and its image can be sent again.
pub(crate) fn resolve_uncertain(s: &mut Session, request_id: String, delivered: bool, cx: &mut Context<Session>) {
    if !delivered {
        live_mut(s).discarded_sends.insert(request_id.clone());
        forget_uncertain(s, &request_id, false);
        cx.notify();
        return;
    }
    run_command(s, cx, send_error, async move |job, cx| {
        let id = request_id.clone();
        job.call(cx, move |api| async move { api.confirm_send_delivered(&id).await }).await?;
        let open = job.apply(cx, |s, _| {
            forget_uncertain(s, &request_id, true);
            s.selected_thread_id.clone()
        });
        if let Some(open) = open.flatten() {
            load_latest(job, &open, cx).await.ok();
        }
        Ok(())
    });
}

fn forget_uncertain(s: &mut Session, request_id: &str, delivered: bool) {
    s.uncertain_sends.retain(|send| send.client_request_id != request_id);
    let local_id = format!("uncertain_opt_text_{request_id}");
    let threads: Vec<_> = s.messages.keys().cloned().collect();
    for thread_id in threads {
        if s.messages[&thread_id].iter().any(|message| message.id == local_id) {
            edit_messages(s, &thread_id, |list| list.retain(|message| message.id != local_id));
        }
    }
    pasted::resolve(s, request_id, delivered);
}
