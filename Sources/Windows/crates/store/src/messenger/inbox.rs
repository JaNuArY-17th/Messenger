//! Thread list: paging, folders, pins and the actions on a row.

use std::collections::HashSet;

use gpui_kit::*;
use messenger_core::api::messenger::{BackendThread, ThreadPage};
use messenger_core::l10n::language;
use messenger_core::model::*;
use messenger_core::transport::BackendError;
use messenger_core::usecase::threads::{new_threads, replace_first_page};

use super::*;
use crate::{Session, SessionEvent, ThreadAction};

pub(super) const PAGE_SIZE: u32 = 50;
/// Most ids the backend accepts in one request.
const PIN_BATCH: usize = 200;

fn pins_key(account: &str, folder: InboxFolder) -> String {
    format!("messenger:{account}:pins:{}", folder.as_str())
}

pub(super) fn blocked_key(account: &str) -> String {
    format!("messenger:{account}:blocked")
}

pub(super) fn load_pins(s: &mut Session) {
    let key = s.account_id.as_deref().map(|account| pins_key(account, s.selected_folder));
    s.pinned_ids = key.map(|key| crate::prefs::load(&key)).unwrap_or_default();
}

fn set_pinned(s: &mut Session, folder: InboxFolder, thread_id: &str, on: bool) {
    let Some(account) = &s.account_id else { return };
    let key = pins_key(account, folder);
    let mut pins: Vec<ThreadId> = crate::prefs::load(&key);
    if !on {
        pins.retain(|id| id != thread_id);
    } else if !pins.iter().any(|id| id == thread_id) {
        pins.push(thread_id.to_owned());
    }
    crate::prefs::save(&key, &pins);
    if s.selected_folder == folder {
        s.pinned_ids = pins;
    }
}

/// Loads the first page and the pinned threads of the open folder.
pub(super) async fn load(job: &Job, cx: &mut AsyncApp) -> Result<(), BackendError> {
    let request = job.apply(cx, |s, _| {
        s.is_loading_threads = s.threads.is_empty();
        let (folder, unread_only, pins) = (s.selected_folder, s.unread_only, s.pinned_ids.clone());
        let live = live_mut(s);
        live.threads_requested += 1;
        (folder, unread_only, pins, live.threads_requested)
    });
    let Some((folder, unread_only, pins, request)) = request else { return Ok(()) };
    let result = job
        .call(cx, move |api| async move {
            let page = api.thread_page(folder, None, unread_only, PAGE_SIZE).await?;
            let mut pinned = Vec::new();
            for batch in pins.chunks(PIN_BATCH) {
                // The page is still useful without them.
                pinned.extend(api.threads(folder, batch).await.unwrap_or_default());
            }
            Ok((page, pinned))
        })
        .await;
    job.apply(cx, |s, cx| {
        let live = live_mut(s);
        let is_latest = live.threads_requested == request;
        let is_newer = live.threads_applied < request;
        if is_latest {
            s.is_loading_threads = false;
        }
        let (page, pinned) = result?;
        if is_newer && s.selected_folder == folder && s.unread_only == unread_only {
            live_mut(s).threads_applied = request;
            let pinned = if unread_only { pinned.into_iter().filter(|row| row.unread).collect() } else { pinned };
            apply_first_page(s, page, pinned, folder, cx);
        }
        Ok(())
    })
    .unwrap_or(Ok(()))
}

/// [`load`] in the background, showing a failure above the list.
pub(super) fn refresh(s: &mut Session, cx: &mut Context<Session>) {
    run_command(s, cx, thread_error, async move |job, cx| load(job, cx).await);
}

fn record_groups(s: &mut Session, rows: &[BackendThread]) {
    let known = rows.iter().filter_map(|row| Some((row.id.clone(), row.is_group?)));
    live_mut(s).is_group.extend(known);
}

fn threads_changed(s: &mut Session, cx: &mut Context<Session>) {
    if s.selected_folder == InboxFolder::Chats && !s.unread_only {
        live_mut(s).inbox = s.threads.clone();
    }
    sync_header(s);
    conversation::mark_visible_read(s, cx);
}

pub(super) fn apply_first_page(
    s: &mut Session,
    page: ThreadPage,
    pinned: Vec<BackendThread>,
    folder: InboxFolder,
    cx: &mut Context<Session>,
) {
    let page_ids: HashSet<ThreadId> = page.threads.iter().map(|row| row.id.clone()).collect();
    let mut rows = page.threads;
    rows.extend(pinned.into_iter().filter(|row| !page_ids.contains(&row.id)));
    record_groups(s, &rows);
    let language = language();
    let rows = rows.iter().map(|row| row.to_conversation(language)).collect();
    let state = live_mut(s);
    let is_refresh = state.loaded_folder.replace(folder) == Some(folder);
    if !(is_refresh && state.has_later_pages) {
        state.has_later_pages = false;
        state.cursor = page.next_cursor;
    }
    s.has_more_threads = state.cursor.is_some() || !state.remote_exhausted;

    let was_empty = s.threads.is_empty();
    let merge = replace_first_page(rows, &s.threads, is_refresh);
    s.threads = merge.threads;
    s.unread_total = usize::try_from(page.unread_count).unwrap_or(0);
    let viewed = s.selected_thread_id.clone().filter(|_| live(s).visible.is_some());
    for thread in merge.unread_notification_candidates {
        if !was_empty && page_ids.contains(&thread.id) && viewed.as_ref() != Some(&thread.id) {
            cx.emit(SessionEvent::Incoming { thread_id: thread.id, title: thread.title, body: thread.snippet });
        }
    }
    threads_changed(s, cx);
}

/// Copies new thread details to the header of the open conversation.
fn sync_header(s: &mut Session) {
    let Some(thread) = s.active_thread().cloned() else { return };
    let is_group = state(s).is_group(&thread.id);
    let Some(header) = &mut s.header else { return };
    header.href = thread.href;
    if !thread.title.is_empty() {
        header.title = thread.title;
    }
    header.avatar_url = thread.avatar_url.or(header.avatar_url.take());
    header.is_group = is_group.or(header.is_group);
    header.is_e2ee = thread.is_e2ee;
    header.custom_emoji = thread.custom_emoji;
    header.custom_emoji_image_url = thread.custom_emoji_image_url;
}

/// Loads the next stored page, or asks Messenger for older conversations when there is none.
pub(crate) fn load_more_threads(s: &mut Session, cx: &mut Context<Session>) {
    if s.is_loading_more_threads || !s.has_more_threads {
        return;
    }
    let (folder, unread_only, cursor) = (s.selected_folder, s.unread_only, live(s).cursor.clone());
    let task = spawn_job(s, cx, async move |job, cx| {
        let result = match cursor {
            Some(cursor) => load_page(&job, folder, unread_only, cursor, cx).await,
            None => fetch_remote(&job, folder, cx).await,
        };
        job.apply(cx, |s, _| {
            s.is_loading_more_threads = false;
            if let Err(error) = result {
                s.thread_action_error = Some(error.to_string());
            }
        });
    });
    s.is_loading_more_threads = task.is_some();
    live_mut(s).more = task;
    cx.notify();
}

async fn load_page(
    job: &Job,
    folder: InboxFolder,
    unread_only: bool,
    cursor: ThreadPageCursor,
    cx: &mut AsyncApp,
) -> Result<(), BackendError> {
    let page = job
        .call(cx, move |api| async move { api.thread_page(folder, Some(&cursor), unread_only, PAGE_SIZE).await })
        .await?;
    job.apply(cx, |s, cx| {
        if s.selected_folder != folder || s.unread_only != unread_only {
            return;
        }
        record_groups(s, &page.threads);
        let added = new_threads(page.conversations(language()), &s.threads);
        s.threads.extend(added);
        s.unread_total = usize::try_from(page.unread_count).unwrap_or(0);
        let live = live_mut(s);
        live.has_later_pages = true;
        live.cursor = page.next_cursor;
        s.has_more_threads = live.cursor.is_some() || !live.remote_exhausted;
        threads_changed(s, cx);
    });
    Ok(())
}

async fn fetch_remote(job: &Job, folder: InboxFolder, cx: &mut AsyncApp) -> Result<(), BackendError> {
    let result = job.call(cx, |api| async move { api.fetch_more_remote_threads().await }).await?;
    let is_current = job.apply(cx, |s, _| {
        let live = live_mut(s);
        live.remote_exhausted = !result.has_more;
        // New rows can be anywhere below the first page, so page through again from there.
        live.has_later_pages &= result.threads_fetched == 0;
        s.has_more_threads = result.has_more;
        s.selected_folder == folder
    });
    if is_current == Some(true) && result.threads_fetched > 0 { load(job, cx).await } else { Ok(()) }
}

pub(crate) fn switch_folder(s: &mut Session, folder: InboxFolder, cx: &mut Context<Session>) {
    s.selected_folder = folder;
    s.threads.clear();
    s.is_loading_threads = state(s).client.is_some();
    s.has_more_threads = false;
    s.is_loading_more_threads = false;
    let live = live_mut(s);
    live.more = None;
    live.loaded_folder = None;
    live.cursor = None;
    live.has_later_pages = false;
    load_pins(s);
    refresh(s, cx);
}

/// The filter itself is applied to the loaded threads; see `Session::visible_threads`.
pub(crate) fn set_unread_only(s: &mut Session, on: bool, cx: &mut Context<Session>) {
    if s.unread_only != on {
        s.unread_only = on;
        s.threads.clear();
        s.is_loading_threads = state(s).client.is_some();
        s.has_more_threads = false;
        s.is_loading_more_threads = false;
        let live = live_mut(s);
        live.more = None;
        live.loaded_folder = None;
        live.cursor = None;
        live.has_later_pages = false;
        refresh(s, cx);
    }
}

pub(crate) fn thread_action(s: &mut Session, action: ThreadAction, thread_id: String, cx: &mut Context<Session>) {
    let folder = s.selected_folder;
    if let ThreadAction::Pin(on) = action {
        s.thread_action_error = None;
        set_pinned(s, folder, &thread_id, on);
        cx.notify();
        return;
    }
    run_command(s, cx, thread_error, async move |job, cx| {
        let id = thread_id.clone();
        match action {
            ThreadAction::Pin(_) => return Ok(()),
            ThreadAction::MarkRead => {
                let is_marked = job
                    .call(cx, move |api| async move {
                        if api.mark_thread_read(&id).await? {
                            return Ok(true);
                        }
                        // Nothing is stored yet, so there is no message to mark.
                        api.load_older_messages(&id, None).await?;
                        api.mark_thread_read(&id).await
                    })
                    .await?;
                if !is_marked {
                    job.apply(cx, |s, _| {
                        s.thread_action_error = Some(text(
                            "Chưa có tin nhắn để đánh dấu đã đọc.",
                            "No messages are available to mark as read.",
                        ));
                    });
                    return Ok(());
                }
            }
            ThreadAction::Mute(on) => job.call(cx, move |api| async move { api.set_muted(&id, on).await }).await?,
            ThreadAction::Archive => job.call(cx, move |api| async move { api.archive_thread(&id).await }).await?,
            ThreadAction::Delete => job.call(cx, move |api| async move { api.delete_thread(&id).await }).await?,
            ThreadAction::Block(on) => job.call(cx, move |api| async move { api.set_blocked(&id, on).await }).await?,
            ThreadAction::OpenProfile => {
                let peer = job.call(cx, move |api| async move { api.direct_peer(&id).await }).await?;
                // The id becomes part of a URL.
                if peer.bytes().all(|byte| byte.is_ascii_digit()) {
                    job.apply(cx, |_, cx| cx.open_url(&format!("https://www.facebook.com/profile.php?id={peer}")));
                }
                return Ok(());
            }
        }
        job.apply(cx, |s, cx| action_done(s, action, &thread_id, folder, cx));
        // The action succeeded, so a failed reload is not its error.
        load(job, cx).await.ok();
        Ok(())
    });
}

/// Shows the result of an action before the list has been reloaded.
fn action_done(
    s: &mut Session,
    action: ThreadAction,
    thread_id: &str,
    folder: InboxFolder,
    cx: &mut Context<Session>,
) {
    match action {
        ThreadAction::Archive | ThreadAction::Delete => {
            set_pinned(s, folder, thread_id, false);
            if s.selected_folder == folder {
                s.threads.retain(|thread| thread.id != thread_id);
            }
            if action == ThreadAction::Delete {
                s.messages.remove(thread_id);
                if s.selected_thread_id.as_deref() == Some(thread_id) {
                    conversation::close(s, cx);
                }
            }
        }
        ThreadAction::Block(on) => {
            if on {
                s.blocked_ids.insert(thread_id.to_owned());
            } else {
                s.blocked_ids.remove(thread_id);
            }
            if let Some(account) = &s.account_id {
                crate::prefs::save(&blocked_key(account), &s.blocked_ids);
            }
        }
        ThreadAction::MarkRead => set_read(s, thread_id),
        ThreadAction::Mute(on) => {
            if let Some(thread) = s.threads.iter_mut().find(|thread| thread.id == thread_id) {
                thread.is_muted = on;
            }
        }
        ThreadAction::Pin(_) | ThreadAction::OpenProfile => {}
    }
    threads_changed(s, cx);
}

pub(super) fn set_read(s: &mut Session, thread_id: &str) {
    if let Some(thread) = s.threads.iter_mut().find(|thread| thread.id == thread_id && thread.is_unread) {
        thread.is_unread = false;
        thread.unread_count = 0;
        s.unread_total = s.unread_total.saturating_sub(1);
    }
}

pub(crate) fn accept_request(s: &mut Session, thread_id: String, cx: &mut Context<Session>) {
    run_command(s, cx, thread_error, async move |job, cx| {
        job.call(cx, move |api| async move { api.accept_message_request(&thread_id).await }).await?;
        load(job, cx).await.ok();
        Ok(())
    });
}
