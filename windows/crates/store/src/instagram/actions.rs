//! Reactions, edits and replies.
use gpui_kit::*;
use messenger_core::api::instagram::InstagramAction;
use messenger_core::model::*;
use messenger_core::usecase::reactions::{has_own_reaction, normalize_emoji};

use super::{api, session::reload};
use crate::remote::{self, begin_edit, find_message, text};
use crate::{Session, SessionEvent};

enum Change {
    React(String),
    Unreact(String),
    Unsend,
}

/// Changes a message, then reloads the conversation.
fn change_message(s: &mut Session, message_id: String, change: Change, cx: &mut Context<Session>) {
    let Some(id) = s.selected_thread_id.clone() else { return };
    s.send_error = None;
    remote::run(s, cx, async move |job, cx| {
        let thread = id.clone();
        let result = job
            .call(cx, move |client| async move {
                let action = match &change {
                    Change::React(emoji) => InstagramAction::React(emoji),
                    Change::Unreact(emoji) => InstagramAction::Unreact(emoji),
                    Change::Unsend => InstagramAction::Unsend,
                };
                api(client).message_action(&thread, &message_id, action).await
            })
            .await;
        if let Err(error) = result {
            return job.apply_in(&id, cx, |s, _| s.send_error = Some(error.to_string()));
        }
        reload(job, cx, &id).await
    });
}

pub(crate) fn react(s: &mut Session, message_id: String, emoji: String, cx: &mut Context<Session>) {
    let Some(message) = find_message(s, &message_id).filter(|message| !message.is_optimistic) else { return };
    let change = if has_own_reaction(&message, &emoji, s.account_id.as_deref()) {
        // Remove it with the exact emoji Instagram stored.
        let wanted = normalize_emoji(&emoji);
        let stored = message.reactions.into_iter().find(|r| normalize_emoji(&r.emoji) == wanted);
        Change::Unreact(stored.map_or(emoji, |reaction| reaction.emoji))
    } else {
        Change::React(emoji)
    };
    change_message(s, message_id, change, cx);
}

pub(crate) fn unsend(s: &mut Session, message_id: String, cx: &mut Context<Session>) {
    if find_message(s, &message_id).is_some_and(|message| message.is_outgoing && !message.is_optimistic) {
        change_message(s, message_id, Change::Unsend, cx);
    }
}

pub(crate) fn start_reply(s: &mut Session, message_id: String, cx: &mut Context<Session>) {
    let Some(message) = find_message(s, &message_id).filter(|message| !message.is_optimistic) else { return };
    remote::cancel_compose_context(s, cx);
    s.replying_to = Some(message);
    cx.emit(SessionEvent::FocusComposer);
}

pub(crate) fn start_edit(s: &mut Session, message_id: String, cx: &mut Context<Session>) {
    let message = find_message(s, &message_id);
    if let Some(message) = message.filter(|m| m.is_outgoing && !m.is_optimistic && !m.text.is_empty()) {
        remote::cancel_compose_context(s, cx);
        begin_edit(s, message, cx);
    }
}

/// Instagram sends the reactions with the message, so there is nothing to load.
pub(crate) fn load_reaction_details(s: &mut Session, message_id: String, cx: &mut Context<Session>) {
    let reactions = find_message(s, &message_id).map(|message| message.reactions).unwrap_or_default();
    s.reaction_details = reactions.iter().flat_map(|reaction| details(s, reaction)).collect();
    s.is_loading_reactions = false;
    cx.notify();
}

fn details(s: &Session, reaction: &MessageReaction) -> Vec<MessageReactionDetail> {
    let describe = |actor: &UserId| {
        let is_self = s.account_id.as_ref() == Some(actor);
        let known = s.participants.iter().find(|person| person.contact_id == *actor);
        let sender = s.active_messages().iter().rfind(|message| message.sender_id.as_ref() == Some(actor));
        let name = match (is_self, known, sender) {
            (true, ..) => text("Bạn", "You"),
            (_, Some(person), _) => person.display_name().to_owned(),
            (_, _, Some(message)) if !message.sender_name.is_empty() => message.sender_name.clone(),
            _ => actor.clone(),
        };
        MessageReactionDetail {
            id: format!("{actor}:{}", reaction.emoji),
            reactor_name: name,
            avatar_url: known.map(|person| person.avatar_url.clone()).filter(|url| !url.is_empty()),
            emoji: reaction.emoji.clone(),
            can_remove: is_self,
            ..Default::default()
        }
    };
    reaction.actor_ids.iter().map(describe).collect()
}
