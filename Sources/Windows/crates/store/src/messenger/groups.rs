//! Members, nicknames, group changes, polls and the thread emoji.

use std::collections::HashMap;
use std::time::Duration;

use gpui_kit::*;
use messenger_core::model::*;
use messenger_core::transport::BackendError;
use messenger_core::usecase::nicknames::apply_nicknames;

use super::conversation::{load_latest, select_thread, set_messages};
use super::*;
use crate::{GroupAction, Session};

const NICKNAME_INTERVAL: Duration = Duration::from_secs(60);

fn participant_error(s: &mut Session) -> &mut Option<String> {
    &mut s.participant_error
}

/// Loads the member list. A failure keeps the list that is shown.
pub(crate) fn load_participants(s: &mut Session, cx: &mut Context<Session>) {
    let Some(thread_id) = s.selected_thread_id.clone() else { return };
    let is_group = s.is_group(&thread_id);
    let task = spawn_job(s, cx, async move |job, cx| {
        if is_group {
            let id = thread_id.clone();
            if let Ok(members) = job.call(cx, move |api| async move { api.participants(&id).await }).await {
                job.apply_in(&thread_id, cx, |s, _| s.participants = members);
            }
        }
        load_nicknames(&job, &thread_id, false, cx).await.ok();
        job.apply_in(&thread_id, cx, |s, _| s.is_loading_participants = false);
    });
    s.is_loading_participants = task.is_some();
    live_mut(s).participants = task;
    cx.notify();
}

/// Keeps nicknames of the open conversation current; they are not part of the sync events.
pub(super) fn watch_nicknames(s: &mut Session, cx: &mut Context<Session>) {
    let Some(thread_id) = s.selected_thread_id.clone() else { return };
    let task = spawn_job(s, cx, async move |job, cx| {
        loop {
            load_nicknames(&job, &thread_id, true, cx).await.ok();
            sleep(cx, NICKNAME_INTERVAL).await;
        }
    });
    live_mut(s).nicknames = task;
}

/// Shows the saved nicknames, after asking Messenger for changes when `refresh` is set.
async fn load_nicknames(job: &Job, thread_id: &str, refresh: bool, cx: &mut AsyncApp) -> Result<(), BackendError> {
    let id = thread_id.to_owned();
    let result = job
        .call(cx, move |api| async move {
            let saved = api.thread_nicknames(&id).await?;
            if refresh && saved.supported && api.refresh_thread_nicknames(&id).await? {
                return api.thread_nicknames(&id).await;
            }
            Ok(saved)
        })
        .await?;
    job.apply_in(thread_id, cx, |s, _| show_nicknames(s, thread_id, result.participants));
    Ok(())
}

pub(super) fn show_nicknames(s: &mut Session, thread_id: &str, mut participants: Vec<ThreadParticipant>) {
    if participants.is_empty() {
        return;
    }
    let mut messages = s.active_messages().to_vec();
    apply_nicknames(&participants, &mut messages);
    if messages != s.active_messages() {
        set_messages(s, thread_id, messages);
    }
    // Only the member list knows who is an admin.
    let roles: HashMap<_, _> = s.participants.iter().map(|member| (member.contact_id.clone(), member.is_admin)).collect();
    for member in &mut participants {
        member.is_admin = roles.get(&member.contact_id).copied().flatten().or(member.is_admin);
    }
    s.participants = participants;
}

pub(crate) fn set_nickname(s: &mut Session, contact_id: String, nickname: String, cx: &mut Context<Session>) {
    let Some(thread_id) = s.selected_thread_id.clone() else { return };
    run_command(s, cx, participant_error, async move |job, cx| {
        let id = thread_id.clone();
        job.call(cx, move |api| async move { api.set_thread_nickname(&id, &contact_id, &nickname).await }).await?;
        load_nicknames(job, &thread_id, false, cx).await.ok();
        Ok(())
    });
}

/// Runs one change of the open conversation at a time.
fn run_exclusive(
    s: &mut Session,
    cx: &mut Context<Session>,
    slot: ErrorSlot,
    f: impl AsyncFnOnce(&Job, &mut AsyncApp) -> Result<(), BackendError> + 'static,
) {
    if live(s).is_action_running {
        return;
    }
    live_mut(s).is_action_running = state(s).client.is_some();
    run_command(s, cx, slot, async move |job, cx| {
        let result = f(job, cx).await;
        job.apply(cx, |s, _| live_mut(s).is_action_running = false);
        result
    });
}

pub(crate) fn group_action(s: &mut Session, action: GroupAction, cx: &mut Context<Session>) {
    s.participant_error = None;
    let Some(thread_id) = s.selected_thread_id.clone() else { return };
    let contact = match &action {
        GroupAction::Rename(_) => Some(0),
        GroupAction::Add(id) | GroupAction::Remove(id) | GroupAction::SetAdmin(id, _) => id.parse::<i64>().ok(),
    };
    let Some(contact) = contact.filter(|_| s.is_group(&thread_id)) else {
        s.participant_error = Some(text("Không thể thay đổi nhóm này.", "This group cannot be changed."));
        cx.notify();
        return;
    };
    run_exclusive(s, cx, participant_error, async move |job, cx| {
        let (id, request) = (thread_id.clone(), action.clone());
        if matches!(&action, GroupAction::Rename(name) if name.trim().is_empty()) {
            return Ok(());
        }
        job.call(cx, move |api| async move {
            match request {
                GroupAction::Add(_) => api.add_participants(&id, &[contact]).await,
                GroupAction::Remove(_) => api.remove_participant(&id, contact).await,
                GroupAction::Rename(name) => api.rename_thread(&id, name.trim()).await,
                GroupAction::SetAdmin(_, on) => api.set_participant_admin(&id, contact, on).await,
            }
        })
        .await?;
        // Sync events bring the confirmed state later.
        job.apply_in(&thread_id, cx, |s, cx| match &action {
            GroupAction::Add(_) => {
                s.participant_results.clear();
                load_participants(s, cx);
            }
            GroupAction::Remove(contact) => s.participants.retain(|member| member.contact_id != *contact),
            GroupAction::SetAdmin(contact, on) => {
                if let Some(member) = s.participants.iter_mut().find(|member| member.contact_id == *contact) {
                    member.is_admin = Some(*on);
                }
            }
            GroupAction::Rename(_) => {}
        });
        if matches!(action, GroupAction::Rename(_)) {
            inbox::load(job, cx).await.ok();
        }
        Ok(())
    });
}

/// Messenger allows polls in groups only.
pub(crate) fn create_poll(s: &mut Session, question: String, options: Vec<String>, cx: &mut Context<Session>) {
    let Some(thread_id) = s.selected_thread_id.clone().filter(|id| s.is_group(id)) else { return };
    let question = question.trim().to_owned();
    let options: Vec<_> = options.iter().map(|option| option.trim().to_owned()).collect();
    if question.is_empty() || options.len() < 2 || options.iter().any(String::is_empty) {
        return;
    }
    run_exclusive(s, cx, send_error, async move |job, cx| {
        let id = thread_id.clone();
        job.call(cx, move |api| async move { api.create_poll(&id, &question, &options).await }).await?;
        // The poll arrives as a message.
        load_latest(job, &thread_id, cx).await.ok();
        Ok(())
    });
}

pub(crate) fn set_thread_emoji(s: &mut Session, emoji: String, cx: &mut Context<Session>) {
    let Some(thread_id) = s.selected_thread_id.clone() else { return };
    run_command(s, cx, thread_error, async move |job, cx| {
        let (id, sent) = (thread_id.clone(), emoji.clone());
        job.call(cx, move |api| async move { api.set_thread_emoji(&id, &sent).await }).await?;
        job.apply_in(&thread_id, cx, |s, _| {
            if let Some(header) = &mut s.header {
                header.custom_emoji = Some(emoji);
                header.custom_emoji_image_url = None;
            }
        });
        inbox::load(job, cx).await.ok();
        load_latest(job, &thread_id, cx).await.ok();
        Ok(())
    });
}

pub(crate) fn toggle_group_member(s: &mut Session, result: RemoteSearchResult, cx: &mut Context<Session>) {
    let position = s.group_selection.iter().position(|member| member.native_user_id == result.native_user_id);
    match position {
        Some(index) => drop(s.group_selection.remove(index)),
        None => s.group_selection.push(result),
    }
    cx.notify();
}

pub(crate) fn create_group(s: &mut Session, cx: &mut Context<Session>) {
    if s.is_creating_group {
        return;
    }
    let ids = s.group_selection.iter().map(|member| member.native_user_id.as_ref()?.parse().ok());
    let ids: Option<Vec<i64>> = ids.collect();
    let Some(ids) = ids.filter(|ids| !ids.is_empty()) else {
        s.new_chat_error = Some(text(
            "Một hoặc nhiều người đã chọn không có ID người dùng.",
            "One or more selected people have no native user ID.",
        ));
        cx.notify();
        return;
    };
    s.is_creating_group = state(s).client.is_some();
    run_command(s, cx, |s| &mut s.new_chat_error, async move |job, cx| {
        let result = job.call(cx, move |api| async move { api.create_group(&ids).await }).await;
        if result.is_ok() {
            inbox::load(job, cx).await.ok();
        }
        job.apply(cx, |s, cx| {
            s.is_creating_group = false;
            result.map(|thread_id| {
                s.group_selection.clear();
                s.new_chat_results.clear();
                live_mut(s).is_group.insert(thread_id.clone(), true);
                select_thread(s, thread_id, cx);
            })
        })
        .unwrap_or(Ok(()))
    });
}
