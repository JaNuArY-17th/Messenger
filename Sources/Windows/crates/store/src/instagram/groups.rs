//! Members, group changes, people search and new chats.
use std::time::Duration;

use gpui_kit::*;
use messenger_core::api::instagram::InstagramUser;
use messenger_core::model::*;

use super::inbox::{insert_thread, refresh_inbox};
use super::{api, live, live_mut};
use crate::remote::{self, Job, people, sleep, text};
use crate::{GroupAction, Session};

const DEBOUNCE: Duration = Duration::from_millis(300);

fn results(users: Vec<InstagramUser>) -> Vec<RemoteSearchResult> {
    people(users.into_iter().map(|user| (user.user_id, user.title, user.avatar_url)))
}

/// Waits until typing pauses, then searches people.
async fn search(job: &Job, cx: &mut AsyncApp, query: String) -> Result<Vec<RemoteSearchResult>, String> {
    sleep(cx, DEBOUNCE).await;
    let users = job.call(cx, |client| async move { api(client).search(query.trim()).await }).await;
    users.map(results).map_err(|error| error.to_string())
}

fn is_searchable(query: &str) -> bool {
    query.trim().chars().count() >= 2
}

pub(crate) fn set_search(s: &mut Session, query: String, cx: &mut Context<Session>) {
    s.search_query = query.clone();
    s.is_searching_remote = is_searchable(&query);
    cx.notify();
    if !s.is_searching_remote {
        s.remote_results.clear();
        remote::live_mut(s).search = None;
        return;
    }
    let task = remote::spawn(s, cx, async move |job, cx| {
        let found = search(job, cx, query).await;
        job.apply(cx, |s, _| {
            s.remote_results = found.unwrap_or_default();
            s.is_searching_remote = false;
        })
    });
    s.is_searching_remote = task.is_some();
    remote::live_mut(s).search = task;
}

pub(crate) fn search_new_chat(s: &mut Session, query: String, cx: &mut Context<Session>) {
    s.new_chat_error = None;
    s.is_searching_new_chat = is_searchable(&query);
    cx.notify();
    if !s.is_searching_new_chat {
        s.new_chat_results.clear();
        remote::live_mut(s).new_chat_search = None;
        return;
    }
    let task = remote::spawn(s, cx, async move |job, cx| {
        let found = search(job, cx, query).await;
        job.apply(cx, |s, _| {
            s.is_searching_new_chat = false;
            s.new_chat_error = found.as_ref().err().cloned();
            s.new_chat_results = found.unwrap_or_default();
        })
    });
    s.is_searching_new_chat = task.is_some();
    remote::live_mut(s).new_chat_search = task;
}

pub(crate) fn search_participants(s: &mut Session, query: String, cx: &mut Context<Session>) {
    cx.notify();
    let id = s.selected_thread_id.clone().filter(|id| s.is_group(id) && is_searchable(&query));
    let Some(id) = id else {
        s.participant_results.clear();
        remote::live_mut(s).participant_search = None;
        return;
    };
    let task = remote::spawn(s, cx, async move |job, cx| {
        let found = search(job, cx, query).await;
        job.apply_in(&id, cx, |s, _| s.participant_results = found.unwrap_or_default())
    });
    remote::live_mut(s).participant_search = task;
}

pub(crate) fn load_participants(s: &mut Session, cx: &mut Context<Session>) {
    let Some(id) = s.selected_thread_id.clone().filter(|id| !super::is_new(id)) else { return };
    cx.notify();
    let task = remote::spawn(s, cx, async move |job, cx| {
        let thread = id.clone();
        let members = job.call(cx, |client| async move { api(client).members(&thread).await }).await;
        job.apply_in(&id, cx, |s, _| {
            s.is_loading_participants = false;
            match members {
                Ok(members) => s.participants = members,
                Err(error) => s.participant_error = Some(error.to_string()),
            }
        })
    });
    s.is_loading_participants = task.is_some();
    remote::live_mut(s).participants = task;
}

pub(crate) fn group_action(s: &mut Session, action: GroupAction, cx: &mut Context<Session>) {
    s.participant_error = None;
    cx.notify();
    let Some(id) = s.selected_thread_id.clone().filter(|id| s.is_group(id)) else { return };
    if live(s).is_action_running {
        return;
    }
    live_mut(s).is_action_running = true;
    let (name, target) = match action {
        GroupAction::Add(user) => ("add", user),
        GroupAction::Remove(user) => ("remove", user),
        GroupAction::Rename(title) => ("rename", title),
        GroupAction::SetAdmin(user, true) => ("promote", user),
        GroupAction::SetAdmin(user, false) => ("demote", user),
    };
    remote::run(s, cx, async move |job, cx| {
        let thread = id.clone();
        let result = job.call(cx, move |client| async move { api(client).manage_group(&thread, name, &target).await });
        let result = result.await;
        job.apply(cx, |s, cx| {
            live_mut(s).is_action_running = false;
            if !remote::is_open(s, &id) {
                return;
            }
            match &result {
                Ok(()) => {
                    s.participant_results.clear();
                    load_participants(s, cx);
                }
                Err(error) => s.participant_error = Some(error.to_string()),
            }
        })?;
        result.ok()?;
        refresh_inbox(job, cx).await
    });
}

pub(crate) fn toggle_group_member(s: &mut Session, result: RemoteSearchResult, cx: &mut Context<Session>) {
    let Some(user) = &result.native_user_id else { return };
    let before = s.group_selection.len();
    s.group_selection.retain(|member| member.native_user_id.as_ref() != Some(user));
    if s.group_selection.len() == before {
        s.group_selection.push(result);
    }
    s.new_chat_error = None;
    cx.notify();
}

pub(crate) fn create_group(s: &mut Session, cx: &mut Context<Session>) {
    if s.is_creating_group {
        return;
    }
    cx.notify();
    let users: Vec<UserId> = s.group_selection.iter().filter_map(|member| member.native_user_id.clone()).collect();
    if users.len() < 2 {
        s.new_chat_error = Some(text("Chọn ít nhất hai người.", "Select at least two people."));
        return;
    }
    let names: Vec<_> = s.group_selection.iter().map(|member| member.title.clone()).collect();
    s.new_chat_error = None;
    s.is_creating_group = true;
    remote::run(s, cx, async move |job, cx| {
        let created = job.call(cx, |client| async move { api(client).create_group(&users).await }).await;
        let id = match created {
            Ok(id) => id,
            Err(error) => {
                return job.apply(cx, |s, _| {
                    s.is_creating_group = false;
                    s.new_chat_error = Some(error.to_string());
                });
            }
        };
        refresh_inbox(job, cx).await?;
        job.apply(cx, |s, cx| {
            s.is_creating_group = false;
            s.group_selection.clear();
            s.new_chat_results.clear();
            remote::live_mut(s).group_ids.insert(id.clone());
            // Instagram can list a new group a little later.
            insert_thread(s, Conversation { id: id.clone(), title: names.join(", "), ..Default::default() });
            super::select_thread(s, id, cx);
        })
    });
}

pub(crate) fn open_chat_with(s: &mut Session, result: RemoteSearchResult, cx: &mut Context<Session>) {
    let Some(user) = result.native_user_id.clone() else { return };
    s.new_chat_error = None;
    s.thread_action_error = None;
    cx.notify();
    remote::run(s, cx, async move |job, cx| {
        let id = job.call(cx, |client| async move { api(client).resolve_thread(&user).await }).await;
        job.apply(cx, |s, cx| match id {
            Ok(id) => {
                let thread = Conversation {
                    id: id.clone(),
                    title: result.title,
                    avatar_url: result.avatar_url,
                    ..Default::default()
                };
                insert_thread(s, thread);
                super::select_thread(s, id, cx);
                // Also when that chat was already open, so the new-chat dialog can close.
                cx.emit(crate::SessionEvent::FocusComposer);
            }
            Err(error) => {
                s.new_chat_error = Some(error.to_string());
                s.thread_action_error = Some(error.to_string());
            }
        })
    });
}
