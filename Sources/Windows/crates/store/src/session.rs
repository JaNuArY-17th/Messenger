//! One signed-in (or signing-in) account. Views read the public fields and call the methods; every
//! mutation goes through a method so persistence and sync stay in the store.
use std::collections::{HashMap, HashSet};
use std::path::PathBuf;

use gpui_kit::*;
use messenger_core::model::*;

use crate::types::*;

pub struct Session {
    pub provider: ProviderId,
    pub capabilities: Capabilities,

    // Account
    pub auth: AuthState,
    pub account_id: Option<String>,
    pub profile: Option<MessagingProfile>,
    pub connection: ConnectionState,
    /// Sign-in progress shown by the account views.
    pub login: LoginUi,
    /// E2EE history restore (Messenger) or phone sync (Zalo).
    pub restore: RestoreUi,
    /// Messenger local backend settings and health.
    pub engine: EngineUi,

    // Inbox
    pub threads: Vec<Conversation>,
    pub selected_folder: InboxFolder,
    pub unread_only: bool,
    pub search_query: String,
    pub remote_results: Vec<RemoteSearchResult>,
    pub is_searching_remote: bool,
    pub is_loading_threads: bool,
    pub is_loading_more_threads: bool,
    pub has_more_threads: bool,
    pub pinned_ids: Vec<String>,
    pub blocked_ids: HashSet<String>,
    pub unread_total: usize,
    /// Cleared when a thread action or `set_thread_emoji` starts, so it always belongs to the latest one.
    pub thread_action_error: Option<String>,

    // Conversation
    pub selected_thread_id: Option<String>,
    pub header: Option<ActiveThreadHeader>,
    /// Loaded messages per thread, oldest first.
    pub messages: HashMap<String, Vec<Message>>,
    /// Bubble grouping of the open conversation, by message id.
    pub grouping: HashMap<String, MessageGroupInfo>,
    pub load_state: ThreadLoadState,
    pub is_loading_older: bool,
    pub has_more_before: bool,
    pub history_needs_retry: bool,
    pub is_other_typing: bool,
    pub typing_senders: Vec<TypingSender>,
    pub participants: Vec<ThreadParticipant>,
    pub is_loading_participants: bool,
    pub participant_results: Vec<RemoteSearchResult>,
    /// Cleared when a group action or `set_nickname` starts, so it always belongs to the latest one.
    pub participant_error: Option<String>,

    // Composer
    pub draft: String,
    pub draft_mentions: Vec<MessageMention>,
    pub editing: Option<Message>,
    pub replying_to: Option<Message>,
    pub pasted_images: Vec<PastedChatImage>,
    pub is_sending_file: bool,
    pub send_error: Option<String>,
    pub uncertain_sends: Vec<UncertainSend>,
    /// Bumped after every local send so the message list can jump to the end.
    pub send_revision: u64,

    // Media catalogs
    pub stickers: Vec<StickerItem>,
    pub sticker_packs: Vec<StickerPack>,
    pub pack_stickers: Vec<PackSticker>,
    pub recent_gifs: Vec<RecentGif>,
    pub remote_gifs: Vec<RemoteGif>,
    pub giphy_enabled: bool,
    pub is_loading_media: bool,
    pub media_error: Option<String>,
    /// Some sticker packs could not be searched, so results may be incomplete.
    pub media_partial: bool,

    // New chat
    pub new_chat_results: Vec<RemoteSearchResult>,
    pub is_searching_new_chat: bool,
    pub group_selection: Vec<RemoteSearchResult>,
    pub is_creating_group: bool,
    pub new_chat_error: Option<String>,

    // Reactions and forwarding
    pub reaction_details: Vec<MessageReactionDetail>,
    pub is_loading_reactions: bool,
    pub forward_targets: Vec<ForwardTarget>,
    /// True from `load_forward_targets` until its result or `forward_error` arrives.
    pub is_loading_forward_targets: bool,
    pub is_forwarding: bool,
    pub forward_error: Option<String>,
    /// Result per target thread; cleared when targets load for another message.
    pub forward_outcomes: HashMap<String, ForwardOutcome>,

    pub(crate) driver: crate::driver::Driver,
}

impl EventEmitter<SessionEvent> for Session {}

macro_rules! commands {
    ($($(#[$doc:meta])* fn $name:ident($($arg:ident: $ty:ty),*);)*) => {
        impl Session { $(
            $(#[$doc])*
            pub fn $name(&mut self, $($arg: $ty,)* cx: &mut Context<Self>) {
                match self.provider {
                    ProviderId::Messenger => crate::messenger::$name(self, $($arg,)* cx),
                    ProviderId::Instagram => crate::instagram::$name(self, $($arg,)* cx),
                    ProviderId::Zalo => crate::zalo::$name(self, $($arg,)* cx),
                    ProviderId::Telegram => crate::telegram::$name(self, $($arg,)* cx),
                    ProviderId::WhatsApp => crate::whatsapp::$name(self, $($arg,)* cx),
                }
            }
        )* }
    };
}

commands! {
    /// Starts the helper process and restores the saved session.
    fn start();
    /// Stops tasks and the helper; keeps saved credentials.
    fn stop();
    fn sign_out();
    fn force_sync();
    /// Submits one sign-in step. The accepted variants depend on the provider.
    fn sign_in(request: LoginRequest);
    fn cancel_sign_in();
    fn restore_history(request: RestoreRequest);

    fn switch_folder(folder: InboxFolder);
    fn set_unread_only(on: bool);
    /// Filters loaded threads and starts a debounced remote search.
    fn set_search(query: String);
    fn load_more_threads();
    fn select_thread(thread_id: String);
    fn thread_action(action: ThreadAction, thread_id: String);
    fn accept_request(thread_id: String);

    fn load_older();
    fn retry_load();
    /// Newest message currently visible, or `None` while the conversation is hidden. Drives read receipts.
    fn set_visible_message(message_id: Option<String>);
    /// Adds, replaces or removes the user's reaction.
    fn react(message_id: String, emoji: String);
    fn unsend(message_id: String);
    fn vote(message_id: String, option_id: i64);
    fn load_reaction_details(message_id: String);
    fn load_forward_targets(message_id: String, query: String);
    fn forward(message_id: String, thread_ids: Vec<String>);

    /// Records typing; saves the draft and sends typing indicators.
    fn set_draft(text: String, mentions: Vec<MessageMention>);
    /// Sends the draft, pasted images, or the edit in progress.
    fn send();
    fn send_quick_reaction();
    fn start_reply(message_id: String);
    fn start_edit(message_id: String);
    /// Leaves reply or edit mode.
    fn cancel_compose_context();
    fn add_pasted_images(images: Vec<PastedChatImage>);
    fn remove_pasted_image(id: uuid::Uuid);
    fn send_files(paths: Vec<PathBuf>);
    fn retry_failed(message_id: String);
    fn delete_failed(message_id: String);
    fn resolve_uncertain(request_id: String, delivered: bool);
    fn create_poll(question: String, options: Vec<String>);

    fn load_stickers();
    fn load_sticker_pack(pack_id: String);
    fn search_stickers(query: String);
    fn load_gifs();
    fn search_gifs(query: String);
    fn send_media(item: MediaPick);

    fn load_participants();
    fn search_participants(query: String);
    fn group_action(action: GroupAction);
    fn set_nickname(contact_id: String, nickname: String);
    fn set_thread_emoji(emoji: String);

    fn search_new_chat(query: String);
    fn toggle_group_member(result: RemoteSearchResult);
    /// Opens a direct chat with a search result, creating it if needed.
    fn open_chat_with(result: RemoteSearchResult);
    fn create_group();
}

impl Session {
    /// Loaded messages of the open conversation, oldest first.
    pub fn active_messages(&self) -> &[Message] {
        self.selected_thread_id.as_ref().and_then(|id| self.messages.get(id)).map_or(&[], Vec::as_slice)
    }

    pub fn active_thread(&self) -> Option<&Conversation> {
        let id = self.selected_thread_id.as_ref()?;
        self.threads.iter().find(|thread| &thread.id == id)
    }

    /// Threads after the unread and search filters, pinned first.
    pub fn visible_threads(&self) -> Vec<Conversation> {
        crate::inbox::visible_threads(self)
    }

    pub fn is_group(&self, thread_id: &str) -> bool {
        crate::inbox::is_group(self, thread_id)
    }

    /// URL the media fetcher can open for an attachment id.
    pub fn media_url(&self, attachment_id: &str) -> Option<String> {
        crate::media::media_url(self, attachment_id)
    }

    /// Handle for fetching this session's media bytes off the main thread.
    pub fn media_fetcher(&self) -> crate::media::MediaFetcher {
        crate::media::fetcher(self)
    }

    /// Older pages for the shared photos/files/links browser, without touching the message list.
    pub fn shared_page(&self, before: SharedCursor, cx: &App) -> Task<anyhow::Result<SharedPage>> {
        crate::inbox::shared_page(self, before, cx)
    }

    /// Loads the Messenger backend's thread backfill settings. Does nothing for other providers.
    pub fn load_engine_settings(&mut self, cx: &mut Context<Self>) {
        if matches!(self.provider, ProviderId::Messenger) {
            crate::messenger::load_engine_settings(self, cx);
        }
    }

    /// Saves thread backfill settings. Does nothing for other providers.
    pub fn update_engine_settings(&mut self, batch_count: i64, batch_delay_ms: i64, cx: &mut Context<Self>) {
        if matches!(self.provider, ProviderId::Messenger) {
            crate::messenger::update_engine_settings(self, batch_count, batch_delay_ms, cx);
        }
    }

    /// Checks backend health and refreshes backfill settings. Does nothing for other providers.
    pub fn check_backend_health(&mut self, cx: &mut Context<Self>) {
        if matches!(self.provider, ProviderId::Messenger) {
            crate::messenger::check_backend_health(self, cx);
        }
    }

    /// Loads clearable Messenger video blob statistics. Does nothing for other providers.
    pub fn load_video_storage(&mut self, cx: &mut Context<Self>) {
        if matches!(self.provider, ProviderId::Messenger) {
            crate::messenger::load_video_storage(self, cx);
        }
    }

    /// Clears clearable Messenger video blobs from SQLite. Does nothing for other providers.
    pub fn clear_video_storage(&mut self, cx: &mut Context<Self>) {
        if matches!(self.provider, ProviderId::Messenger) {
            crate::messenger::clear_video_storage(self, cx);
        }
    }

    /// Loads Messenger backend diagnostics snapshot. Does nothing for other providers.
    pub fn load_diagnostics(&mut self, cx: &mut Context<Self>) {
        if matches!(self.provider, ProviderId::Messenger) {
            crate::messenger::load_diagnostics(self, cx);
        }
    }
}
