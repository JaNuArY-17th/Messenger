//! Keeps the palette, GPUI Kit's theme and the window backdrops in step with settings and the system.
use gpui_kit::component::{Root, Theme, ThemeMode};
use gpui_kit::*;
use messenger_store::{Appearance, Settings};

use crate::accent::{AccentTheme, readable_against};
use crate::backdrop::Backdrop;
use crate::fonts;
use crate::palette::{Current, Palette, build, palette};

pub(crate) fn init(cx: &mut App) {
    sync(cx);
    cx.observe_global::<Settings>(sync).detach();
    cx.observe_new::<Root>(|_, window, cx| {
        let Some(window) = window else { return };
        Backdrop::current(Settings::get(cx).translucent).apply(palette(cx).is_dark, window);
        window
            .observe_window_appearance(|_, cx| {
                // GPUI gives the title bar the system's appearance after this callback, so ours has
                // to be applied on a later turn.
                cx.spawn(async |cx| {
                    cx.update(|cx| {
                        sync(cx);
                        apply_backdrop(cx);
                    });
                })
                .detach();
            })
            .detach();
    })
    .detach();
}

fn is_dark(cx: &App) -> bool {
    match Settings::get(cx).appearance {
        Appearance::Light => false,
        Appearance::Dark => true,
        Appearance::System => ThemeMode::from(cx.window_appearance()).is_dark(),
    }
}

/// Rebuilds the palette and GPUI Kit's theme if the settings or the system changed them.
pub(crate) fn sync(cx: &mut App) {
    let settings = Settings::get(cx);
    let accent = AccentTheme::from_id(&settings.accent).color_with_custom(&settings.last_custom_accent_hex);
    let colors = build(is_dark(cx), Backdrop::current(settings.translucent), accent);
    let font = fonts::family(cx);
    if cx.try_global::<Current>().is_some_and(|current| current.0 == colors) && Theme::global(cx).font_family == font {
        return;
    }
    cx.set_global(Current(colors));
    let mode = if colors.is_dark { ThemeMode::Dark } else { ThemeMode::Light };
    if Theme::global(cx).mode != mode {
        Theme::change(mode, None, cx);
    }
    Theme::update(cx, |theme| style_components(theme, &colors, font));
    apply_backdrop(cx);
}

fn apply_backdrop(cx: &mut App) {
    // A window that is being updated right now cannot be entered again, so wait for it.
    cx.defer(|cx| {
        let backdrop = Backdrop::current(Settings::get(cx).translucent);
        let dark = palette(cx).is_dark;
        for window in cx.windows() {
            let _ = window.update(cx, |_, window, _| backdrop.apply(dark, window));
        }
    });
}

fn style_components(theme: &mut Theme, colors: &Palette, font: SharedString) {
    let hovered = |color: Hsla| Hsla { l: color.l * 0.94, ..color };
    let pressed = |color: Hsla| Hsla { l: color.l * 0.88, ..color };
    let accent = colors.accent;

    theme.font_family = font;
    theme.font_size = px(14.);
    theme.radius = px(8.);
    theme.radius_lg = px(14.);

    theme.background = colors.overlay;
    theme.foreground = colors.text;
    theme.muted = colors.field;
    theme.muted_foreground = colors.text_muted;
    theme.border = colors.panel_border;
    theme.input = colors.text.opacity(0.16);
    theme.popover = colors.overlay;
    theme.popover_foreground = colors.text;
    theme.overlay = colors.scrim;
    // In GPUI Kit `accent` is the highlighted menu row, not the brand colour.
    theme.accent = colors.hover;
    theme.accent_foreground = colors.text;

    theme.primary = accent;
    theme.primary_hover = hovered(accent);
    theme.primary_active = pressed(accent);
    theme.primary_foreground = colors.on_accent;
    theme.button_primary = accent;
    theme.button_primary_hover = hovered(accent);
    theme.button_primary_active = pressed(accent);
    theme.button_primary_foreground = colors.on_accent;
    theme.secondary = colors.field;
    theme.secondary_hover = hovered(colors.field);
    theme.secondary_active = pressed(colors.field);
    theme.secondary_foreground = colors.text;

    theme.ring = colors.accent_text;
    theme.caret = colors.accent_text;
    theme.selection = accent.opacity(if colors.is_dark { 0.5 } else { 0.25 });
    theme.link = colors.accent_text;
    theme.link_hover = colors.accent_text;
    theme.link_active = colors.accent_text;

    theme.colors.list = transparent_black();
    theme.list_hover = colors.hover;
    theme.list_active = colors.selected;
    theme.list_active_border = transparent_black();
    theme.switch = colors.text.opacity(0.22);
    theme.slider_bar = accent;
    theme.progress_bar = accent;
    theme.skeleton = colors.text.opacity(if colors.is_dark { 0.085 } else { 0.065 });
    theme.title_bar = transparent_black();
    theme.title_bar_border = transparent_black();
    theme.scrollbar = transparent_black();
    theme.scrollbar_thumb = colors.text.opacity(0.26);
    theme.scrollbar_thumb_hover = colors.text.opacity(0.42);

    let danger = readable_against(rgb(0xd92d35).into(), white());
    theme.danger = danger;
    theme.danger_hover = hovered(danger);
    theme.danger_active = pressed(danger);
    theme.danger_foreground = white();
    theme.success = colors.success;
    theme.warning = colors.warning;
}
