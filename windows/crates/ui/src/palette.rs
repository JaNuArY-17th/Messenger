//! Semantic colours for the current appearance and accent.
use gpui_kit::*;

use crate::accent::{AccentTheme, readable_against};
use crate::backdrop::Backdrop;

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Palette {
    pub is_dark: bool,
    /// Fill for the main action, selection and outgoing bubbles. For text use `accent_text`.
    pub accent: Hsla,
    pub on_accent: Hsla,
    /// The accent as text or an icon on `panel`, `overlay` or `field`.
    pub accent_text: Hsla,
    /// Window background behind the panels; translucent when the backdrop effect is on.
    pub window: Hsla,
    /// Floating panel (sidebar, chat, info).
    pub panel: Hsla,
    pub panel_border: Hsla,
    /// Popovers, menus and dialogs: always opaque enough to read over content.
    pub overlay: Hsla,
    pub scrim: Hsla,
    pub text: Hsla,
    pub text_muted: Hsla,
    pub hover: Hsla,
    pub selected: Hsla,
    pub field: Hsla,
    pub bubble_in: Hsla,
    pub bubble_in_text: Hsla,
    pub bubble_out: Hsla,
    pub bubble_out_text: Hsla,
    pub danger: Hsla,
    pub success: Hsla,
    pub warning: Hsla,
}

#[derive(Clone, Copy)]
pub(crate) struct Current(pub Palette);

impl Global for Current {}

/// Palette for the current theme. Cheap: call it at the top of `render`.
pub fn palette(cx: &App) -> Palette {
    match cx.try_global::<Current>() {
        Some(current) => current.0,
        None => build(false, Backdrop::Solid, AccentTheme::default().color()),
    }
}

/// Rounded floating panel surface used by every pane.
pub fn glass(radius: impl Into<Pixels>, cx: &App) -> Div {
    let colors = palette(cx);
    let panel = div().rounded(radius.into()).bg(colors.panel).border_1().border_color(colors.panel_border);
    // A shadow would show through a translucent panel as a darker inner area.
    if colors.panel.a < 1. {
        return panel;
    }
    panel.shadow(vec![BoxShadow {
        color: black().opacity(if colors.is_dark { 0.28 } else { 0.08 }),
        offset: point(px(0.), px(2.)),
        blur_radius: px(10.),
        spread_radius: px(0.),
        inset: false,
    }])
}

pub(crate) fn build(dark: bool, backdrop: Backdrop, accent: Hsla) -> Palette {
    let color = |light: u32, dark_value: u32| Hsla::from(rgb(if dark { dark_value } else { light }));
    let (window_alpha, panel_alpha) = match backdrop {
        Backdrop::Solid => (1., 1.),
        Backdrop::Mica => (0.35, 0.7),
        // What lies behind can be of any brightness, so little of it may show.
        Backdrop::Acrylic => (0.75, 0.88),
    };
    let text = color(0x1b1b1f, 0xf2f2f4);
    let accent_fill = readable_against(accent, white());
    let field = color(0xe6e8ed, 0x38383b);
    Palette {
        is_dark: dark,
        accent: accent_fill,
        on_accent: white(),
        // Fields are the least contrasting surface that carries accent text.
        accent_text: readable_against(accent, field),
        window: color(0xebeef3, 0x141519).opacity(window_alpha),
        panel: color(0xfbfbfc, 0x222225).opacity(panel_alpha),
        panel_border: text.opacity(if dark { 0.1 } else { 0.08 }),
        overlay: color(0xffffff, 0x2b2b2e),
        scrim: black().opacity(if dark { 0.55 } else { 0.35 }),
        text,
        text_muted: color(0x5a5d65, 0xabaeb5),
        hover: text.opacity(if dark { 0.07 } else { 0.045 }),
        selected: accent_fill.opacity(if dark { 0.3 } else { 0.14 }),
        field,
        bubble_in: color(0xe8e8ea, 0x4a4a4d),
        bubble_in_text: text,
        bubble_out: accent_fill,
        bubble_out_text: white(),
        danger: color(0xc0262d, 0xff8a8a),
        success: color(0x11703f, 0x4cd68f),
        warning: color(0x855300, 0xffc14d),
    }
}

#[cfg(test)]
mod tests {
    // Not the `test` macro that `gpui_kit::*` brings in.
    use core::prelude::v1::test;

    use super::*;
    use crate::accent::contrast;

    /// The brightnesses that can lie behind a window.
    fn behind(dark: bool, backdrop: Backdrop) -> [Hsla; 2] {
        match (backdrop, dark) {
            (Backdrop::Mica, true) => [black(), rgb(0x3c3c3c).into()],
            (Backdrop::Mica, false) => [rgb(0xd8d8d8).into(), white()],
            _ => [black(), white()],
        }
    }

    #[test]
    fn text_keeps_its_contrast_on_every_surface() {
        for dark in [false, true] {
            for backdrop in [Backdrop::Solid, Backdrop::Mica, Backdrop::Acrylic] {
                for theme in AccentTheme::ALL {
                    let p = build(dark, backdrop, theme.color());
                    let mut pairs = vec![
                        ("on accent", p.on_accent, p.accent),
                        ("bubble in", p.bubble_in_text, p.bubble_in),
                        ("bubble out", p.bubble_out_text, p.bubble_out),
                        ("muted on field", p.text_muted, p.field),
                        ("accent on field", p.accent_text, p.field),
                        ("muted on overlay", p.text_muted, p.overlay),
                    ];
                    for behind in behind(dark, backdrop) {
                        let window = behind.blend(p.window);
                        let panel = window.blend(p.panel);
                        pairs.extend([
                            ("text on window", p.text, window),
                            ("text", p.text, panel),
                            ("muted", p.text_muted, panel),
                            ("muted on hover", p.text_muted, panel.blend(p.hover)),
                            ("text on selected", p.text, panel.blend(p.selected)),
                            ("accent", p.accent_text, panel),
                            ("danger", p.danger, panel),
                            ("success", p.success, panel),
                            ("warning", p.warning, panel),
                        ]);
                    }
                    for (name, text, surface) in pairs {
                        let ratio = contrast(text, surface);
                        assert!(ratio >= 4.5, "{name}: {ratio:.2} ({theme:?}, dark {dark}, {backdrop:?})");
                    }
                }
            }
        }
    }
}
