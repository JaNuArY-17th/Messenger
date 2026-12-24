//! The call window: the caller, the controls, and the web client where it has to be seen.
use gpui_kit::component::button::{Button, ButtonVariants as _};
use gpui_kit::component::spinner::Spinner;
use gpui_kit::component::{h_flex, v_flex};
use gpui_kit::prelude::FluentBuilder as _;
use gpui_kit::*;
use messenger_core::l10n::language;
use messenger_core::model::{CallKind, CallPhase};
use messenger_ui::{Avatar, Glyph, palette};

use super::session::CallSession;

pub struct CallView {
    session: Entity<CallSession>,
    _subscription: Subscription,
}

impl CallView {
    pub fn new(session: Entity<CallSession>, cx: &mut Context<Self>) -> Self {
        let subscription = cx.observe(&session, |_, _, cx| cx.notify());
        Self { session, _subscription: subscription }
    }

    /// A button that sends `command` to the session.
    fn button(
        &self,
        id: &'static str,
        label: &'static str,
        command: impl Fn(&mut CallSession, &mut Context<CallSession>) + 'static,
    ) -> Button {
        let session = self.session.clone();
        Button::new(id).label(label).on_click(move |_, _, cx| session.update(cx, |session, cx| command(session, cx)))
    }

    fn controls(&self, cx: &App) -> Vec<Button> {
        let session = self.session.read(cx);
        let text = |vi, en| language().pick(vi, en);
        let again = session.retry_destination().is_some();
        let call_again = || {
            self.button("call-again", text("Gọi lại", "Call again"), CallSession::retry_call)
                .icon(Glyph::Phone)
                .primary()
        };
        let reconnect = || {
            self.button("call-reconnect", text("Kết nối lại", "Reconnect"), CallSession::reload).icon(Glyph::Refresh)
        };
        let mut buttons = Vec::new();
        match session.phase() {
            CallPhase::SignIn => buttons
                .push(self.button("call-sign-in", text("Đăng nhập", "Sign in"), CallSession::authenticate).primary()),
            CallPhase::Incoming => {
                buttons.push(self.button("call-decline", text("Từ chối", "Decline"), CallSession::decline).danger());
                buttons.push(
                    self.button("call-answer", text("Trả lời", "Answer"), CallSession::answer)
                        .icon(Glyph::Phone)
                        .primary(),
                );
            }
            CallPhase::InCall => {
                let mic = if session.muted() { text("Bật mic", "Unmute") } else { text("Tắt mic", "Mute") };
                buttons.push(self.button("call-mic", mic, CallSession::toggle_microphone));
                if session.kind() == CallKind::Video {
                    let camera = if session.camera_off() {
                        text("Bật camera", "Turn camera on")
                    } else {
                        text("Tắt camera", "Turn camera off")
                    };
                    let button = self.button("call-camera", camera, CallSession::toggle_camera);
                    buttons.push(button.icon(Glyph::Videocamera));
                }
                buttons.push(self.button("call-end", text("Kết thúc", "End call"), CallSession::end).danger());
            }
            CallPhase::Listening if again => buttons.push(call_again()),
            CallPhase::Unconfirmed => {
                if again {
                    buttons.push(call_again());
                }
                buttons.push(reconnect());
            }
            CallPhase::Failed(_) => {
                if again {
                    buttons.push(call_again());
                }
                buttons.push(reconnect().primary());
            }
            CallPhase::Preparing | CallPhase::Opening | CallPhase::Listening => {}
        }
        buttons
    }

    /// The question shown while the page waits for the camera or microphone.
    fn consent(&self, cx: &App) -> Option<impl IntoElement + use<>> {
        let question = match self.session.read(cx).asked_devices() {
            (false, false) => return None,
            (true, true) => language()
                .pick("Cho phép cuộc gọi dùng micrô và camera?", "Let this call use your microphone and camera?"),
            (false, true) => language().pick("Cho phép cuộc gọi dùng camera?", "Let this call use your camera?"),
            (true, false) => language().pick("Cho phép cuộc gọi dùng micrô?", "Let this call use your microphone?"),
        };
        let block = self
            .button("call-block", language().pick("Chặn", "Block"), |session, cx| session.answer_devices(false, cx));
        let allow = self.button("call-allow", language().pick("Cho phép", "Allow"), |session, cx| {
            session.answer_devices(true, cx)
        });
        Some(
            h_flex()
                .flex_none()
                .flex_wrap()
                .justify_center()
                .gap_3()
                .px_4()
                .py_2()
                .child(question)
                .child(block)
                .child(allow.primary()),
        )
    }
}

fn status(phase: &CallPhase) -> SharedString {
    let text = |vi, en| SharedString::from(language().pick(vi, en));
    match phase {
        CallPhase::Preparing => text("Đang chuẩn bị cuộc gọi", "Preparing call"),
        CallPhase::SignIn => text("Đăng nhập để tiếp tục cuộc gọi", "Sign in to continue the call"),
        CallPhase::Listening => text("Sẵn sàng nhận cuộc gọi", "Ready for calls"),
        CallPhase::Opening => text("Đang kết nối", "Connecting"),
        CallPhase::Incoming => text("Cuộc gọi đến", "Incoming call"),
        CallPhase::InCall => text("Đang trong cuộc gọi", "Call in progress"),
        CallPhase::Unconfirmed => text("Không xác nhận được trạng thái cuộc gọi", "Call status could not be confirmed"),
        CallPhase::Failed(message) => message.clone().into(),
    }
}

impl Render for CallView {
    fn render(&mut self, _window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let colors = palette(cx);
        let session = self.session.read(cx);
        let name: SharedString = match session.title() {
            "" => session.account().provider.title().into(),
            title => title.to_owned().into(),
        };
        let status = status(session.phase());
        let notice = session.notice();
        let web_visible = session.web_visible();
        let waiting = matches!(session.phase(), CallPhase::Preparing | CallPhase::Opening);
        let avatar = Avatar::new(name.clone(), px(104.))
            .url(session.retry_destination().and_then(|destination| destination.avatar_url.clone()))
            .fetcher(session.fetcher());
        let (toggle_icon, toggle_label) = if session.showing_web() {
            (Glyph::EyeOff, language().pick("Ẩn trang web", "Hide web page"))
        } else {
            (Glyph::Global, language().pick("Hiện trang web", "Show web page"))
        };
        let target = self.session.clone();
        let warning = move |notice: &'static str| div().text_sm().text_color(colors.warning).child(notice);

        let header = h_flex()
            .flex_none()
            .gap_3()
            .px_4()
            .py_2()
            .child(v_flex().flex_1().min_w_0().when(web_visible, |header| {
                header
                    .child(div().truncate().font_weight(FontWeight::SEMIBOLD).child(name.clone()))
                    .child(div().text_sm().text_color(colors.text_muted).child(status.clone()))
                    .when_some(notice, |header, notice| header.child(warning(notice)))
            }))
            .child(
                self.button("call-web", "", CallSession::toggle_web)
                    .icon(toggle_icon)
                    .ghost()
                    .tooltip(toggle_label)
                    .accessibility_label(toggle_label),
            );

        // The web view is a native child window: the canvas tells it where the body is.
        let placement = canvas(
            move |bounds, window, cx| {
                let scale = window.scale_factor();
                let device = |value: Pixels| (f32::from(value) * scale).round() as i32;
                let area = [
                    device(bounds.origin.x),
                    device(bounds.origin.y),
                    device(bounds.size.width),
                    device(bounds.size.height),
                ];
                target.update(cx, |session, _| session.place(area));
            },
            |_, _, _, _| {},
        );
        let body =
            div().flex_1().min_h_0().relative().child(placement.absolute().size_full()).when(!web_visible, |body| {
                body.child(
                    v_flex()
                        .size_full()
                        .items_center()
                        .justify_center()
                        .gap_4()
                        .px_6()
                        .child(avatar)
                        .child(div().text_xl().font_weight(FontWeight::SEMIBOLD).text_center().child(name))
                        .child(div().text_color(colors.text_muted).text_center().child(status))
                        .when(waiting, |panel| panel.child(Spinner::new()))
                        .when_some(notice, |panel, notice| panel.child(warning(notice).text_center())),
                )
            });

        v_flex()
            .size_full()
            .bg(colors.overlay)
            .text_color(colors.text)
            .child(header)
            .child(body)
            .children(self.consent(cx))
            .child(h_flex().flex_none().flex_wrap().justify_center().gap_3().p_4().children(self.controls(cx)))
    }
}
