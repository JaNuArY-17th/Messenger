//! The unified inbox across providers.

use std::cmp::Reverse;
use std::collections::HashMap;

use crate::model::WorkspaceConversation;

/// Filters and orders the unified inbox: pinned rows in pin order, then newest activity first.
/// `query` matches title and snippet without regard to case.
pub fn sorted_inbox(
    conversations: &[WorkspaceConversation],
    query: &str,
    unread_only: bool,
    pinned_storage_keys: &[String],
) -> Vec<WorkspaceConversation> {
    let query = query.trim().to_lowercase();
    let mut rank: HashMap<&str, usize> = HashMap::new();
    for (index, key) in pinned_storage_keys.iter().enumerate() {
        rank.entry(key).or_insert(index);
    }
    let mut rows: Vec<_> = conversations
        .iter()
        .filter(|row| {
            let conversation = &row.conversation;
            (!unread_only || conversation.is_unread)
                && (query.is_empty()
                    || conversation.title.to_lowercase().contains(&query)
                    || conversation.snippet.to_lowercase().contains(&query))
        })
        .cloned()
        .collect();
    rows.sort_by_cached_key(|row| {
        let id = &row.id;
        let pin = rank.get(id.storage_key().as_str()).copied().unwrap_or(usize::MAX);
        let activity = Reverse(row.conversation.last_activity_timestamp_ms.unwrap_or(0));
        (pin, activity, id.account.provider.as_str(), id.account.value.clone(), id.value.clone())
    });
    rows
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::model::{AccountId, Conversation, ProviderId, WorkspaceConversationId};

    fn item(provider: ProviderId, title: &str, timestamp: i64, unread: bool) -> WorkspaceConversation {
        WorkspaceConversation {
            id: WorkspaceConversationId {
                account: AccountId { provider, value: "account".into() },
                value: "same".into(),
            },
            conversation: Conversation {
                title: title.into(),
                snippet: "Hello".into(),
                is_unread: unread,
                last_activity_timestamp_ms: Some(timestamp),
                ..Default::default()
            },
        }
    }

    fn titles(rows: Vec<WorkspaceConversation>) -> Vec<String> {
        rows.into_iter().map(|row| row.conversation.title).collect()
    }

    #[test]
    fn sorts_searches_and_filters_across_providers() {
        let rows = [
            item(ProviderId::Messenger, "Alice", 10, true),
            item(ProviderId::Zalo, "Đức", 20, true),
            item(ProviderId::Instagram, "Bob", 20, false),
        ];
        assert_ne!(rows[0].id, rows[1].id);
        assert_eq!(titles(sorted_inbox(&rows, "", false, &[])), ["Bob", "Đức", "Alice"]);
        assert_eq!(titles(sorted_inbox(&rows, "  ALICE ", false, &[])), ["Alice"]);
        assert_eq!(titles(sorted_inbox(&rows, "đỨC", false, &[])), ["Đức"]);
        assert_eq!(titles(sorted_inbox(&rows, "hello", true, &[])), ["Đức", "Alice"]);
        assert!(sorted_inbox(&rows, "missing", false, &[]).is_empty());
    }

    #[test]
    fn pinned_rows_come_first_in_pin_order() {
        let rows = [
            item(ProviderId::Messenger, "Alice", 10, false),
            item(ProviderId::Instagram, "Bob", 30, false),
            item(ProviderId::Zalo, "Carol", 20, false),
        ];
        let pins = [rows[2].id.storage_key(), rows[0].id.storage_key(), rows[2].id.storage_key()];
        assert_eq!(pins[0], "zalo:account:same");
        assert_eq!(titles(sorted_inbox(&rows, "", false, &pins)), ["Carol", "Alice", "Bob"]);
    }
}
