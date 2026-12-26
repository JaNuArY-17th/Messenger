//! Keeps the virtual list in step with the loaded messages. List row 0 is the history header, rows
//! `1..=n` are the messages and the last row is the footer (typing indicator and bottom spacing).
use std::collections::HashMap;
use std::hash::{DefaultHasher, Hash as _, Hasher as _};
use std::ops::Range;

use messenger_core::model::Message;
use messenger_store::MessageGroupInfo;

/// What the list remembers about a message it has already placed.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(super) struct Row {
    pub id: String,
    /// Changes whenever the row may need another height.
    shape: u64,
}

impl Row {
    pub fn new(message: &Message, group: MessageGroupInfo) -> Self {
        let mut hasher = DefaultHasher::new();
        group.hash(&mut hasher);
        (message.text.len(), message.attachments.len(), message.reactions.is_empty()).hash(&mut hasher);
        (message.is_edited, message.is_pinned, message.is_admin, message.is_optimistic, &message.delivery_status).hash(&mut hasher);
        (message.section_timestamp.is_some(), message.reply_to.is_some()).hash(&mut hasher);
        (message.read_receipts.is_empty() && message.seen_by_avatars.is_empty()).hash(&mut hasher);
        message.poll.as_ref().map(|poll| poll.options.len()).hash(&mut hasher);
        Self { id: message.id.clone(), shape: hasher.finish() }
    }
}

pub(super) fn rows(messages: &[Message], grouping: &HashMap<String, MessageGroupInfo>) -> Vec<Row> {
    messages.iter().map(|m| Row::new(m, grouping.get(&m.id).copied().unwrap_or_default())).collect()
}

/// `old` message indexes replaced by `new` messages; everything around them kept its identity.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(super) struct Splice {
    pub old: Range<usize>,
    pub new: usize,
}

pub(super) fn splice(old: &[Row], new: &[Row]) -> Option<Splice> {
    let prefix = old.iter().zip(new).take_while(|(a, b)| a.id == b.id).count();
    let limit = old.len().min(new.len()) - prefix;
    let suffix = old.iter().rev().zip(new.iter().rev()).take(limit).take_while(|(a, b)| a.id == b.id).count();
    let splice = Splice { old: prefix..old.len() - suffix, new: new.len() - suffix - prefix };
    (!splice.old.is_empty() || splice.new > 0).then_some(splice)
}

/// New indexes of kept messages whose height may have changed.
pub(super) fn reshaped(old: &[Row], new: &[Row], splice: Option<&Splice>) -> Vec<usize> {
    let (start, old_end, new_end) =
        splice.map_or((old.len(), old.len(), new.len()), |s| (s.old.start, s.old.end, s.old.start + s.new));
    let before = (0..start).map(|ix| (ix, ix));
    let after = (old_end..old.len()).zip(new_end..new.len());
    before.chain(after).filter(|&(a, b)| old[a].shape != new[b].shape).map(|(_, b)| b).collect()
}

/// Where the message at `index` went, or its nearest surviving predecessor.
pub(super) fn follow_anchor(old: &[Row], new: &[Row], splice: &Splice, index: usize) -> usize {
    if index < splice.old.start {
        return index;
    }
    if index >= splice.old.end {
        return index - splice.old.len() + splice.new;
    }
    let inserted = splice.old.start..splice.old.start + splice.new;
    (splice.old.start..=index)
        .rev()
        .find_map(|ix| inserted.clone().find(|&n| new[n].id == old[ix].id))
        .unwrap_or_else(|| {
            // Everything was replaced, as when sent messages get their real ids: keep the position.
            let offset = (index - splice.old.start).min(splice.new.saturating_sub(1));
            (splice.old.start + offset).min(new.len().saturating_sub(1))
        })
}

/// Incoming messages after `last_seen`. Zero when that message is no longer loaded.
pub(super) fn incoming_after(messages: &[Message], last_seen: &str) -> usize {
    messages
        .iter()
        .rposition(|m| m.id == last_seen)
        .map_or(0, |ix| messages[ix + 1..].iter().filter(|m| !m.is_outgoing).count())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn list(ids: &[&str]) -> Vec<Row> {
        ids.iter().map(|id| Row { id: id.to_string(), shape: 0 }).collect()
    }

    #[test]
    fn splices_only_what_changed() {
        let old = list(&["a", "b", "c"]);
        assert_eq!(splice(&old, &old), None);
        assert_eq!(splice(&old, &list(&["x", "y", "a", "b", "c"])), Some(Splice { old: 0..0, new: 2 }));
        assert_eq!(splice(&old, &list(&["a", "b", "c", "d"])), Some(Splice { old: 3..3, new: 1 }));
        assert_eq!(splice(&old, &list(&["a", "b", "real"])), Some(Splice { old: 2..3, new: 1 }));
        assert_eq!(splice(&old, &list(&["a", "c"])), Some(Splice { old: 1..2, new: 0 }));
        assert_eq!(splice(&old, &[]), Some(Splice { old: 0..3, new: 0 }));
        // Repeated ids must not make the prefix and suffix overlap.
        assert_eq!(splice(&list(&["a", "a"]), &list(&["a"])), Some(Splice { old: 1..2, new: 0 }));
    }

    #[test]
    fn anchor_follows_its_message() {
        let old = list(&["a", "b", "c", "d"]);
        let check = |new: &[&str], index| {
            let new = list(new);
            let change = splice(&old, &new).unwrap();
            new[follow_anchor(&old, &new, &change, index)].id.clone()
        };
        assert_eq!(check(&["x", "y", "a", "b", "c", "d"], 1), "b", "older messages arrived");
        assert_eq!(check(&["a", "b", "c", "d", "e"], 2), "c", "a new message arrived");
        assert_eq!(check(&["a", "c", "d"], 1), "c", "the anchor itself was removed");
        assert_eq!(check(&["x", "b", "y"], 1), "b", "a refetch replaced its surroundings");
        assert_eq!(check(&["a", "x", "y"], 3), "y");
    }

    #[test]
    fn remeasures_changed_rows_at_their_new_index() {
        let old = list(&["a", "b", "c"]);
        let mut new = list(&["x", "a", "b", "c"]);
        new[2].shape = 9;
        assert_eq!(reshaped(&old, &new, splice(&old, &new).as_ref()), [2]);
        let mut edited = old.clone();
        edited[0].shape = 9;
        assert_eq!(reshaped(&old, &edited, None), [0]);
    }

    #[test]
    fn counts_incoming_messages_only() {
        let message = |id: &str, is_outgoing| Message { id: id.into(), is_outgoing, ..Default::default() };
        let messages = [message("a", false), message("b", true), message("c", false), message("d", false)];
        assert_eq!(incoming_after(&messages, "a"), 2);
        assert_eq!(incoming_after(&messages, "d"), 0);
        assert_eq!(incoming_after(&messages, "gone"), 0);
    }
}
