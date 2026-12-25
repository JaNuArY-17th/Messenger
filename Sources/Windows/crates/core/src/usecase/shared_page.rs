//! Paging through a conversation to collect shared media, links and files.

use crate::model::{Message, MessageId};

/// Where the next older page starts. Each provider reads the part it needs.
#[derive(Clone, Debug, Default, PartialEq, Eq, Hash)]
pub struct SharedCursor {
    pub timestamp: Option<i64>,
    pub id: Option<MessageId>,
    pub token: Option<String>,
}

#[derive(Clone, Debug, Default, PartialEq)]
pub struct SharedPage {
    /// Oldest first.
    pub messages: Vec<Message>,
    /// `None` when there is nothing older.
    pub next: Option<SharedCursor>,
    /// Encrypted history must be restored before older messages can load.
    pub restore: bool,
}

impl SharedPage {
    pub fn new(messages: Vec<Message>, more: bool, token: Option<String>, restore: bool) -> Self {
        let first = messages.first();
        let next = more.then(|| SharedCursor {
            timestamp: first.and_then(|m| m.timestamp_ms),
            id: first.map(|m| m.id.clone()),
            token,
        });
        Self { messages, next, restore }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn cursor_points_at_the_oldest_message() {
        let messages = || vec![Message { id: "a".into(), timestamp_ms: Some(5), ..Default::default() }, Message::default()];
        let next = SharedPage::new(messages(), true, Some("t".into()), false).next.unwrap();
        assert_eq!(next, SharedCursor { timestamp: Some(5), id: Some("a".into()), token: Some("t".into()) });
        assert_eq!(SharedPage::new(messages(), false, None, true).next, None);
    }
}
