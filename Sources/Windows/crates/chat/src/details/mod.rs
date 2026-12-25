//! Conversation details panel and its dialogs.
mod forward;
mod history;
mod info;
mod library;
mod members;
mod nickname;
mod thread_emoji;

pub use forward::ForwardDialog;
pub use info::ThreadInfo;
pub use nickname::NicknameEditor;
pub use thread_emoji::ThreadEmojiPicker;
pub(crate) use history::{link_ranges, url_host};

use std::rc::Rc;

use gpui_kit::component::{
    Sizable as _, WindowExt as _,
    button::{Button, ButtonVariant, ButtonVariants as _},
    h_flex, v_flex,
};
use gpui_kit::*;
use messenger_core::l10n::{Key, language, tr};
use messenger_store::{Session, Workspace};
use messenger_ui::{Glyph, glyph, palette};

use crate::composer::widgets::close_button;

/// Vietnamese or English text that has no shared key.
fn text(vi: &'static str, en: &'static str) -> &'static str {
    language().pick(vi, en)
}

/// Id of the open chat, for telling whether an action still targets it.
fn is_open(session: &Session, thread_id: &str) -> bool {
    session.selected_thread_id.as_deref() == Some(thread_id)
}

/// 44 px row of the details panel that runs a command.
fn action_row(id: impl Into<ElementId>, icon: Glyph, label: impl Into<SharedString>, color: Hsla) -> Button {
    let label = label.into();
    Button::new(id)
        .ghost()
        .w_full()
        .h(px(44.))
        .rounded(px(9.))
        .pl(px(18.))
        .pr(px(10.))
        .accessibility_label(label.clone())
        .child(
            h_flex()
                .w_full()
                .gap(px(10.))
                .text_size(px(12.))
                .font_weight(FontWeight::MEDIUM)
                .text_color(color)
                .child(glyph(icon, px(16.)).flex_none().text_color(color))
                .child(div().min_w_0().truncate().child(label)),
        )
}

struct Confirmation {
    title: SharedString,
    body: SharedString,
    action: SharedString,
    destructive: bool,
}

fn confirm(content: Confirmation, on_ok: impl Fn(&mut App) + 'static, window: &mut Window, cx: &mut App) {
    let on_ok = Rc::new(on_ok);
    window.open_alert_dialog(cx, move |alert, _, _| {
        let on_ok = on_ok.clone();
        alert
            .confirm()
            .title(content.title.clone())
            .description(content.body.clone())
            .cancel_text(tr(Key::Cancel))
            .ok_text(content.action.clone())
            .ok_variant(if content.destructive { ButtonVariant::Danger } else { ButtonVariant::Primary })
            .on_ok(move |_, _, cx| {
                on_ok(cx);
                true
            })
    });
}

fn close_overlay(workspace: &Entity<Workspace>, cx: &mut App) {
    workspace.update(cx, |workspace, cx| workspace.close_overlay(cx));
}

/// Dialog surface with a centred title and a close button. The shell draws the scrim behind it.
fn dialog_shell(
    title: impl Into<SharedString>,
    width: Pixels,
    busy: bool,
    on_close: impl Fn(&ClickEvent, &mut Window, &mut App) + 'static,
    cx: &App,
) -> Div {
    use gpui_kit::component::Disableable as _;
    let colors = palette(cx);
    v_flex()
        .w(width)
        .max_h_full()
        .rounded(px(14.))
        .bg(colors.overlay)
        .border_1()
        .border_color(colors.panel_border)
        .shadow_lg()
        .text_color(colors.text)
        .child(
            h_flex()
                .relative()
                .flex_none()
                .h(px(54.))
                .justify_center()
                .border_b_1()
                .border_color(colors.panel_border)
                .child(div().text_size(px(18.)).font_weight(FontWeight::BOLD).child(title.into()))
                .child(
                    div()
                        .absolute()
                        .right(px(12.))
                        .child(close_button("dialog-close", cx).disabled(busy).on_click(on_close)),
                ),
        )
}

fn spinner() -> Div {
    h_flex().justify_center().p_3().child(gpui_kit::component::spinner::Spinner::new().small())
}
