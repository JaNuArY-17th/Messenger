//! Searches on Messenger's servers and opening their results.

use std::time::Duration;

use gpui_kit::*;
use messenger_core::api::messenger::UserSearchResult;
use messenger_core::model::*;

use super::*;
use crate::Session;

const SEARCH_DELAY: Duration = Duration::from_millis(280);
const MIN_QUERY: usize = 2;

/// The query to send, or `None` when it is too short.
fn remote_query(query: &str) -> Option<String> {
    let query = query.trim();
    (query.chars().count() >= MIN_QUERY).then(|| query.to_owned())
}

fn people(rows: Vec<UserSearchResult>) -> Vec<RemoteSearchResult> {
    let result = |(index, row): (usize, UserSearchResult)| RemoteSearchResult {
        index,
        title: row.title,
        avatar_url: row.avatar_url,
        native_user_id: Some(row.user_id),
        native_thread_id: None,
    };
    rows.into_iter().enumerate().map(result).collect()
}

/// Filters the loaded threads at once and searches Messenger after a pause in typing.
pub(crate) fn set_search(s: &mut Session, query: String, cx: &mut Context<Session>) {
    let remote = remote_query(&query);
    s.search_query = query;
    s.remote_results.clear();
    // Dropping the previous task also drops its late results.
    let task = remote.and_then(|query| {
        spawn_job(s, cx, async move |job, cx| {
            sleep(cx, SEARCH_DELAY).await;
            let rows = job.call(cx, move |api| async move { api.search_threads(&query).await }).await;
            job.apply(cx, |s, _| {
                s.is_searching_remote = false;
                let result = |(index, row): (usize, ForwardTarget)| RemoteSearchResult {
                    index,
                    title: row.title,
                    avatar_url: row.avatar_url,
                    native_thread_id: Some(row.thread_id),
                    native_user_id: None,
                };
                s.remote_results = rows.unwrap_or_default().into_iter().enumerate().map(result).collect();
            });
        })
    });
    s.is_searching_remote = task.is_some();
    live_mut(s).search = task;
    cx.notify();
}

/// Searches people to add to the open group.
pub(crate) fn search_participants(s: &mut Session, query: String, cx: &mut Context<Session>) {
    let is_group = s.selected_thread_id.as_deref().is_some_and(|id| s.is_group(id));
    let task = remote_query(&query).filter(|_| is_group).and_then(|query| {
        spawn_job(s, cx, async move |job, cx| {
            sleep(cx, SEARCH_DELAY).await;
            let rows = job.call(cx, move |api| async move { api.search_users(&query).await }).await;
            job.apply(cx, |s, _| s.participant_results = people(rows.unwrap_or_default()));
        })
    });
    if task.is_none() {
        s.participant_results.clear();
    }
    live_mut(s).participant_search = task;
    cx.notify();
}

pub(crate) fn search_new_chat(s: &mut Session, query: String, cx: &mut Context<Session>) {
    s.new_chat_error = state(s).client.is_none().then(not_connected);
    let task = remote_query(&query).and_then(|query| {
        spawn_job(s, cx, async move |job, cx| {
            sleep(cx, SEARCH_DELAY).await;
            let rows = job.call(cx, move |api| async move { api.search_users(&query).await }).await;
            job.apply(cx, |s, _| {
                s.is_searching_new_chat = false;
                match rows {
                    Ok(rows) => s.new_chat_results = people(rows),
                    Err(error) => {
                        s.new_chat_results.clear();
                        s.new_chat_error = Some(error.to_string());
                    }
                }
            });
        })
    });
    if task.is_none() {
        s.new_chat_results.clear();
    }
    s.is_searching_new_chat = task.is_some();
    live_mut(s).new_chat_search = task;
    cx.notify();
}

pub(crate) fn open_chat_with(s: &mut Session, result: RemoteSearchResult, cx: &mut Context<Session>) {
    if let Some(thread_id) = result.native_thread_id {
        set_search(s, String::new(), cx);
        select_thread(s, thread_id, cx);
        return;
    }
    let Some(user_id) = result.native_user_id else {
        s.new_chat_error = Some(text(
            "Không thể mở kết quả này vì thiếu ID người dùng.",
            "This recipient cannot be opened without a native user ID.",
        ));
        cx.notify();
        return;
    };
    run_command(s, cx, |s| &mut s.new_chat_error, async move |job, cx| {
        let thread_id = job.call(cx, move |api| async move { api.open_chat(&user_id).await }).await?;
        // The new chat is usually in the list then, with its title and avatar.
        inbox::load(job, cx).await.ok();
        job.apply(cx, |s, cx| {
            s.new_chat_results.clear();
            select_thread(s, thread_id, cx);
        });
        Ok(())
    });
}
