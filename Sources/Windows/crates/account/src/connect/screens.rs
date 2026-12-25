//! What each provider and sign-in state looks like.
use gpui_kit::component::{
    Disableable as _, IconName,
    button::{Button, ButtonCustomVariant, ButtonVariants as _},
    h_flex,
    input::Input,
    scroll::ScrollableElement as _,
    spinner::Spinner,
    v_flex,
};
use gpui_kit::prelude::FluentBuilder as _;
use gpui_kit::*;
use messenger_core::model::{AuthPromptInfo, AuthState, ProviderId};
use messenger_core::usecase::cookies::CookieLoginStatus;
use messenger_store::{LoginRequest, LoginUi};
use messenger_ui::{Glyph, glyph, palette, provider_logo};

use super::form::{Field, SignIn};
use crate::widgets::{busy_view, error_banner, text};

const COLUMN: Pixels = px(264.);
const FORM: Pixels = px(544.);

/// Brand colour of a provider, independent of theme and accent.
fn tint(provider: ProviderId) -> Hsla {
    match provider {
        ProviderId::Messenger => rgb(0x0085ff),
        ProviderId::Instagram => rgb(0xcc2b7d),
        ProviderId::Zalo => rgb(0x0180c6),
    }
    .into()
}

fn primary(id: &'static str, label: &'static str, provider: ProviderId, cx: &App) -> Button {
    let color = tint(provider);
    let variant = ButtonCustomVariant::new(cx)
        .color(color)
        .foreground(white())
        .hover(color.opacity(0.88))
        .active(color.opacity(0.76));
    Button::new(id).custom(variant).label(label).w(px(360.)).max_w_full().h(px(40.))
}

fn muted(message: impl Into<SharedString>, cx: &App) -> Div {
    div().text_size(px(13.)).text_center().text_color(palette(cx).text_muted).child(message.into())
}

fn title(message: impl Into<SharedString>) -> Div {
    div().text_size(px(23.)).font_weight(FontWeight::BOLD).text_center().child(message.into())
}

fn welcome(provider: ProviderId) -> Div {
    let name = provider.title();
    v_flex()
        .items_center()
        .gap_4()
        .child(provider_logo(provider, px(72.)))
        .child(title(text(format!("Chào mừng đến {name}"), format!("Welcome to {name}"))))
}

fn input(field: &Field, label: impl Into<SharedString>, icon: Glyph, disabled: bool, cx: &App) -> Input {
    Input::new(&field.input)
        .h(px(36.))
        .prefix(glyph(icon, px(13.)).text_color(palette(cx).text_muted))
        .aria_label(label)
        .disabled(disabled)
        .when(field.secret, Input::mask_toggle)
}

impl SignIn {
    fn content(&self, cx: &mut Context<Self>) -> Div {
        let provider = self.provider;
        let session = self.session(cx);
        let session = session.read(cx);
        let (auth, login) = (session.auth.clone(), session.login.clone());
        match auth {
            AuthState::Loading => {
                let name = provider.title();
                busy_view(
                    text(format!("Đang kết nối {name}"), format!("Connecting to {name}")),
                    text("Đang khởi động phiên bảo mật…", "Starting a secure session…"),
                    cx,
                )
            }
            AuthState::Ready => busy_view(
                text("Đã kết nối", "Connected"),
                text("Đang mở các cuộc trò chuyện…", "Opening your conversations…"),
                cx,
            ),
            AuthState::NeedsAuth(prompt) if prompt.stage == "startupError" => v_flex()
                .items_center()
                .gap(px(14.))
                .w_full()
                .max_w(px(440.))
                .child(title(prompt.title))
                .child(muted(prompt.message, cx))
                .children(prompt.error_message.map(|error| error_banner(error, cx)))
                .child(self.retry(cx)),
            AuthState::NeedsAuth(prompt) => match provider {
                ProviderId::Zalo => self.zalo(&prompt, &login, cx),
                ProviderId::Messenger if !login.fields.is_empty() || login.can_go_back => self.native(&login, cx),
                // Busy without submitted cookies: the native form is being fetched.
                ProviderId::Messenger if login.busy && self.draft.status() != CookieLoginStatus::Submitting => {
                    welcome(provider)
                        .child(Spinner::new().color(tint(provider)))
                        .child(muted(text("Đang bắt đầu đăng nhập…", "Starting sign-in…"), cx))
                        .child(self.cancel_button(cx))
                }
                _ => self.cookie_form(&prompt, &login, cx),
            },
        }
    }

    fn retry(&self, cx: &mut Context<Self>) -> Button {
        Button::new("connect-retry").label(text("Thử kết nối lại", "Retry connection")).on_click(cx.listener(
            |this, _, _, cx| {
                this.session(cx).update(cx, |session, cx| session.start(cx));
            },
        ))
    }

    fn cancel_button(&self, cx: &mut Context<Self>) -> Button {
        Button::new("connect-cancel")
            .label(text("Hủy", "Cancel"))
            .on_click(cx.listener(|this, _, _, cx| this.cancel(cx)))
    }

    /// Why the screen is shown, and a way to restore the saved session when that failed.
    fn prompt_notes(&self, prompt: &AuthPromptInfo, cx: &mut Context<Self>) -> Vec<AnyElement> {
        let mut notes = Vec::new();
        if !prompt.message.is_empty() {
            notes.push(muted(prompt.message.clone(), cx).max_w(FORM).into_any_element());
        }
        if let Some(error) = prompt.error_message.clone() {
            notes.push(error_banner(error, cx).max_w(FORM).into_any_element());
            notes.push(self.retry(cx).into_any_element());
        }
        notes
    }

    fn cookie_form(&self, prompt: &AuthPromptInfo, login: &LoginUi, cx: &mut Context<Self>) -> Div {
        let colors = palette(cx);
        let provider = self.provider;
        let name = provider.title();
        let site = if provider == ProviderId::Messenger { "messenger.com" } else { "instagram.com" };
        let busy = login.busy;
        let status = self.draft.status();
        let message: String = match status {
            CookieLoginStatus::Empty => text(
                format!("Nhập cookie của {name} để tiếp tục."),
                format!("Enter your {name} cookies to continue."),
            ),
            CookieLoginStatus::MissingText => {
                text("Bộ nhớ tạm không có văn bản.", "There’s no text on the clipboard.").into()
            }
            CookieLoginStatus::Incomplete => text(
                "Cookie chưa đủ hoặc sai định dạng. Hãy kiểm tra lại.",
                "Missing or invalid cookies. Please check the fields.",
            )
            .into(),
            CookieLoginStatus::WrongPlatform => {
                text(format!("Chỉ dán cookie của {name}."), format!("Paste cookies for {name} only."))
            }
            CookieLoginStatus::Ready => {
                text("Đã nhận đủ cookie. Bạn có thể đăng nhập.", "Cookies received. Ready to sign in.").into()
            }
            CookieLoginStatus::Submitting => {
                text(format!("Đang xác thực phiên {name}…"), format!("Verifying your {name} session…"))
            }
            CookieLoginStatus::Rejected => text(
                "Không thể xác thực phiên. Hãy nhập cookie mới.",
                "Couldn’t verify this session. Enter fresh cookies.",
            )
            .into(),
            CookieLoginStatus::Retry => text(
                "Chưa thể đăng nhập. Kiểm tra kết nối và thử lại.",
                "Couldn’t sign in. Check your connection and try again.",
            )
            .into(),
        };
        let has_error = !matches!(
            status,
            CookieLoginStatus::Empty | CookieLoginStatus::Ready | CookieLoginStatus::Submitting
        );
        let column = |heading: &'static str, fields: &[Field]| {
            v_flex()
                .w(COLUMN)
                .gap_2()
                .child(
                    div()
                        .px_1()
                        .text_size(px(12.))
                        .font_weight(FontWeight::SEMIBOLD)
                        .text_color(colors.text_muted)
                        .child(heading),
                )
                .children(fields.iter().map(|field| {
                    let is_id = matches!(field.name.as_str(), "c_user" | "ds_user_id");
                    let icon = if is_id { Glyph::UserId } else { Glyph::Lock };
                    input(field, field.name.clone(), icon, busy, cx)
                }))
        };
        let (required, optional) = self.cookies.split_at(self.cookies.len().min(3));
        let columns = h_flex()
            .flex_wrap()
            .justify_center()
            .items_start()
            .gap_4()
            .child(column(text("Bắt buộc", "Required"), required))
            .child(column(text("Tùy chọn", "Optional"), optional));
        let help = v_flex()
            .w_full()
            .max_w(FORM)
            .gap(px(5.))
            .px(px(13.))
            .py(px(11.))
            .rounded(px(13.))
            .bg(colors.field)
            .text_size(px(11.5))
            .text_color(colors.text_muted)
            .child(text(
                format!("Mở {site} trong trình duyệt và đăng nhập."),
                format!("Open {site} in your browser and sign in."),
            ))
            .child(text(
                "Nhấn F12, mở Application → Cookies. Sao chép giá trị từng cookie vào các ô bên dưới.",
                "Press F12, open Application → Cookies. Copy each cookie value into the fields below.",
            ));
        let shortcuts = h_flex()
            .gap_2()
            .child(
                Button::new("connect-open-site")
                    .label(text(format!("Mở {site}"), format!("Open {site}")))
                    .on_click(move |_, _, cx| cx.open_url(&format!("https://www.{site}/"))),
            )
            .child(
                Button::new("connect-paste")
                    .label(text("Dán cookie", "Paste cookies"))
                    .disabled(busy)
                    .on_click(cx.listener(|this, _, window, cx| this.paste(window, cx))),
            );
        let submit_label =
            if busy { text("Đang đăng nhập…", "Signing in…") } else { text("Đăng nhập", "Sign in") };
        let submit = primary("connect-submit", submit_label, provider, cx)
            .loading(busy)
            .disabled(!self.draft.can_submit())
            .on_click(cx.listener(|this, _, _, cx| this.submit(cx)));
        welcome(provider)
            .w_full()
            .children(self.prompt_notes(prompt, cx))
            .child(help)
            .child(shortcuts)
            .child(columns)
            .children(login.error.clone().map(|error| error_banner(error, cx).max_w(FORM)))
            .child(submit)
            .child(muted(message, cx).when(has_error, |line| line.text_color(colors.danger)))
            .when(busy, |form| form.child(self.cancel_button(cx)))
            .when(!busy && provider == ProviderId::Messenger, |form| {
                form.child(
                    Button::new("connect-native")
                        .link()
                        .label(text("Đăng nhập bằng email hoặc số điện thoại", "Sign in with email or phone"))
                        .on_click(cx.listener(|this, _, _, cx| this.start_native(cx))),
                )
            })
    }

    /// Messenger's multi-step form: credentials, two-factor code, captcha or approval on another device.
    fn native(&self, login: &LoginUi, cx: &mut Context<Self>) -> Div {
        let busy = login.busy;
        // No fields and no error: Messenger is waiting for an approval elsewhere.
        let waiting = login.fields.is_empty() && login.error.is_none();
        let fields: Vec<_> = self
            .step_labels()
            .map(|(info, field)| {
                let icon = if info.secret { Glyph::Lock } else { Glyph::UserCircle };
                v_flex()
                    .w_full()
                    .gap_1()
                    .child(div().px_1().text_size(px(12.)).font_weight(FontWeight::SEMIBOLD).child(info.label.clone()))
                    .child(input(field, info.label.clone(), icon, busy, cx))
            })
            .collect();
        let back = Button::new("connect-back")
            .label(text("Quay lại", "Back"))
            .disabled(busy)
            .on_click(cx.listener(|this, _, _, cx| this.request(LoginRequest::NativeBack, cx)));
        welcome(self.provider)
            .w_full()
            .max_w(px(380.))
            .children(login.instructions.clone().map(|instructions| muted(instructions, cx)))
            .children(self.image.as_ref().map(|(_, image)| img(image.clone()).max_w_full().max_h(px(220.))))
            .children(fields)
            .children(login.error.clone().map(|error| error_banner(error, cx)))
            .when(waiting, |form| {
                let line = text("Đang chờ Messenger xác nhận…", "Waiting for Messenger to confirm…");
                form.child(Spinner::new().color(tint(self.provider))).child(muted(line, cx))
            })
            .when(!login.fields.is_empty(), |form| {
                form.child(
                    primary("connect-step", text("Tiếp tục", "Continue"), self.provider, cx)
                        .loading(busy)
                        .on_click(cx.listener(|this, _, _, cx| this.submit(cx))),
                )
            })
            .child(h_flex().gap_2().when(login.can_go_back, |row| row.child(back)).child(self.cancel_button(cx)))
    }

    fn zalo(&self, prompt: &AuthPromptInfo, login: &LoginUi, cx: &mut Context<Self>) -> Div {
        let busy = login.busy;
        let scanned = login.scanned_name.clone();
        let code = self.image.as_ref().filter(|_| busy && scanned.is_none());
        welcome(ProviderId::Zalo)
            .w_full()
            .max_w(px(440.))
            .when(!busy, |form| form.children(self.prompt_notes(prompt, cx)))
            .children(code.map(|(_, image)| {
                // A white margin keeps the code readable on dark themes.
                div()
                    .id("zalo-qr")
                    .role(Role::Image)
                    .aria_label(text("Mã QR Zalo", "Zalo QR code"))
                    .p_2()
                    .rounded(px(12.))
                    .bg(white())
                    .child(img(image.clone()).size(px(220.)))
            }))
            .when(code.is_some(), |form| {
                form.child(muted(text("Quét mã bằng ứng dụng Zalo", "Scan with the Zalo app"), cx))
            })
            .when(busy && code.is_none(), |form| form.child(Spinner::new().color(tint(ProviderId::Zalo))))
            .children(scanned.map(|name| {
                let line = text("Xác nhận trên điện thoại", "Confirm on your phone");
                muted(if name.is_empty() { line.to_owned() } else { format!("{name} · {line}") }, cx)
            }))
            .children(login.error.clone().map(|error| error_banner(error, cx)))
            .child(if busy {
                self.cancel_button(cx)
            } else {
                primary("connect-qr", text("Đăng nhập bằng QR", "Sign in with QR"), ProviderId::Zalo, cx)
                    .on_click(cx.listener(|this, _, _, cx| this.request(LoginRequest::Qr, cx)))
            })
    }

    fn arrow(&self, id: &'static str, icon: IconName, delta: isize, cx: &mut Context<Self>) -> Button {
        let label = if delta < 0 {
            text("Nền tảng trước", "Previous platform")
        } else {
            text("Nền tảng tiếp theo", "Next platform")
        };
        Button::new(id)
            .ghost()
            .icon(icon)
            .size(px(44.))
            .rounded(px(22.))
            .tooltip(label)
            .accessibility_label(label)
            .on_click(cx.listener(move |this, _, window, cx| this.cycle(delta, window, cx)))
    }
}

impl Render for SignIn {
    fn render(&mut self, window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        // Only a form on screen takes the focus: the first-run view also exists while hidden.
        if self.focus_pending && self.session(cx).read(cx).auth != AuthState::Loading {
            self.focus_pending = false;
            if let Some(field) = self.step.first().or(self.cookies.first()) {
                field.input.update(cx, |input, cx| input.focus(window, cx));
            }
        }
        let arrows = self.providers(cx).len() > 1;
        let side = |arrow: Option<Button>| h_flex().flex_none().w(px(60.)).h_full().justify_center().children(arrow);
        let previous = arrows.then(|| self.arrow("connect-previous", IconName::ChevronLeft, -1, cx));
        let next = arrows.then(|| self.arrow("connect-next", IconName::ChevronRight, 1, cx));
        let content = self.content(cx);
        h_flex()
            .track_focus(&self.focus)
            .size_full()
            .child(side(previous))
            .child(
                div().flex_1().min_w_0().h_full().child(
                    v_flex()
                        .size_full()
                        .overflow_y_scrollbar()
                        .child(v_flex().w_full().items_center().py_4().child(content)),
                ),
            )
            .child(side(next))
    }
}
