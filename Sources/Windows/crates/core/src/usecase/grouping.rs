//! Groups consecutive bubbles from one sender.

use std::collections::{HashMap, HashSet};

use crate::l10n::{Key, Language};
use crate::model::{Message, MessageId};

/// Position of a bubble in its group; decides which corners are rounded.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Hash)]
pub enum BubbleGroupPosition {
    #[default]
    Single,
    Top,
    Middle,
    Bottom,
}

/// `Default` is a lone bubble that is not the last one, used until grouping is computed.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Hash)]
pub struct MessageGroupInfo {
    pub position: BubbleGroupPosition,
    /// Grouped with the message above.
    pub same_prev: bool,
    /// Grouped with the message below.
    pub same_next: bool,
    /// Last message of the conversation.
    pub is_thread_final: bool,
}

impl MessageGroupInfo {
    fn new(same_prev: bool, same_next: bool, is_thread_final: bool) -> Self {
        let position = match (same_prev, same_next) {
            (false, false) => BubbleGroupPosition::Single,
            (false, true) => BubbleGroupPosition::Top,
            (true, true) => BubbleGroupPosition::Middle,
            (true, false) => BubbleGroupPosition::Bottom,
        };
        Self { position, same_prev, same_next, is_thread_final }
    }
}

/// Grouping of each message, in order. `messages` is oldest first.
pub fn compute_groups(messages: &[Message]) -> Vec<MessageGroupInfo> {
    let mut same_as_previous = vec![false; messages.len()];
    let mut last_incoming_sender = "";
    let mut previous_sender = None;
    for (index, message) in messages.iter().enumerate() {
        // `None` is the signed-in user.
        let sender = if message.is_outgoing {
            last_incoming_sender = "";
            None
        } else {
            let continues_run = message.sender_name.is_empty()
                && index > 0
                && !messages[index - 1].is_outgoing
                && !starts_section(message);
            if !continues_run {
                last_incoming_sender = &message.sender_name;
            }
            Some(last_incoming_sender)
        };
        if index > 0 {
            same_as_previous[index] = previous_sender == Some(sender) && can_group(&messages[index - 1], message);
        }
        previous_sender = Some(sender);
    }
    (0..messages.len())
        .map(|index| {
            let same_next = same_as_previous.get(index + 1).copied().unwrap_or(false);
            MessageGroupInfo::new(same_as_previous[index], same_next, index + 1 == messages.len())
        })
        .collect()
}

/// [`compute_groups`], keyed by message id.
pub fn groups_by_message_id(messages: &[Message]) -> HashMap<MessageId, MessageGroupInfo> {
    messages.iter().map(|message| message.id.clone()).zip(compute_groups(messages)).collect()
}

/// Grouping changes after putting `older` before `existing`, without regrouping everything.
/// `None` means the shortcut does not apply; recompute with [`groups_by_message_id`].
pub fn prepended_page_updates(
    older: &[Message],
    existing: &[Message],
    existing_first: Option<MessageGroupInfo>,
) -> Option<HashMap<MessageId, MessageGroupInfo>> {
    let (oldest, boundary, existing_first) = (older.first()?, existing.first()?, existing_first?);
    // A leading row without a sender depends on the page before it.
    if !oldest.is_outgoing && oldest.sender_name.is_empty() {
        return None;
    }
    let ids: HashSet<&str> = older.iter().map(|message| message.id.as_str()).collect();
    if ids.len() != older.len() {
        return None;
    }
    let mut window = older.to_vec();
    window.push(boundary.clone());
    let mut updates = groups_by_message_id(&window);
    let same_prev = updates[&boundary.id].same_prev;
    updates.insert(boundary.id.clone(), MessageGroupInfo::new(same_prev, existing_first.same_next, false));
    Some(updates)
}

fn starts_section(message: &Message) -> bool {
    message.section_timestamp.as_ref().is_some_and(|text| !text.is_empty())
}

/// Everything except the sender name, which the caller resolves.
fn can_group(first: &Message, second: &Message) -> bool {
    let sender_ids_differ = matches!((&first.sender_id, &second.sender_id), (Some(a), Some(b)) if a != b);
    let first_status_allows = match first.delivery_status.as_deref() {
        None | Some("") => true,
        Some(status) => first.is_outgoing && status.eq_ignore_ascii_case("sent"),
    };
    first.is_outgoing == second.is_outgoing
        && !first.is_system_message()
        && !second.is_system_message()
        && !starts_section(second)
        && !sender_ids_differ
        && first.seen_by_avatars.is_empty()
        && first.read_receipts.is_empty()
        && first.reactions.is_empty()
        && second.reactions.is_empty()
        && first_status_allows
        && second.reply_to.is_none()
        && !first.is_standalone_big_emoji()
        && !second.is_standalone_big_emoji()
}

/// Status line under a bubble. "Sending" shows on every message; "Sent", "Delivered", "Read" and
/// "Played" only on the last outgoing message of the thread, and not once read receipts are shown.
pub fn delivery_status_text(message: &Message, is_thread_final: bool, language: Language) -> Option<String> {
    let sending = || Some(Key::SendingStatus.text(language).to_owned());
    if message.is_optimistic {
        return sending();
    }
    let raw = message.delivery_status.as_deref().filter(|raw| !raw.is_empty())?;
    let visible = message.is_outgoing && is_thread_final && message.read_receipts.is_empty();
    match raw.to_lowercase().as_str() {
        "sending" => sending(),
        "sent" => visible.then(|| Key::SentStatus.text(language).to_owned()),
        "delivered" => visible.then(|| Key::DeliveredStatus.text(language).to_owned()),
        "read" => visible.then(|| language.pick("Đã xem", "Read").to_owned()),
        "played" => visible.then(|| language.pick("Đã phát", "Played").to_owned()),
        _ => Some(raw.to_owned()),
    }
}

#[cfg(test)]
mod tests {
    use super::BubbleGroupPosition::{Bottom, Middle, Single, Top};
    use super::*;
    use crate::model::{MessageReaction, MessageReadReceipt};

    fn message(id: &str, sender: &str) -> Message {
        Message { id: id.into(), sender_name: sender.into(), text: id.into(), ..Default::default() }
    }

    fn outgoing(id: &str) -> Message {
        Message { is_outgoing: true, ..message(id, "Me") }
    }

    fn positions(messages: &[Message]) -> Vec<BubbleGroupPosition> {
        compute_groups(messages).iter().map(|group| group.position).collect()
    }

    #[test]
    fn sent_rows_group_until_pending_or_failed() {
        let rows: Vec<_> = ["sent", "Sent", "sent", "sending", "failed", "sent"]
            .iter()
            .enumerate()
            .map(|(i, status)| Message { delivery_status: Some(status.to_string()), ..outgoing(&i.to_string()) })
            .collect();
        assert_eq!(positions(&rows[..3]), [Top, Middle, Bottom]);
        assert_eq!(positions(&rows), [Top, Middle, Middle, Bottom, Single, Single]);
    }

    #[test]
    fn same_or_missing_sender_groups() {
        assert_eq!(positions(&[message("a", "Ada"), message("b", "Ada"), message("c", "Ada")]), [Top, Middle, Bottom]);
        assert_eq!(positions(&[message("a", "Ada"), message("b", ""), message("c", "")]), [Top, Middle, Bottom]);
    }

    #[test]
    fn section_sender_and_direction_break_groups() {
        let mut section = message("b", "Ada");
        section.section_timestamp = Some("Today".into());
        let rows = [message("a", "Ada"), section, message("c", "Bea"), Message { is_outgoing: true, ..message("d", "Bea") }];
        assert_eq!(positions(&rows), [Single; 4]);

        let mut other = message("b", "Ada");
        other.sender_id = Some("2".into());
        let first = Message { sender_id: Some("1".into()), ..message("a", "Ada") };
        assert_eq!(positions(&[first, other]), [Single; 2]);
    }

    #[test]
    fn reactions_and_receipts_stand_alone() {
        let reacted = Message { reactions: vec![MessageReaction::default()], ..message("a", "Ada") };
        let seen = Message { seen_by_avatars: vec!["avatar".into()], ..message("a", "Ada") };
        assert_eq!(positions(&[reacted, message("b", "Ada")]), [Single; 2]);
        assert_eq!(positions(&[seen, message("b", "Ada")]), [Single; 2]);
    }

    #[test]
    fn prepended_page_matches_full_grouping() {
        let existing = [message("c", "Ada"), message("d", "Ada")];
        let older = [message("a", "Ada"), message("b", "Ada")];
        let first = groups_by_message_id(&existing)["c"];
        let updates = prepended_page_updates(&older, &existing, Some(first)).unwrap();
        let full = groups_by_message_id(&[older.as_slice(), &existing].concat());
        assert_eq!(updates.len(), 3);
        for (id, info) in &updates {
            assert_eq!(info, &full[id], "{id}");
            assert!(!info.is_thread_final);
        }
    }

    #[test]
    fn prepended_page_falls_back() {
        let existing = [message("c", "Ada")];
        let first = groups_by_message_id(&existing).get("c").copied();
        let missing_sender = [message("a", ""), message("b", "")];
        let duplicates = [message("a", "Ada"), message("b", "Ada"), message("b", "Ada")];
        assert_eq!(prepended_page_updates(&missing_sender, &existing, first), None);
        assert_eq!(prepended_page_updates(&duplicates, &existing, first), None);
        assert_eq!(prepended_page_updates(&[], &existing, first), None);
        assert_eq!(prepended_page_updates(&[message("a", "Ada")], &existing, None), None);
    }

    #[test]
    fn only_the_last_row_is_thread_final() {
        let finals = |rows: &[Message]| compute_groups(rows).iter().map(|g| g.is_thread_final).collect::<Vec<_>>();
        assert_eq!(finals(&[outgoing("a"), outgoing("b"), message("c", "Ada")]), [false, false, true]);
        assert_eq!(finals(&[outgoing("a")]), [true]);
        assert!(finals(&[]).is_empty());
    }

    #[test]
    fn delivery_status() {
        let text = |status: Option<&str>, is_outgoing, last, read| {
            let read_receipts = if read { vec![MessageReadReceipt::default()] } else { vec![] };
            let message =
                Message { delivery_status: status.map(Into::into), is_outgoing, read_receipts, ..Default::default() };
            delivery_status_text(&message, last, Language::En)
        };
        assert_eq!(text(Some("sending"), true, false, false).as_deref(), Some("Sending"));
        assert_eq!(text(Some("sent"), true, true, false).as_deref(), Some("Sent"));
        assert_eq!(text(Some("Delivered"), true, true, false).as_deref(), Some("Delivered"));
        assert_eq!(text(Some("read"), true, true, false).as_deref(), Some("Read"));
        assert_eq!(text(Some("played"), true, true, false).as_deref(), Some("Played"));
        for status in ["sent", "delivered", "read", "played"] {
            assert_eq!(text(Some(status), true, false, false), None);
            assert_eq!(text(Some(status), true, true, true), None);
            assert_eq!(text(Some(status), false, true, false), None);
        }
        assert_eq!(text(Some("weird"), true, false, false).as_deref(), Some("weird"));
        assert_eq!(text(Some(""), true, true, false), None);
        assert_eq!(text(None, true, true, false), None);
        let pending = Message { is_optimistic: true, ..Default::default() };
        assert_eq!(delivery_status_text(&pending, false, Language::Vi).as_deref(), Some("Đang gửi"));
    }
}
