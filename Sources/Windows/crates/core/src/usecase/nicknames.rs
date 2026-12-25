//! Shows nicknames instead of account names in a conversation.

use std::collections::HashMap;

use crate::model::{Message, ThreadParticipant};

/// Renames incoming senders and quoted senders to the participants' display names.
pub fn apply_nicknames(participants: &[ThreadParticipant], messages: &mut [Message]) {
    let mut names: HashMap<&str, &str> = HashMap::new();
    for participant in participants {
        names.entry(&participant.contact_id).or_insert_with(|| participant.display_name());
    }
    let mut quoted_names: HashMap<String, &str> = HashMap::new();
    for message in messages.iter() {
        if let Some(name) = message.sender_id.as_deref().and_then(|id| names.get(id)) {
            quoted_names.entry(message.id.clone()).or_insert(name);
        }
    }
    for message in messages {
        if !message.is_outgoing
            && let Some(name) = message.sender_id.as_deref().and_then(|id| names.get(id))
        {
            message.sender_name = (*name).to_owned();
        }
        if let Some(reply) = &mut message.reply_to
            && let Some(name) = reply.target_id.as_ref().and_then(|id| quoted_names.get(id))
        {
            reply.sender_name = (*name).to_owned();
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::model::ReplyPreview;

    #[test]
    fn renames_senders_and_quotes_by_id() {
        let message = |id: &str, name: &str, sender: &str, outgoing| Message {
            id: id.into(),
            sender_name: name.into(),
            sender_id: Some(sender.into()),
            is_outgoing: outgoing,
            ..Default::default()
        };
        let member = |nickname: &str| ThreadParticipant {
            contact_id: "8".into(),
            name: "Alice".into(),
            nickname: nickname.into(),
            ..Default::default()
        };
        let mut reply = message("b", "Alice", "9", false);
        reply.reply_to =
            Some(ReplyPreview { sender_name: "Alice".into(), snippet: "Hi".into(), target_id: Some("a".into()) });
        let mut messages = [message("a", "Alice", "8", false), reply, message("c", "You", "7", true)];

        apply_nicknames(&[member("Bee")], &mut messages);
        assert_eq!(messages[0].sender_name, "Bee");
        assert_eq!(messages[1].sender_name, "Alice");
        assert_eq!(messages[1].reply_to.as_ref().unwrap().sender_name, "Bee");
        assert_eq!(messages[2].sender_name, "You");

        apply_nicknames(&[member("")], &mut messages);
        assert_eq!(messages[0].sender_name, "Alice");
    }
}
