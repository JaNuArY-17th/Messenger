//! Open conversation, message history, sending and message actions for WhatsApp.
use std::time::Duration;

use gpui_kit::*;
use messenger_core::api::whatsapp::{WhatsAppPollRequest, WhatsAppSendRequest};
use messenger_core::l10n::language;
use messenger_core::model::*;
use messenger_core::usecase::reconciler::prepend_with_section_seam;

use super::{api, live, live_mut, same_whatsapp_id};
use crate::remote::{self, Job, merge_newest, set_messages, sleep, take_draft, text};
use crate::{Session, SharedCursor, SharedPage, ThreadLoadState};

fn self_ids_for(s: &Session) -> Vec<String> {
    let mut ids = live(s).self_ids.clone();
    if let Some(acct) = s.account_id.as_ref()
        && !acct.is_empty()
        && !ids.iter().any(|id| id == acct)
    {
        ids.push(acct.clone());
    }
    ids
}

fn enrich_reply_previews(messages: &mut [Message], existing: &[Message]) {
    let lookup: std::collections::HashMap<String, (String, String)> = existing
        .iter()
        .chain(messages.iter())
        .map(|m| (m.id.clone(), (m.sender_name.clone(), m.reply_quote_snippet().to_owned())))
        .collect();
    for msg in messages.iter_mut() {
        if let Some(reply) = msg.reply_to.as_mut()
            && let Some(target_id) = reply.target_id.as_deref()
            && let Some((name, snippet)) = lookup.get(target_id)
        {
            if reply.sender_name.is_empty() {
                reply.sender_name = name.clone();
            }
            if reply.snippet.is_empty() {
                reply.snippet = snippet.clone();
            }
        }
    }
}

pub(super) fn stop_typing(s: &mut Session, cx: &mut Context<Session>) {
    let l = live_mut(s);
    l.typing = None;
    let was_sent = std::mem::replace(&mut l.typing_sent, false);
    if let Some(id) = l.typing_thread.take()
        && was_sent
    {
        remote::run(s, cx, async move |job, cx| {
            job.call(cx, move |client| async move { api(client).typing(&id, false, Some("text")).await.ok() }).await
        });
    }
}

pub(crate) fn select_thread(s: &mut Session, thread_id: String, cx: &mut Context<Session>) {
    if s.selected_thread_id.as_deref() == Some(thread_id.as_str()) {
        return;
    }
    stop_typing(s, cx);
    remote::open_thread(s, thread_id.clone(), cx);
    if s.is_group(&thread_id) {
        load_participants(s, cx);
    }
    let is_loaded = !s.active_messages().is_empty();
    if !is_loaded {
        s.load_state = ThreadLoadState::Loading;
    }
    s.has_more_before = !live(s).exhausted.contains(&thread_id);
    load(s, thread_id, is_loaded, cx);
}

fn load(s: &mut Session, thread_id: String, refresh: bool, cx: &mut Context<Session>) {
    let task = remote::spawn(s, cx, async move |job, cx| load_messages(job, cx, &thread_id, refresh).await);
    remote::live_mut(s).load = task;
}

pub(super) async fn load_messages(job: &Job, cx: &mut AsyncApp, thread_id: &str, refresh: bool) -> Option<()> {
    let number = job.apply(cx, |s, _| remote::begin_load(s, thread_id))?;
    let id = thread_id.to_owned();
    let result = job
        .call(cx, move |client| async move { api(client).messages(&id, Some(40), None, None, None).await })
        .await;
    job.apply(cx, |s, _| {
        let is_current = remote::is_latest_load(s, thread_id, number);
        let is_empty = s.messages.get(thread_id).is_none_or(Vec::is_empty);
        if remote::is_open(s, thread_id) && is_current {
            s.load_state = ThreadLoadState::Idle;
        }
        match result {
            Ok(page) => {
                let has_cursor = live(s).before_cursors.contains_key(thread_id);
                if !page.has_more && (!refresh || !has_cursor) {
                    live_mut(s).exhausted.insert(thread_id.to_owned());
                }
                if refresh && page.messages.is_empty() && !is_empty || !is_current {
                    return;
                }
                if (!refresh || !has_cursor)
                    && let Some(oldest) = page.messages.first()
                {
                    live_mut(s).before_cursors.insert(thread_id.to_owned(), (oldest.id.clone(), oldest.timestamp));
                }
                let self_ids = self_ids_for(s);
                let self_refs: Vec<&str> = self_ids.iter().map(String::as_str).collect();
                let mut fresh = page.to_messages_for(language(), &self_refs);
                let existing = s.messages.get(thread_id).map_or(&[][..], Vec::as_slice);
                enrich_reply_previews(&mut fresh, existing);
                let merged = if refresh { merge_newest(existing, fresh) } else { fresh };
                set_messages(s, thread_id, merged);
                if remote::is_open(s, thread_id) {
                    if !refresh || !has_cursor {
                        s.has_more_before = page.has_more;
                    }
                    s.history_needs_retry = false;
                }
            }
            Err(error) => {
                if remote::is_open(s, thread_id) && is_current {
                    s.history_needs_retry = true;
                    s.send_error = Some(error.to_string());
                }
            }
        }
    })
}

pub(crate) fn load_older(s: &mut Session, cx: &mut Context<Session>) {
    if s.is_loading_older || !s.has_more_before {
        return;
    }
    let Some(thread_id) = s.selected_thread_id.clone() else { return };
    let Some((before_id, _before_ts)) = live(s).before_cursors.get(&thread_id).cloned() else {
        s.has_more_before = false;
        return;
    };
    s.is_loading_older = true;
    cx.notify();
    let task = remote::spawn(s, cx, async move |job, cx| {
        let id = thread_id.clone();
        let before_id_param = before_id.clone();
        // Pass `None` for `before_ts` so Go uses `(timestamp < ? OR (timestamp = ? AND msg_id < ?))`.
        let result = job
            .call(cx, move |client| async move {
                api(client).messages(&id, Some(40), Some(&before_id_param), None, None).await
            })
            .await;
        job.apply(cx, |s, _| {
            s.is_loading_older = false;
            match result {
                Ok(page) => {
                    if !page.has_more {
                        live_mut(s).exhausted.insert(thread_id.clone());
                    }
                    if let Some(oldest) = page.messages.first() {
                        live_mut(s)
                            .before_cursors
                            .insert(thread_id.clone(), (oldest.id.clone(), oldest.timestamp));
                    }
                    let self_ids = self_ids_for(s);
                    let self_refs: Vec<&str> = self_ids.iter().map(String::as_str).collect();
                    let older = page.to_messages_for(language(), &self_refs);
                    let existing = s.messages.get(&thread_id).cloned().unwrap_or_default();
                    let mut combined = prepend_with_section_seam(older, &existing);
                    enrich_reply_previews(&mut combined, &[]);
                    set_messages(s, &thread_id, combined);
                    if remote::is_open(s, &thread_id) {
                        s.has_more_before = page.has_more;
                        s.history_needs_retry = false;
                    }
                }
                Err(error) => {
                    if remote::is_open(s, &thread_id) {
                        s.history_needs_retry = true;
                        s.send_error = Some(error.to_string());
                    }
                }
            }
        })
    });
    remote::live_mut(s).older = task;
}

pub(crate) fn retry_load(s: &mut Session, cx: &mut Context<Session>) {
    let Some(id) = s.selected_thread_id.clone() else { return };
    s.history_needs_retry = false;
    if s.active_messages().is_empty() {
        s.load_state = ThreadLoadState::Loading;
    }
    cx.notify();
    load(s, id, false, cx);
}

pub(crate) fn set_visible_message(s: &mut Session, message_id: Option<String>, cx: &mut Context<Session>) {
    let Some(message_id) = message_id else { return };
    let Some(thread_id) = s.selected_thread_id.clone() else { return };
    if live(s).reads_running.contains(&thread_id) {
        return;
    }
    live_mut(s).reads_running.insert(thread_id.clone());
    remote::run(s, cx, async move |job, cx| {
        let id = thread_id.clone();
        let ids = vec![message_id];
        let _ = job
            .call(cx, move |client| async move { api(client).mark_read(&id, Some(&ids), None).await })
            .await;
        job.apply(cx, |s, _| {
            live_mut(s).reads_running.remove(&thread_id);
        })
    });
}

pub(crate) fn set_draft(s: &mut Session, value: String, mentions: Vec<MessageMention>, cx: &mut Context<Session>) {
    s.draft = value;
    s.draft_mentions = mentions;
    cx.notify();
    if s.draft.trim().is_empty() || s.editing.is_some() {
        stop_typing(s, cx);
        return;
    }
    let Some(thread_id) = s.selected_thread_id.clone() else { return };
    if live(s).typing_sent && live(s).typing_thread.as_deref() == Some(thread_id.as_str()) {
        // Refresh the idle stop timer without spamming another typing=true POST.
        let task = remote::spawn(s, cx, async move |job, cx| {
            sleep(cx, Duration::from_secs(4)).await;
            job.apply(cx, |s, cx| stop_typing(s, cx))
        });
        live_mut(s).typing = task;
        return;
    }
    let task = remote::spawn(s, cx, async move |job, cx| {
        sleep(cx, Duration::from_millis(350)).await;
        job.apply_in(&thread_id, cx, |s, _| {
            let l = live_mut(s);
            l.typing_thread = Some(thread_id.clone());
            l.typing_sent = true;
        })?;
        let id = thread_id.clone();
        let _ = job.call(cx, move |client| async move { api(client).typing(&id, true, Some("text")).await }).await;
        sleep(cx, Duration::from_secs(4)).await;
        job.apply(cx, |s, cx| stop_typing(s, cx))
    });
    live_mut(s).typing = task;
}

pub(crate) fn send(s: &mut Session, cx: &mut Context<Session>) {
    let text = s.draft.trim().to_owned();
    if text.is_empty() {
        return;
    }
    let Some(thread_id) = s.selected_thread_id.clone() else { return };
    stop_typing(s, cx);
    s.send_error = None;
    let draft = take_draft(s, cx);
    if let Some(editing) = s.editing.take() {
        let editing_backup = editing.clone();
        cx.notify();
        remote::run(s, cx, async move |job, cx| {
            let id = thread_id.clone();
            let result = job
                .call(cx, move |client| async move { api(client).edit_message(&id, &editing.id, &text).await })
                .await;
            match result {
                Ok(_) => load_messages(job, cx, &thread_id, true).await,
                Err(error) => job.apply(cx, |s, cx| {
                    s.send_error = Some(error.to_string());
                    let restore_editing =
                        remote::is_open(s, &thread_id) && s.editing.is_none() && s.draft.trim().is_empty();
                    remote::restore_draft(s, &thread_id, draft, cx);
                    if restore_editing {
                        s.editing = Some(editing_backup);
                    }
                }),
            }
        });
        return;
    }
    let replying_backup = s.replying_to.take();
    let reply_to_id = replying_backup.as_ref().map(|m| m.id.clone());
    let mentions: Option<Vec<String>> = (!draft.1.is_empty())
        .then(|| draft.1.iter().map(|m| m.user_id.clone()).collect());
    s.send_revision = s.send_revision.wrapping_add(1);
    cx.notify();
    let request = WhatsAppSendRequest {
        text: Some(text),
        reply_to_id,
        mentions,
        ..Default::default()
    };
    remote::run(s, cx, async move |job, cx| {
        let id = thread_id.clone();
        let result = job
            .call(cx, move |client| async move { api(client).send(&id, &request).await })
            .await;
        match result {
            Ok(_) => load_messages(job, cx, &thread_id, true).await,
            Err(error) => job.apply(cx, |s, cx| {
                s.send_error = Some(error.to_string());
                if remote::is_open(s, &thread_id) && s.replying_to.is_none() && s.editing.is_none() {
                    s.replying_to = replying_backup;
                }
                remote::restore_draft(s, &thread_id, draft, cx);
            }),
        }
    });
}

pub(crate) fn start_reply(s: &mut Session, message_id: String, cx: &mut Context<Session>) {
    if let Some(message) = remote::find_message(s, &message_id) {
        s.editing = None;
        s.replying_to = Some(message);
        cx.emit(crate::SessionEvent::FocusComposer);
        cx.notify();
    }
}

pub(crate) fn start_edit(s: &mut Session, message_id: String, cx: &mut Context<Session>) {
    if let Some(message) = remote::find_message(s, &message_id) {
        remote::begin_edit(s, message, cx);
        cx.notify();
    }
}

pub(crate) fn react(s: &mut Session, message_id: String, emoji: String, cx: &mut Context<Session>) {
    let Some(thread_id) = s.selected_thread_id.clone() else { return };
    s.send_error = None;
    remote::run(s, cx, async move |job, cx| {
        let id = thread_id.clone();
        let result = job
            .call(cx, move |client| async move { api(client).react(&id, &message_id, &emoji).await })
            .await;
        if let Err(error) = result {
            job.apply(cx, |s, _| s.send_error = Some(error.to_string()));
        }
        load_messages(job, cx, &thread_id, true).await
    });
}

pub(crate) fn unsend(s: &mut Session, message_id: String, cx: &mut Context<Session>) {
    let Some(thread_id) = s.selected_thread_id.clone() else { return };
    s.send_error = None;
    remote::run(s, cx, async move |job, cx| {
        let id = thread_id.clone();
        let result = job
            .call(cx, move |client| async move { api(client).delete_message(&id, &message_id, true).await })
            .await;
        if let Err(error) = result {
            job.apply(cx, |s, _| s.send_error = Some(error.to_string()));
        }
        load_messages(job, cx, &thread_id, true).await
    });
}

pub(crate) fn vote(s: &mut Session, message_id: String, option_id: i64, cx: &mut Context<Session>) {
    let Some(thread_id) = s.selected_thread_id.clone() else { return };
    let Some(selected_option) = s
        .active_messages()
        .iter()
        .find(|m| m.id == message_id)
        .and_then(|m| m.poll.as_ref())
        .and_then(|p| p.options.iter().find(|o| o.option_id == option_id))
        .map(|o| o.text.clone())
    else {
        s.send_error = Some(text(
            "Không tìm thấy lựa chọn bình chọn.",
            "Could not find the selected poll option.",
        ));
        cx.notify();
        return;
    };
    s.send_error = None;
    remote::run(s, cx, async move |job, cx| {
        let id = thread_id.clone();
        let result = job
            .call(cx, move |client| async move { api(client).vote_poll(&id, &message_id, &[selected_option]).await })
            .await;
        if let Err(error) = result {
            job.apply(cx, |s, _| s.send_error = Some(error.to_string()));
        }
        load_messages(job, cx, &thread_id, true).await
    });
}

pub(crate) fn create_poll(s: &mut Session, question: String, options: Vec<String>, cx: &mut Context<Session>) {
    let Some(thread_id) = s.selected_thread_id.clone() else { return };
    s.send_error = None;
    let request = WhatsAppPollRequest { question, options, selectable_count: 1 };
    remote::run(s, cx, async move |job, cx| {
        let id = thread_id.clone();
        let result = job
            .call(cx, move |client| async move { api(client).create_poll(&id, &request).await })
            .await;
        if let Err(error) = result {
            job.apply(cx, |s, _| s.send_error = Some(error.to_string()));
        }
        load_messages(job, cx, &thread_id, true).await
    });
}

pub(crate) fn load_participants(s: &mut Session, cx: &mut Context<Session>) {
    let Some(thread_id) = s.selected_thread_id.clone() else { return };
    s.is_loading_participants = true;
    s.participant_error = None;
    cx.notify();
    let task = remote::spawn(s, cx, async move |job, cx| {
        let id = thread_id.clone();
        let result = job.call(cx, move |client| async move { api(client).members(&id).await }).await;
        job.apply_in(&thread_id, cx, |s, _| {
            s.is_loading_participants = false;
            match result {
                Ok(members) => {
                    let self_ids = self_ids_for(s);
                    s.participants = members
                        .into_iter()
                        .map(|member| {
                            let is_self = self_ids.iter().any(|me| {
                                same_whatsapp_id(&member.id, me)
                                    || member.lid.as_deref().is_some_and(|lid| same_whatsapp_id(lid, me))
                            });
                            ThreadParticipant {
                                contact_id: member.id,
                                name: member.display_name,
                                avatar_url: member.avatar_url.unwrap_or_default(),
                                is_admin: Some(member.is_admin || member.is_super_admin),
                                is_self,
                                ..Default::default()
                            }
                        })
                        .collect();
                }
                Err(error) => s.participant_error = Some(error.to_string()),
            }
        })
    });
    remote::live_mut(s).participants = task;
}

pub(crate) fn shared_page(_: &Session, _: SharedCursor, _: &App) -> Task<anyhow::Result<SharedPage>> {
    Task::ready(Ok(SharedPage::default()))
}
