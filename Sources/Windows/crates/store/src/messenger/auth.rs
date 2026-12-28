//! Sign-in with cookies or with the native multi-step form.

use std::collections::{BTreeMap, HashMap};
use std::sync::Arc;
use std::time::Duration;

use gpui_kit::*;
use messenger_core::api::messenger::{MessengerApi, NativeLoginResponse, NativeLoginStep};
use messenger_core::l10n::{Key, tr};
use messenger_core::model::*;
use messenger_core::process::BackendProcess;
use messenger_core::secrets::{Cookies, StoredSession};
use messenger_core::usecase::cookies::validated_cookies;

use super::session::{Account, Identity, activate, ensure_ready, open_account, session_store};
use super::*;
use crate::{LoginField, LoginRequest, LoginUi, Session};

pub(crate) fn sign_in(s: &mut Session, request: LoginRequest, cx: &mut Context<Session>) {
    match request {
        LoginRequest::Cookies(cookies) => {
            let Some(cookies) = validated_cookies(ProviderId::Messenger, &cookies.into_iter().collect()) else {
                s.login.error = Some(text(
                    "Phiên Messenger cần các cookie c_user, xs và datr.",
                    "Messenger session requires c_user, xs, and datr cookies.",
                ));
                cx.notify();
                return;
            };
            run_login(s, cx, async move |login, cx| login.with_cookies(cookies, cx).await);
        }
        LoginRequest::NativeStep(input) if !s.login.busy => {
            let input = resolve_answers(state(s).login_step.as_ref(), input);
            run_login(s, cx, async move |login, cx| login.native_steps(input, cx).await);
        }
        LoginRequest::NativeBack if !s.login.busy => {
            run_login(s, cx, async move |login, cx| login.step_back(cx).await);
        }
        // QR, phone pairing, and Telegram sign-in belong to other providers.
        LoginRequest::NativeStep(_)
        | LoginRequest::NativeBack
        | LoginRequest::Qr
        | LoginRequest::WhatsAppPairPhone(_)
        | LoginRequest::TelegramConfig { .. }
        | LoginRequest::TelegramPhone { .. }
        | LoginRequest::TelegramCode(_)
        | LoginRequest::TelegramPassword(_) => {}
    }
}

pub(crate) fn cancel_sign_in(s: &mut Session, cx: &mut Context<Session>) {
    let state = state_mut(s);
    let had_native_step = state.login_step.take().is_some() || state.login.is_some();
    state.login = None;
    let client = state.process.client(None);
    s.login = LoginUi::default();
    cx.notify();
    if had_native_step && let Some(client) = client {
        cx.background_spawn(async move { MessengerApi::new(client).cancel_native_login().await.ok() }).detach();
    }
}

struct Login {
    this: WeakEntity<Session>,
    process: BackendProcess,
}

/// Replaces the running sign-in; dropping its task cancels it.
fn run_login(
    s: &mut Session,
    cx: &mut Context<Session>,
    f: impl AsyncFnOnce(&Login, &mut AsyncApp) -> Result<(), String> + 'static,
) {
    s.login.busy = true;
    s.login.error = None;
    cx.notify();
    let process = state(s).process.clone();
    let task = cx.spawn(async move |this, cx| {
        let login = Login { this, process };
        let result = f(&login, cx).await;
        login
            .this
            .update(cx, |s, cx| {
                state_mut(s).login = None;
                s.login.busy = false;
                if let Err(error) = result {
                    s.login.error = Some(error);
                }
                cx.notify();
            })
            .ok();
    });
    state_mut(s).login = Some(task);
}

fn message(error: impl std::fmt::Display) -> String {
    error.to_string()
}

impl Login {
    async fn with_cookies(&self, cookies: Cookies, cx: &mut AsyncApp) -> Result<(), String> {
        let client = ensure_ready(&self.process).await.map_err(message)?;
        let (api, sent) = (MessengerApi::new(client.clone()), cookies.clone());
        let login =
            cx.background_spawn(async move { api.login(&sent, "messenger", None).await }).await.map_err(message)?;
        let account = open_account(&self.this, client, login.into(), cx).await.map_err(message)?;
        let session = StoredSession {
            platform: "messenger".into(),
            cookies,
            native_session: None,
            account_id: Some(account.identity.account_id.clone()),
        };
        self.finish(account, session, cx)
    }

    /// Sends one step, then keeps asking while Messenger waits for approval on another device.
    async fn native_steps(&self, mut input: HashMap<String, String>, cx: &mut AsyncApp) -> Result<(), String> {
        let client = ensure_ready(&self.process).await.map_err(message)?;
        loop {
            let (api, sent) = (MessengerApi::new(client.clone()), std::mem::take(&mut input));
            let response =
                cx.background_spawn(async move { api.native_login(&sent, false).await }).await.map_err(message)?;
            if response.state == "connected" {
                return self.finish_native(client, response, cx).await;
            }
            let step = response.step.ok_or_else(cannot_continue)?;
            let is_waiting = response.state == "waiting" || step.kind == "display_and_wait";
            self.show(step, cx);
            if !is_waiting {
                return Ok(());
            }
            sleep(cx, Duration::from_secs(1)).await;
        }
    }

    async fn step_back(&self, cx: &mut AsyncApp) -> Result<(), String> {
        let client = self.process.client(None).ok_or_else(not_connected)?;
        let api = MessengerApi::new(client);
        let response = cx.background_spawn(async move { api.step_back_native_login().await }).await.map_err(message)?;
        match response.step {
            Some(step) => self.show(step, cx),
            // Back on the first screen.
            None => {
                self.this
                    .update(cx, |s, _| {
                        state_mut(s).login_step = None;
                        s.login = LoginUi::default();
                    })
                    .ok();
            }
        }
        Ok(())
    }

    /// Not busy, so the user can go back or answer while the app waits.
    fn show(&self, step: NativeLoginStep, cx: &mut AsyncApp) {
        self.this
            .update(cx, |s, cx| {
                s.login = login_ui(&step);
                state_mut(s).login_step = Some(step);
                cx.notify();
            })
            .ok();
    }

    async fn finish_native(
        &self,
        client: messenger_core::api::BackendClient,
        response: NativeLoginResponse,
        cx: &mut AsyncApp,
    ) -> Result<(), String> {
        let (Some(cookies), Some(user_id), Some(platform)) = (response.cookies, response.user_id, response.platform)
        else {
            return Err(message(messenger_core::transport::BackendError::InvalidLoginResponse));
        };
        let identity = Identity {
            account_id: user_id.to_string(),
            name: response.name.unwrap_or_default(),
            username: response.username.unwrap_or_default(),
            avatar_url: response.avatar_url,
        };
        let session = StoredSession {
            platform,
            cookies,
            native_session: response.native_session,
            account_id: Some(identity.account_id.clone()),
        };
        // Save first: this sign-in cannot be repeated if loading the inbox fails.
        self.save(&session)?;
        let account = open_account(&self.this, client, identity, cx).await.map_err(message)?;
        self.finish(account, session, cx)
    }

    fn save(&self, session: &StoredSession) -> Result<(), String> {
        session_store(&self.process).map_err(message)?.save(ProviderId::Messenger, session).map_err(message)
    }

    fn finish(&self, account: Account, session: StoredSession, cx: &mut AsyncApp) -> Result<(), String> {
        self.save(&session)?;
        self.this
            .update(cx, |s, cx| {
                state_mut(s).login_step = None;
                activate(s, account, cx);
            })
            .map_err(message)
    }
}

fn cannot_continue() -> String {
    text("Không thể tiếp tục đăng nhập.", "Sign-in could not continue.")
}

/// Form for one step of the native sign-in.
pub(super) fn login_ui(step: &NativeLoginStep) -> LoginUi {
    let fields = step.fields().iter().map(|field| {
        let choices: Vec<_> = field.options.iter().map(|option| option.label.as_str()).collect();
        let hint = if choices.is_empty() { field.description.clone().unwrap_or_default() } else { choices.join(" / ") };
        LoginField {
            id: field.id.clone(),
            label: field.name.clone().unwrap_or_else(|| field.id.clone()),
            secret: field.kind == "password",
            hint,
        }
    });
    let is_supported = step.has_input_fields() || step.kind == "display_and_wait";
    LoginUi {
        instructions: step.instructions.clone().filter(|text| !text.trim().is_empty()),
        fields: if step.has_input_fields() { fields.collect() } else { Vec::new() },
        error: (!is_supported).then(|| tr(Key::LoginStepUnsupported).to_owned()),
        can_go_back: true,
        // A captcha; the form shows it like a QR code.
        qr_image: step.attachments().iter().find_map(|image| image.content.clone()).map(Arc::new),
        ..Default::default()
    }
}

/// Fills in defaults and turns the label of a choice, which is what the form shows, into its value.
pub(super) fn resolve_answers(
    step: Option<&NativeLoginStep>,
    answers: BTreeMap<String, String>,
) -> HashMap<String, String> {
    let mut answers: HashMap<_, _> = answers.into_iter().collect();
    for field in step.map_or(&[][..], NativeLoginStep::fields) {
        let answer = answers.entry(field.id.clone()).or_default();
        if answer.is_empty() {
            *answer = field.default_value.clone().unwrap_or_default();
        }
        let typed = answer.trim().to_lowercase();
        if let Some(option) = field.options.iter().find(|option| option.label.to_lowercase() == typed) {
            *answer = option.value.clone();
        }
    }
    answers
}
