//! Which commands a message offers, and how its attachments are described.
use messenger_core::model::{Capabilities, Message, MessageAttachment};

pub(super) const QUICK_REACTIONS: [&str; 6] = ["❤️", "😆", "😮", "😢", "😠", "👍"];

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) enum Command {
    Copy,
    Reply,
    Edit,
    Forward,
    Save,
    Retry,
    DeleteFailed,
    Unsend,
}

pub(super) fn is_failed(message: &Message) -> bool {
    message.id.starts_with("failed_")
}

fn is_uncertain(message: &Message) -> bool {
    message.id.starts_with("uncertain_")
}

pub(super) fn is_sending(message: &Message) -> bool {
    message.is_optimistic || message.delivery_status.as_deref() == Some("sending")
}

/// The provider has the message, so it can be answered, edited, unsent or forwarded.
fn is_settled(message: &Message) -> bool {
    !is_sending(message) && !is_failed(message) && !is_uncertain(message)
}

pub(super) fn can_react(message: &Message, capabilities: Capabilities) -> bool {
    capabilities.contains(Capabilities::REACTIONS) && is_settled(message)
}

pub(super) fn can_reply(message: &Message, capabilities: Capabilities) -> bool {
    capabilities.contains(Capabilities::REPLIES)
        && is_settled(message)
        && (!capabilities.contains(Capabilities::TEXT_REPLIES_ONLY)
            || (!message.text.is_empty() && message.attachments.is_empty()))
}

/// Menu commands in display order.
pub(super) fn commands(message: &Message, capabilities: Capabilities) -> Vec<Command> {
    let own = message.is_outgoing && is_settled(message);
    let editable = !message.text.is_empty() && message.attachments.is_empty();
    [
        (Command::Copy, !message.text.is_empty()),
        (Command::Reply, can_reply(message, capabilities)),
        (Command::Edit, own && editable && capabilities.contains(Capabilities::EDITING)),
        (
            Command::Forward,
            message.can_forward && is_settled(message) && capabilities.contains(Capabilities::FORWARDING),
        ),
        (Command::Save, message.attachments.iter().any(is_downloadable)),
        (Command::Retry, is_failed(message)),
        (Command::DeleteFailed, is_failed(message) || is_uncertain(message)),
        (Command::Unsend, own && capabilities.contains(Capabilities::UNSENDING)),
    ]
    .into_iter()
    .filter_map(|(command, offered)| offered.then_some(command))
    .collect()
}

pub(super) fn is_downloadable(attachment: &MessageAttachment) -> bool {
    matches!(attachment.kind.as_str(), "image" | "gif" | "video" | "audio" | "file")
        && !source_url(attachment).is_empty()
}

/// Address of the full file: videos may keep it apart from the page link.
pub(super) fn source_url(attachment: &MessageAttachment) -> &str {
    attachment.playable_url.as_deref().filter(|url| !url.is_empty()).unwrap_or(&attachment.url)
}

/// Whether the text gets a bubble. A lone ellipsis above a link card only stands in for the link.
pub(super) fn shows_text(message: &Message) -> bool {
    let placeholder =
        matches!(message.text.trim(), "..." | "…") && message.attachments.iter().any(|a| a.kind == "link");
    !message.text.is_empty() && message.poll.is_none() && !placeholder
}

pub(super) fn duration_text(ms: i64) -> String {
    let seconds = ms.max(0) / 1000;
    if seconds >= 3600 {
        format!("{}:{:02}:{:02}", seconds / 3600, seconds / 60 % 60, seconds % 60)
    } else {
        format!("{}:{:02}", seconds / 60, seconds % 60)
    }
}

pub(super) fn size_text(bytes: i64) -> String {
    let bytes = bytes.max(0);
    let kib = bytes as f64 / 1024.;
    if bytes < 1024 {
        format!("{bytes} B")
    } else if kib < 1024. {
        format!("{kib:.0} KB")
    } else {
        format!("{:.1} MB", kib / 1024.)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn text(id: &str, is_outgoing: bool) -> Message {
        Message { id: id.into(), text: "hi".into(), is_outgoing, can_forward: true, ..Default::default() }
    }

    fn attachment(kind: &str) -> MessageAttachment {
        MessageAttachment { kind: kind.into(), url: "https://example.com/a".into(), ..Default::default() }
    }

    #[test]
    fn commands_follow_capabilities_and_ownership() {
        use Command::*;
        assert_eq!(commands(&text("1", true), Capabilities::MESSENGER), [Copy, Reply, Edit, Forward, Unsend]);
        assert_eq!(commands(&text("1", false), Capabilities::MESSENGER), [Copy, Reply, Forward]);
        assert_eq!(commands(&text("1", true), Capabilities::ZALO), [Copy, Reply]);
    }

    #[test]
    fn unsettled_messages_offer_recovery_only() {
        use Command::*;
        assert_eq!(commands(&text("failed_1", true), Capabilities::MESSENGER), [Copy, Retry, DeleteFailed]);
        assert_eq!(commands(&text("uncertain_1", true), Capabilities::MESSENGER), [Copy, DeleteFailed]);
        let sending = Message { is_optimistic: true, ..text("opt_1", true) };
        assert_eq!(commands(&sending, Capabilities::MESSENGER), [Copy]);
        assert!(!can_react(&sending, Capabilities::MESSENGER));
    }

    #[test]
    fn zalo_quotes_text_only() {
        let photo = Message { attachments: vec![attachment("image")], ..text("1", false) };
        assert!(!can_reply(&photo, Capabilities::ZALO));
        assert!(can_reply(&photo, Capabilities::MESSENGER));
        assert!(commands(&photo, Capabilities::ZALO).contains(&Command::Save));
    }

    #[test]
    fn link_placeholders_are_hidden() {
        let mut message = Message { text: " … ".into(), ..Default::default() };
        assert!(shows_text(&message));
        message.attachments.push(attachment("link"));
        assert!(!shows_text(&message));
    }

    #[test]
    fn formats_durations_and_sizes() {
        assert_eq!([0, 65_000, 3_725_000].map(duration_text), ["0:00", "1:05", "1:02:05"]);
        assert_eq!([12, 2048, 5 * 1024 * 1024].map(size_text), ["12 B", "2 KB", "5.0 MB"]);
    }
}
