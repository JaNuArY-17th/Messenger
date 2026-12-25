//! Loading messages and read receipts.
use gpui_kit::*;
use messenger_core::api::instagram::InstagramMessagePage;
use messenger_core::l10n::language;
use messenger_core::usecase::reconciler::prepend_with_section_seam;

use super::inbox::{refresh_inbox, refresh_unread_count};
use super::{ReadTarget, api, composer, live, live_mut};
use crate::remote::{self, Job, is_open, merge_newest, set_messages};
use crate::{Session, SharedCursor, SharedPage, ThreadLoadState};

fn next_cursor(page: &InstagramMessagePage, current: Option<&str>) -> Option<String> {
    let next = Some(page.next_cursor.clone()).filter(|next| page.has_more && !next.is_empty());
    next.filter(|next| current != Some(next))
}

fn set_cursor(s: &mut Session, thread_id: &str, cursor: Option<String>) {
    match cursor {
        Some(cursor) => drop(live_mut(s).cursors.insert(thread_id.to_owned(), cursor)),
        None => drop(live_mut(s).cursors.remove(thread_id)),
    }
}

pub(crate) fn select_thread(s: &mut Session, thread_id: String, cx: &mut Context<Session>) {
    composer::stop_typing(s, cx);
    live_mut(s).visible = None;
    remote::open_thread(s, thread_id.clone(), cx);
    if remote::live(s).unsent_threads.contains(&thread_id) {
        return;
    }
    let is_loaded = !s.active_messages().is_empty();
    s.has_more_before = live(s).cursors.contains_key(&thread_id);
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

/// `refresh` asks Instagram and keeps the older pages that are loaded.
pub(super) async fn load_messages(job: &Job, cx: &mut AsyncApp, thread_id: &str, refresh: bool) -> Option<()> {
    if super::is_new(thread_id) {
        return Some(());
    }
    let number = job.apply(cx, |s, _| remote::begin_load(s, thread_id))?;
    let id = thread_id.to_owned();
    let answer = job
        .call(cx, move |client| async move {
            let page = api(client).messages(&id, None, refresh).await?;
            Ok::<_, messenger_core::api::BackendError>((page.to_messages(language()), next_cursor(&page, None)))
        })
        .await;
    job.apply(cx, |s, cx| {
        if !remote::is_latest_load(s, thread_id, number) {
            return;
        }
        match answer {
            Ok((page, cursor)) => {
                let existing = s.messages.get(thread_id).map_or(&[][..], Vec::as_slice);
                let has_history = refresh && existing.iter().any(|message| !message.is_optimistic);
                if !has_history {
                    set_cursor(s, thread_id, cursor);
                }
                let existing = s.messages.get(thread_id).map_or(&[][..], Vec::as_slice);
                let merged = if refresh {
                    merge_newest(existing, page)
                } else {
                    let previews: Vec<_> = existing.iter().filter(|m| m.is_optimistic).cloned().collect();
                    page.into_iter().chain(previews).collect()
                };
                set_messages(s, thread_id, merged);
                if is_open(s, thread_id) {
                    s.load_state = ThreadLoadState::Idle;
                    s.history_needs_retry = false;
                    s.has_more_before = live(s).cursors.contains_key(thread_id);
                    check_read(s, cx);
                }
            }
            Err(_) if is_open(s, thread_id) && s.active_messages().is_empty() => {
                s.load_state = ThreadLoadState::EmptyTimeout;
                s.history_needs_retry = true;
            }
            Err(_) => {}
        }
    })
}

pub(crate) fn load_older(s: &mut Session, cx: &mut Context<Session>) {
    let Some(id) = s.selected_thread_id.clone().filter(|_| !s.is_loading_older) else { return };
    let Some(cursor) = live(s).cursors.get(&id).cloned() else { return };
    s.is_loading_older = true;
    s.history_needs_retry = false;
    cx.notify();
    // Leaving the conversation drops this task, and `open_thread` resets the flags.
    let task = remote::spawn(s, cx, async move |job, cx| {
        let (thread, from) = (id.clone(), cursor.clone());
        let page = job.call(cx, move |client| async move { api(client).messages(&thread, Some(&from), false).await });
        let page = page.await;
        job.apply_in(&id, cx, |s, _| {
            s.is_loading_older = false;
            let Ok(page) = page else { return s.history_needs_retry = true };
            let merged = prepend_with_section_seam(page.to_messages(language()), s.active_messages());
            set_messages(s, &id, merged);
            set_cursor(s, &id, next_cursor(&page, Some(&cursor)));
            s.has_more_before = live(s).cursors.contains_key(&id);
        })
    });
    remote::live_mut(s).older = task;
}

pub(crate) fn shared_page(s: &Session, before: SharedCursor, cx: &App) -> Task<anyhow::Result<SharedPage>> {
    let client = remote::core(s).client.as_ref().zip(s.account_id.clone()).map(|(client, id)| client.scoped(id));
    let Some((client, thread)) = client.zip(s.selected_thread_id.clone()) else {
        return Task::ready(Err(anyhow::anyhow!("no conversation is open")));
    };
    cx.background_spawn(async move {
        let page = api(client).messages(&thread, before.token.as_deref(), false).await?;
        let next = next_cursor(&page, before.token.as_deref());
        Ok(SharedPage::new(page.to_messages(language()), next.is_some(), next, false))
    })
}

pub(crate) fn set_visible_message(s: &mut Session, message_id: Option<String>, cx: &mut Context<Session>) {
    let target = message_id.and_then(|id| {
        let message = remote::find_message(s, &id).filter(|message| !message.is_optimistic)?;
        Some(ReadTarget {
            thread_id: s.selected_thread_id.clone()?,
            message_id: id,
            timestamp: message.timestamp_ms?,
        })
    });
    live_mut(s).visible = target;
    check_read(s, cx);
}

/// Marks the open thread as read while its newest visible message is on screen. A failure is
/// retried on the next inbox refresh.
pub(super) fn check_read(s: &mut Session, cx: &mut Context<Session>) {
    let Some(target) = live(s).visible.clone() else { return };
    let is_unread = s.active_thread().is_some_and(|thread| thread.is_unread);
    if !is_open(s, &target.thread_id)
        || !is_unread
        || super::is_request(s, &target.thread_id)
        || live(s).reads_done.contains(&target)
        || !live_mut(s).reads_running.insert(target.clone())
    {
        return;
    }
    remote::run(s, cx, async move |job, cx| {
        let read = target.clone();
        let result = job
            .call(cx, |client| async move {
                api(client).mark_read(&read.thread_id, &read.message_id, read.timestamp).await
            })
            .await;
        job.apply(cx, |s, cx| {
            live_mut(s).reads_running.remove(&target);
            if result.is_ok() {
                live_mut(s).reads_done.insert(target);
                refresh_unread_count(s, cx);
            }
        })?;
        result.ok()?;
        refresh_inbox(job, cx).await
    });
}
