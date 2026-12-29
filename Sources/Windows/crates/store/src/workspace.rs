//! All accounts plus navigation: the unified inbox, per-provider routes and overlay state.
use gpui_kit::*;
use messenger_core::model::*;
pub use messenger_core::model::WorkspaceRoute as Route;
use messenger_core::usecase::workspace::sorted_inbox;

use crate::{ConnectionState, Session, inbox, prefs};

const PINS_KEY: &str = "unified.inbox.pins";
const PROVIDER_ORDER_KEY: &str = "navigation.providerOrder";

/// Modal surfaces drawn by the shell above the panes. At most one is open.
#[derive(Clone, Debug, PartialEq)]
pub enum Overlay {
    Settings,
    Connect(ProviderId),
    QuickSwitcher,
    NewChat,
    Restore,
    Forward(Message),
    ConfirmUnsend(Message),
    Reactions(Message),
    Photo { url: String, message_id: String },
    Emoji,
    Nicknames(Option<ThreadParticipant>),
}

impl Overlay {
    /// Shows data of the active account, so it must not outlive that account.
    fn belongs_to_account(&self) -> bool {
        !matches!(self, Self::Settings | Self::Connect(_) | Self::QuickSwitcher)
    }
}

pub struct Workspace {
    pub messenger: Entity<Session>,
    pub instagram: Entity<Session>,
    pub zalo: Entity<Session>,
    pub telegram: Entity<Session>,
    pub whatsapp: Entity<Session>,
    pub active: ProviderId,
    pub route: Route,
    pub unified_search: String,
    pub unified_unread_only: bool,
    pub unified_pins: Vec<String>,
    provider_order: Vec<ProviderId>,
    pub overlay: Option<Overlay>,
    pub show_info: bool,
    pub(crate) _subscriptions: Vec<Subscription>,
    /// Signed-in account per provider at the last reconcile, in `ProviderId::ALL` order.
    accounts: [Option<AccountId>; 5],
    /// Until the user picks something, the first connected provider becomes active.
    has_navigated: bool,
}

impl Workspace {
    /// Observes every session, so observing the workspace is enough to redraw on any change.
    pub fn new(cx: &mut Context<Self>) -> Self {
        let [messenger, instagram, zalo, telegram, whatsapp] =
            ProviderId::ALL.map(|provider| cx.new(|_| Session::new(provider)));
        let subscriptions = [&messenger, &instagram, &zalo, &telegram, &whatsapp]
            .map(|session| {
                cx.observe(session, |this, _, cx| {
                    this.reconcile(cx);
                    cx.notify();
                })
            })
            .into();
        Self {
            messenger,
            instagram,
            zalo,
            telegram,
            whatsapp,
            active: ProviderId::Messenger,
            route: Route::Unified,
            unified_search: String::new(),
            unified_unread_only: false,
            unified_pins: prefs::load(PINS_KEY),
            provider_order: {
                let saved: Vec<ProviderId> = prefs::load(PROVIDER_ORDER_KEY);
                let mut order = Vec::new();
                for provider in saved.into_iter().chain(ProviderId::ALL) {
                    if !order.contains(&provider) { order.push(provider); }
                }
                order
            },
            overlay: None,
            show_info: false,
            _subscriptions: subscriptions,
            accounts: Default::default(),
            has_navigated: false,
        }
    }

    /// Starts all providers concurrently.
    pub fn start(&mut self, cx: &mut Context<Self>) {
        for provider in ProviderId::ALL {
            self.session(provider).clone().update(cx, |s, cx| s.start(cx));
        }
    }

    pub fn stop(&mut self, cx: &mut Context<Self>) {
        for provider in ProviderId::ALL {
            self.session(provider).clone().update(cx, |s, cx| s.stop(cx));
        }
    }

    pub fn session(&self, provider: ProviderId) -> &Entity<Session> {
        match provider {
            ProviderId::Messenger => &self.messenger,
            ProviderId::Instagram => &self.instagram,
            ProviderId::Zalo => &self.zalo,
            ProviderId::Telegram => &self.telegram,
            ProviderId::WhatsApp => &self.whatsapp,
        }
    }

    pub fn active_session(&self) -> &Entity<Session> {
        self.session(self.active)
    }

    /// The signed-in account of a provider.
    pub fn account(&self, provider: ProviderId, cx: &App) -> Option<AccountId> {
        let session = self.session(provider).read(cx);
        let value = session.account_id.clone().filter(|_| session.auth == AuthState::Ready)?;
        Some(AccountId { provider, value })
    }

    /// Providers with a signed-in account, in display order.
    pub fn connected(&self, cx: &App) -> Vec<ProviderId> {
        self.provider_order.iter().copied().filter(|provider| self.account(*provider, cx).is_some()).collect()
    }

    /// Reorder connected providers while retaining the order of disconnected ones.
    pub fn move_connected_provider(&mut self, provider: ProviderId, target: usize, cx: &mut Context<Self>) {
        let mut connected = self.connected(cx);
        let Some(from) = connected.iter().position(|item| *item == provider) else { return };
        if target >= connected.len() || from == target { return; }
        connected.remove(from);
        connected.insert(target, provider);
        let disconnected: Vec<_> = self.provider_order.iter().copied().filter(|item| !connected.contains(item)).collect();
        connected.extend(disconnected);
        self.provider_order = connected;
        prefs::save(PROVIDER_ORDER_KEY, &self.provider_order);
        cx.notify();
    }

    fn is_current(&self, item: &WorkspaceConversation, cx: &App) -> bool {
        self.account(item.id.account.provider, cx).as_ref() == Some(&item.id.account)
    }

    /// Runs `f` on every signed-in session.
    fn each_connected(&self, cx: &mut Context<Self>, f: impl Fn(&mut Session, &mut Context<Session>)) {
        for provider in self.connected(cx) {
            self.session(provider).clone().update(cx, &f);
        }
    }

    /// Follows sign-ins and sign-outs: moves off disconnected providers and closes what belonged
    /// to an account that is gone.
    fn reconcile(&mut self, cx: &mut Context<Self>) {
        let accounts = ProviderId::ALL.map(|provider| self.account(provider, cx));
        let old = std::mem::replace(&mut self.accounts, accounts);
        if old == self.accounts {
            return;
        }
        let index = self.active as usize;
        if old[index].is_some() && old[index] != self.accounts[index] {
            self.show_info = false;
            self.overlay.take_if(|overlay| overlay.belongs_to_account());
        }
        if let Some(Overlay::Connect(provider)) = self.overlay
            && self.accounts[provider as usize].is_some()
        {
            self.overlay = None;
        }
        let connected = self.connected(cx);
        if let Some(first) = connected.first()
            && (!self.has_navigated || !connected.contains(&self.active))
        {
            self.active = *first;
        }
        if let Route::Provider(provider) = self.route
            && !connected.contains(&provider)
        {
            self.route = Route::Unified;
        }
        if connected.is_empty() {
            self.unified_search.clear();
            self.unified_unread_only = false;
            self.has_navigated = false;
        }
    }

    pub fn navigate(&mut self, route: Route, cx: &mut Context<Self>) {
        if let Route::Provider(provider) = route {
            if self.account(provider, cx).is_none() {
                return;
            }
            self.active = provider;
        }
        self.has_navigated = true;
        self.route = route;
        if route == Route::Unified {
            self.each_connected(cx, |session, cx| {
                if session.unread_only {
                    session.set_unread_only(false, cx);
                }
                if session.selected_folder != InboxFolder::Chats {
                    session.switch_folder(InboxFolder::Chats, cx);
                }
            });
        }
        cx.notify();
    }

    /// The unified inbox after its search and unread filters, pinned first.
    pub fn conversations(&self, cx: &App) -> Vec<WorkspaceConversation> {
        sorted_inbox(&self.rows(cx), &self.unified_search, self.unified_unread_only, &self.unified_pins)
    }

    /// Every loaded conversation regardless of filters; feeds the quick switcher.
    pub fn all_conversations(&self, cx: &App) -> Vec<WorkspaceConversation> {
        sorted_inbox(&self.rows(cx), "", false, &[])
    }

    fn rows(&self, cx: &App) -> Vec<WorkspaceConversation> {
        ProviderId::ALL
            .into_iter()
            .filter_map(|provider| Some((self.account(provider, cx)?, self.session(provider).read(cx))))
            .flat_map(|(account, session)| {
                inbox::unified_rows(session).iter().map(move |conversation| WorkspaceConversation {
                    id: WorkspaceConversationId { account: account.clone(), value: conversation.id.clone() },
                    conversation: conversation.clone(),
                })
            })
            .collect()
    }

    pub fn is_pinned(&self, item: &WorkspaceConversation) -> bool {
        self.unified_pins.contains(&item.id.storage_key())
    }

    pub fn set_pinned(&mut self, item: &WorkspaceConversation, on: bool, cx: &mut Context<Self>) {
        if !self.is_current(item, cx) || self.is_pinned(item) == on {
            return;
        }
        let key = item.id.storage_key();
        if on {
            self.unified_pins.push(key);
        } else {
            self.unified_pins.retain(|pin| *pin != key);
        }
        prefs::save(PINS_KEY, &self.unified_pins);
        cx.notify();
    }

    pub fn select(&mut self, item: &WorkspaceConversation, cx: &mut Context<Self>) {
        if !self.is_current(item, cx) {
            return;
        }
        let provider = item.id.account.provider;
        if self.route != Route::Provider(provider) {
            self.route = Route::Unified;
        }
        self.open_chat(provider, item.id.value.clone(), cx);
    }

    fn open_chat(&mut self, provider: ProviderId, thread_id: String, cx: &mut Context<Self>) {
        self.active = provider;
        self.has_navigated = true;
        self.session(provider).clone().update(cx, |session, cx| {
            // The folder that is open already lists this thread when a provider inbox is shown.
            if session.selected_folder != InboxFolder::Chats && !session.threads.iter().any(|t| t.id == thread_id) {
                session.switch_folder(InboxFolder::Chats, cx);
            }
            session.select_thread(thread_id, cx);
        });
        cx.notify();
    }

    /// Opens a conversation from a notification or the tray.
    pub fn open_external(&mut self, account: &AccountId, thread_id: &str, cx: &mut Context<Self>) {
        if self.account(account.provider, cx).as_ref() != Some(account) {
            return;
        }
        self.route = Route::Unified;
        self.overlay = None;
        self.open_chat(account.provider, thread_id.to_owned(), cx);
    }

    /// Ctrl+1 to Ctrl+9.
    pub fn select_index(&mut self, index: usize, cx: &mut Context<Self>) {
        match self.route {
            Route::Unified => {
                if let Some(item) = self.conversations(cx).get(index) {
                    self.select(item, cx);
                }
            }
            Route::Provider(provider) => {
                let threads = self.session(provider).read(cx).visible_threads();
                if let Some(thread) = threads.into_iter().nth(index) {
                    self.open_chat(provider, thread.id, cx);
                }
            }
        }
    }

    pub fn load_more_unified(&mut self, cx: &mut Context<Self>) {
        self.each_connected(cx, |session, cx| {
            if session.has_more_threads && !session.is_loading_more_threads {
                session.load_more_threads(cx);
            }
        });
    }

    pub fn has_more_unified(&self, cx: &App) -> bool {
        self.connected(cx).into_iter().any(|provider| self.session(provider).read(cx).has_more_threads)
    }

    pub fn set_unified_search(&mut self, query: String, cx: &mut Context<Self>) {
        self.unified_search = query;
        cx.notify();
    }

    pub fn set_unified_unread_only(&mut self, on: bool, cx: &mut Context<Self>) {
        self.unified_unread_only = on;
        if on {
            self.each_connected(cx, |session, cx| {
                // The other providers already load their unread threads with the inbox.
                if session.provider == ProviderId::Instagram {
                    crate::instagram::load_unread(session, cx);
                }
            });
        }
        cx.notify();
    }

    pub fn unread_total(&self, cx: &App) -> usize {
        self.connected(cx).into_iter().map(|provider| self.session(provider).read(cx).unread_total).sum()
    }

    /// Worst connection state across signed-in accounts.
    pub fn connection(&self, cx: &App) -> ConnectionState {
        let severity = |state: &ConnectionState| match state {
            ConnectionState::Online => 0,
            ConnectionState::Syncing => 1,
            ConnectionState::Reconnecting => 2,
            ConnectionState::Offline => 3,
            ConnectionState::Failed => 4,
            ConnectionState::Expired => 5,
        };
        self.connected(cx)
            .into_iter()
            .map(|provider| self.session(provider).read(cx).connection)
            .max_by_key(severity)
            .unwrap_or_default()
    }

    pub fn sync_all(&mut self, cx: &mut Context<Self>) {
        self.each_connected(cx, |session, cx| session.force_sync(cx));
    }

    pub fn open_overlay(&mut self, overlay: Overlay, cx: &mut Context<Self>) {
        self.overlay = Some(overlay);
        cx.notify();
    }

    pub fn close_overlay(&mut self, cx: &mut Context<Self>) {
        self.overlay = None;
        cx.notify();
    }

    pub fn toggle_info(&mut self, cx: &mut Context<Self>) {
        self.show_info = !self.show_info;
        cx.notify();
    }
}

#[cfg(test)]
#[path = "workspace_tests.rs"]
mod tests;
