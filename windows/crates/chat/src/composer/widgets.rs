//! Small controls shared by the composer, its pickers and the details dialogs.
use gpui_kit::component::{
    Sizable as _,
    button::{Button, ButtonVariants as _},
    input::{Input, InputState},
};
use gpui_kit::prelude::FluentBuilder as _;
use gpui_kit::*;
use messenger_core::l10n::{Key, tr};
use messenger_store::Session;
use messenger_ui::{Glyph, glyph, palette};

/// Quiet icon-only button. `label` is both the tooltip and the accessible name.
pub(crate) fn icon_button(
    id: impl Into<ElementId>,
    icon: Glyph,
    icon_size: Pixels,
    color: Hsla,
    label: impl Into<SharedString>,
) -> Button {
    child_button(id, glyph(icon, icon_size).text_color(color), label).size(icon_size + px(11.))
}

/// Like [`icon_button`], showing `child`.
pub(crate) fn child_button(
    id: impl Into<ElementId>,
    child: impl IntoElement,
    label: impl Into<SharedString>,
) -> Button {
    let label = label.into();
    Button::new(id)
        .ghost()
        .compact()
        .small()
        .rounded(px(8.))
        .p_0()
        .tooltip(label.clone())
        .accessibility_label(label)
        .child(child)
}

pub(crate) fn close_button(id: impl Into<ElementId>, cx: &App) -> Button {
    icon_button(id, Glyph::Close, px(12.), palette(cx).text_muted, tr(Key::Close))
}

/// Pill-shaped search input with a magnifier and a clear button.
pub(crate) fn search_field(id: impl Into<ElementId>, state: &Entity<InputState>, cx: &App) -> Input {
    let colors = palette(cx);
    Input::new(state)
        .id(id)
        .appearance(false)
        .cleanable(true)
        .prefix(glyph(Glyph::Magnifier, px(15.)).text_color(colors.text_muted))
        .h(px(36.))
        .px_3()
        .text_size(px(13.))
        .rounded(px(18.))
        .bg(colors.field)
}

/// `#RRGGBB` or `#AARRGGBB`, as sent in chat themes.
pub(crate) fn theme_color(value: Option<&str>) -> Option<Hsla> {
    let hex = value?.trim().trim_start_matches('#');
    let value = u32::from_str_radix(hex, 16).ok()?;
    match hex.len() {
        6 => Some(rgb(value).into()),
        8 => Some(rgba(value.rotate_left(8)).into()),
        _ => None,
    }
}

/// Accent of the open chat: its Messenger theme when it has one, else the app accent.
pub(crate) fn chat_accent(session: &Session, cx: &App) -> Hsla {
    chat_theme(session)
        .and_then(|theme| theme_color(theme.controls.as_deref()).or_else(|| theme_color(theme.outgoing.as_deref())))
        .unwrap_or_else(|| palette(cx).accent)
}

/// Theme of the open chat, ignoring a header left over from the previous one.
pub(crate) fn chat_theme(session: &Session) -> Option<&messenger_core::model::ConversationTheme> {
    let header = session.header.as_ref()?;
    (Some(&header.thread_id) == session.selected_thread_id.as_ref()).then_some(header.theme.as_ref())?
}

/// Small muted or error line under a control.
pub(crate) fn note(text: impl Into<SharedString>, danger: bool, cx: &App) -> Div {
    let colors = palette(cx);
    div()
        .text_size(px(12.))
        .text_color(colors.text_muted)
        .when(danger, |this| this.text_color(colors.danger))
        .child(text.into())
}

#[cfg(test)]
mod tests {
    use super::theme_color;

    #[test]
    fn theme_colors_put_alpha_first() {
        let opaque = theme_color(Some("#FF0000")).unwrap();
        assert_eq!(theme_color(Some("#FFFF0000")), Some(opaque));
        assert!((theme_color(Some("#80FF0000")).unwrap().a - 0.5).abs() < 0.01);
        for bad in [None, Some(""), Some("#12"), Some("red")] {
            assert_eq!(theme_color(bad), None);
        }
    }
}
