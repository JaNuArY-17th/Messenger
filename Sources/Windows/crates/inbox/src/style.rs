//! Small visual helpers shared by the inbox views.
use gpui_kit::component::button::{Button, ButtonCustomVariant, ButtonVariants};
use gpui_kit::component::input::{Input, InputState};
use gpui_kit::component::skeleton::Skeleton;
use gpui_kit::component::{h_flex, v_flex};
use gpui_kit::prelude::FluentBuilder;
use gpui_kit::*;
use messenger_core::l10n::{AppLanguage, Language};
use messenger_core::model::ProviderId;
use messenger_store::{ConnectionState, LanguagePref, Settings};
use messenger_ui::{Glyph, Palette, glyph};

pub fn lang(cx: &App) -> Language {
    match Settings::get(cx).language {
        LanguagePref::System => AppLanguage::System.resolved(),
        LanguagePref::Vietnamese => Language::Vi,
        LanguagePref::English => Language::En,
    }
}

/// Brand colour of a provider (Swift `inboxThemeColor`). Independent of theme and accent.
pub fn provider_tint(provider: ProviderId) -> Hsla {
    match provider {
        ProviderId::Messenger => rgb(0x0085ff),
        ProviderId::Instagram => rgb(0xcc2b7d),
        ProviderId::Zalo => rgb(0x0180c6),
        ProviderId::Telegram => rgb(0x26a5e4),
        ProviderId::WhatsApp => rgb(0x0f7a41),
    }
    .into()
}

/// `a` mixed with `amount` of `b`, fully opaque.
pub fn mix(a: Hsla, b: Hsla, amount: f32) -> Hsla {
    let (a, b) = (a.to_rgb(), b.to_rgb());
    let lerp = |a: f32, b: f32| a + (b - a) * amount;
    Rgba { r: lerp(a.r, b.r), g: lerp(a.g, b.g), b: lerp(a.b, b.b), a: 1. }.into()
}

pub fn status_text(state: ConnectionState, lang: Language) -> &'static str {
    match state {
        ConnectionState::Online => lang.pick("Đã kết nối", "Connected"),
        ConnectionState::Syncing => lang.pick("Đang đồng bộ", "Synchronizing"),
        ConnectionState::Reconnecting => lang.pick("Đang kết nối lại", "Reconnecting"),
        ConnectionState::Failed => lang.pick("Không thể đồng bộ", "Unable to synchronize"),
        ConnectionState::Offline => lang.pick("Mất kết nối mạng", "Network offline"),
        ConnectionState::Expired => lang.pick("Phiên đăng nhập đã hết hạn", "Session expired"),
    }
}

/// Colour that flags a connection problem; `None` while things work.
pub fn status_color(state: ConnectionState, p: &Palette) -> Option<Hsla> {
    match state {
        ConnectionState::Expired => Some(p.danger),
        ConnectionState::Failed | ConnectionState::Offline => Some(p.warning),
        _ => None,
    }
}

/// Flat button filled with `fill`; hover and press deepen the fill.
pub fn fill_button(id: impl Into<ElementId>, fill: Hsla, text: Hsla, p: &Palette, cx: &App) -> Button {
    let variant = ButtonCustomVariant::new(cx)
        .color(fill)
        .foreground(text)
        .hover_foreground(text)
        .hover(fill.blend(p.text.opacity(0.08)))
        .active(fill.blend(p.text.opacity(0.14)));
    // Custom variants tint their resting colour; paint the fill as given.
    Button::new(id).custom(variant).bg(fill)
}

/// Round icon-only button with a tooltip and accessible name.
pub fn round_button(
    id: impl Into<ElementId>,
    label: impl Into<SharedString>,
    icon: impl IntoElement,
    size: f32,
    colors: (Hsla, Hsla),
    p: &Palette,
    cx: &App,
) -> Button {
    let label = label.into();
    fill_button(id, colors.0, colors.1, p, cx)
        .rounded(px(size / 2.))
        .size(px(size))
        .p_0()
        .child(icon)
        .tooltip(label.clone())
        .accessibility_label(label)
}

/// Default fill of round header buttons.
pub fn button_fill(p: &Palette) -> Hsla {
    p.text.opacity(if p.is_dark { 0.13 } else { 0.08 })
}

/// Selectable capsule: filters and dialog modes.
pub fn pill(id: &'static str, title: impl Into<SharedString>, selected: bool, p: &Palette, cx: &App) -> Button {
    let (fill, text) =
        if selected { (p.accent.opacity(0.16), p.accent) } else { (p.text.opacity(0.06), p.text_muted) };
    let title = title.into();
    fill_button(id, fill, text, p, cx)
        .rounded(px(13.))
        .h(px(26.))
        .px(px(11.))
        .accessibility_label(title.clone())
        .aria_selected(selected)
        .child(
            div()
                .text_size(px(11.5))
                .font_weight(if selected { FontWeight::SEMIBOLD } else { FontWeight::MEDIUM })
                .child(title),
        )
}

/// Rounded search box; `trailing` holds the clear button or a shortcut hint.
pub fn search_field(
    id: &'static str,
    input: &Entity<InputState>,
    label: &'static str,
    trailing: impl IntoElement,
    p: &Palette,
    window: &Window,
    cx: &App,
) -> Div {
    let focused = input.focus_handle(cx).is_focused(window);
    h_flex()
        .h(px(32.))
        .px(px(11.))
        .gap(px(7.))
        .rounded(px(14.))
        .bg(p.field)
        .border_1()
        .border_color(if focused { p.accent } else { p.panel_border })
        .child(glyph(Glyph::Magnifier, px(13.)).flex_none().text_color(p.text_muted))
        .child(div().flex_1().min_w_0().text_size(px(12.)).child(
            Input::new(input).id(id).appearance(false).aria_label(label).px_0().text_size(px(12.)),
        ))
        .child(trailing)
}

pub fn bone(width: f32, height: f32) -> Skeleton {
    Skeleton::new().flex_none().w(px(width)).h(px(height)).rounded(px(5.))
}

/// Loading placeholder shaped like a conversation row.
pub fn thread_skeleton(ix: usize, compact: bool) -> Div {
    const TITLES: [f32; 9] = [128., 96., 146., 112., 134., 88., 140., 106., 122.];
    const SNIPPETS: [f32; 9] = [178., 142., 192., 154., 168., 128., 184., 148., 164.];
    let avatar = if compact { 36. } else { 44. };
    h_flex()
        .h(px(if compact { 50. } else { 60. }))
        .px(px(10.))
        .gap(px(11.))
        .overflow_hidden()
        .child(bone(avatar, avatar).rounded_full())
        .child(
            v_flex()
                .flex_1()
                .min_w_0()
                .gap(px(6.))
                .child(
                    h_flex().justify_between().child(bone(TITLES[ix % 9], 12.)).child(bone(32., 9.)),
                )
                .child(bone(SNIPPETS[ix % 9], 10.)),
        )
}

/// Loading placeholder shaped like a person row.
pub fn person_skeleton(width: f32, avatar: f32) -> Div {
    h_flex()
        .px(px(10.))
        .py(px(7.))
        .gap(px(10.))
        .child(bone(avatar, avatar).rounded_full())
        .child(bone(width, 12.))
}

/// Centred icon, title, hint and optional action for empty and error states.
pub fn notice(
    icon: Glyph,
    title: impl Into<SharedString>,
    hint: Option<SharedString>,
    actions: Vec<AnyElement>,
    p: &Palette,
) -> Div {
    v_flex()
        .size_full()
        .items_center()
        .justify_center()
        .gap(px(10.))
        .p(px(24.))
        .text_center()
        .child(glyph(icon, px(28.)).text_color(p.text_muted))
        .child(div().text_size(px(14.)).font_weight(FontWeight::SEMIBOLD).text_color(p.text).child(title.into()))
        .when_some(hint, |el, hint| el.child(div().text_size(px(12.)).text_color(p.text_muted).child(hint)))
        .children(actions)
}
