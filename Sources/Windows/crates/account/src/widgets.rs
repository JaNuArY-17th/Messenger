//! Controls shared by the views of this crate.
use gpui_kit::component::{h_flex, spinner::Spinner, v_flex};
use gpui_kit::*;
use messenger_core::l10n;
use messenger_ui::{Glyph, glyph, palette};

/// Text in the current interface language.
pub(crate) fn text<T>(vi: T, en: T) -> T {
    l10n::language().pick(vi, en)
}

pub(crate) fn error_banner(message: impl Into<SharedString>, cx: &App) -> Div {
    let colors = palette(cx);
    h_flex()
        .items_start()
        .gap_2()
        .w_full()
        .px_3()
        .py_2()
        .rounded(px(12.))
        .border_1()
        .border_color(colors.danger.opacity(0.35))
        .bg(colors.danger.opacity(0.14))
        .text_size(px(12.5))
        .text_color(colors.text)
        .child(div().pt(px(2.)).flex_none().child(glyph(Glyph::DangerTriangle, px(13.)).text_color(colors.danger)))
        .child(div().flex_1().min_w_0().child(message.into()))
}

/// A title, an explanation and a spinner while something runs.
pub(crate) fn busy_view(title: impl Into<SharedString>, message: impl Into<SharedString>, cx: &App) -> Div {
    let colors = palette(cx);
    v_flex()
        .items_center()
        .gap_4()
        .child(
            v_flex()
                .items_center()
                .gap(px(6.))
                .text_center()
                .child(div().text_size(px(20.)).font_weight(FontWeight::BOLD).child(title.into()))
                .child(div().text_size(px(13.)).text_color(colors.text_muted).child(message.into())),
        )
        .child(Spinner::new().color(colors.accent))
}
