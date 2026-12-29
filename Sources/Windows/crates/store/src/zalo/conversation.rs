//! Loading and sending messages, read receipts and sends with an unknown result.
use gpui_kit::*;
use messenger_core::api::zalo::{ZaloPage, ZaloSend};
use messenger_core::l10n::language;
use messenger_core::model::*;
use messenger_core::usecase::media_url::accepts_zalo_cdn;
use messenger_core::usecase::reconciler::prepend_with_section_seam;

use super::session::{refresh_inbox, refresh_outbox};
use super::{api, live, live_mut, uncertain_text};
use crate::driver::Driver;
use crate::remote::{self, Job, has_uncertain_send, is_open, merge_newest, set_messages, take_draft};
use crate::{Session, SessionEvent, SharedCursor, SharedPage, ThreadLoadState};

/// Remembers the preview of every photo and video, for when the full-size file is gone.
fn register_fallbacks(s: &Session, messages: &[Message]) {
    let Driver::Zalo(state) = &s.driver else { return };
    let mut fallbacks = state.fallbacks.lock().unwrap_or_else(|error| error.into_inner());
    for attachment in messages.iter().flat_map(|message| &message.attachments) {
        if let Some(preview) = &attachment.preview_url
            && *preview != attachment.url
            && accepts_zalo_cdn(preview)
            && accepts_zalo_cdn(&attachment.url)
        {
            fallbacks.insert(attachment.url.clone(), preview.clone());
        }
    }
}

pub(super) fn clear_fallbacks(s: &Session) {
    if let Driver::Zalo(state) = &s.driver {
        state.fallbacks.lock().unwrap_or_else(|error| error.into_inner()).clear();
    }
}

fn has_more_remote(s: &Session, thread_id: &str, page: &ZaloPage) -> bool {
    page.has_more_remote.unwrap_or(!live(s).exhausted.contains(thread_id))
}

pub(crate) fn select_thread(s: &mut Session, thread_id: String, cx: &mut Context<Session>) {
    remote::open_thread(s, thread_id.clone(), cx);
    if s.is_group(&thread_id) {
        super::load_participants(s, cx);
    }
    let is_loaded = !s.active_messages().is_empty();
    if !is_loaded {
        s.load_state = ThreadLoadState::Loading;
    }
    load(s, thread_id, is_loaded, cx);
}

fn load(s: &mut Session, thread_id: String, refresh: bool, cx: &mut Context<Session>) {
    let task = remote::spawn(s, cx, async move |job, cx| load_messages(job, cx, &thread_id, refresh).await);
    remote::live_mut(s).load = task;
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

/// `refresh` reads only the local database and keeps the older pages that are loaded.
pub(super) async fn load_messages(job: &Job, cx: &mut AsyncApp, thread_id: &str, refresh: bool) -> Option<()> {
    let number = job.apply(cx, |s, _| remote::begin_load(s, thread_id))?;
    let id = thread_id.to_owned();
    let page = job.call(cx, move |client| async move { api(client).messages(&id, None, !refresh).await }).await;
    job.apply(cx, |s, _| {
        let is_current = remote::is_latest_load(s, thread_id, number);
        let is_empty = s.messages.get(thread_id).is_none_or(Vec::is_empty);
        match page {
            Ok(page) => {
                if page.history_state.as_deref() == Some("exhausted") {
                    live_mut(s).exhausted.insert(thread_id.to_owned());
                }
                // An empty refresh says nothing new, but it must not hide a slower first load.
                if refresh && page.messages.is_empty() && !is_empty || !is_current {
                    return;
                }
                let fresh = page.to_messages(language());
                register_fallbacks(s, &fresh);
                let count = fresh.len();
                let existing = s.messages.get(thread_id).map_or(&[][..], Vec::as_slice);
                let merged = if refresh { merge_newest(existing, fresh) } else { fresh };
                let has_older_loaded = merged.len() > count;
                set_messages(s, thread_id, merged);
                if is_open(s, thread_id) {
                    s.load_state = ThreadLoadState::Idle;
                    s.history_needs_retry = false;
                    s.has_more_before = page.has_more || has_older_loaded || has_more_remote(s, thread_id, &page);
                }
            }
            Err(_) if is_current && is_empty && is_open(s, thread_id) => {
                s.load_state = ThreadLoadState::EmptyTimeout;
                s.history_needs_retry = true;
            }
            Err(_) => {}
        }
    })
}

pub(crate) fn load_older(s: &mut Session, cx: &mut Context<Session>) {
    let Some(id) = s.selected_thread_id.clone().filter(|_| !s.is_loading_older) else { return };
    let first = s.active_messages().first();
    let Some((before, first)) = first.and_then(|first| Some((first.timestamp_ms?, first.id.clone()))) else { return };
    s.is_loading_older = true;
    s.history_needs_retry = false;
    cx.notify();
    // Leaving the conversation drops this task, and `open_thread` resets the flags.
    let task = remote::spawn(s, cx, async move |job, cx| {
        let thread = id.clone();
        let page = job
            .call(cx, |client| async move { api(client).messages(&thread, Some((before, &first)), true).await })
            .await;
        job.apply_in(&id, cx, |s, _| {
            s.is_loading_older = false;
            let page = page.ok().filter(|page| !is_unavailable(page));
            let Some(page) = page else { return s.history_needs_retry = true };
            if page.history_state.as_deref() == Some("exhausted") {
                live_mut(s).exhausted.insert(id.clone());
            }
            let older = page.to_messages(language());
            if !older.is_empty() {
                register_fallbacks(s, &older);
                let merged = prepend_with_section_seam(older, s.active_messages());
                set_messages(s, &id, merged);
            }
            s.has_more_before = page.has_more || has_more_remote(s, &id, &page);
        })
    });
    remote::live_mut(s).older = task;
}

/// Zalo could not be asked for older messages, so an empty page does not mean the beginning.
fn is_unavailable(page: &ZaloPage) -> bool {
    page.messages.is_empty() && page.history_state.as_deref() == Some("unavailable")
}

pub(crate) fn shared_page(s: &Session, before: SharedCursor, cx: &App) -> Task<anyhow::Result<SharedPage>> {
    let client = remote::core(s).client.as_ref().zip(s.account_id.clone()).map(|(client, id)| client.scoped(id));
    let Some((client, thread)) = client.zip(s.selected_thread_id.clone()) else {
        return Task::ready(Err(anyhow::anyhow!("no conversation is open")));
    };
    cx.background_spawn(async move {
        let cursor = before.timestamp.zip(before.id.as_deref());
        let page = api(client).messages(&thread, cursor, true).await?;
        anyhow::ensure!(!is_unavailable(&page), "older messages are unavailable");
        let more = page.has_more
            || page.has_more_remote.unwrap_or(page.history_state.as_deref() != Some("exhausted"));
        // An empty page has no message to continue from.
        let more = more && !page.messages.is_empty();
        Ok(SharedPage::new(page.to_messages(language()), more, None, false))
    })
}

pub(crate) fn set_visible_message(s: &mut Session, message_id: Option<String>, cx: &mut Context<Session>) {
    let is_unread = s.active_thread().is_some_and(|thread| thread.is_unread);
    let Some(id) = s.selected_thread_id.clone().filter(|_| message_id.is_some() && is_unread) else { return };
    if !live_mut(s).reads_running.insert(id.clone()) {
        return;
    }
    remote::run(s, cx, async move |job, cx| {
        let thread = id.clone();
        job.call(cx, |client| async move { api(client).mark_read(&thread).await.ok() }).await;
        let refreshed = refresh_inbox(job, cx).await;
        job.apply(cx, |s, _| live_mut(s).reads_running.remove(&id))?;
        refreshed
    });
}

// ---------------------------------------------------------------------------------------------
// Composer

pub(crate) fn set_draft(s: &mut Session, value: String, mentions: Vec<MessageMention>, cx: &mut Context<Session>) {
    s.draft = value;
    s.draft_mentions = mentions;
    cx.notify();
}

/// Zalo can only quote plain text.
pub(crate) fn start_reply(s: &mut Session, message_id: String, cx: &mut Context<Session>) {
    let message = remote::find_message(s, &message_id);
    if let Some(message) = message.filter(|message| !message.text.is_empty() && message.attachments.is_empty()) {
        s.replying_to = Some(message);
        cx.emit(SessionEvent::FocusComposer);
        cx.notify();
    }
}

pub(crate) fn send(s: &mut Session, cx: &mut Context<Session>) {
    let Some(id) = s.selected_thread_id.clone().filter(|_| !s.draft.trim().is_empty()) else { return };
    cx.notify();
    if has_uncertain_send(s, &id) {
        s.send_error = Some(uncertain_text());
        return;
    }
    let (raw_body, mentions) = take_draft(s, cx);
    let body = trim_trailing_empty_lines(&raw_body);
    let message = ZaloSend {
        request_id: uuid::Uuid::new_v4().to_string(),
        body,
        reply_to: s.replying_to.take().map(|message| message.id),
        mentions,
    };
    s.send_error = None;
    remote::run(s, cx, async move |job, cx| {
        let thread = id.clone();
        let result = job.call(cx, |client| async move { api(client).send(&thread, &message).await }).await;
        if !result.is_ok_and(|result| result.state == "sent") {
            job.apply(cx, |s, _| s.send_error = Some(uncertain_text()))?;
            return refresh_outbox(job, cx).await;
        }
        job.apply(cx, |s, _| {
            remote::live_mut(s).unsent_threads.remove(&id);
            s.send_revision += 1;
        })?;
        load_messages(job, cx, &id, true).await?;
        refresh_inbox(job, cx).await
    });
}

pub(crate) fn resolve_uncertain(s: &mut Session, request_id: String, delivered: bool, cx: &mut Context<Session>) {
    let Some(item) = s.uncertain_sends.iter().find(|item| item.client_request_id == request_id).cloned() else {
        return;
    };
    s.send_error = None;
    cx.notify();
    remote::run(s, cx, async move |job, cx| {
        let id = item.client_request_id.clone();
        let result = job.call(cx, move |client| async move { api(client).resolve_send(&id, delivered).await }).await;
        job.apply(cx, |s, cx| match result {
            Ok(()) => {
                s.uncertain_sends.retain(|send| send.client_request_id != item.client_request_id);
                if !delivered {
                    remote::restore_draft(s, &item.thread_id, (item.body, Vec::new()), cx);
                }
            }
            Err(error) => s.send_error = Some(error.to_string()),
        })
    });
}
