//! Restores Messenger's encrypted history, or copies older Zalo messages from the phone.
use gpui_kit::component::{
    Disableable as _, Selectable as _, Sizable as _, Size,
    button::{Button, ButtonVariants as _},
    h_flex,
    input::{Input, InputEvent, InputState, OtpEvent, OtpInput, OtpState},
    spinner::Spinner,
    v_flex,
};
use gpui_kit::*;
use messenger_core::l10n::{Key, tr};
use messenger_core::model::AuthState;
use messenger_core::model::ProviderId;
use messenger_store::{ConnectionState, RestoreRequest, RestoreUi, Session, Workspace};
use messenger_ui::{Glyph, glyph, palette};

use crate::widgets::{error_banner, text};

#[derive(Clone, Copy, PartialEq)]
enum Method {
    Pin,
    RecoveryCode,
}

pub struct RestoreView {
    workspace: Entity<Workspace>,
    session: Entity<Session>,
    method: Method,
    pin: Entity<OtpState>,
    code: Entity<InputState>,
    /// Zalo asks before it sends the request to the phone.
    confirming: bool,
    was_busy: bool,
    focus: FocusHandle,
    _subscriptions: [Subscription; 4],
}

impl RestoreView {
    pub fn new(workspace: Entity<Workspace>, window: &mut Window, cx: &mut Context<Self>) -> Self {
        let session = workspace.read(cx).active_session().clone();
        let pin = cx.new(|cx| OtpState::new(6, window, cx).masked(true));
        let code = cx.new(|cx| {
            let placeholder = text("Mã khôi phục 40 ký tự", "40-character recovery code");
            InputState::new(window, cx)
                .placeholder(placeholder)
                .masked(true)
        });
        let subscriptions = [
            cx.observe_in(&session, window, |this, _, window, cx| {
                this.session_changed(window, cx)
            }),
            cx.subscribe_in(&pin, window, |this, _, event: &OtpEvent, _, cx| {
                if *event == OtpEvent::Complete {
                    this.submit(cx);
                }
            }),
            cx.subscribe_in(
                &code,
                window,
                |this, _, event: &InputEvent, _, cx| match event {
                    InputEvent::PressEnter { .. } => this.submit(cx),
                    InputEvent::Change => cx.notify(),
                    _ => {}
                },
            ),
            // Escape and the scrim drop the view without going through `close`.
            cx.on_release(|this: &mut Self, cx| this.dismiss(cx)),
        ];
        let focus = cx.focus_handle();
        let mut this = Self {
            workspace,
            session,
            method: Method::Pin,
            pin,
            code,
            confirming: false,
            was_busy: false,
            focus,
            _subscriptions: subscriptions,
        };
        if !matches!(this.provider(cx), ProviderId::Instagram | ProviderId::Telegram | ProviderId::WhatsApp) {
            this.request(RestoreRequest::Open, cx);
        }
        this.was_busy = this.session.read(cx).restore.busy;
        this.focus_field(window, cx);
        this
    }

    fn provider(&self, cx: &App) -> ProviderId {
        self.session.read(cx).provider
    }

    fn request(&self, request: RestoreRequest, cx: &mut App) {
        self.session
            .update(cx, |session, cx| session.restore_history(request, cx));
    }

    /// Only while open: a second `Dismiss` would mean "not now" to the Messenger banner.
    fn dismiss(&self, cx: &mut App) {
        if self.session.read(cx).restore.open {
            self.request(RestoreRequest::Dismiss, cx);
        }
    }

    fn close(&mut self, cx: &mut Context<Self>) {
        self.dismiss(cx);
        self.workspace
            .update(cx, |workspace, cx| workspace.close_overlay(cx));
    }

    fn focus_field(&self, window: &mut Window, cx: &mut Context<Self>) {
        let restore = &self.session.read(cx).restore;
        // A status means there is nothing left to enter.
        if self.provider(cx) != ProviderId::Messenger || restore.status.is_some() {
            self.focus.focus(window, cx);
        } else if self.method == Method::Pin {
            self.pin.update(cx, |pin, cx| pin.focus(window, cx));
        } else {
            self.code.update(cx, |code, cx| code.focus(window, cx));
        }
    }

    fn session_changed(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        let restore = self.session.read(cx).restore.clone();
        let finished = std::mem::replace(&mut self.was_busy, restore.busy) && !restore.busy;
        if finished && self.provider(cx) == ProviderId::Messenger {
            // A rejected PIN is typed again; an accepted code is no longer needed.
            self.pin.update(cx, |pin, cx| pin.set_value("", window, cx));
            if restore.error.is_none() {
                self.code
                    .update(cx, |code, cx| code.set_value("", window, cx));
            }
            self.focus_field(window, cx);
        }
        cx.notify();
    }

    fn submit(&mut self, cx: &mut Context<Self>) {
        if self.session.read(cx).restore.busy {
            return;
        }
        let request = match self.method {
            Method::Pin => {
                let pin = self.pin.read(cx).value().to_string();
                (pin.len() == 6).then_some(RestoreRequest::Pin(pin))
            }
            Method::RecoveryCode => {
                let code = self.code.read(cx).value().trim().to_owned();
                (!code.is_empty()).then_some(RestoreRequest::RecoveryCode(code))
            }
        };
        if let Some(request) = request {
            self.request(request, cx);
            // The request can fail before it starts, which never turns `busy` on.
            self.was_busy = self.session.read(cx).restore.busy;
            cx.notify();
        }
    }

    fn paste(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        if self.session.read(cx).restore.busy {
            return;
        }
        let Some(pasted) = cx.read_from_clipboard().and_then(|item| item.text()) else {
            return;
        };
        match self.method {
            Method::Pin => {
                let digits: String = pasted
                    .chars()
                    .filter(char::is_ascii_digit)
                    .take(6)
                    .collect();
                self.pin
                    .update(cx, |pin, cx| pin.set_value(digits, window, cx));
                self.submit(cx);
            }
            Method::RecoveryCode => {
                let code = pasted.trim().to_owned();
                self.code
                    .update(cx, |input, cx| input.set_value(code, window, cx));
                cx.notify();
            }
        }
    }

    fn messenger(&self, restore: &RestoreUi, cx: &mut Context<Self>) -> Div {
        let colors = palette(cx);
        let body = v_flex().gap_4();
        let error = restore.error.clone().map(|error| error_banner(error, cx));
        // Enrolled, or without a backup: only the state of the history is left to show.
        if let Some(status) = restore.status.clone() {
            let retry = !restore.completed;
            return body
                .child(note(status, cx))
                .children(error)
                .children(retry.then(|| {
                    Button::new("restore-refresh")
                        .label(text("Kiểm tra lại", "Check again"))
                        .on_click(
                            cx.listener(|this, _, _, cx| this.request(RestoreRequest::Open, cx)),
                        )
                }));
        }
        let busy = restore.busy;
        let tab =
            |id: &'static str, label: &'static str, method: Method, cx: &mut Context<Self>| {
                let selected = self.method == method;
                let button = Button::new(id)
                    .label(label)
                    .selected(selected)
                    .disabled(busy)
                    .flex_1();
                let button = if selected {
                    button.primary()
                } else {
                    button.ghost()
                };
                button.on_click(cx.listener(move |this, _, window, cx| {
                    this.method = method;
                    this.focus_field(window, cx);
                    cx.notify();
                }))
            };
        let tabs = h_flex()
            .gap_1()
            .p_1()
            .rounded(px(12.))
            .bg(colors.field)
            .child(tab(
                "restore-pin",
                text("Mã PIN 6 số", "6-digit PIN"),
                Method::Pin,
                cx,
            ))
            .child(tab(
                "restore-code",
                text("Mã 40 ký tự", "40-character code"),
                Method::RecoveryCode,
                cx,
            ));
        let body = body.child(tabs).children(error);
        match self.method {
            Method::Pin => body
                .child(note(
                    text(
                        "Nhập mã PIN Messenger 6 chữ số của kho lưu trữ an toàn.",
                        "Enter your 6-digit Messenger PIN for secure storage.",
                    ),
                    cx,
                ))
                .child(
                    OtpInput::new(&self.pin)
                        .with_size(Size::Size(px(42.)))
                        .disabled(busy),
                )
                .child(if busy {
                    h_flex()
                        .justify_center()
                        .gap_2()
                        .child(Spinner::new().small().color(colors.accent))
                        .child(note(text("Đang xác minh mã PIN…", "Verifying PIN…"), cx))
                } else {
                    note(
                        text(
                            "Mã PIN được xác minh ngay khi bạn nhập đủ 6 chữ số.",
                            "PIN is verified automatically when all 6 digits are entered.",
                        ),
                        cx,
                    )
                }),
            Method::RecoveryCode => {
                let empty = self.code.read(cx).value().trim().is_empty();
                body.child(note(
                    text(
                        "Nhập hoặc dán mã khôi phục 40 ký tự.",
                        "Enter or paste your 40-character recovery code.",
                    ),
                    cx,
                ))
                .child(
                    h_flex()
                        .gap_2()
                        .child(
                            div().flex_1().min_w_0().child(
                                Input::new(&self.code)
                                    .id("restore-recovery-code")
                                    .mask_toggle()
                                    .disabled(busy),
                            ),
                        )
                        .child(
                            Button::new("restore-paste")
                                .label(text("Dán", "Paste"))
                                .disabled(busy)
                                .on_click(
                                    cx.listener(|this, _, window, cx| this.paste(window, cx)),
                                ),
                        ),
                )
                .child(
                    Button::new("restore-submit")
                        .primary()
                        .label(if busy {
                            text("Đang khôi phục…", "Restoring…")
                        } else {
                            text("Khôi phục tin nhắn", "Restore Messages")
                        })
                        .loading(busy)
                        .disabled(busy || empty)
                        .on_click(cx.listener(|this, _, _, cx| this.submit(cx))),
                )
            }
        }
    }

    fn zalo(&self, restore: &RestoreUi, cx: &mut Context<Self>) -> Div {
        let colors = palette(cx);
        let session = self.session.read(cx);
        let connected =
            session.auth == AuthState::Ready && session.connection == ConnectionState::Online;
        let body = v_flex().gap_4();
        let error = restore.error.clone().map(|error| error_banner(error, cx));
        if restore.busy {
            // The store has no report yet while the request is on its way.
            let status = restore.status.clone().unwrap_or_else(|| {
                text(
                    "Đang gửi yêu cầu đến điện thoại…",
                    "Sending the request to your phone…",
                )
                .into()
            });
            return body
                .child(
                    h_flex()
                        .justify_center()
                        .child(Spinner::new().color(colors.accent)),
                )
                .child(note(status, cx))
                .children(error)
                .child(
                    Button::new("restore-cancel-sync")
                        .label(text("Hủy đồng bộ", "Cancel sync"))
                        .on_click(cx.listener(|this, _, _, cx| {
                            this.request(RestoreRequest::CancelPhoneSync, cx)
                        })),
                );
        }
        if self.confirming {
            return body
                .child(note(
                    text(
                        "Zalo sẽ yêu cầu bạn xác nhận trên điện thoại. Hãy để ứng dụng này mở trong khi chuyển dữ liệu.",
                        "Zalo will ask you to confirm on your phone. Keep this app open during the transfer.",
                    ),
                    cx,
                ))
                .child(
                    h_flex()
                        .justify_end()
                        .gap_2()
                        .child(Button::new("restore-back").label(tr(Key::Cancel)).on_click(cx.listener(
                            |this, _, _, cx| {
                                this.confirming = false;
                                cx.notify();
                            },
                        )))
                        .child(
                            Button::new("restore-request-sync")
                                .primary()
                                .label(text("Gửi yêu cầu", "Request sync"))
                                .disabled(!connected)
                                .on_click(cx.listener(|this, _, _, cx| {
                                    this.confirming = false;
                                    this.request(RestoreRequest::StartPhoneSync, cx);
                                    cx.notify();
                                })),
                        ),
                );
        }
        let retry = error.is_some() || (restore.status.is_some() && !restore.completed);
        let status = restore.status.clone().unwrap_or_else(|| {
            text(
                "Nhập lịch sử tin nhắn cũ trực tiếp từ điện thoại của bạn.",
                "Import older message history directly from your phone.",
            )
            .into()
        });
        body.child(note(status, cx))
            .children(error)
            .children((!connected).then(|| {
                note(
                    text("Cần kết nối Zalo để đồng bộ.", "Connect to Zalo to sync."),
                    cx,
                )
            }))
            .child(
                Button::new("restore-sync")
                    .primary()
                    .label(if retry {
                        text("Thử đồng bộ lại…", "Try syncing again…")
                    } else {
                        text("Đồng bộ từ điện thoại…", "Sync from phone…")
                    })
                    .disabled(!connected)
                    .on_click(cx.listener(|this, _, _, cx| {
                        this.confirming = true;
                        cx.notify();
                    })),
            )
    }
}

fn note(message: impl Into<SharedString>, cx: &App) -> Div {
    div()
        .w_full()
        .text_center()
        .text_size(px(12.5))
        .text_color(palette(cx).text_muted)
        .child(message.into())
}

impl Render for RestoreView {
    fn render(&mut self, _: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let colors = palette(cx);
        let restore = self.session.read(cx).restore.clone();
        let (title, subtitle, content) = match self.provider(cx) {
            ProviderId::Messenger => (
                tr(Key::RestoreEncryptedMessages),
                text(
                    "Mở khóa lịch sử trò chuyện mã hóa đầu cuối",
                    "Unlock end-to-end encrypted chat history",
                ),
                self.messenger(&restore, cx),
            ),
            ProviderId::Zalo => (
                text("Đồng bộ tin nhắn từ điện thoại", "Phone Message Sync"),
                text(
                    "Sao chép tin nhắn cũ sang máy tính",
                    "Copy older messages to this computer",
                ),
                self.zalo(&restore, cx),
            ),
            ProviderId::Instagram | ProviderId::Telegram | ProviderId::WhatsApp => {
                let name = self.provider(cx).title();
                (
                    text("Khôi phục tin nhắn", "Restore messages"),
                    name,
                    div().child(note(
                        text(
                            format!("{name} không hỗ trợ khôi phục lịch sử tin nhắn trong ứng dụng này."),
                            format!("Restoring message history is not available for {name}."),
                        ),
                        cx,
                    )),
                )
            }
        };
        let header = h_flex()
            .gap_3()
            .child(
                div()
                    .flex()
                    .flex_none()
                    .items_center()
                    .justify_center()
                    .size(px(44.))
                    .rounded_full()
                    .bg(colors.accent.opacity(0.14))
                    .child(glyph(Glyph::ShieldLock, px(20.)).text_color(colors.accent_text)),
            )
            .child(
                v_flex()
                    .flex_1()
                    .min_w_0()
                    .child(
                        div()
                            .text_size(px(17.))
                            .font_weight(FontWeight::BOLD)
                            .child(title),
                    )
                    .child(
                        div()
                            .text_size(px(12.))
                            .text_color(colors.text_muted)
                            .child(subtitle),
                    ),
            )
            .child(
                Button::new("restore-close")
                    .ghost()
                    .compact()
                    .small()
                    .rounded_full()
                    .size(px(28.))
                    .tooltip(tr(Key::Close))
                    .accessibility_label(tr(Key::Close))
                    .child(glyph(Glyph::Close, px(12.)).text_color(colors.text_muted))
                    .on_click(cx.listener(|this, _, _, cx| this.close(cx))),
            );
        v_flex()
            .track_focus(&self.focus)
            .on_key_down(cx.listener(|this, event: &KeyDownEvent, window, cx| {
                // The PIN boxes only take typed digits, so pasting is handled here.
                if this.method == Method::Pin
                    && this.pin.focus_handle(cx).is_focused(window)
                    && event.keystroke.modifiers.secondary(cx)
                    && event.keystroke.key == "v"
                {
                    cx.stop_propagation();
                    this.paste(window, cx);
                }
            }))
            .w(px(400.))
            .max_h_full()
            .gap(px(18.))
            .p_6()
            .rounded(px(14.))
            .bg(colors.overlay)
            .border_1()
            .border_color(colors.panel_border)
            .shadow_lg()
            .text_color(colors.text)
            .child(header)
            .child(content)
    }
}
