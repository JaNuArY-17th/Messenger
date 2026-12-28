//! State of the provider carousel and its sign-in forms. The store does the signing in.
use std::collections::BTreeMap;
use std::sync::Arc;

use gpui_kit::component::input::{InputEvent, InputState};
use gpui_kit::*;
use messenger_core::api::BackendError;
use messenger_core::model::{AuthState, ProviderId};
use messenger_core::usecase::cookies::{CookieLoginDraft, CookieLoginStatus, SubmissionId, parse_session_cookies};
use messenger_store::{LoginField, LoginRequest, Session, Workspace};

/// One input of the current form.
pub(super) struct Field {
    pub name: String,
    pub secret: bool,
    pub input: Entity<InputState>,
    _events: Subscription,
}

pub(super) struct SignIn {
    pub workspace: Entity<Workspace>,
    pub provider: ProviderId,
    /// Shown inside the dialog, which closes once the shown provider is connected.
    modal: bool,
    pub cookies: Vec<Field>,
    pub telegram_fields: Vec<Field>,
    pub telegram_phone_mode: bool,
    pub telegram_credentials_open: bool,
    telegram_qr_attempted: bool,
    pub whatsapp_fields: Vec<Field>,
    pub whatsapp_pair_mode: bool,
    pub draft: CookieLoginDraft,
    submission: Option<SubmissionId>,
    pub step: Vec<Field>,
    step_fields: Vec<LoginField>,
    /// The captcha or QR code, decoded once per content.
    pub image: Option<(Arc<Vec<u8>>, Arc<Image>)>,
    was_ready: bool,
    pub focus_pending: bool,
    pub focus: FocusHandle,
    _subscriptions: [Subscription; 2],
}

/// Cookie names per provider; the first three are required.
fn cookie_names(provider: ProviderId) -> &'static [&'static str] {
    match provider {
        ProviderId::Messenger => &["c_user", "xs", "datr", "sb", "fr", "wd", "ps_l", "ps_n"],
        ProviderId::Instagram => &["sessionid", "csrftoken", "ds_user_id", "mid", "ig_did", "rur", "shbid", "shbts"],
        ProviderId::Zalo | ProviderId::Telegram | ProviderId::WhatsApp => &[],
    }
}

/// The provider `delta` places away from `current`, wrapping around.
fn neighbour(providers: &[ProviderId], current: ProviderId, delta: isize) -> ProviderId {
    let index = providers.iter().position(|provider| *provider == current).unwrap_or(0) as isize;
    match providers.len() as isize {
        0 => current,
        len => providers[(index + delta).rem_euclid(len) as usize],
    }
}

fn image_format(bytes: &[u8]) -> ImageFormat {
    match bytes {
        [0xff, 0xd8, ..] => ImageFormat::Jpeg,
        [b'G', b'I', b'F', ..] => ImageFormat::Gif,
        [b'<', ..] => ImageFormat::Svg,
        _ => ImageFormat::Png,
    }
}

impl SignIn {
    pub fn new(
        workspace: Entity<Workspace>,
        provider: ProviderId,
        modal: bool,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) -> Self {
        let subscriptions = [
            cx.observe_in(&workspace, window, |this, _, window, cx| this.sync(window, cx)),
            // Closing the form abandons an unfinished sign-in.
            cx.on_release(|this: &mut Self, cx| this.abandon(cx)),
        ];
        let focus = cx.focus_handle();
        if modal {
            focus.focus(window, cx);
        }
        let mut this = Self {
            was_ready: workspace.read(cx).session(provider).read(cx).auth == AuthState::Ready,
            workspace,
            provider,
            modal,
            cookies: Vec::new(),
            telegram_fields: Vec::new(),
            telegram_phone_mode: false,
            telegram_credentials_open: false,
            telegram_qr_attempted: false,
            whatsapp_fields: Vec::new(),
            whatsapp_pair_mode: false,
            draft: CookieLoginDraft::default(),
            submission: None,
            step: Vec::new(),
            step_fields: Vec::new(),
            image: None,
            focus_pending: true,
            focus,
            _subscriptions: subscriptions,
        };
        this.reset(window, cx);
        this
    }

    pub fn session(&self, cx: &App) -> Entity<Session> {
        self.workspace.read(cx).session(self.provider).clone()
    }

    /// Providers the arrows cycle through: those without an account, plus the one being shown.
    pub fn providers(&self, cx: &App) -> Vec<ProviderId> {
        let connected = self.workspace.read(cx).connected(cx);
        ProviderId::ALL.into_iter().filter(|p| *p == self.provider || !connected.contains(p)).collect()
    }

    pub fn cycle(&mut self, delta: isize, window: &mut Window, cx: &mut Context<Self>) {
        let next = neighbour(&self.providers(cx), self.provider, delta);
        if next == self.provider {
            return;
        }
        self.abandon(cx);
        self.provider = next;
        self.was_ready = self.session(cx).read(cx).auth == AuthState::Ready;
        self.focus.focus(window, cx);
        self.reset(window, cx);
    }

    fn abandon(&self, cx: &mut App) {
        let session = self.session(cx);
        if session.read(cx).auth != AuthState::Ready {
            session.update(cx, |session, cx| session.cancel_sign_in(cx));
        }
    }

    /// Drops everything typed, so secrets do not outlive the sign-in they were typed for.
    fn reset(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        self.draft.clear();
        self.submission = None;
        self.cookies = cookie_names(self.provider)
            .iter()
            .map(|name| {
                let plain = matches!(*name, "c_user" | "ds_user_id" | "wd" | "ps_l" | "ps_n");
                self.field(name, name, !plain, window, cx)
            })
            .collect();
        self.telegram_fields = if self.provider == ProviderId::Telegram {
            vec![
                self.field("api_id", "API ID", false, window, cx),
                self.field("api_hash", "API Hash", true, window, cx),
                self.field("phone", "+1 555 123 4567", false, window, cx),
                self.field("code", "12345", false, window, cx),
                self.field("password", "2FA password", true, window, cx),
            ]
        } else {
            Vec::new()
        };
        self.whatsapp_fields = if self.provider == ProviderId::WhatsApp {
            vec![self.field("phone", "+15551234567", false, window, cx)]
        } else {
            Vec::new()
        };
        self.whatsapp_pair_mode = false;
        self.telegram_phone_mode = false;
        self.telegram_credentials_open = false;
        self.telegram_qr_attempted = false;
        self.step = Vec::new();
        self.step_fields = Vec::new();
        self.image = None;
        self.focus_pending = true;
        self.sync(window, cx);
    }

    fn field(
        &self,
        name: &str,
        placeholder: &str,
        secret: bool,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) -> Field {
        let placeholder = SharedString::from(placeholder.to_owned());
        let input = cx.new(|cx| InputState::new(window, cx).placeholder(placeholder).masked(secret));
        let id = name.to_owned();
        let events = cx.subscribe_in(&input, window, move |this, input, event: &InputEvent, _, cx| match event {
            InputEvent::Change => {
                if this.cookies.iter().any(|field| &field.input == input) {
                    let value = input.read(cx).value();
                    this.draft.update_field(&id, &value, this.provider);
                    cx.notify();
                }
            }
            InputEvent::PressEnter { .. } => {
                if this.provider == ProviderId::Telegram && matches!(id.as_str(), "api_id" | "api_hash") {
                    this.save_telegram_credentials(cx);
                } else {
                    this.submit(cx);
                }
            }
            _ => {}
        });
        Field { name: name.to_owned(), secret, input, _events: events }
    }

    /// Follows the store: a finished sign-in, a failed one, or the next step of the native form.
    fn sync(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        let session = self.session(cx);
        let session = session.read(cx);
        let ready = session.auth == AuthState::Ready;
        let (busy, failed) = (session.login.busy, session.login.error.is_some());
        let telegram_login = session.login.clone();
        let fields = session.login.fields.clone();
        let image = session.login.qr_image.clone();

        if ready != self.was_ready {
            self.was_ready = ready;
            if ready && self.modal {
                self.workspace.update(cx, |workspace, cx| workspace.close_overlay(cx));
            }
            return self.reset(window, cx);
        }
        if !busy && let Some(submission) = self.submission.take() {
            // The store keeps only the message, so every failure can be sent again.
            let error = BackendError::InvalidLoginResponse;
            self.draft.finish_submit(submission, if failed { Err(&error) } else { Ok(()) });
        }
        if fields != self.step_fields {
            self.step = fields
                .iter()
                .map(|field| self.field(&field.id, &field.hint, field.secret, window, cx))
                .collect();
            self.step_fields = fields;
            self.focus_pending = true;
        }
        if image.as_ref() != self.image.as_ref().map(|(bytes, _)| bytes) {
            self.image = image.map(|bytes| {
                let image = Arc::new(Image::from_bytes(image_format(&bytes), bytes.to_vec()));
                (bytes, image)
            });
        }
        if self.provider == ProviderId::Telegram {
            let login = &telegram_login;
            if login.telegram_configured == Some(true) && !login.busy && login.error.is_none()
                && !self.telegram_phone_mode && !self.telegram_qr_attempted
                && login.auth_step.as_deref().unwrap_or("idle") == "idle"
            {
                self.telegram_qr_attempted = true;
                self.request(LoginRequest::Qr, cx);
            }
        }
        cx.notify();
    }

    pub fn step_labels(&self) -> impl Iterator<Item = (&LoginField, &Field)> {
        self.step_fields.iter().zip(&self.step)
    }

    pub fn request(&mut self, request: LoginRequest, cx: &mut Context<Self>) {
        self.session(cx).update(cx, |session, cx| session.sign_in(request, cx));
    }

    pub fn cancel(&mut self, cx: &mut Context<Self>) {
        self.session(cx).update(cx, |session, cx| session.cancel_sign_in(cx));
    }

    /// Starts Telegram QR login after credentials have been saved.
    pub fn start_telegram_qr(&mut self, cx: &mut Context<Self>) {
        if self.session(cx).read(cx).login.busy {
            return;
        }
        self.telegram_qr_attempted = true;
        self.request(LoginRequest::Qr, cx);
    }

    pub fn save_telegram_credentials(&mut self, cx: &mut Context<Self>) {
        let value = |name: &str, cx: &App| -> String {
            self.telegram_fields
                .iter()
                .find(|field| field.name == name)
                .map(|field| field.input.read(cx).value().trim().to_owned())
                .unwrap_or_default()
        };
        let api_id = value("api_id", cx).parse::<i64>().ok().filter(|id| *id > 0);
        let api_hash = Some(value("api_hash", cx)).filter(|hash| !hash.is_empty());
        if let (Some(api_id), Some(api_hash)) = (api_id, api_hash) {
            self.telegram_qr_attempted = false;
            self.telegram_credentials_open = false;
            self.request(LoginRequest::TelegramConfig { api_id, api_hash }, cx);
        }
    }

    pub fn set_telegram_phone_mode(&mut self, phone: bool, cx: &mut Context<Self>) {
        if self.telegram_phone_mode == phone { return; }
        self.telegram_phone_mode = phone;
        self.telegram_qr_attempted = false;
        let step = self.session(cx).read(cx).login.auth_step.clone();
        if step.as_deref().is_some_and(|s| s != "idle") { self.cancel(cx); }
        if !phone {
            let session = self.session(cx);
            let login = &session.read(cx).login;
            if login.telegram_configured == Some(true) && !login.busy {
                self.start_telegram_qr(cx);
            }
        }
        self.focus_pending = phone;
        cx.notify();
    }

    pub fn toggle_telegram_credentials(&mut self, cx: &mut Context<Self>) {
        self.telegram_credentials_open = !self.telegram_credentials_open;
        cx.notify();
    }

    pub fn cancel_telegram_step(&mut self, cx: &mut Context<Self>) {
        self.telegram_phone_mode = true;
        self.telegram_qr_attempted = false;
        self.cancel(cx);
    }

    /// Submits the current Telegram auth step based on `login.auth_step`.
    pub fn submit_telegram(&mut self, cx: &mut Context<Self>) {
        if self.session(cx).read(cx).login.busy {
            return;
        }
        let value = |name: &str, cx: &App| -> String {
            self.telegram_fields
                .iter()
                .find(|field| field.name == name)
                .map(|field| field.input.read(cx).value().trim().to_owned())
                .unwrap_or_default()
        };
        let step = self.session(cx).read(cx).login.auth_step.clone().unwrap_or_default();
        match step.as_str() {
            "awaiting_code" => {
                let code = value("code", cx);
                if !code.is_empty() {
                    self.request(LoginRequest::TelegramCode(code), cx);
                }
            }
            "awaiting_password" => {
                let password = value("password", cx);
                if !password.is_empty() {
                    self.request(LoginRequest::TelegramPassword(password), cx);
                }
            }
            _ => {
                let phone = value("phone", cx);
                let api_id = value("api_id", cx).parse::<i64>().ok().filter(|id| *id > 0);
                let api_hash = Some(value("api_hash", cx)).filter(|hash| !hash.is_empty());
                if !phone.is_empty() {
                    self.request(LoginRequest::TelegramPhone { phone, api_id, api_hash }, cx);
                } else if let (Some(api_id), Some(api_hash)) = (api_id, api_hash) {
                    self.request(LoginRequest::TelegramConfig { api_id, api_hash }, cx);
                }
            }
        }
    }

    /// Submits the WhatsApp phone-number pairing request.
    pub fn submit_whatsapp(&mut self, cx: &mut Context<Self>) {
        let session = self.session(cx);
        let (busy, step) = {
            let s = session.read(cx);
            (s.login.busy, s.login.auth_step.clone().unwrap_or_default())
        };
        if busy {
            return;
        }
        let pair_mode = self.whatsapp_pair_mode || step == "awaiting_pair_code";
        let phone = self
            .whatsapp_fields
            .iter()
            .find(|field| field.name == "phone")
            .map(|field| field.input.read(cx).value().trim().to_owned())
            .unwrap_or_default();
        if pair_mode {
            if phone.is_empty() {
                session.update(cx, |s, cx| {
                    s.login.error = Some(
                        crate::widgets::text(
                            "Vui lòng nhập số điện thoại kèm mã quốc gia.",
                            "Please enter your phone number with country code.",
                        )
                        .to_owned(),
                    );
                    cx.notify();
                });
                return;
            }
            self.request(LoginRequest::WhatsAppPairPhone(phone), cx);
        } else {
            self.request(LoginRequest::Qr, cx);
        }
    }

    pub fn set_whatsapp_pair_mode(&mut self, pair_mode: bool, cx: &mut Context<Self>) {
        let step = self.session(cx).read(cx).login.auth_step.clone().unwrap_or_default();
        let active_qr = step == "awaiting_qr";
        let active_pair = step == "awaiting_pair_code";
        if (pair_mode && active_qr) || (!pair_mode && active_pair) {
            self.cancel(cx);
        }
        if self.whatsapp_pair_mode != pair_mode {
            self.whatsapp_pair_mode = pair_mode;
            if pair_mode {
                self.focus_pending = true;
            }
            cx.notify();
        }
    }

    /// Enter or the main button: the native step when one is shown, else the cookies.
    pub fn submit(&mut self, cx: &mut Context<Self>) {
        if self.session(cx).read(cx).login.busy {
            return;
        }
        if self.provider == ProviderId::Telegram {
            return self.submit_telegram(cx);
        }
        if self.provider == ProviderId::WhatsApp {
            return self.submit_whatsapp(cx);
        }
        if !self.step.is_empty() {
            let answers = self
                .step
                .iter()
                .map(|field| (field.name.clone(), field.input.read(cx).value().to_string()))
                .collect();
            return self.request(LoginRequest::NativeStep(answers), cx);
        }
        let Some((submission, cookies)) = self.draft.begin_submit() else { return };
        let cookies = cookie_names(self.provider)
            .iter()
            .filter_map(|name| Some(((*name).to_owned(), cookies.get(name)?.to_owned())))
            .collect();
        self.request(LoginRequest::Cookies(cookies), cx);
        // The store may refuse without ever becoming busy.
        if self.session(cx).read(cx).login.busy {
            self.submission = Some(submission);
        } else {
            self.draft.finish_submit(submission, Err(&BackendError::InvalidLoginResponse));
        }
        cx.notify();
    }

    /// Starts Messenger's native form; an empty step asks for the first screen.
    pub fn start_native(&mut self, cx: &mut Context<Self>) {
        self.request(LoginRequest::NativeStep(BTreeMap::new()), cx);
    }

    pub fn paste(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        if self.draft.status() == CookieLoginStatus::Submitting {
            return;
        }
        let pasted = cx.read_from_clipboard().and_then(|item| item.text());
        self.draft.paste(pasted.as_deref(), self.provider);
        let usable = matches!(self.draft.status(), CookieLoginStatus::Ready | CookieLoginStatus::Incomplete);
        let parsed = parse_session_cookies(pasted.as_deref().filter(|_| usable).unwrap_or_default());
        for field in &self.cookies {
            let value = parsed.get(&field.name).unwrap_or_default().to_owned();
            if usable {
                self.draft.update_field(&field.name, &value, self.provider);
            }
            field.input.update(cx, |input, cx| input.set_value(value, window, cx));
        }
        cx.notify();
    }
}

#[cfg(test)]
mod tests {
    // Not a glob: GPUI's `test` macro would shadow the built-in one.
    use super::{ProviderId, neighbour};

    #[test]
    fn arrows_wrap_around() {
        let all = ProviderId::ALL;
        assert_eq!(neighbour(&all, ProviderId::Messenger, -1), ProviderId::WhatsApp);
        assert_eq!(neighbour(&all, ProviderId::WhatsApp, 1), ProviderId::Messenger);
        assert_eq!(neighbour(&all[..1], ProviderId::Messenger, 1), ProviderId::Messenger);
        assert_eq!(neighbour(&[], ProviderId::Zalo, 1), ProviderId::Zalo);
    }
}
