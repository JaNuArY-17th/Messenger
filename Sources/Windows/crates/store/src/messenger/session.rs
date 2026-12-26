//! Startup, activation of an account, the event loop, saving of credentials, and sign-out.

use std::collections::HashSet;
use std::time::Duration;

use gpui_kit::*;
use messenger_core::api::BackendClient;
use messenger_core::api::messenger::{LoginResult, MessengerApi, SessionCredentials, SyncEventBatch, ThreadPage};
use messenger_core::model::*;
use messenger_core::process::{BackendProcess, ProcessError};
use messenger_core::secrets::{SessionStore, StoredSession};
use messenger_core::transport::BackendError;
use messenger_core::usecase::backoff::RetryBackoff;
use messenger_core::usecase::cookies::validated_cookies;

use super::*;
use crate::{RestoreUi, Session, ThreadLoadState};

const SAVE_INTERVAL: Duration = Duration::from_secs(60);

/// Starts the helper and restores the saved session. On an expired session, asks to sign in.
pub(crate) fn start(s: &mut Session, cx: &mut Context<Session>) {
    if s.auth == AuthState::Ready {
        if s.connection == crate::ConnectionState::Expired {
            show_sign_in(s, RestoreError::Expired, cx);
        }
        return;
    }
    if state(s).startup.is_some() {
        return;
    }
    s.auth = AuthState::Loading;
    cx.notify();
    let process = state(s).process.clone();
    let task = cx.spawn(async move |this, cx| {
        let result = match ensure_ready(&process).await {
            Ok(client) => restore_session(&this, client, session_store(&process), cx).await,
            Err(error) => Err(RestoreError::Process(error.to_string())),
        };
        this.update(cx, |s, cx| {
            state_mut(s).startup = None;
            if let Err(error) = result {
                show_sign_in(s, error, cx);
            }
        })
        .ok();
    });
    state_mut(s).startup = Some(task);
}

/// Starts the helper if needed, giving a slow one a second chance.
pub(super) async fn ensure_ready(process: &BackendProcess) -> Result<BackendClient, ProcessError> {
    match process.start().await {
        Err(ProcessError::NotReady) => process.restart().await?,
        result => result?,
    }
    process.client(None).ok_or(ProcessError::NotReady)
}

/// Messenger's data folder is the data root, where all sessions are saved.
pub(super) fn session_store(process: &BackendProcess) -> Result<SessionStore, ProcessError> {
    process.data_dir().map(SessionStore::new)
}

pub(super) enum RestoreError {
    NoSession,
    /// Messenger rejected the saved session.
    Rejected,
    /// The session stopped working while the app was running.
    Expired,
    Verification(String),
    Process(String),
    Failed(String),
}

impl RestoreError {
    /// Whether only the user can fix it. Anything else may pass by itself.
    fn needs_user(&self) -> bool {
        matches!(self, Self::NoSession | Self::Rejected | Self::Expired | Self::Verification(_))
    }

    fn prompt(self) -> AuthPromptInfo {
        let sign_in = |message| AuthPromptInfo {
            stage: "nativeLogin".into(),
            title: text("Đăng nhập Messenger", "Sign in to Messenger"),
            message,
            ..Default::default()
        };
        let failure = |title, message, error| AuthPromptInfo {
            stage: "startupError".into(),
            title,
            message,
            error_message: Some(error),
            ..Default::default()
        };
        match self {
            Self::NoSession => sign_in(String::new()),
            Self::Rejected => sign_in(text("Vui lòng đăng nhập lại.", "Please sign in again.")),
            Self::Expired => sign_in(text(
                "Phiên Messenger của bạn cần được làm mới.",
                "Your Messenger session needs to be refreshed.",
            )),
            Self::Verification(error) => failure(
                text("Cần xác minh tài khoản", "Account verification required"),
                text(
                    "Hãy xác minh tài khoản Messenger trong trình duyệt rồi thử lại.",
                    "Verify your Messenger account in a browser, then retry.",
                ),
                error,
            ),
            Self::Process(error) => failure(
                text("Không thể khởi động Messenger", "Messenger backend unavailable"),
                text("Hãy thử lại.", "Try again."),
                error,
            ),
            Self::Failed(error) => failure(
                text("Không thể khôi phục phiên", "Unable to restore session"),
                text("Kiểm tra kết nối mạng rồi thử lại.", "Check your connection, then retry."),
                error,
            ),
        }
    }
}

/// Shows the sign-in screen. Saved credentials stay, because a retry may still succeed.
pub(super) fn show_sign_in(s: &mut Session, error: RestoreError, cx: &mut Context<Session>) {
    recovery::stop(s);
    let live = live_mut(s);
    live.events = None;
    live.persistence = None;
    s.auth = AuthState::NeedsAuth(error.prompt());
    cx.notify();
}

pub(super) async fn restore_session(
    this: &WeakEntity<Session>,
    client: BackendClient,
    store: Result<SessionStore, ProcessError>,
    cx: &mut AsyncApp,
) -> Result<(), RestoreError> {
    let failed = |error: BackendError| RestoreError::Failed(error.to_string());
    let store = store.map_err(|error| RestoreError::Failed(error.to_string()))?;
    let saved = cx.background_spawn(async move { store.load(ProviderId::Messenger) }).await;
    let saved = saved.map_err(|error| RestoreError::Failed(error.to_string()))?;
    let saved = saved.filter(|saved| !saved.cookies.is_empty()).ok_or(RestoreError::NoSession)?;
    let api = MessengerApi::new(client.clone());
    let login = cx
        .background_spawn(async move { api.login(&saved.cookies, &saved.platform, saved.native_session.as_ref()).await })
        .await
        .map_err(|error| match error {
            BackendError::Http { status: 401, .. } => RestoreError::Rejected,
            BackendError::Http { status: 403, message, .. } => RestoreError::Verification(message),
            error => failed(error),
        })?;
    let account = open_account(this, client, login.into(), cx).await.map_err(failed)?;
    this.update(cx, |s, cx| activate(s, account, cx)).ok();
    Ok(())
}

#[derive(Default)]
pub(super) struct Identity {
    pub account_id: String,
    pub name: String,
    pub username: String,
    pub avatar_url: Option<String>,
}

impl From<LoginResult> for Identity {
    fn from(login: LoginResult) -> Self {
        Self {
            account_id: login.user_id.to_string(),
            name: login.name,
            username: login.username,
            avatar_url: login.avatar_url,
        }
    }
}

/// A signed-in account with the first data to show.
pub(super) struct Account {
    pub client: BackendClient,
    pub identity: Identity,
    pub cursor: i64,
    pub folder: InboxFolder,
    pub page: ThreadPage,
}

/// Loads what [`activate`] needs. The cursor comes first, so no event after the page is missed.
pub(super) async fn open_account(
    this: &WeakEntity<Session>,
    client: BackendClient,
    identity: Identity,
    cx: &mut AsyncApp,
) -> Result<Account, BackendError> {
    let (folder, unread_only) =
        this.read_with(cx, |s, _| (s.selected_folder, s.unread_only)).unwrap_or_default();
    let client = client.scoped(&identity.account_id);
    let api = MessengerApi::new(client.clone());
    let (cursor, page) = cx
        .background_spawn(async move {
            let cursor = api.current_event_cursor().await?;
            Ok((cursor, api.thread_page(folder, None, unread_only, inbox::PAGE_SIZE).await?))
        })
        .await?;
    Ok(Account { client, identity, cursor, folder, page })
}

pub(super) fn deferred_key(account: &str) -> String {
    format!("messenger:{account}:history-deferred")
}

/// Shows an account and starts its background tasks. Runs again for the same account after the
/// helper restarted; loaded conversations and unfinished sends then stay.
pub(super) fn activate(s: &mut Session, account: Account, cx: &mut Context<Session>) {
    let Account { client, identity, cursor, folder, page } = account;
    let id = identity.account_id;
    if s.account_id.as_ref() != Some(&id) {
        clear_account(s);
        crate::media::clear();
    }
    state_mut(s).client = Some(client);
    let live = live_mut(s);
    live.typing.reset();
    live.history = None;
    live.history_deferred = crate::prefs::load(&deferred_key(&id));
    s.blocked_ids = crate::prefs::load(&inbox::blocked_key(&id));
    s.profile = Some(MessagingProfile {
        name: identity.name,
        avatar_url: identity.avatar_url.filter(|url| !url.is_empty()),
        username: Some(identity.username),
        nickname: None,
    });
    s.account_id = Some(id);
    s.auth = AuthState::Ready;
    s.login = Default::default();
    s.restore = RestoreUi::default();
    inbox::load_pins(s);
    if s.selected_folder == folder {
        inbox::apply_first_page(s, page, Vec::new(), folder, cx);
    }
    if !s.pinned_ids.is_empty() || s.selected_folder != folder {
        inbox::refresh(s, cx);
    }
    restore::watch_status(s, cx);
    recovery::start(s, cx);
    start_events(s, cursor, cx);
    start_profile_refresh(s, cx);
    start_persistence(s, cx);
    if let Some(open) = s.selected_thread_id.clone() {
        select_thread(s, open, cx);
    }
    cx.notify();
}

/// Forgets the account in memory. Dropping `Live` cancels its tasks.
fn clear_account(s: &mut Session) {
    let state = state_mut(s);
    state.client = None;
    state.epoch += 1;
    state.live = Live::default();

    s.account_id = None;
    s.profile = None;
    s.connection = Default::default();
    s.restore = Default::default();
    s.engine = Default::default();

    s.threads.clear();
    s.search_query.clear();
    s.remote_results.clear();
    s.is_searching_remote = false;
    s.is_loading_threads = false;
    s.is_loading_more_threads = false;
    s.has_more_threads = false;
    s.pinned_ids.clear();
    s.blocked_ids.clear();
    s.unread_total = 0;
    s.thread_action_error = None;

    s.selected_thread_id = None;
    s.header = None;
    s.messages.clear();
    s.grouping.clear();
    s.load_state = ThreadLoadState::Idle;
    s.is_loading_older = false;
    s.has_more_before = false;
    s.history_needs_retry = false;
    s.is_other_typing = false;
    s.typing_senders.clear();
    s.participants.clear();
    s.is_loading_participants = false;
    s.participant_results.clear();
    s.participant_error = None;

    s.draft.clear();
    s.draft_mentions.clear();
    s.editing = None;
    s.replying_to = None;
    s.pasted_images.clear();
    s.is_sending_file = false;
    s.send_error = None;
    s.uncertain_sends.clear();

    s.stickers.clear();
    s.sticker_packs.clear();
    s.pack_stickers.clear();
    s.recent_gifs.clear();
    s.remote_gifs.clear();
    s.giphy_enabled = false;
    s.is_loading_media = false;
    s.media_error = None;
    s.media_partial = false;

    s.new_chat_results.clear();
    s.is_searching_new_chat = false;
    s.group_selection.clear();
    s.is_creating_group = false;
    s.new_chat_error = None;

    s.reaction_details.clear();
    s.is_loading_reactions = false;
    s.forward_targets.clear();
    s.is_loading_forward_targets = false;
    s.is_forwarding = false;
    s.forward_error = None;
    s.forward_outcomes.clear();
}

/// Stops all work and the helper. Unsaved drafts are written first; credentials stay.
pub(crate) fn stop(s: &mut Session, cx: &mut Context<Session>) {
    let drafts = drafts::unsaved(s);
    let api = state(s).client.clone().map(MessengerApi::new);
    let process = state(s).process.clone();
    let state = state_mut(s);
    state.startup = None;
    state.login = None;
    state.login_step = None;
    clear_account(s);
    s.auth = AuthState::Loading;
    s.login = Default::default();
    cx.emit(crate::SessionEvent::DraftReplaced);
    cx.notify();
    cx.background_spawn(async move {
        if let Some(api) = api {
            for (thread, body) in drafts {
                let _ = api.save_draft(&thread, &body).await;
            }
        }
        let _ = process.stop().await;
    })
    .detach();
}

pub(crate) fn sign_out(s: &mut Session, cx: &mut Context<Session>) {
    let api = state(s).client.clone().map(MessengerApi::new);
    // On this thread, so that it cannot race with a save.
    let deleted = session_store(&state(s).process).map(|store| store.delete(ProviderId::Messenger));
    let state = state_mut(s);
    state.login = None;
    state.login_step = None;
    clear_account(s);
    crate::media::clear();
    let mut prompt = RestoreError::NoSession.prompt();
    prompt.message = text(
        "Kết nối tài khoản Messenger để tải đoạn chat.",
        "Connect your Messenger account to load conversations.",
    );
    if let Ok(Err(error)) = deleted {
        prompt.error_message = Some(error.to_string());
    }
    s.auth = AuthState::NeedsAuth(prompt);
    s.login = Default::default();
    cx.emit(crate::SessionEvent::DraftReplaced);
    cx.notify();
    if let Some(api) = api {
        cx.background_spawn(async move { api.logout().await.ok() }).detach();
    }
}

// ---------------------------------------------------------------------------------------------
// Events

fn start_events(s: &mut Session, cursor: i64, cx: &mut Context<Session>) {
    let task = spawn_job(s, cx, async move |job, cx| {
        composer::reload_uncertain(&job, cx).await;
        let mut cursor = cursor.max(0);
        let mut backoff = RetryBackoff::default();
        loop {
            match poll_events(&job, &mut cursor, cx).await {
                Ok(true) => backoff.reset(),
                Ok(false) => return,
                Err(_) => {
                    if !is_healthy(&job, cx).await && !restart_helper(&job, cx).await {
                        return;
                    }
                    sleep(cx, backoff.next_delay()).await;
                }
            }
        }
    });
    live_mut(s).events = task;
}

/// What a batch of events asks to reload.
#[derive(Debug, Default, PartialEq)]
pub(super) struct Changes {
    pub everything: bool,
    pub threads: HashSet<ThreadId>,
    pub typing: HashSet<ThreadId>,
}

impl Changes {
    pub fn new(batch: &SyncEventBatch) -> Self {
        let mut changes = Self { everything: batch.reset_required, ..Default::default() };
        for event in &batch.events {
            match event.thread_id.strip_prefix("typing:") {
                Some(id) => changes.typing.insert(id.to_owned()),
                None => changes.threads.insert(event.thread_id.clone()),
            };
        }
        changes
    }
}

/// The cursor after a batch was handled. Only a reset may move it back.
pub(super) fn committed_cursor(previous: i64, received: i64, reset: bool) -> i64 {
    if reset { received.max(0) } else { previous.max(received) }
}

/// Waits for events and reloads what changed. The cursor moves only after that succeeded.
/// `false` once the account is gone.
async fn poll_events(job: &Job, cursor: &mut i64, cx: &mut AsyncApp) -> Result<bool, BackendError> {
    let after = *cursor;
    let batch = job.call(cx, move |api| async move { api.events(after, 250).await }).await?;
    let selected = job.apply(cx, |s, cx| {
        if let Some(link) = &batch.connection_status {
            recovery::observe_link(s, link, cx);
        }
        s.selected_thread_id.clone()
    });
    let Some(selected) = selected else { return Ok(false) };
    let changes = Changes::new(&batch);
    if changes.everything || !changes.threads.is_empty() {
        inbox::load(job, cx).await?;
        if let Some(open) = selected.filter(|id| changes.everything || changes.threads.contains(id)) {
            conversation::load_latest(job, &open, cx).await?;
            conversation::refresh_typing(job, &open, cx).await?;
        }
    } else if let Some(open) = selected.filter(|id| changes.typing.contains(id)) {
        conversation::refresh_typing(job, &open, cx).await?;
    }
    *cursor = committed_cursor(after, batch.cursor, batch.reset_required);
    Ok(true)
}

async fn is_healthy(job: &Job, cx: &mut AsyncApp) -> bool {
    for attempt in 0..3 {
        if attempt > 0 {
            sleep(cx, Duration::from_millis(400)).await;
        }
        if job.api.client.health().await.is_ok_and(|health| health.status == "ready") {
            return true;
        }
    }
    false
}

/// Restarts the helper and signs in again. Returns whether the calling event loop should go on:
/// on success a new loop has taken over. A passing failure keeps the loaded chats on screen.
async fn restart_helper(job: &Job, cx: &mut AsyncApp) -> bool {
    let Some(process) = job.apply(cx, |s, _| state(s).process.clone()) else { return false };
    if process.restart().await.is_err() {
        return true;
    }
    let Some(client) = process.client(None) else { return true };
    match restore_session(&job.this, client, session_store(&process), cx).await {
        Ok(()) => false,
        Err(error) if error.needs_user() => {
            job.apply(cx, |s, cx| show_sign_in(s, error, cx));
            false
        }
        Err(_) => true,
    }
}

// ---------------------------------------------------------------------------------------------
// Profile and credentials

/// The avatar can become available a while after sign-in.
fn start_profile_refresh(s: &mut Session, cx: &mut Context<Session>) {
    let task = spawn_job(s, cx, async move |job, cx| {
        for delay in [0, 2, 5, 15, 60] {
            sleep(cx, Duration::from_secs(delay)).await;
            let Ok(profile) = job.call(cx, |api| async move { api.profile(false).await }).await else { continue };
            if profile.account_id != job.account {
                return;
            }
            if !profile.avatar_url.is_empty() {
                job.apply(cx, |s, _| s.profile.get_or_insert_default().avatar_url = Some(profile.avatar_url));
                return;
            }
        }
    });
    live_mut(s).profile = task;
}

fn start_persistence(s: &mut Session, cx: &mut Context<Session>) {
    let task = spawn_job(s, cx, async move |job, cx| {
        loop {
            sleep(cx, SAVE_INTERVAL).await;
            let Some(store) = job.apply(cx, |s, _| session_store(&state(s).process).ok()) else { return };
            let Some(store) = store else { continue };
            let Ok(fresh) = job.call(cx, |api| async move { api.session_credentials().await }).await else { continue };
            let (account, reader) = (job.account.clone(), store.clone());
            let update = cx
                .background_spawn(async move {
                    let saved = reader.load(ProviderId::Messenger).ok().flatten();
                    refreshed_session(saved.as_ref(), fresh, &account)
                })
                .await;
            if let Some(session) = update {
                // On the main thread, so that a sign-out cannot be undone by a late save. A failed
                // save is retried at the next interval.
                job.apply(cx, |_, _| store.save(ProviderId::Messenger, &session).ok());
            }
        }
    });
    live_mut(s).persistence = task;
}

/// The session to save, or `None` when nothing changed or the cookies are incomplete.
pub(super) fn refreshed_session(
    saved: Option<&StoredSession>,
    fresh: SessionCredentials,
    account: &str,
) -> Option<StoredSession> {
    if fresh.user_id.to_string() != account
        || fresh.cookies.get("c_user") != Some(account)
        || validated_cookies(ProviderId::Messenger, &fresh.cookies).is_none()
    {
        return None;
    }
    let session = StoredSession {
        platform: fresh.platform,
        cookies: fresh.cookies,
        native_session: fresh.native_session.or_else(|| saved.and_then(|saved| saved.native_session.clone())),
        account_id: Some(account.to_owned()),
    };
    (saved != Some(&session)).then_some(session)
}
