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
        ProviderId::Telegram => rgb(0x26a5e4),
        ProviderId::WhatsApp => rgb(0x25d366),
    }
    .into()
}

fn luminance(color: Hsla) -> f32 {
    let linear = |c: f32| if c <= 0.04045 { c / 12.92 } else { ((c + 0.055) / 1.055).powf(2.4) };
    let color = color.to_rgb();
    0.2126 * linear(color.r) + 0.7152 * linear(color.g) + 0.0722 * linear(color.b)
}

fn contrast(a: Hsla, b: Hsla) -> f32 {
    let (a, b) = (luminance(a), luminance(b));
    (a.max(b) + 0.05) / (a.min(b) + 0.05)
}

/// `color`, made just light or dark enough to reach 4.5:1 against an opaque colour.
fn readable_against(mut color: Hsla, other: Hsla) -> Hsla {
    let step = if luminance(other) > 0.18 { -0.005 } else { 0.005 };
    while contrast(color, other) < 4.5 && (0.0..=1.0).contains(&(color.l + step)) {
        color.l += step;
    }
    color
}

fn primary(id: &'static str, label: &'static str, provider: ProviderId, cx: &App) -> Button {
    let color = readable_against(tint(provider), white());
    let variant = ButtonCustomVariant::new(cx)
        .color(color)
        .foreground(white())
        .hover_foreground(white())
        .hover(color.opacity(0.88))
        .active(color.opacity(0.76));
    Button::new(id).custom(variant).label(label).w(px(360.)).max_w_full().h(px(40.))
}

fn whatsapp_sync_phase(phase: &str) -> &'static str {
    match phase {
        "idle" => text("Chờ đồng bộ", "Idle"),
        "bootstrap" => text("Khởi tạo", "Initial sync"),
        "recent" => text("Tin nhắn gần đây", "Recent chats"),
        "full" => text("Toàn bộ lịch sử", "Full history"),
        "status" => text("Trạng thái", "Status updates"),
        "on_demand" => text("Theo yêu cầu", "On demand"),
        "push_names" => text("Tên hiển thị", "Display names"),
        "complete" => text("Hoàn tất", "Complete"),
        "error" | "failed" => text("Lỗi đồng bộ", "Sync error"),
        _ => text("Đang đồng bộ", "Syncing"),
    }
}

fn format_pair_code(raw: &str) -> String {
    let clean: String = raw.chars().filter(|c| c.is_ascii_alphanumeric()).collect::<String>().to_ascii_uppercase();
    if clean.len() == 8 { format!("{}-{}", &clean[..4], &clean[4..]) } else { raw.to_owned() }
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
                ProviderId::Telegram => self.telegram(&prompt, &login, cx),
                ProviderId::WhatsApp => self.whatsapp(&prompt, &login, cx),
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

    fn telegram(&self, _prompt: &AuthPromptInfo, login: &LoginUi, cx: &mut Context<Self>) -> Div {
        let colors = palette(cx);
        let busy = login.busy;
        let step = login.auth_step.as_deref().unwrap_or("idle");
        let configured = login.telegram_configured == Some(true);
        let phone = self.telegram_phone_mode;
        let brand = readable_against(tint(ProviderId::Telegram), colors.field);
        let field = |name: &str, label: &'static str, icon: Glyph| {
            self.telegram_fields.iter().find(|f| f.name == name).map(|f| {
                v_flex().w_full().gap_1()
                    .child(div().px_1().text_size(px(12.)).text_color(colors.text_muted).child(label))
                    .child(input(f, label, icon, busy, cx))
            })
        };
        let credentials = v_flex().w_full().max_w(px(380.)).gap_3().p_3()
            .rounded(px(14.)).bg(colors.field)
            .child(Button::new("telegram-credentials-toggle")
                .label(if configured { text("Đã cấu hình API Telegram", "API Credentials Configured") }
                       else { text("Cần cấu hình API Telegram", "Telegram API Credentials Required") })
                .on_click(cx.listener(|this, _, _, cx| this.toggle_telegram_credentials(cx))))
            .when(!configured || self.telegram_credentials_open, |col| col
                .child(muted(text("Lấy API ID và API Hash tại my.telegram.org/apps.",
                                  "Get your API ID and API Hash from my.telegram.org/apps."), cx))
                .children(field("api_id", "API ID", Glyph::UserId))
                .children(field("api_hash", "API Hash", Glyph::Lock))
                .child(primary("telegram-save-api", text("Lưu cấu hình", "Save Credentials"), ProviderId::Telegram, cx)
                    .disabled(busy)
                    .on_click(cx.listener(|this, _, _, cx| this.save_telegram_credentials(cx)))));
        let mode_button = |id, label: &'static str, selected: bool| {
            let color = if selected { brand } else { colors.field };
            let variant = ButtonCustomVariant::new(cx).color(color)
                .foreground(if selected { white() } else { colors.text_muted })
                .hover(color.opacity(0.88));
            Button::new(id).custom(variant).label(label).w_full().h(px(36.))
        };
        let toggle = h_flex().w_full().max_w(px(380.)).gap(px(4.)).p(px(3.))
            .rounded(px(18.)).bg(colors.field)
            .child(mode_button("telegram-mode-qr", text("Mã QR", "QR Code"), !phone)
                .on_click(cx.listener(|this, _, _, cx| this.set_telegram_phone_mode(false, cx))))
            .child(mode_button("telegram-mode-phone", text("Số điện thoại", "Phone Number"), phone)
                .on_click(cx.listener(|this, _, _, cx| this.set_telegram_phone_mode(true, cx))));
        let body = match step {
            "awaiting_code" | "awaiting_password" => {
                let password = step == "awaiting_password";
                v_flex().w_full().max_w(px(380.)).gap_3()
                    .child(muted(if password { text("Nhập mật khẩu xác thực hai bước.", "Enter your two-step verification password.") }
                        else { text("Nhập mã xác nhận đã gửi tới Telegram.", "Enter the verification code sent to Telegram.") }, cx))
                    .children(if password { field("password", text("Mật khẩu 2FA", "2FA password"), Glyph::Lock) }
                        else { field("code", text("Mã xác nhận", "Verification code"), Glyph::Lock) })
                    .child(primary("telegram-verify", text("Xác nhận", "Verify"), ProviderId::Telegram, cx)
                        .loading(busy).on_click(cx.listener(|this, _, _, cx| this.submit_telegram(cx))))
                    .child(Button::new("telegram-cancel-step").label(text("Hủy", "Cancel"))
                        .disabled(busy).on_click(cx.listener(|this, _, _, cx| this.cancel_telegram_step(cx))))
            }
            _ if phone => v_flex().w_full().max_w(px(380.)).gap_3()
                .children(field("phone", text("Số điện thoại", "Phone number"), Glyph::UserCircle))
                .child(primary("telegram-phone", text("Tiếp tục bằng số điện thoại", "Continue with Phone"), ProviderId::Telegram, cx)
                    .disabled(busy || !configured)
                    .on_click(cx.listener(|this, _, _, cx| this.submit_telegram(cx)))),
            _ => v_flex().w_full().max_w(px(380.)).items_center().gap_3()
                .when(configured && self.image.is_none() && login.error.is_none(), |col| col.child(Spinner::new().color(brand)))
                .when(configured, |col| col.children(self.image.as_ref().map(|(_, image)| {
                    div().id("telegram-qr").role(Role::Image)
                        .aria_label(text("Mã QR Telegram", "Telegram QR code"))
                        .p_4().rounded(px(16.)).bg(white()).child(img(image.clone()).size(px(204.)))
                })))
                .child(muted(text("Mở Telegram → Cài đặt → Thiết bị → Liên kết thiết bị.",
                                 "Open Telegram → Settings → Devices → Link Desktop Device."), cx))
                .when(configured && login.error.is_some(), |col| col.child(
                    primary("telegram-qr-retry", text("Thử lại", "Retry"), ProviderId::Telegram, cx)
                        .disabled(busy).on_click(cx.listener(|this, _, _, cx| this.start_telegram_qr(cx))))),
        };
        v_flex().items_center().gap_4().w_full().max_w(px(440.))
            .child(provider_logo(ProviderId::Telegram, px(72.)))
            .child(title(text("Liên kết Telegram", "Link Telegram")))
            .child(muted(text("Liên kết Telegram bằng mã QR hoặc số điện thoại.", "Connect Telegram with a QR code or phone number."), cx))
            .child(credentials)
            .when(!matches!(step, "awaiting_code" | "awaiting_password"), |col| col.child(toggle))
            .child(body)
            .children(login.error.clone().map(|error| error_banner(error, cx).max_w(px(380.))))
    }

    fn whatsapp(&self, prompt: &AuthPromptInfo, login: &LoginUi, cx: &mut Context<Self>) -> Div {
        let colors = palette(cx);
        let busy = login.busy;
        let step = login.auth_step.as_deref().unwrap_or("idle");
        let brand = tint(ProviderId::WhatsApp);
        let brand_ui = readable_against(brand, colors.field);
        let pair_mode = step == "awaiting_pair_code" || (step != "awaiting_qr" && self.whatsapp_pair_mode);
        let on_qr = cx.listener(|this, _, _, cx| this.set_whatsapp_pair_mode(false, cx));
        let on_phone = cx.listener(|this, _, _, cx| this.set_whatsapp_pair_mode(true, cx));
        let mode_button = |id: &'static str, label: &'static str, selected: bool| {
            let (fill, fg) = if selected {
                (colors.overlay, colors.text)
            } else {
                (transparent_black(), colors.text_muted)
            };
            let variant = ButtonCustomVariant::new(cx)
                .color(fill)
                .foreground(fg)
                .hover_foreground(colors.text)
                .hover(if selected { colors.overlay } else { colors.hover })
                .active(if selected { colors.overlay } else { colors.text.opacity(0.10) });
            Button::new(id)
                .custom(variant)
                .bg(fill)
                .flex_1()
                .h(px(30.))
                .rounded(px(8.))
                .disabled(busy)
                .accessibility_label(label)
                .aria_selected(selected)
                .child(
                    div()
                        .text_size(px(12.5))
                        .font_weight(if selected { FontWeight::SEMIBOLD } else { FontWeight::MEDIUM })
                        .child(label),
                )
        };
        let toggle = h_flex()
            .w_full()
            .max_w(px(380.))
            .gap(px(4.))
            .p(px(3.))
            .rounded(px(11.))
            .bg(colors.text.opacity(0.06))
            .border_1()
            .border_color(colors.panel_border)
            .child(mode_button("connect-wa-mode-qr", text("Mã QR", "QR Code"), !pair_mode).on_click(on_qr))
            .child(
                mode_button("connect-wa-mode-phone", text("Số điện thoại", "Phone number"), pair_mode)
                    .on_click(on_phone),
            );
        let phone_field = self.whatsapp_fields.iter().find(|f| f.name == "phone").map(|f| {
            let label = text("Số điện thoại (E.164)", "Phone number (E.164)");
            v_flex()
                .w_full()
                .gap_1()
                .child(div().px_1().text_size(px(12.)).font_weight(FontWeight::SEMIBOLD).child(label))
                .child(input(f, label, Glyph::UserCircle, busy, cx))
        });
        let history_card = (login.history_sync_progress.is_some() || login.sync_status.is_some()).then(|| {
            let phase = whatsapp_sync_phase(login.sync_status.as_deref().unwrap_or("syncing"));
            let progress = login.history_sync_progress.unwrap_or(0.0).clamp(0.0, 1.0);
            let pct = (progress * 100.0).round() as u32;
            let chats = login.synced_chats.unwrap_or(0);
            let messages = login.synced_messages.unwrap_or(0);
            v_flex()
                .w_full()
                .max_w(px(380.))
                .gap_2()
                .px_3()
                .py_2()
                .rounded(px(10.))
                .bg(colors.field)
                .border_1()
                .border_color(colors.panel_border)
                .child(
                    h_flex()
                        .justify_between()
                        .child(
                            div()
                                .text_size(px(12.))
                                .font_weight(FontWeight::SEMIBOLD)
                                .child(text("Đồng bộ lịch sử", "History sync")),
                        )
                        .child(div().text_size(px(11.5)).text_color(colors.text_muted).child(format!("{phase} · {pct}%"))),
                )
                .child(
                    div().w_full().h(px(6.)).rounded(px(3.)).bg(colors.text.opacity(0.10)).child(
                        div().h_full().w(relative(progress)).rounded(px(3.)).bg(brand_ui),
                    ),
                )
                .child(
                    div()
                        .text_size(px(11.5))
                        .text_color(colors.text_muted)
                        .child(text(
                            format!("{chats} đoạn chat · {messages} tin nhắn"),
                            format!("{chats} chats · {messages} messages"),
                        )),
                )
        });
        let body = if step == "awaiting_qr" {
            v_flex()
                .w_full()
                .max_w(px(380.))
                .items_center()
                .gap_3()
                .children(login.instructions.clone().map(|line| muted(line, cx)))
                .children(self.image.as_ref().map(|(_, image)| {
                    div()
                        .id("whatsapp-qr")
                        .role(Role::Image)
                        .aria_label(text("Mã QR WhatsApp", "WhatsApp QR code"))
                        .p_3()
                        .rounded(px(12.))
                        .bg(white())
                        .border_1()
                        .border_color(colors.panel_border)
                        .child(img(image.clone()).size(px(220.)))
                }))
                .when(self.image.is_none(), |col| {
                    col.child(Spinner::new().color(brand_ui))
                        .child(muted(text("Đang tạo mã QR…", "Generating QR code…"), cx))
                })
        } else if step == "awaiting_pair_code" {
            v_flex()
                .w_full()
                .max_w(px(380.))
                .items_center()
                .gap_3()
                .child(Spinner::new().color(brand_ui))
                .children(login.instructions.clone().map(|line| muted(line, cx)))
                .children(login.pair_code.clone().map(|code| {
                    let raw_code = code.clone();
                    let display_code = format_pair_code(&code);
                    v_flex()
                        .w_full()
                        .items_center()
                        .gap_2()
                        .child(
                            div()
                                .w_full()
                                .px_4()
                                .py_3()
                                .rounded(px(10.))
                                .bg(colors.field)
                                .border_1()
                                .border_color(colors.panel_border)
                                .text_size(px(28.))
                                .font_weight(FontWeight::BOLD)
                                .text_center()
                                .text_color(colors.text)
                                .child(display_code),
                        )
                        .child(
                            Button::new("connect-wa-copy-code")
                                .child(
                                    h_flex()
                                        .items_center()
                                        .gap(px(6.))
                                        .child(glyph(Glyph::ClipboardCopy, px(13.)))
                                        .child(text("Sao chép mã", "Copy code")),
                                )
                                .on_click(move |_, _, cx| {
                                    cx.write_to_clipboard(ClipboardItem::new_string(raw_code.clone()));
                                }),
                        )
                }))
                .child(muted(
                    text("Mã gồm 8 ký tự sẽ hết hạn sau ít phút.", "This 8-digit pairing code expires shortly."),
                    cx,
                ))
        } else if pair_mode {
            v_flex()
                .w_full()
                .max_w(px(380.))
                .gap_3()
                .child(muted(
                    text(
                        "Nhập số điện thoại kèm mã quốc gia để nhận mã liên kết 8 ký tự.",
                        "Enter your phone number with country code to receive an 8-digit pairing code.",
                    ),
                    cx,
                ))
                .children(phone_field)
                .child(
                    primary("connect-wa-pair", text("Lấy mã liên kết", "Get pairing code"), ProviderId::WhatsApp, cx)
                        .loading(busy)
                        .on_click(cx.listener(|this, _, _, cx| this.submit_whatsapp(cx))),
                )
        } else {
            v_flex()
                .w_full()
                .max_w(px(380.))
                .items_center()
                .gap_3()
                .child(muted(
                    text(
                        "Quét mã QR bằng ứng dụng WhatsApp trên điện thoại.",
                        "Scan a QR code using WhatsApp on your phone.",
                    ),
                    cx,
                ))
                .child(
                    primary("connect-wa-qr", if login.error.is_some() { text("Thử lại", "Retry") } else { text("Đăng nhập bằng QR", "Sign in with QR") }, ProviderId::WhatsApp, cx)
                        .loading(busy)
                        .on_click(cx.listener(|this, _, _, cx| this.request(LoginRequest::Qr, cx))),
                )
        };
        welcome(ProviderId::WhatsApp)
            .w_full()
            .max_w(px(440.))
            .children(self.prompt_notes(prompt, cx))
            .child(toggle)
            .child(body)
            .children(history_card)
            .children(login.error.clone().map(|error| error_banner(error, cx).max_w(px(380.))))
            .when(busy || step != "idle", |form| form.child(self.cancel_button(cx)))
    }

    fn zalo(&self, prompt: &AuthPromptInfo, login: &LoginUi, cx: &mut Context<Self>) -> Div {
        let colors = palette(cx);
        let busy = login.busy;
        let scanned = login.scanned_name.clone();
        let code = self.image.as_ref().filter(|_| busy && scanned.is_none());
        welcome(ProviderId::Zalo)
            .w_full()
            .max_w(px(440.))
            .when(!busy, |form| form.children(self.prompt_notes(prompt, cx)))
            .children(code.map(|(_, image)| {
                // A white margin and subtle border keep the code readable on both dark and light themes.
                div()
                    .id("zalo-qr")
                    .role(Role::Image)
                    .aria_label(text("Mã QR Zalo", "Zalo QR code"))
                    .p_3()
                    .rounded(px(12.))
                    .bg(white())
                    .border_1()
                    .border_color(colors.panel_border)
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
            let wa_field = (self.provider == ProviderId::WhatsApp && self.whatsapp_pair_mode)
                .then(|| self.whatsapp_fields.first())
                .flatten();
            if let Some(field) = self.step.first().or(self.cookies.first()).or(wa_field) {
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
