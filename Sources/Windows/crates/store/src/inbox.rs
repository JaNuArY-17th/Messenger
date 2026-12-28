//! Provider-independent inbox queries.
use gpui_kit::*;
use messenger_core::model::*;
use messenger_core::usecase::threads::sidebar_order;

use crate::driver::Driver;
use crate::{Session, SharedCursor, SharedPage};

pub(crate) fn visible_threads(s: &Session) -> Vec<Conversation> {
    let query = s.search_query.trim().to_lowercase();
    // Only Messenger also searches the last message.
    let in_snippet = s.provider == ProviderId::Messenger;
    let visible: Vec<_> = s
        .threads
        .iter()
        .filter(|thread| {
            (!s.unread_only || thread.is_unread)
                && (query.is_empty()
                    || thread.title.to_lowercase().contains(&query)
                    || in_snippet && thread.snippet.to_lowercase().contains(&query))
        })
        .cloned()
        .collect();
    sidebar_order(&visible, &s.pinned_ids)
}

/// Rows for the unified inbox: the Chats folder, even while another folder is open.
pub(crate) fn unified_rows(s: &Session) -> &[Conversation] {
    match &s.driver {
        Driver::Messenger(state) => state.inbox_threads(),
        Driver::Instagram(state) if s.selected_folder != InboxFolder::Chats => state.chat_threads(),
        Driver::Instagram(_) | Driver::Zalo(_) | Driver::Telegram(_) | Driver::WhatsApp(_) => &s.threads,
    }
}

pub(crate) fn is_group(s: &Session, thread_id: &str) -> bool {
    match &s.driver {
        Driver::Messenger(state) => state.is_group(thread_id).unwrap_or(false),
        Driver::Instagram(state) => state.is_group(thread_id),
        Driver::Zalo(state) => state.is_group(thread_id),
        Driver::Telegram(state) => state.is_group(thread_id),
        Driver::WhatsApp(state) => state.is_group(thread_id),
    }
}

pub(crate) fn shared_page(s: &Session, before: SharedCursor, cx: &App) -> Task<anyhow::Result<SharedPage>> {
    match s.provider {
        ProviderId::Messenger => crate::messenger::shared_page(s, before, cx),
        ProviderId::Instagram => crate::instagram::shared_page(s, before, cx),
        ProviderId::Zalo => crate::zalo::shared_page(s, before, cx),
        ProviderId::Telegram => crate::telegram::shared_page(s, before, cx),
        ProviderId::WhatsApp => crate::whatsapp::shared_page(s, before, cx),
    }
}

#[cfg(test)]
mod tests {
    // Not the `test` macro that `gpui_kit::*` brings in.
    use core::prelude::v1::test;

    use super::*;

    #[test]
    fn filters_then_puts_pins_first() {
        let row = |id: &str, title: &str, at, is_unread| Conversation {
            id: id.into(),
            title: title.into(),
            snippet: "hello".into(),
            last_activity_timestamp_ms: Some(at),
            is_unread,
            ..Default::default()
        };
        let mut s = Session::new(ProviderId::Zalo);
        s.threads = vec![row("a", "Ánh", 1, false), row("b", "Bình", 3, true), row("c", "Chi", 2, true)];
        s.pinned_ids = vec!["a".into()];
        let ids = |s: &Session| visible_threads(s).into_iter().map(|t| t.id).collect::<Vec<_>>().join("");
        assert_eq!(ids(&s), "abc");
        s.unread_only = true;
        assert_eq!(ids(&s), "bc");
        s.search_query = " ÁNH ".into();
        assert_eq!(ids(&s), "");
        s.unread_only = false;
        assert_eq!(ids(&s), "a");
        s.search_query = "hello".into();
        assert_eq!(ids(&s), "");
        s.provider = ProviderId::Messenger;
        assert_eq!(ids(&s), "abc");
    }
}
