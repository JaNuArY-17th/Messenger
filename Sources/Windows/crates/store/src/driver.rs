//! Private per-provider machinery: helper process, API client, cursors and running tasks.
use std::collections::{HashMap, HashSet};

use messenger_core::model::*;

use crate::{Session, instagram, messenger, telegram, types::*, whatsapp, zalo};

#[expect(clippy::large_enum_variant, reason = "one per session, never moved around")]
pub(crate) enum Driver {
    Messenger(messenger::State),
    Instagram(instagram::State),
    Zalo(zalo::State),
    Telegram(telegram::State),
    WhatsApp(whatsapp::State),
}

impl Session {
    pub(crate) fn new(provider: ProviderId) -> Self {
        let driver = match provider {
            ProviderId::Messenger => Driver::Messenger(messenger::State::default()),
            ProviderId::Instagram => Driver::Instagram(instagram::State::default()),
            ProviderId::Zalo => Driver::Zalo(zalo::State::default()),
            ProviderId::Telegram => Driver::Telegram(telegram::State::default()),
            ProviderId::WhatsApp => Driver::WhatsApp(whatsapp::State::default()),
        };
        Self {
            provider,
            capabilities: provider.capabilities(),
            auth: AuthState::Loading,
            account_id: None,
            profile: None,
            connection: ConnectionState::Online,
            login: LoginUi::default(),
            restore: RestoreUi::default(),
            engine: EngineUi::default(),
            threads: Vec::new(),
            selected_folder: InboxFolder::Chats,
            unread_only: false,
            search_query: String::new(),
            remote_results: Vec::new(),
            is_searching_remote: false,
            is_loading_threads: false,
            is_loading_more_threads: false,
            has_more_threads: false,
            pinned_ids: Vec::new(),
            blocked_ids: HashSet::new(),
            unread_total: 0,
            thread_action_error: None,
            selected_thread_id: None,
            header: None,
            messages: HashMap::new(),
            grouping: HashMap::new(),
            load_state: ThreadLoadState::Idle,
            is_loading_older: false,
            has_more_before: false,
            history_needs_retry: false,
            is_other_typing: false,
            typing_senders: Vec::new(),
            participants: Vec::new(),
            is_loading_participants: false,
            participant_results: Vec::new(),
            participant_error: None,
            draft: String::new(),
            draft_mentions: Vec::new(),
            editing: None,
            replying_to: None,
            pasted_images: Vec::new(),
            is_sending_file: false,
            send_error: None,
            uncertain_sends: Vec::new(),
            send_revision: 0,
            stickers: Vec::new(),
            sticker_packs: Vec::new(),
            pack_stickers: Vec::new(),
            recent_gifs: Vec::new(),
            remote_gifs: Vec::new(),
            giphy_enabled: false,
            is_loading_media: false,
            media_error: None,
            media_partial: false,
            new_chat_results: Vec::new(),
            is_searching_new_chat: false,
            group_selection: Vec::new(),
            is_creating_group: false,
            new_chat_error: None,
            reaction_details: Vec::new(),
            is_loading_reactions: false,
            forward_targets: Vec::new(),
            is_loading_forward_targets: false,
            is_forwarding: false,
            forward_error: None,
            forward_outcomes: HashMap::new(),
            driver,
        }
    }

    /// Forgets everything about the account except the driver, so nothing leaks to the next one.
    pub(crate) fn reset_account_state(&mut self) {
        let fresh = Self::new(self.provider);
        let driver = std::mem::replace(&mut self.driver, fresh.driver);
        *self = Self { driver, auth: self.auth.clone(), ..Self::new(self.provider) };
    }
}
