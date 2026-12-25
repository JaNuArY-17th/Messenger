//! Settings overlay: section sidebar, header and the scrolling section body.
mod accounts;
mod fonts;
mod preferences;
mod widgets;

use gpui_kit::component::button::{Button, ButtonVariants as _};
use gpui_kit::component::input::{InputEvent, InputState};
use gpui_kit::component::scroll::ScrollableElement as _;
use gpui_kit::component::slider::SliderState;
use gpui_kit::component::{h_flex, v_flex};
use gpui_kit::prelude::FluentBuilder as _;
use gpui_kit::*;
use messenger_core::l10n::{Key, tr};
use messenger_core::model::ProviderId;
use messenger_store::{Settings, Workspace};
use messenger_ui::{Glyph, glyph, palette};

use crate::widgets::text;

const SIZE: (f32, f32) = (900., 620.);
const MARGIN: f32 = 40.;

#[derive(Clone, Copy, PartialEq, Eq)]
enum Section {
    General,
    Appearance,
    Accounts,
}

impl Section {
    const ALL: [Self; 3] = [Self::General, Self::Appearance, Self::Accounts];

    fn title(self) -> &'static str {
        match self {
            Self::General => tr(Key::GeneralTitle),
            Self::Appearance => tr(Key::AppearanceTitle),
            Self::Accounts => text("Tài khoản", "Accounts"),
        }
    }

    fn subtitle(self) -> &'static str {
        match self {
            Self::General => tr(Key::GeneralSubtitle),
            Self::Appearance => tr(Key::AppearanceSubtitle),
            Self::Accounts => text("Đăng nhập, đồng bộ và bộ nhớ đệm", "Sign-in, sync and cached media"),
        }
    }

    fn icon(self) -> Glyph {
        match self {
            Self::General => Glyph::LayersMinimalistic,
            Self::Appearance => Glyph::PaintBrush,
            Self::Accounts => Glyph::UserCircle,
        }
    }
}

pub struct SettingsView {
    workspace: Entity<Workspace>,
    section: Section,
    focus: FocusHandle,
    font_size: Entity<SliderState>,
    roundness: Entity<SliderState>,
    custom_hex_input: Entity<InputState>,
    accent_hex_error: Option<&'static str>,
    font_error: Option<String>,
    cache_cleared: bool,
    _subscriptions: Vec<Subscription>,
}

impl SettingsView {
    pub fn new(workspace: Entity<Workspace>, window: &mut Window, cx: &mut Context<Self>) -> Self {
        let settings = Settings::get(cx);
        let (size, radius) = (settings.message_font_size, settings.bubble_corner_radius);
        let initial_hex = settings.last_custom_accent_hex.clone();
        let (font_size, on_size) = preferences::slider(12., 18., 0.5, size, |s, value| s.message_font_size = value, cx);
        let (roundness, on_radius) =
            preferences::slider(14., 24., 1., radius, |s, value| s.bubble_corner_radius = value, cx);
        let custom_hex_input = cx.new(|cx| {
            InputState::new(window, cx)
                .placeholder("#0085FF")
                .default_value(initial_hex)
        });
        let on_hex = cx.subscribe_in(&custom_hex_input, window, |this, _, event: &InputEvent, _, cx| match event {
            InputEvent::PressEnter { .. } => this.apply_custom_accent(cx),
            InputEvent::Change => {
                if this.accent_hex_error.is_some() {
                    this.accent_hex_error = None;
                    cx.notify();
                }
            }
            _ => {}
        });
        let subscriptions = vec![
            cx.observe(&workspace, |_, _, cx| cx.notify()),
            cx.observe_global::<Settings>(|_, cx| cx.notify()),
            on_size,
            on_radius,
            on_hex,
        ];
        let focus = cx.focus_handle();
        focus.focus(window, cx);
        Self {
            workspace,
            section: Section::General,
            focus,
            font_size,
            roundness,
            custom_hex_input,
            accent_hex_error: None,
            font_error: None,
            cache_cleared: false,
            _subscriptions: subscriptions,
        }
    }

    pub(super) fn apply_custom_accent(&mut self, cx: &mut Context<Self>) {
        let raw = self.custom_hex_input.read(cx).value().to_string();
        match messenger_ui::normalize_hex_color(&raw) {
            Some(hex) => {
                self.accent_hex_error = None;
                Settings::update(cx, |settings| {
                    settings.accent = messenger_ui::AccentTheme::Custom.id().into();
                    settings.last_custom_accent_hex = hex.clone();
                    settings.record_recent_accent_color(&hex);
                });
            }
            None => {
                self.accent_hex_error = Some(tr(Key::CustomAccentHexInvalid));
            }
        }
        cx.notify();
    }

    fn sidebar(&self, cx: &mut Context<Self>) -> impl IntoElement {
        let colors = palette(cx);
        v_flex()
            .w(px(210.))
            .h_full()
            .flex_none()
            .p(px(12.))
            .gap(px(6.))
            .bg(colors.text.opacity(0.03))
            .border_r_1()
            .border_color(colors.panel_border)
            .child(div().px(px(12.)).py(px(8.)).text_size(px(19.)).font_weight(FontWeight::BOLD).child(tr(Key::Settings)))
            .children(Section::ALL.into_iter().map(|section| {
                let selected = self.section == section;
                let color = if selected { colors.accent_text } else { colors.text };
                Button::new(("settings-section", section as usize))
                    .ghost()
                    .w_full()
                    .h(px(36.))
                    .rounded(px(12.))
                    .accessibility_label(section.title())
                    .when(selected, |button| button.bg(colors.accent.opacity(0.14)))
                    .child(
                        h_flex()
                            .w_full()
                            .gap(px(10.))
                            .text_color(color)
                            .font_weight(if selected { FontWeight::SEMIBOLD } else { FontWeight::MEDIUM })
                            .child(glyph(section.icon(), px(15.)).text_color(color))
                            .child(section.title()),
                    )
                    .on_click(cx.listener(move |this, _, _, cx| {
                        this.section = section;
                        this.cache_cleared = false;
                        if section == Section::Accounts {
                            let session = this.workspace.read(cx).session(ProviderId::Messenger).clone();
                            session.update(cx, |session, cx| session.load_engine_settings(cx));
                        }
                        cx.notify();
                    }))
            }))
    }

    fn header(&self, cx: &mut Context<Self>) -> impl IntoElement {
        let colors = palette(cx);
        h_flex()
            .justify_between()
            .px(px(22.))
            .pt(px(18.))
            .pb(px(12.))
            .border_b_1()
            .border_color(colors.panel_border)
            .child(
                v_flex()
                    .gap(px(3.))
                    .child(div().text_size(px(18.)).font_weight(FontWeight::BOLD).child(self.section.title()))
                    .child(div().text_size(px(11.5)).text_color(colors.text_muted).child(self.section.subtitle())),
            )
            .child(
                Button::new("settings-close")
                    .ghost()
                    .size(px(30.))
                    .rounded_full()
                    .icon(Glyph::Close)
                    .tooltip(tr(Key::Close))
                    .accessibility_label(tr(Key::Close))
                    .on_click(cx.listener(|this, _, _, cx| {
                        this.workspace.update(cx, |workspace, cx| workspace.close_overlay(cx));
                    })),
            )
    }
}

impl Render for SettingsView {
    fn render(&mut self, window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let colors = palette(cx);
        let viewport = window.viewport_size();
        let width = SIZE.0.min(f32::from(viewport.width) - MARGIN);
        let height = SIZE.1.min(f32::from(viewport.height) - MARGIN);
        let body = match self.section {
            Section::General => self.general(cx),
            Section::Appearance => self.appearance(cx),
            Section::Accounts => self.accounts(cx),
        };
        h_flex()
            .track_focus(&self.focus)
            .items_start()
            .w(px(width))
            .h(px(height))
            .rounded(px(14.))
            .overflow_hidden()
            .bg(colors.overlay)
            .border_1()
            .border_color(colors.panel_border)
            .text_color(colors.text)
            .text_size(px(13.))
            .child(self.sidebar(cx))
            .child(
                v_flex().flex_1().min_w_0().h_full().child(self.header(cx)).child(
                    // One id per section, so each keeps its own scroll position.
                    div()
                        .id(("settings-body", self.section as usize))
                        .flex_1()
                        .min_h_0()
                        .child(v_flex().size_full().p(px(22.)).gap(px(18.)).children(body).overflow_y_scrollbar()),
                ),
            )
    }
}
