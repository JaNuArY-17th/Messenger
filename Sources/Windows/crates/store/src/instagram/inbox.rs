//! Folders, paging and the actions on inbox rows.
use std::collections::{HashMap, HashSet};

use gpui_kit::*;
use messenger_core::api::BackendError;
use messenger_core::api::instagram::{InstagramInboxPage, InstagramThread};
use messenger_core::l10n::language;
use messenger_core::model::*;

use super::conversation::{check_read, load_messages};
use super::{Chats, Paging, api, close_if_open, live, live_mut, unsupported_text};
use crate::remote::{self, Job, is_open, set_threads, sync_header, text};
use crate::{ConnectionState, Session, ThreadAction};

fn conversations(threads: &[InstagramThread]) -> Vec<Conversation> {
    threads.iter().map(|thread| thread.to_conversation(language())).collect()
}

fn next_cursor(page: &InstagramInboxPage, current: Option<&str>) -> Option<String> {
    let next = Some(page.next_cursor.clone()).filter(|next| page.has_more && !next.is_empty());
    next.filter(|next| current != Some(next))
}

/// Remembers what the rows say about groups and blocked people.
fn learn(s: &mut Session, threads: &[InstagramThread]) {
    let groups = threads.iter().filter(|thread| thread.is_group).map(|thread| thread.id.clone());
    remote::live_mut(s).group_ids.extend(groups);
    for thread in threads {
        match thread.blocked {
            Some(true) => drop(s.blocked_ids.insert(thread.id.clone())),
            Some(false) => drop(s.blocked_ids.remove(&thread.id)),
            None => {}
        }
    }
}

fn pinned(threads: &[InstagramThread]) -> impl Iterator<Item = ThreadId> {
    threads.iter().filter(|thread| thread.pinned).map(|thread| thread.id.clone())
}

fn set_paging(s: &mut Session, paging: Paging) {
    s.has_more_threads = paging.cursor.is_some();
    live_mut(s).paging = paging;
}

/// Copies the open Chats folder to where the unified inbox finds it while another one is open.
fn remember_chats(s: &mut Session) {
    let chats = Chats { threads: s.threads.clone(), paging: live(s).paging.clone() };
    live_mut(s).chats = chats;
}

pub(super) async fn refresh_inbox(job: &Job, cx: &mut AsyncApp) -> Option<()> {
    let (folder, request) = job.apply(cx, |s, cx| {
        refresh_unread_count(s, cx);
        s.is_loading_threads = s.threads.is_empty();
        live_mut(s).inbox_requests += 1;
        (s.selected_folder, live(s).inbox_requests)
    })?;
    let is_current = move |s: &Session| s.selected_folder == folder && live(s).inbox_requests == request;
    let requests = folder == InboxFolder::Requests;
    if requests && let Ok(page) = job.call(cx, |client| async move { api(client).inbox(None, false).await }).await {
        job.apply(cx, |s, _| {
            if is_current(s) {
                refresh_chats_in_background(s, &page);
            }
        })?;
    }
    let page = job.call(cx, move |client| async move { api(client).inbox(None, requests).await }).await;
    job.apply(cx, |s, cx| {
        if !is_current(s) {
            return;
        }
        s.is_loading_threads = false;
        match page {
            Ok(page) => show_first_page(s, &page, cx),
            Err(error) => {
                s.connection = ConnectionState::Offline;
                if requests {
                    s.thread_action_error = Some(error.to_string());
                }
            }
        }
    })
}

fn refresh_chats_in_background(s: &mut Session, page: &InstagramInboxPage) {
    learn(s, &page.threads);
    s.pinned_ids = pinned(&page.threads).collect();
    let chats = &mut live_mut(s).chats;
    let mut threads = conversations(&page.threads);
    if chats.paging.has_later_pages {
        let fresh: HashSet<_> = threads.iter().map(|thread| thread.id.clone()).collect();
        threads.extend(chats.threads.drain(..).filter(|thread| !fresh.contains(&thread.id)));
    } else {
        chats.paging.cursor = next_cursor(page, None);
    }
    chats.threads = threads;
}

fn show_first_page(s: &mut Session, page: &InstagramInboxPage, cx: &mut Context<Session>) {
    learn(s, &page.threads);
    let is_listed = |id: &ThreadId| page.threads.iter().any(|thread| thread.id == *id);
    let keeps_later_pages = live(s).paging.has_later_pages;
    let mut threads = conversations(&page.threads);
    let unsent = &remote::live(s).unsent_threads;
    threads.extend(
        s.threads.iter().filter(|t| !is_listed(&t.id) && (keeps_later_pages || unsent.contains(&t.id))).cloned(),
    );
    let is_chats = s.selected_folder == InboxFolder::Chats;
    if is_chats {
        let mut pins: Vec<_> = pinned(&page.threads).collect();
        if keeps_later_pages {
            pins.extend(s.pinned_ids.drain(..).filter(|id| !is_listed(id)));
        }
        s.pinned_ids = pins;
        set_threads(s, threads, cx);
    } else {
        // Message requests are not announced.
        s.threads = threads;
        sync_header(s);
    }
    if !keeps_later_pages {
        set_paging(s, Paging { cursor: next_cursor(page, None), has_later_pages: false });
    }
    if is_chats {
        remember_chats(s);
    }
    s.connection = ConnectionState::Online;
    check_read(s, cx);
}

/// Lists sends whose result is unknown, including first messages to people without a thread.
pub(super) async fn refresh_outbox(job: &Job, cx: &mut AsyncApp) -> Option<()> {
    let Ok(items) = job.call(cx, |client| async move { api(client).uncertain_sends().await }).await else {
        return Some(());
    };
    job.apply(cx, |s, _| {
        for item in items.iter().filter(|item| super::is_new(&item.thread_id)) {
            if !s.threads.iter().any(|thread| thread.id == item.thread_id) {
                remote::live_mut(s).unsent_threads.insert(item.thread_id.clone());
                s.threads.push(Conversation {
                    id: item.thread_id.clone(),
                    title: text("Đoạn chat Instagram chưa xác nhận", "Unconfirmed Instagram chat"),
                    snippet: item.body.clone(),
                    ..Default::default()
                });
            }
        }
        s.uncertain_sends = items;
    })
}

pub(super) fn refresh_unread_count(s: &mut Session, cx: &mut Context<Session>) {
    if live(s).unread_count.is_some() {
        return;
    }
    let task = remote::spawn(s, cx, async |job, cx| {
        let count = job.call(cx, |client| async move { api(client).unread_count().await }).await;
        job.apply(cx, |s, _| {
            if let Ok(count) = count {
                s.unread_total = usize::try_from(count).unwrap_or(0);
            }
            live_mut(s).unread_count = None;
        })
    });
    live_mut(s).unread_count = task;
}

pub(crate) fn load_more_threads(s: &mut Session, cx: &mut Context<Session>) {
    let Some(cursor) = live(s).paging.cursor.clone().filter(|_| !s.is_loading_more_threads) else { return };
    s.is_loading_more_threads = true;
    cx.notify();
    let folder = s.selected_folder;
    remote::run(s, cx, async move |job, cx| {
        let from = cursor.clone();
        let requests = folder == InboxFolder::Requests;
        let page = job.call(cx, move |client| async move { api(client).inbox(Some(&from), requests).await }).await;
        job.apply(cx, |s, _| {
            s.is_loading_more_threads = false;
            if s.selected_folder != folder {
                return;
            }
            let page = match page {
                Ok(page) => page,
                Err(error) => return s.thread_action_error = Some(error.to_string()),
            };
            learn(s, &page.threads);
            let added = messenger_core::usecase::threads::new_threads(conversations(&page.threads), &s.threads);
            s.threads.extend(added);
            set_paging(s, Paging { cursor: next_cursor(&page, Some(&cursor)), has_later_pages: true });
            if folder == InboxFolder::Chats {
                let new_pins: Vec<_> = pinned(&page.threads).filter(|id| !s.pinned_ids.contains(id)).collect();
                s.pinned_ids.extend(new_pins);
                remember_chats(s);
            }
        })
    });
}

pub(crate) fn switch_folder(s: &mut Session, folder: InboxFolder, cx: &mut Context<Session>) {
    if !matches!(folder, InboxFolder::Chats | InboxFolder::Requests) || s.selected_folder == folder {
        return;
    }
    if let Some(id) = s.selected_thread_id.clone() {
        close_if_open(s, &id, cx);
    }
    if s.selected_folder == InboxFolder::Chats {
        remember_chats(s);
    }
    s.selected_folder = folder;
    if folder == InboxFolder::Chats {
        s.threads = live(s).chats.threads.clone();
        set_paging(s, live(s).chats.paging.clone());
    } else {
        s.threads.clear();
        set_paging(s, Paging::default());
    }
    s.is_loading_more_threads = false;
    s.thread_action_error = None;
    cx.notify();
    remote::run(s, cx, async |job, cx| refresh_inbox(job, cx).await);
}

pub(crate) fn force_sync(s: &mut Session, cx: &mut Context<Session>) {
    remote::run(s, cx, async |job, cx| {
        refresh_inbox(job, cx).await?;
        let id = job.apply(cx, |s, _| s.selected_thread_id.clone())??;
        load_messages(job, cx, &id, true).await
    });
}

pub(crate) fn set_unread_only(s: &mut Session, on: bool, cx: &mut Context<Session>) {
    s.unread_only = on;
    cx.notify();
    if on {
        load_unread(s, cx);
    }
}

/// Loads every page of the Chats folder, because unread threads can be on any of them.
pub(crate) fn load_unread(s: &mut Session, cx: &mut Context<Session>) {
    if live(s).unread_scan.is_some() {
        return;
    }
    let started_at = live(s).inbox_requests;
    let task = remote::spawn(s, cx, async move |job, cx| {
        let scan = job
            .call(cx, |client| async move {
                let api = api(client);
                let (mut all, mut cursor, mut seen) = (Vec::new(), None::<String>, HashSet::new());
                loop {
                    let page = api.inbox(cursor.as_deref(), false).await?;
                    let next = next_cursor(&page, None);
                    all.extend(page.threads);
                    match next {
                        // A repeated cursor means that the list is not complete.
                        Some(next) if !seen.insert(next.clone()) => return Ok(None),
                        Some(next) => cursor = Some(next),
                        None => return Ok::<_, BackendError>(Some(all)),
                    }
                }
            })
            .await;
        job.apply(cx, |s, _| {
            live_mut(s).unread_scan = None;
            if let Ok(Some(all)) = scan {
                show_scan(s, &all, started_at);
            }
        })
    });
    live_mut(s).unread_scan = task;
}

fn show_scan(s: &mut Session, all: &[InstagramThread], started_at: u64) {
    learn(s, all);
    let is_chats = s.selected_folder == InboxFolder::Chats;
    let refreshed_since = live(s).inbox_requests != started_at;
    let shown = if is_chats { &s.threads } else { &live(s).chats.threads };
    let newer: HashMap<&str, &Conversation> = shown.iter().map(|thread| (thread.id.as_str(), thread)).collect();
    let mut seen = HashSet::new();
    let mut merged: Vec<Conversation> = Vec::new();
    for row in conversations(all) {
        if !seen.insert(row.id.clone()) {
            continue;
        }
        let at = |thread: &Conversation| thread.last_activity_timestamp_ms.unwrap_or(0);
        let kept = newer.get(row.id.as_str()).filter(|shown| {
            at(shown) > at(&row) || at(shown) == at(&row) && refreshed_since
        });
        merged.push(kept.map_or(row, |shown| (*shown).clone()));
    }
    let unsent = &remote::live(s).unsent_threads;
    merged.extend(shown.iter().filter(|t| unsent.contains(&t.id) && !seen.contains(&t.id)).cloned());
    let paging = Paging { cursor: None, has_later_pages: true };
    if is_chats {
        s.threads = merged;
        set_paging(s, paging);
        remember_chats(s);
    } else {
        live_mut(s).chats = Chats { threads: merged, paging };
    }
}

pub(crate) fn accept_request(s: &mut Session, thread_id: String, cx: &mut Context<Session>) {
    if live(s).is_action_running || !super::is_request(s, &thread_id) {
        return;
    }
    s.thread_action_error = None;
    live_mut(s).is_action_running = true;
    cx.notify();
    remote::run(s, cx, async move |job, cx| {
        let id = thread_id.clone();
        let result = job.call(cx, |client| async move { api(client).accept_message_request(&id).await }).await;
        job.apply(cx, |s, cx| {
            live_mut(s).is_action_running = false;
            match &result {
                Ok(()) => close_if_open(s, &thread_id, cx),
                Err(error) => s.thread_action_error = Some(error.to_string()),
            }
        })?;
        result.ok()?;
        refresh_inbox(job, cx).await
    });
}

pub(crate) fn thread_action(s: &mut Session, action: ThreadAction, thread_id: String, cx: &mut Context<Session>) {
    s.thread_action_error = None;
    cx.notify();
    if action == ThreadAction::Archive {
        s.thread_action_error = Some(unsupported_text());
        return;
    }
    let newest = s.messages.get(&thread_id).and_then(|m| m.iter().rfind(|m| !m.is_optimistic));
    let newest = newest.map(|message| (message.id.clone(), message.timestamp_ms.unwrap_or(0)));
    remote::run(s, cx, async move |job, cx| {
        let id = thread_id.clone();
        let result = job
            .call(cx, move |client| async move {
                let api = api(client);
                match action {
                    ThreadAction::MarkRead => {
                        let newest = match newest {
                            Some(newest) => Some(newest),
                            None => {
                                let page = api.messages(&id, None, false).await?;
                                page.messages.first().map(|message| (message.id.clone(), message.timestamp))
                            }
                        };
                        if let Some((message, timestamp)) = newest {
                            api.mark_read(&id, &message, timestamp).await?;
                        }
                    }
                    ThreadAction::Mute(on) => api.set_muted(&id, on).await?,
                    ThreadAction::Pin(on) => api.set_pinned(&id, on).await?,
                    ThreadAction::Delete => api.delete_thread(&id).await?,
                    ThreadAction::Block(on) => api.set_blocked(&id, on).await?,
                    ThreadAction::OpenProfile => return api.profile_url(&id).await.map(Some),
                    ThreadAction::Archive => {}
                }
                Ok::<_, BackendError>(None)
            })
            .await;
        job.apply(cx, |s, cx| match result {
            Ok(Some(url)) => {
                if is_profile(&url) {
                    cx.open_url(&url);
                }
            }
            Ok(None) => match action {
                ThreadAction::Delete => {
                    close_if_open(s, &thread_id, cx);
                    s.threads.retain(|thread| thread.id != thread_id);
                    s.messages.remove(&thread_id);
                    live_mut(s).chats.threads.retain(|thread| thread.id != thread_id);
                }
                ThreadAction::Block(true) => drop(s.blocked_ids.insert(thread_id.clone())),
                ThreadAction::Block(false) => drop(s.blocked_ids.remove(&thread_id)),
                ThreadAction::Mute(on) => {
                    if let Some(thread) = s.threads.iter_mut().find(|thread| thread.id == thread_id) {
                        thread.is_muted = on;
                    }
                    if let Some(thread) = live_mut(s).chats.threads.iter_mut().find(|thread| thread.id == thread_id) {
                        thread.is_muted = on;
                    }
                }
                _ => {}
            },
            Err(error) => s.thread_action_error = Some(error.to_string()),
        })?;
        if action == ThreadAction::OpenProfile {
            return None;
        }
        refresh_inbox(job, cx).await
    });
}

fn is_profile(url: &str) -> bool {
    messenger_core::usecase::media_url::https_host(url) == Some(("www.instagram.com".into(), None))
}

/// Adds a chat to the top of the open list, for one that the inbox does not have yet.
pub(super) fn insert_thread(s: &mut Session, thread: Conversation) {
    if !s.threads.iter().any(|existing| existing.id == thread.id) {
        if super::is_new(&thread.id) {
            remote::live_mut(s).unsent_threads.insert(thread.id.clone());
        }
        s.threads.insert(0, thread);
    }
}

/// Removes a chat that only existed until its first message was sent.
pub(super) fn remove_unsent(s: &mut Session, thread_id: &str) {
    remote::live_mut(s).unsent_threads.remove(thread_id);
    s.threads.retain(|thread| thread.id != thread_id);
    debug_assert!(!is_open(s, thread_id) || super::is_new(thread_id));
}

#[cfg(test)]
mod tests {
    // Not the `test` macro that `gpui_kit::*` brings in.
    use core::prelude::v1::test;

    use super::*;

    #[test]
    fn profiles_open_on_instagram_only() {
        assert!(is_profile("https://www.instagram.com/ada/"));
        for url in ["http://www.instagram.com/a", "https://www.instagram.com.evil.test/", "https://instagram.com:8/"] {
            assert!(!is_profile(url), "{url}");
        }
    }

    #[test]
    fn paging_stops_at_a_repeated_cursor() {
        let page = |next: &str, has_more| InstagramInboxPage { next_cursor: next.into(), has_more, threads: vec![] };
        assert_eq!(next_cursor(&page("b", true), Some("a")).as_deref(), Some("b"));
        assert_eq!(next_cursor(&page("a", true), Some("a")), None);
        assert_eq!(next_cursor(&page("b", false), None), None);
        assert_eq!(next_cursor(&page("", true), None), None);
    }
}
