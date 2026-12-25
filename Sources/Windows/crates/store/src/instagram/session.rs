//! Sign-in, saved cookies and the polling loop that keeps the session current.
use std::time::Duration;

use anyhow::{Context as _, bail};
use gpui_kit::*;
use messenger_core::api::BackendError;
use messenger_core::model::*;
use messenger_core::process::BackendProcess;
use messenger_core::secrets::{Cookies, SessionStore, StoredSession};
use messenger_core::usecase::backoff::RetryBackoff;
use messenger_core::usecase::cookies::validated_cookies;

use super::conversation::load_messages;
use super::inbox::{refresh_inbox, refresh_outbox};
use super::{Live, api, composer, is_new, live, live_mut};
use crate::remote::{self, Job, core, core_mut, is_open, sleep, text};
use crate::{ConnectionState, LoginRequest, Session, network};

const PROVIDER: ProviderId = ProviderId::Instagram;
const POLL: Duration = Duration::from_secs(2);
/// Polls between reloads that happen even without a new revision.
const FULL_REFRESH: u32 = 30;

fn saved_sessions(process: &BackendProcess) -> anyhow::Result<SessionStore> {
    Ok(SessionStore::new(process.data_dir()?))
}

fn sign_in_title() -> String {
    text("Đăng nhập Instagram", "Sign in to Instagram")
}

fn verify_title() -> String {
    text("Xác minh tài khoản Instagram", "Verify your Instagram account")
}

fn verify_message() -> String {
    text(
        "Mở Instagram trong trình duyệt để hoàn tất xác minh, rồi thử lại.",
        "Open Instagram in a browser to complete verification, then retry.",
    )
}

fn expired_message() -> String {
    text("Phiên đăng nhập Instagram đã hết hạn.", "Your Instagram session has expired.")
}

/// What the sign-in screen says when the saved session could not be restored.
fn restore_prompt(error: &anyhow::Error) -> AuthState {
    let (title, message) = match error.downcast_ref::<BackendError>().and_then(BackendError::status) {
        Some(401) => (sign_in_title(), expired_message()),
        Some(403) => (verify_title(), verify_message()),
        _ => (
            text("Instagram tạm thời không khả dụng", "Instagram temporarily unavailable"),
            text(
                "Kiểm tra kết nối và thử lại. Phiên đã lưu vẫn được giữ.",
                "Check your connection and retry. Your saved session is still kept.",
            ),
        ),
    };
    remote::needs_auth(PROVIDER, title, message, Some(error.to_string()))
}

pub(crate) fn start(s: &mut Session, cx: &mut Context<Session>) {
    if s.auth == AuthState::Ready && core(s).process.is_running() {
        return;
    }
    s.auth = AuthState::Loading;
    cx.notify();
    let process = core(s).process.clone();
    let task = cx.spawn(async move |this, cx| {
        let saved = async {
            process.start().await?;
            let client = process.client(None).context("the backend is not running")?;
            this.update(cx, |s, _| core_mut(s).client = Some(client))?;
            blocking::unblock(move || Ok(saved_sessions(&process)?.load(PROVIDER)?)).await
        };
        let auth = match saved.await {
            Ok(Some(saved)) => match connect(&this, cx, saved.cookies, false).await {
                Ok(()) => return,
                Err(error) => restore_prompt(&error),
            },
            Ok(None) => remote::needs_auth(PROVIDER, sign_in_title(), String::new(), None),
            Err(error) => remote::needs_auth(
                PROVIDER,
                text("Instagram không khả dụng", "Instagram unavailable"),
                text("Kiểm tra dịch vụ nền rồi thử lại.", "Check the local backend and try again."),
                Some(anyhow::Error::to_string(&error)),
            ),
        };
        let _ = this.update(cx, |s, cx| {
            s.auth = auth;
            cx.notify();
        });
    });
    core_mut(s).startup = Some(task);
}

/// Signs in with cookies and starts loading. Saves them first when they are new.
async fn connect(this: &WeakEntity<Session>, cx: &mut AsyncApp, cookies: Cookies, save: bool) -> anyhow::Result<()> {
    let (client, process, logout) = this.update(cx, |s, _| {
        let core = core_mut(s);
        (core.client.clone(), core.process.clone(), core.logout.take())
    })?;
    if let Some(logout) = logout {
        let _ = logout.recv().await;
    }
    let client = client.context("the backend is not running")?;
    let sent = cookies.clone();
    let login = cx.background_spawn(async move { api(client).login(&sent).await }).await?;
    if login.user_id <= 0 {
        bail!(text("Hãy đăng nhập lại Instagram.", "Sign in to Instagram again."));
    }
    let account = login.user_id.to_string();
    if save {
        save_cookies(process, cookies.clone(), account.clone()).await?;
    }
    this.update(cx, |s, cx| {
        let profile = MessagingProfile {
            name: login.name,
            avatar_url: Some(login.avatar_url).filter(|url| !url.is_empty()),
            username: Some(login.username).filter(|name| !name.is_empty()),
            nickname: None,
        };
        if s.account_id.as_ref() != Some(&account) {
            *live_mut(s) = Live::default();
        }
        remote::activate(s, account, profile, cx);
        s.connection = ConnectionState::Online;
        live_mut(s).saved_cookies = cookies;
        start_events(s, cx);
        remote::live_mut(s).network = Some(network::watch(cx, |s, online, cx| {
            if online {
                start_events(s, cx);
            } else {
                s.connection = ConnectionState::Offline;
                cx.notify();
            }
        }));
    })
}

async fn save_cookies(process: BackendProcess, cookies: Cookies, account: String) -> anyhow::Result<()> {
    blocking::unblock(move || {
        let session = StoredSession {
            platform: PROVIDER.as_str().into(),
            cookies,
            native_session: None,
            account_id: Some(account),
        };
        Ok(saved_sessions(&process)?.save(PROVIDER, &session)?)
    })
    .await
}

pub(crate) fn sign_in(s: &mut Session, request: LoginRequest, cx: &mut Context<Session>) {
    let LoginRequest::Cookies(raw) = request else { return };
    if s.login.busy {
        return;
    }
    let mut cookies = Cookies::default();
    for (name, value) in raw {
        cookies.insert(name, value);
    }
    s.login.error = None;
    cx.notify();
    let Some(cookies) = validated_cookies(PROVIDER, &cookies) else {
        s.login.error = Some(text(
            "Thiếu cookie sessionid, csrftoken hoặc ds_user_id.",
            "The sessionid, csrftoken or ds_user_id cookie is missing.",
        ));
        return;
    };
    s.login.busy = true;
    let task = cx.spawn(async move |this, cx| {
        let result = connect(&this, cx, cookies, true).await;
        let _ = this.update(cx, |s, cx| {
            s.login.busy = false;
            s.login.error = result.err().map(|error| error.to_string());
            cx.notify();
        });
    });
    core_mut(s).login = Some(task);
}

pub(crate) fn cancel_sign_in(s: &mut Session, cx: &mut Context<Session>) {
    core_mut(s).login = None;
    s.login = Default::default();
    cx.notify();
}

/// Ends everything that runs for the account.
fn clear(s: &mut Session, cx: &mut Context<Session>) {
    composer::stop_typing(s, cx);
    *live_mut(s) = Live::default();
    let core = core_mut(s);
    core.startup = None;
    core.login = None;
    remote::clear_account(s, cx);
}

pub(crate) fn stop(s: &mut Session, cx: &mut Context<Session>) {
    clear(s, cx);
    s.auth = AuthState::Loading;
    let core = core_mut(s);
    core.client = None;
    let process = core.process.clone();
    cx.background_spawn(async move { process.stop().await.ok() }).detach();
}

pub(crate) fn sign_out(s: &mut Session, cx: &mut Context<Session>) {
    let client = core(s).client.clone().zip(s.account_id.clone()).map(|(client, account)| client.scoped(account));
    // On this thread, so that it cannot delete the session of a later sign-in.
    let deleted = saved_sessions(&core(s).process).and_then(|store| Ok(store.delete(PROVIDER)?));
    clear(s, cx);
    crate::media::clear();
    let error = deleted.err().map(|error| error.to_string());
    s.auth = remote::needs_auth(PROVIDER, sign_in_title(), String::new(), error);
    if let Some(client) = client {
        let (done, logout) = async_channel::bounded::<()>(1);
        core_mut(s).logout = Some(logout);
        cx.background_spawn(async move {
            let _ = api(client).logout().await;
            drop(done);
        })
        .detach();
    }
}

// ---------------------------------------------------------------------------------------------
// Polling

pub(super) fn start_events(s: &mut Session, cx: &mut Context<Session>) {
    let task = remote::spawn(s, cx, async |job, cx| {
        refresh_inbox(job, cx).await?;
        refresh_outbox(job, cx).await?;
        let mut poll = Poll { revision: None, ticks: 0, backoff: RetryBackoff::new(POLL, Duration::from_secs(60)) };
        loop {
            poll.once(job, cx).await?;
            poll.ticks += 1;
            sleep(cx, POLL).await;
        }
    });
    remote::live_mut(s).events = task;
}

struct Poll {
    revision: Option<i64>,
    ticks: u32,
    backoff: RetryBackoff,
}

impl Poll {
    /// `None` ends the loop: the session expired or belongs to another account.
    async fn once(&mut self, job: &Job, cx: &mut AsyncApp) -> Option<()> {
        let answer = job
            .call(cx, |client| async move {
                let api = api(client);
                let status = api.status().await?;
                let revision = api.revision().await?;
                Ok::<_, BackendError>((status, revision))
            })
            .await;
        let Ok((status, revision)) = answer else {
            job.apply(cx, |s, _| s.connection = ConnectionState::Offline)?;
            return self.revive(job, cx).await;
        };
        self.backoff.reset();
        if status == "expired" || status == "verification_required" {
            expire(job, cx, status == "verification_required");
            return None;
        }
        if self.ticks >= FULL_REFRESH {
            keep_cookies(job, cx).await?;
        }
        if let Some(id) = job.apply(cx, |s, _| s.selected_thread_id.clone())?.filter(|id| !is_new(id)) {
            let thread = id.clone();
            let typing = job.call(cx, |client| async move { api(client).is_typing(&thread).await }).await;
            job.apply_in(&id, cx, |s, _| s.is_other_typing = typing.unwrap_or(false));
        }
        if self.revision != Some(revision) || self.ticks >= FULL_REFRESH {
            refresh_inbox(job, cx).await?;
            refresh_outbox(job, cx).await?;
            if let Some(id) = job.apply(cx, |s, _| s.selected_thread_id.clone())? {
                load_messages(job, cx, &id, true).await?;
            }
            self.revision = Some(revision);
            self.ticks = 0;
        }
        job.apply(cx, |s, _| {
            s.connection =
                if status == "online" { ConnectionState::Online } else { ConnectionState::Reconnecting };
        })
    }

    /// Restarts a crashed backend and signs in again with the saved cookies.
    async fn revive(&mut self, job: &Job, cx: &mut AsyncApp) -> Option<()> {
        let (process, client, cookies) =
            job.apply(cx, |s, _| (core(s).process.clone(), core(s).client.clone(), live(s).saved_cookies.clone()))?;
        if process.is_running() {
            return Some(());
        }
        sleep(cx, self.backoff.next_delay()).await;
        if process.start().await.is_err() {
            return Some(());
        }
        let client = client?;
        let login = cx.background_spawn(async move { api(client).login(&cookies).await }).await;
        match login.map_err(|error| error.status()) {
            Err(Some(status @ (401 | 403))) => {
                expire(job, cx, status == 403);
                None
            }
            _ => {
                self.revision = None;
                Some(())
            }
        }
    }
}

/// Asks for a new sign-in. The saved cookies stay, because Instagram may accept them later.
fn expire(job: &Job, cx: &mut AsyncApp, verify: bool) {
    let (title, message) =
        if verify { (verify_title(), verify_message()) } else { (sign_in_title(), expired_message()) };
    job.apply(cx, |s, _| {
        s.connection = ConnectionState::Expired;
        s.auth = remote::needs_auth(PROVIDER, title, message, None);
    });
}

/// Saves cookies that Instagram has renewed. Incomplete ones, or another account's, are ignored.
async fn keep_cookies(job: &Job, cx: &mut AsyncApp) -> Option<()> {
    let Ok(cookies) = job.call(cx, |client| async move { api(client).cookies().await }).await else {
        return Some(());
    };
    let changed = job.apply(cx, |s, _| {
        let account = s.account_id.clone()?;
        let valid = validated_cookies(PROVIDER, &cookies)?;
        (valid.get("ds_user_id") == Some(account.as_str()) && valid != live(s).saved_cookies)
            .then(|| (core(s).process.clone(), valid, account))
    })?;
    if let Some((process, cookies, account)) = changed
        && save_cookies(process, cookies.clone(), account).await.is_ok()
    {
        job.apply(cx, |s, _| live_mut(s).saved_cookies = cookies)?;
    }
    Some(())
}

/// Shows the result of a short command and reloads what it changed.
pub(super) async fn reload(job: &Job, cx: &mut AsyncApp, thread_id: &str) -> Option<()> {
    if job.apply(cx, |s, _| is_open(s, thread_id))? {
        load_messages(job, cx, thread_id, true).await?;
    }
    refresh_inbox(job, cx).await
}

#[cfg(test)]
mod tests {
    // Not the `test` macro that `gpui_kit::*` brings in.
    use core::prelude::v1::test;

    use anyhow::anyhow;

    use super::*;

    #[test]
    fn restore_failures_have_their_own_prompt() {
        let title = |status| {
            let error = BackendError::Http { status, code: None, message: "x".into(), request_id: None };
            match restore_prompt(&anyhow!(error)) {
                AuthState::NeedsAuth(prompt) => prompt.title,
                _ => unreachable!(),
            }
        };
        assert_eq!(title(401), sign_in_title());
        assert_eq!(title(403), verify_title());
        assert!(![sign_in_title(), verify_title()].contains(&title(500)));
    }
}
