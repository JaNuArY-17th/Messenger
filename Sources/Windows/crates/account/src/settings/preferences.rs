//! The General and Appearance sections.
use gpui_kit::component::button::{Button, ButtonVariants as _};
use gpui_kit::component::input::Input;
use gpui_kit::component::slider::{Slider, SliderEvent, SliderState};
use gpui_kit::component::switch::Switch;
use gpui_kit::component::{Sizable as _, h_flex};
use gpui_kit::*;
use messenger_core::feedback::{FeedbackDraft, FeedbackKind};
use messenger_core::l10n::{AppLanguage, Key, language, tr};
use messenger_store::{ACCENTS, Appearance, BUBBLE_DENSITIES, HeaderTabAlignment, LanguagePref, NavigationPosition, NavigationTabStyle, Settings};
use messenger_ui::{AccentTheme, palette};

use super::SettingsView;
use super::widgets::{card, row, segments};
use crate::widgets::text;

const LICENSE_URL: &str = "https://creativecommons.org/licenses/by/4.0/";
const EMOJI_URL: &str = "https://github.com/iamcal/emoji-data";

/// A slider that writes its value to the settings while it moves.
pub(super) fn slider(
    min: f32,
    max: f32,
    step: f32,
    value: f32,
    apply: fn(&mut Settings, f32),
    cx: &mut Context<SettingsView>,
) -> (Entity<SliderState>, Subscription) {
    let state = cx.new(|_| SliderState::new().min(min).max(max).step(step).default_value(value.clamp(min, max)));
    let subscription = cx.subscribe(&state, move |_, _, event: &SliderEvent, cx| {
        let (SliderEvent::Change(value) | SliderEvent::Release(value)) = event;
        let value = value.end();
        Settings::update(cx, |settings| apply(settings, value));
    });
    (state, subscription)
}

fn switch(id: &'static str, label: &'static str, on: bool, set: fn(&mut Settings, bool)) -> Switch {
    Switch::new(id)
        .checked(on)
        .accessibility_label(label)
        .on_click(move |on, _, cx| Settings::update(cx, |settings| set(settings, *on)))
}

fn accent_name(theme: AccentTheme) -> &'static str {
    match theme {
        AccentTheme::MessengerBlue => text("Xanh Messenger", "Messenger blue"),
        AccentTheme::System => text("Theo Windows", "Windows accent"),
        AccentTheme::Indigo => text("Chàm", "Indigo"),
        AccentTheme::Emerald => text("Ngọc lục bảo", "Emerald"),
        AccentTheme::Rose => text("Hồng", "Rose"),
        AccentTheme::Graphite => text("Than chì", "Graphite"),
        AccentTheme::Custom => tr(Key::CustomAccentTitle),
    }
}

fn accent_swatches(selected: &str, custom_hex: &str, recent: &[String], cx: &App) -> Div {
    let colors = palette(cx);
    let custom_selected = selected == AccentTheme::Custom.id();
    let custom_ring = if custom_selected { colors.text } else { transparent_black() };
    let custom_color = AccentTheme::Custom.color_with_custom(custom_hex);
    let recent_hexes = recent.to_vec();
    h_flex()
        .gap(px(4.))
        .children(ACCENTS.iter().enumerate().map(|(index, &id)| {
            let theme = AccentTheme::from_id(id);
            let ring = if id == selected { colors.text } else { transparent_black() };
            Button::new(("accent", index))
                .ghost()
                .size(px(28.))
                .rounded_full()
                .tooltip(accent_name(theme))
                .accessibility_label(accent_name(theme))
                .child(div().size(px(20.)).rounded_full().border_2().border_color(ring).bg(theme.color()))
                .on_click(move |_, _, cx| Settings::update(cx, |settings| settings.accent = id.into()))
        }))
        .child(
            Button::new(("accent", ACCENTS.len()))
                .ghost()
                .size(px(28.))
                .rounded_full()
                .tooltip(accent_name(AccentTheme::Custom))
                .accessibility_label(accent_name(AccentTheme::Custom))
                .child(div().size(px(20.)).rounded_full().border_2().border_color(custom_ring).bg(custom_color))
                .on_click(|_, _, cx| {
                    Settings::update(cx, |settings| {
                        settings.accent = AccentTheme::Custom.id().into();
                        let current = settings.last_custom_accent_hex.clone();
                        settings.record_recent_accent_color(&current);
                    })
                }),
        )
        .children(recent_hexes.into_iter().take(4).enumerate().map(|(index, hex)| {
            let fill = AccentTheme::Custom.color_with_custom(&hex);
            let active = custom_selected && hex.eq_ignore_ascii_case(custom_hex);
            let ring = if active { colors.text } else { transparent_black() };
            let hex_for_click = hex.clone();
            Button::new(("accent-recent", index))
                .ghost()
                .size(px(22.))
                .rounded_full()
                .tooltip(hex.clone())
                .accessibility_label(hex)
                .child(div().size(px(14.)).rounded_full().border_1().border_color(ring).bg(fill))
                .on_click(move |_, _, cx| {
                    let chosen = hex_for_click.clone();
                    Settings::update(cx, |settings| {
                        settings.accent = AccentTheme::Custom.id().into();
                        settings.last_custom_accent_hex = chosen.clone();
                        settings.record_recent_accent_color(&chosen);
                    });
                })
        }))
}

fn sized_slider(state: &Entity<SliderState>, label: &'static str) -> Div {
    div().w(px(200.)).child(Slider::new(state).accessibility_label(label))
}

fn link(id: &'static str, label: &'static str, url: &'static str) -> impl IntoElement {
    Button::new(id).link().small().label(label).on_click(move |_, _, cx| cx.open_url(url))
}

impl SettingsView {
    pub(super) fn general(&mut self, cx: &mut Context<Self>) -> Vec<AnyElement> {
        let settings = Settings::get(cx);
        let launch = switch("launch-at-login", tr(Key::StartAtLoginLabel), settings.launch_at_login, |s, on| {
            s.launch_at_login = on;
        });
        let enabled = settings.notifications_enabled;
        let notify = switch("notifications", tr(Key::EnableNotificationsLabel), enabled, |s, on| {
            s.notifications_enabled = on;
        });
        let language_pills = segments(
            "language",
            &[
                (LanguagePref::System, AppLanguage::System.title(language())),
                (LanguagePref::Vietnamese, AppLanguage::Vietnamese.title(language())),
                (LanguagePref::English, AppLanguage::English.title(language())),
            ],
            settings.language,
            |value, cx| Settings::update(cx, |s| s.language = value),
            cx,
        );
        let feedback_provider = format!("{:?}", self.workspace.read(cx).active).to_lowercase();
        let feedback_btn = Button::new("send-feedback")
            .small()
            .label(tr(Key::FeedbackTitle))
            .on_click(move |_, _, cx| {
                let draft = FeedbackDraft {
                    title: String::new(),
                    body: String::new(),
                    app_version: env!("CARGO_PKG_VERSION").into(),
                    os_version: "Windows".into(),
                    active_provider: feedback_provider.clone(),
                    recent_errors: Vec::new(),
                };
                cx.open_url(&draft.github_issue_url("", FeedbackKind::Bug));
            });
        vec![
            card(
                tr(Key::GeneralTitle),
                vec![
                    row(tr(Key::StartAtLoginLabel), Some(tr(Key::StartAtLoginHint).into()), launch, cx),
                    row(tr(Key::LanguageLabel), None, language_pills, cx),
                    row(
                        tr(Key::FeedbackTitle),
                        Some(text("Mở biểu mẫu góp ý hoặc báo lỗi trên GitHub.", "Open GitHub feedback or bug report.").into()),
                        feedback_btn,
                        cx,
                    ),
                ],
                cx,
            ),
            card(
                tr(Key::NotificationsSection),
                vec![row(tr(Key::EnableNotificationsLabel), Some(tr(Key::NotificationsHint).into()), notify, cx)],
                cx,
            ),
        ]
    }

    pub(super) fn appearance(&mut self, cx: &mut Context<Self>) -> Vec<AnyElement> {
        let settings = Settings::get(cx).clone();
        let translucent_label = text("Hiệu ứng trong suốt", "Translucent window");
        let translucent_hint = if settings.translucent {
            text("Nền cửa sổ xuyên mờ theo Windows.", "The window uses the Windows backdrop material.")
        } else {
            text("Nền đặc, không xuyên mờ.", "Solid surfaces without transparency.")
        };
        let rail_label = text("Mở rộng thanh điều hướng", "Expanded navigation rail");
        let translucent = switch("translucent", translucent_label, settings.translucent, |s, on| s.translucent = on);
        let rail = switch("nav-rail", rail_label, settings.nav_rail_expanded, |s, on| s.nav_rail_expanded = on);
        let position = segments(
            "navigation-position",
            &[(NavigationPosition::Left, text("Bên trái", "Left")), (NavigationPosition::Header, text("Trên header", "Header"))],
            settings.navigation_position,
            |value, cx| Settings::update(cx, |s| s.navigation_position = value),
            cx,
        );
        let alignment = segments(
            "header-tab-alignment",
            &[(HeaderTabAlignment::Left, text("Bên trái", "Left")), (HeaderTabAlignment::Center, text("Căn giữa", "Center"))],
            settings.header_tab_alignment,
            |value, cx| Settings::update(cx, |s| s.header_tab_alignment = value),
            cx,
        );
        let tab_style = segments(
            "navigation-tab-style",
            &[(NavigationTabStyle::IconAndName, text("Icon và tên", "Icon and name")), (NavigationTabStyle::IconOnly, text("Chỉ icon", "Icon only"))],
            settings.navigation_tab_style,
            |value, cx| Settings::update(cx, |s| s.navigation_tab_style = value),
            cx,
        );
        let scheme = segments(
            "appearance",
            &[
                (Appearance::System, text("Hệ thống", "System")),
                (Appearance::Light, text("Sáng", "Light")),
                (Appearance::Dark, text("Tối", "Dark")),
            ],
            settings.appearance,
            |value, cx| Settings::update(cx, |s| s.appearance = value),
            cx,
        );
        let density = segments(
            "density",
            &[(0, text("Thoải mái", "Comfortable")), (1, text("Gọn", "Compact"))],
            BUBBLE_DENSITIES.iter().position(|id| *id == settings.bubble_density).unwrap_or(0),
            |index, cx| Settings::update(cx, |s| s.bubble_density = BUBBLE_DENSITIES[index].into()),
            cx,
        );
        let size_label = text("Cỡ chữ tin nhắn", "Message text size");
        let radius_label = text("Độ bo tròn bong bóng", "Bubble roundness");
        let size_value = format!("{:.1} pt", settings.message_font_size);
        let radius_value = format!("{:.0} pt", settings.bubble_corner_radius);

        let mut chat_rows = vec![row(
            text("Màu nhấn", "Accent color"),
            None,
            accent_swatches(
                &settings.accent,
                &settings.last_custom_accent_hex,
                &settings.recent_accent_colors,
                cx,
            ),
            cx,
        )];
        if settings.accent == AccentTheme::Custom.id() {
            let preview_color = AccentTheme::Custom.color_with_custom(&settings.last_custom_accent_hex);
            let apply_hex = Button::new("apply-custom-accent")
                .small()
                .primary()
                .label(text("Áp dụng", "Apply"))
                .on_click(cx.listener(|this, _, _, cx| this.apply_custom_accent(cx)));
            let hex_controls = h_flex()
                .gap(px(8.))
                .items_center()
                .child(div().size(px(20.)).rounded(px(6.)).bg(preview_color))
                .child(div().w(px(110.)).child(Input::new(&self.custom_hex_input)))
                .child(apply_hex);
            let subtitle = self
                .accent_hex_error
                .map(SharedString::from)
                .unwrap_or_else(|| text("Nhập mã màu #RRGGBB (ví dụ #0085FF)", "Enter a #RRGGBB hex color (e.g. #0085FF)").into());
            chat_rows.push(row(tr(Key::CustomAccentTitle), Some(subtitle), hex_controls, cx));
        }
        chat_rows.extend([
            row(text("Mật độ tin nhắn", "Bubble density"), None, density, cx),
            row(size_label, Some(size_value.into()), sized_slider(&self.font_size, size_label), cx),
            row(radius_label, Some(radius_value.into()), sized_slider(&self.roundness, radius_label), cx),
        ]);

        let mut appearance_rows = vec![
            row(text("Chế độ màu", "Color scheme"), None, scheme, cx),
            row(translucent_label, Some(translucent_hint.into()), translucent, cx),
            row(text("Vị trí điều hướng", "Navigation position"), None, position, cx),
        ];
        if settings.navigation_position == NavigationPosition::Header {
            appearance_rows.push(row(text("Tab điều hướng", "Navigation tabs"), None, tab_style, cx));
            appearance_rows.push(row(text("Căn lề tab", "Tab alignment"), None, alignment, cx));
        } else {
            appearance_rows.push(row(rail_label, None, rail, cx));
        }
        vec![
            card(tr(Key::AppearanceTitle), appearance_rows, cx),
            card(text("Giao diện đoạn chat", "Chat appearance"), chat_rows, cx),
            self.font_card(cx),
            card(
                text("Ghi công", "Credits"),
                vec![
                    row(
                        text("Biểu tượng Solar của 480 Design", "Solar Icons by 480 Design"),
                        Some(text("Giấy phép CC BY 4.0", "Licensed under CC BY 4.0").into()),
                        link("icon-license", "CC BY 4.0", LICENSE_URL),
                        cx,
                    ),
                    row(
                        text("Emoji của Meta (Facebook)", "Meta (Facebook) emoji"),
                        Some(
                            text(
                                "Hình emoji © Meta, đóng gói bởi dự án emoji-data.",
                                "Emoji artwork © Meta, packaged by the emoji-data project.",
                            )
                            .into(),
                        ),
                        link("emoji-source", "emoji-data", EMOJI_URL),
                        cx,
                    ),
                ],
                cx,
            ),
        ]
    }
}
