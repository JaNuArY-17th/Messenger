//! Members, nicknames, people search and new chats.
use std::time::Duration;

use gpui_kit::*;
use messenger_core::model::*;

use super::session::{is_user_id, refresh_inbox};
use super::{api, live, live_mut, unsupported_text};
use crate::Session;
use crate::remote::{self, Job, people, sleep};

fn is_searchable(query: &str) -> bool {
    query.trim().chars().count() >= 2
}

/// Waits until typing pauses, then searches people.
async fn search(job: &Job, cx: &mut AsyncApp, query: String) -> Result<Vec<RemoteSearchResult>, String> {
    sleep(cx, Duration::from_millis(300)).await;
    let users = job.call(cx, |client| async move { api(client).search(query.trim()).await }).await;
    let users = users.map_err(|error| error.to_string())?;
    Ok(people(users.into_iter().map(|user| (user.user_id, user.title, user.avatar_url))))
}

pub(crate) fn set_search(s: &mut Session, query: String, cx: &mut Context<Session>) {
    s.search_query = query.clone();
    cx.notify();
    if !is_searchable(&query) {
        s.is_searching_remote = false;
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
    cx.notify();
    if !is_searchable(&query) {
        s.is_searching_new_chat = false;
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

pub(crate) fn open_chat_with(s: &mut Session, result: RemoteSearchResult, cx: &mut Context<Session>) {
    let Some(user) = result.native_user_id.filter(|user| is_user_id(user)) else { return };
    let id = format!("u-{user}");
    if !s.threads.iter().any(|thread| thread.id == id) {
        remote::live_mut(s).unsent_threads.insert(id.clone());
        s.threads.insert(
            0,
            Conversation {
                id: id.clone(),
                title: result.title,
                avatar_url: result.avatar_url,
                ..Default::default()
            },
        );
    }
    super::select_thread(s, id, cx);
}

pub(crate) fn load_participants(s: &mut Session, cx: &mut Context<Session>) {
    let Some(id) = s.selected_thread_id.clone().filter(|_| !s.is_loading_participants) else { return };
    cx.notify();
    if !s.is_group(&id) {
        s.participants.clear();
        return;
    }
    let task = remote::spawn(s, cx, async move |job, cx| {
        let thread = id.clone();
        let members = job.call(cx, |client| async move { api(client).members(&thread).await }).await;
        job.apply_in(&id, cx, |s, _| {
            s.is_loading_participants = false;
            match members {
                Ok(members) => {
                    s.participant_error = None;
                    s.participants = members;
                }
                Err(error) => {
                    s.participants.clear();
                    s.participant_error = Some(error.to_string());
                }
            }
        })
    });
    s.is_loading_participants = task.is_some();
    remote::live_mut(s).participants = task;
}

/// Changes the user's own name for a group member. An empty nickname removes it.
pub(crate) fn set_nickname(s: &mut Session, contact_id: String, nickname: String, cx: &mut Context<Session>) {
    s.participant_error = None;
    cx.notify();
    let can_edit = |person: &ThreadParticipant| {
        person.contact_id == contact_id && person.can_edit_nickname == Some(true)
    };
    let id = s.selected_thread_id.clone().filter(|_| s.participants.iter().any(can_edit));
    let Some(id) = id else {
        s.participant_error = Some(unsupported_text());
        return;
    };
    if live(s).is_nickname_saving {
        return;
    }
    live_mut(s).is_nickname_saving = true;
    remote::run(s, cx, async move |job, cx| {
        let (thread, alias) = (id.clone(), nickname.trim().to_owned());
        let result =
            job.call(cx, |client| async move { api(client).set_alias(&thread, &contact_id, &alias).await }).await;
        job.apply(cx, |s, cx| {
            live_mut(s).is_nickname_saving = false;
            if !remote::is_open(s, &id) {
                return;
            }
            match &result {
                Ok(()) => {
                    // Replaces a load that started before the change.
                    s.is_loading_participants = false;
                    load_participants(s, cx);
                }
                Err(error) => s.participant_error = Some(error.to_string()),
            }
        })?;
        result.ok()?;
        refresh_inbox(job, cx).await?;
        super::conversation::load_messages(job, cx, &id, true).await
    });
}
