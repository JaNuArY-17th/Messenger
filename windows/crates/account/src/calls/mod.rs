//! Audio and video calls on the providers' own web clients, one WebView2 profile per account.
mod script;
mod session;
mod site;
mod view;

use std::collections::HashMap;

use gpui_kit::*;
use messenger_core::model::{AccountId, CallDestination, CallKind, ProviderId};
use messenger_store::Workspace;

use session::{CallSession, Ringing};

pub enum CallEvent {
    /// Someone is calling this account. The text names the caller, or the provider when unknown.
    Incoming(AccountId, String),
}

/// Keeps one call session per signed-in Messenger and Instagram account.
pub struct CallController {
    workspace: Entity<Workspace>,
    sessions: HashMap<AccountId, (Entity<CallSession>, Subscription)>,
    stopped: bool,
    _subscriptions: Vec<Subscription>,
}

impl EventEmitter<CallEvent> for CallController {}

impl CallController {
    pub fn new(workspace: Entity<Workspace>, cx: &mut Context<Self>) -> Self {
        let mut subscriptions = vec![cx.observe(&workspace, |this, _, cx| this.reconcile(cx))];
        for provider in [ProviderId::Messenger, ProviderId::Instagram] {
            let session = workspace.read(cx).session(provider).clone();
            subscriptions.push(cx.observe(&session, |this, _, cx| this.reconcile(cx)));
        }
        // Accounts may already be signed in.
        let this = cx.weak_entity();
        cx.defer(move |cx| drop(this.update(cx, |this, cx| this.reconcile(cx))));
        Self { workspace, sessions: HashMap::new(), stopped: false, _subscriptions: subscriptions }
    }

    /// Opens a session for every new account and erases those of accounts that signed out.
    fn reconcile(&mut self, cx: &mut Context<Self>) {
        if self.stopped {
            return;
        }
        let workspace = self.workspace.read(cx);
        let wanted: Vec<AccountId> = [ProviderId::Messenger, ProviderId::Instagram]
            .into_iter()
            .filter_map(|provider| {
                let value = workspace.session(provider).read(cx).account_id.clone()?;
                Some(AccountId { provider, value })
            })
            .collect();
        self.sessions.retain(|account, (session, _)| {
            let keep = wanted.contains(account);
            if !keep {
                session.update(cx, |session, cx| session.stop(true, cx));
            }
            keep
        });
        for account in wanted {
            if self.sessions.contains_key(&account) {
                continue;
            }
            let fetcher = self.workspace.read(cx).session(account.provider).read(cx).media_fetcher();
            let session = cx.new(|cx| CallSession::new(account.clone(), fetcher, cx));
            let subscription = cx.subscribe(&session, |_, session, _: &Ringing, cx| {
                // With the app in front the window comes up by itself; the shell notifies otherwise.
                if cx.active_window().is_some() {
                    session.update(cx, |session, cx| session.show(cx));
                }
                let account = session.read(cx).account().clone();
                let caller = account.provider.title().to_owned();
                cx.emit(CallEvent::Incoming(account, caller));
            });
            self.sessions.insert(account, (session, subscription));
        }
    }

    /// Opens the call window and starts the call, or shows the call already in progress.
    pub fn start(&mut self, destination: CallDestination, kind: CallKind, cx: &mut Context<Self>) {
        self.reconcile(cx);
        if let Some((busy, _)) = self.sessions.values().find(|(session, _)| session.read(cx).is_busy()) {
            busy.update(cx, |session, cx| session.show(cx));
            return;
        }
        if let Some((session, _)) = self.sessions.get(&destination.account) {
            session.update(cx, |session, cx| session.start(destination, kind, cx));
        }
    }

    /// Brings an account's call window forward; for notification clicks.
    pub fn show(&mut self, account: &AccountId, cx: &mut Context<Self>) {
        if let Some((session, _)) = self.sessions.get(account) {
            session.update(cx, |session, cx| session.show(cx));
        }
    }

    /// Closes every call page. Call before quitting.
    pub fn stop(&mut self, cx: &mut Context<Self>) {
        self.stopped = true;
        for (_, (session, _)) in self.sessions.drain() {
            session.update(cx, |session, cx| session.stop(false, cx));
        }
    }
}
