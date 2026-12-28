//! Open conversation, message history, sending and message actions for Telegram.
use gpui_kit::*;
use messenger_core::api::telegram::{TelegramPollRequest, TelegramSendRequest};
use messenger_core::l10n::language;
use messenger_core::model::*;
use messenger_core::usecase::grouping::groups_by_message_id;

use super::{api, live, live_mut};
use crate::remote::{self, core, is_open, run, spawn};
use crate::{Session, SharedCursor, SharedPage, ThreadLoadState};

pub(crate) fn select_thread(s: &mut Session, thread_id: String, cx: &mut Context<Session>) {
    if s.selected_thread_id.as_deref() == Some(thread_id.as_str()) {
        return;
    }
    remote::open_thread(s, thread_id.clone(), cx);
    live_mut(s).active_topic_id = None;
    s.load_state = ThreadLoadState::Loading;
    s.is_loading_older = false;
    s.has_more_before = !live(s).exhausted.contains(&thread_id);
    if let Some(thread) = s.threads.iter().find(|t| t.id == thread_id) {
        s.header = Some(ActiveThreadHeader {
            thread_id: thread.id.clone(),
            title: thread.title.clone(),
            avatar_url: thread.avatar_url.clone(),
            is_group: Some(live(s).topics.contains_key(&thread_id) || core(s).live.group_ids.contains(&thread_id)),
            ..Default::default()
        });
    }
    load_messages(s, thread_id, cx);
    cx.notify();
}

pub(crate) fn load_messages(s: &mut Session, thread_id: String, cx: &mut Context<Session>) {
    let topic_id = live(s).active_topic_id;
    let task = spawn(s, cx, async move |job, cx| {
        let req_thread = thread_id.clone();
        let result = job
            .call(cx, move |client| async move { api(client).messages(&req_thread, topic_id, Some(40), None, None).await })
            .await;
        job.apply(cx, |s, _| {
            if is_open(s, &thread_id) {
                s.load_state = ThreadLoadState::Idle;
            }
            if let Ok(page) = result {
                let messages = page.to_messages(language());
                let l = live_mut(s);
                if let Some(before) = page.next_before_id {
                    l.before_cursors.insert(thread_id.clone(), before);
                }
                if !page.has_more {
                    l.exhausted.insert(thread_id.clone());
                }
                let merged = {
                    let existing = s.messages.get(&thread_id).map_or(&[][..], Vec::as_slice);
                    remote::merge_newest(existing, messages)
                };
                if is_open(s, &thread_id) {
                    s.has_more_before = page.has_more;
                }
                remote::set_messages(s, &thread_id, merged);
            }
        })
    });
    remote::live_mut(s).load = task;
}

pub(crate) fn load_older(s: &mut Session, cx: &mut Context<Session>) {
    if s.is_loading_older || !s.has_more_before {
        return;
    }
    let Some(thread_id) = s.selected_thread_id.clone() else { return };
    let Some(before_id) = live(s).before_cursors.get(&thread_id).cloned() else {
        s.has_more_before = false;
        return;
    };
    let topic_id = live(s).active_topic_id;
    s.is_loading_older = true;
    cx.notify();
    let task = spawn(s, cx, async move |job, cx| {
        let req_thread = thread_id.clone();
        let result = job
            .call(cx, move |client| async move {
                api(client).messages(&req_thread, topic_id, Some(40), Some(&before_id), None).await
            })
            .await;
        job.apply(cx, |s, _| {
            s.is_loading_older = false;
            if let Ok(page) = result {
                let older = page.to_messages(language());
                let l = live_mut(s);
                if let Some(next) = page.next_before_id {
                    l.before_cursors.insert(thread_id.clone(), next);
                }
                if !page.has_more {
                    l.exhausted.insert(thread_id.clone());
                }
                let opened = is_open(s, &thread_id);
                let entry = s.messages.entry(thread_id.clone()).or_default();
                let mut combined = older;
                for msg in entry.drain(..) {
                    if !combined.iter().any(|existing| existing.id == msg.id) {
                        combined.push(msg);
                    }
                }
                if opened {
                    s.has_more_before = page.has_more;
                    s.grouping = groups_by_message_id(&combined);
                }
                *entry = combined;
            }
        })
    });
    remote::live_mut(s).older = task;
}

pub(crate) fn retry_load(s: &mut Session, cx: &mut Context<Session>) {
    if let Some(thread_id) = s.selected_thread_id.clone() {
        s.load_state = ThreadLoadState::Loading;
        load_messages(s, thread_id, cx);
        cx.notify();
    }
}

pub(crate) fn set_visible_message(s: &mut Session, message_id: Option<String>, cx: &mut Context<Session>) {
    let Some(message_id) = message_id else { return };
    let Some(thread_id) = s.selected_thread_id.clone() else { return };
    if live(s).reads_running.contains(&thread_id) {
        return;
    }
    let topic_id = live(s).active_topic_id;
    live_mut(s).reads_running.insert(thread_id.clone());
    run(s, cx, async move |job, cx| {
        let req_thread = thread_id.clone();
        let _ = job
            .call(cx, move |client| async move { api(client).mark_read(&req_thread, Some(&message_id), topic_id).await })
            .await;
        job.apply(cx, |s, _| {
            live_mut(s).reads_running.remove(&thread_id);
        })
    });
}

pub(crate) fn set_draft(s: &mut Session, text: String, mentions: Vec<MessageMention>, cx: &mut Context<Session>) {
    let changed = text != s.draft;
    s.draft = text;
    s.draft_mentions = mentions;
    if !changed || s.draft.trim().is_empty() {
        return;
    }
    if let Some(thread_id) = s.selected_thread_id.clone() {
        let now = std::time::Instant::now();
        let should_send = match &live(s).last_typing_at {
            Some((last_thread, at)) if last_thread == &thread_id => {
                now.duration_since(*at) >= std::time::Duration::from_secs(3)
            }
            _ => true,
        };
        if !should_send {
            return;
        }
        live_mut(s).last_typing_at = Some((thread_id.clone(), now));
        let topic_id = live(s).active_topic_id;
        run(s, cx, async move |job, cx| {
            let _ = job
                .call(cx, move |client| async move { api(client).typing(&thread_id, Some("typing"), topic_id).await })
                .await;
            Some(())
        });
    }
}

pub(crate) fn send(s: &mut Session, cx: &mut Context<Session>) {
    let text = s.draft.trim().to_owned();
    if text.is_empty() {
        return;
    }
    let Some(thread_id) = s.selected_thread_id.clone() else { return };
    s.send_error = None;
    let saved_draft = (s.draft.clone(), s.draft_mentions.clone());
    if let Some(editing) = s.editing.take() {
        s.draft.clear();
        cx.notify();
        run(s, cx, async move |job, cx| {
            let req_thread = thread_id.clone();
            let message_id = editing.id.clone();
            let result = job
                .call(cx, move |client| async move {
                    api(client).edit_message(&req_thread, &message_id, &text, None).await
                })
                .await;
            job.apply(cx, |s, cx| match result {
                Ok(_) => load_messages(s, thread_id, cx),
                Err(error) => {
                    s.editing = Some(editing);
                    remote::restore_draft(s, &thread_id, saved_draft, cx);
                    s.send_error = Some(error.to_string());
                }
            })
        });
        return;
    }
    let saved_reply = s.replying_to.take();
    let reply_to_id = saved_reply.as_ref().map(|m| m.id.clone());
    let topic_id = live(s).active_topic_id;
    s.draft.clear();
    s.draft_mentions.clear();
    s.send_revision = s.send_revision.wrapping_add(1);
    cx.notify();
    let request = TelegramSendRequest { text, reply_to_id, topic_id, ..Default::default() };
    run(s, cx, async move |job, cx| {
        let req_thread = thread_id.clone();
        let result = job.call(cx, move |client| async move { api(client).send(&req_thread, &request).await }).await;
        job.apply(cx, |s, cx| match result {
            Ok(_) => load_messages(s, thread_id, cx),
            Err(error) => {
                if s.replying_to.is_none() {
                    s.replying_to = saved_reply;
                }
                remote::restore_draft(s, &thread_id, saved_draft, cx);
                s.send_error = Some(error.to_string());
            }
        })
    });
}

pub(crate) fn start_reply(s: &mut Session, message_id: String, cx: &mut Context<Session>) {
    if let Some(message) = s.active_messages().iter().find(|m| m.id == message_id).cloned() {
        s.editing = None;
        s.replying_to = Some(message);
        cx.emit(crate::SessionEvent::FocusComposer);
        cx.notify();
    }
}

pub(crate) fn start_edit(s: &mut Session, message_id: String, cx: &mut Context<Session>) {
    if let Some(message) = s.active_messages().iter().find(|m| m.id == message_id).cloned() {
        s.replying_to = None;
        s.draft = message.text.clone();
        s.editing = Some(message);
        cx.emit(crate::SessionEvent::DraftReplaced);
        cx.emit(crate::SessionEvent::FocusComposer);
        cx.notify();
    }
}

pub(crate) fn react(s: &mut Session, message_id: String, emoji: String, cx: &mut Context<Session>) {
    let Some(thread_id) = s.selected_thread_id.clone() else { return };
    run(s, cx, async move |job, cx| {
        let req_thread = thread_id.clone();
        let result = job
            .call(cx, move |client| async move { api(client).react(&req_thread, &message_id, &emoji, None).await })
            .await;
        job.apply(cx, |s, cx| match result {
            Ok(()) => load_messages(s, thread_id, cx),
            Err(error) => s.send_error = Some(error.to_string()),
        })
    });
}

pub(crate) fn unsend(s: &mut Session, message_id: String, cx: &mut Context<Session>) {
    let Some(thread_id) = s.selected_thread_id.clone() else { return };
    run(s, cx, async move |job, cx| {
        let req_thread = thread_id.clone();
        let result = job
            .call(cx, move |client| async move { api(client).delete_message(&req_thread, &message_id, true).await })
            .await;
        job.apply(cx, |s, cx| match result {
            Ok(()) => load_messages(s, thread_id, cx),
            Err(error) => s.send_error = Some(error.to_string()),
        })
    });
}

pub(crate) fn vote(s: &mut Session, message_id: String, option_id: i64, cx: &mut Context<Session>) {
    let Some(thread_id) = s.selected_thread_id.clone() else { return };
    run(s, cx, async move |job, cx| {
        let req_thread = thread_id.clone();
        let result = job
            .call(cx, move |client| async move { api(client).vote_poll(&req_thread, &message_id, &[option_id]).await })
            .await;
        job.apply(cx, |s, cx| match result {
            Ok(_) => load_messages(s, thread_id, cx),
            Err(error) => s.send_error = Some(error.to_string()),
        })
    });
}

pub(crate) fn create_poll(s: &mut Session, question: String, options: Vec<String>, cx: &mut Context<Session>) {
    let Some(thread_id) = s.selected_thread_id.clone() else { return };
    let request = TelegramPollRequest { question, options, ..Default::default() };
    run(s, cx, async move |job, cx| {
        let req_thread = thread_id.clone();
        let result = job
            .call(cx, move |client| async move { api(client).create_poll(&req_thread, &request).await })
            .await;
        job.apply(cx, |s, cx| match result {
            Ok(_) => load_messages(s, thread_id, cx),
            Err(error) => s.send_error = Some(error.to_string()),
        })
    });
}

pub(crate) fn load_participants(s: &mut Session, cx: &mut Context<Session>) {
    let Some(thread_id) = s.selected_thread_id.clone() else { return };
    s.is_loading_participants = true;
    cx.notify();
    let task = spawn(s, cx, async move |job, cx| {
        let result = job.call(cx, move |client| async move { api(client).members(&thread_id).await }).await;
        job.apply(cx, |s, _| {
            s.is_loading_participants = false;
            if let Ok(members) = result {
                s.participants = members
                    .into_iter()
                    .map(|member| ThreadParticipant {
                        contact_id: member.id,
                        name: member.name,
                        avatar_url: member.avatar_url.unwrap_or_default(),
                        is_admin: Some(matches!(member.role.as_deref(), Some("admin" | "creator" | "owner"))),
                        is_self: member.is_self,
                        ..Default::default()
                    })
                    .collect();
            }
        })
    });
    remote::live_mut(s).participants = task;
}

pub(crate) fn shared_page(_: &Session, _: SharedCursor, _: &App) -> Task<anyhow::Result<SharedPage>> {
    Task::ready(Ok(SharedPage::default()))
}
