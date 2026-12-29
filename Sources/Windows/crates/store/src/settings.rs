//! User preferences, persisted as JSON in the data directory. Install once with [`Settings::init`].
use std::collections::HashSet;

use gpui_kit::*;
use messenger_core::l10n::{self, AppLanguage};
use serde::de::DeserializeOwned;
use serde::{Deserialize, Deserializer, Serialize};

use crate::{prefs, startup};

/// Ids of the accent themes, in menu order. `system` follows the Windows accent color.
pub const ACCENTS: [&str; 6] = ["messengerBlue", "system", "indigo", "emerald", "rose", "graphite"];
/// Default custom hex accent color.
pub const DEFAULT_CUSTOM_ACCENT_HEX: &str = "#FF5E5B";
/// Ids of the bubble densities, in menu order.
pub const BUBBLE_DENSITIES: [&str; 2] = ["comfortable", "compact"];
const MAX_RECENT_EMOJI: usize = 24;
const MAX_RECENT_ACCENTS: usize = 8;
const KEY: &str = "settings";

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize, Default)]
pub enum Appearance { #[default] System, Light, Dark }

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize, Default)]
pub enum NavigationPosition { #[default] Left, Header }

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize, Default)]
pub enum NavigationTabStyle { #[default] IconAndName, IconOnly }

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize, Default)]
pub enum HeaderTabAlignment { #[default] Left, Center }

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize, Default)]
pub enum LanguagePref { #[default] System, Vietnamese, English }

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct Settings {
    #[serde(deserialize_with = "lenient")]
    pub appearance: Appearance,
    /// One of [`ACCENTS`] or `"custom"`.
    #[serde(deserialize_with = "lenient")]
    pub accent: String,
    /// Last valid `#RRGGBB` custom accent chosen by the user.
    #[serde(deserialize_with = "lenient")]
    pub last_custom_accent_hex: String,
    /// Recently selected custom `#RRGGBB` accents, newest first, at most 8.
    #[serde(deserialize_with = "lenient")]
    pub recent_accent_colors: Vec<String>,
    /// One of [`BUBBLE_DENSITIES`].
    #[serde(deserialize_with = "lenient")]
    pub bubble_density: String,
    #[serde(deserialize_with = "lenient")]
    pub message_font_size: f32,
    #[serde(deserialize_with = "lenient")]
    pub bubble_corner_radius: f32,
    #[serde(deserialize_with = "lenient")]
    pub language: LanguagePref,
    pub notifications_enabled: bool,
    /// Mica/acrylic window backdrop; the Windows counterpart of Liquid Glass.
    pub translucent: bool,
    #[serde(deserialize_with = "lenient")]
    pub font_id: String,
    /// Mirrors the Run key in the registry.
    pub launch_at_login: bool,
    pub nav_rail_expanded: bool,
    #[serde(deserialize_with = "lenient")]
    pub navigation_position: NavigationPosition,
    #[serde(deserialize_with = "lenient")]
    pub navigation_tab_style: NavigationTabStyle,
    #[serde(deserialize_with = "lenient")]
    pub header_tab_alignment: HeaderTabAlignment,
    #[serde(deserialize_with = "lenient")]
    pub sidebar_width: f32,
    /// Newest first, at most 24.
    #[serde(deserialize_with = "lenient")]
    pub recent_emoji: Vec<String>,
}

/// A value of the wrong type becomes empty, and [`Settings::repair`] then gives it its default,
/// so one bad value does not reset every setting.
fn lenient<'de, D: Deserializer<'de>, T: DeserializeOwned + Default>(deserializer: D) -> Result<T, D::Error> {
    Ok(serde_json::from_value(serde_json::Value::deserialize(deserializer)?).unwrap_or_default())
}

impl Default for Settings {
    fn default() -> Self {
        Self {
            appearance: Appearance::System,
            accent: ACCENTS[0].into(),
            last_custom_accent_hex: DEFAULT_CUSTOM_ACCENT_HEX.into(),
            recent_accent_colors: Vec::new(),
            bubble_density: BUBBLE_DENSITIES[0].into(),
            message_font_size: 14.,
            bubble_corner_radius: 18.,
            language: LanguagePref::System,
            notifications_enabled: true,
            translucent: true,
            font_id: String::new(),
            launch_at_login: false,
            nav_rail_expanded: true,
            navigation_position: NavigationPosition::default(),
            navigation_tab_style: NavigationTabStyle::default(),
            header_tab_alignment: HeaderTabAlignment::default(),
            sidebar_width: 300.,
            recent_emoji: Vec::new(),
        }
    }
}

impl Global for Settings {}

/// Present once preferences are backed by the real data directory and registry.
struct Installed;
impl Global for Installed {}

impl Settings {
    /// Loads saved preferences into the global. Call before opening a window.
    ///
    /// Tests should use `cx.set_global(Settings::default())` instead, which leaves the user's
    /// files and registry alone.
    pub fn init(cx: &mut App) {
        if let Ok(root) = messenger_core::process::data_root() {
            prefs::init(root.join("preferences.json"));
        }
        let mut settings: Self = prefs::load(KEY);
        settings.repair();
        settings.launch_at_login = startup::is_enabled();
        settings.apply_language();
        cx.set_global(settings);
        cx.set_global(Installed);
        cx.on_app_quit(|_| async { prefs::flush() }).detach();
    }

    pub fn get(cx: &App) -> &Self {
        cx.global::<Self>()
    }

    /// Edits, persists and notifies every `observe_global::<Settings>` observer.
    pub fn update(cx: &mut App, edit: impl FnOnce(&mut Self)) {
        let installed = cx.has_global::<Installed>();
        let old = Self::get(cx).clone();
        let mut new = old.clone();
        edit(&mut new);
        new.repair();
        if installed && new.launch_at_login != old.launch_at_login {
            // The registry decides: a refused change flips the switch back.
            let _ = startup::set_enabled(new.launch_at_login);
            new.launch_at_login = startup::is_enabled();
        }
        if new == old {
            return;
        }
        new.apply_language();
        if installed {
            prefs::save(KEY, &new);
        }
        cx.set_global(new);
    }

    fn repair(&mut self) {
        let defaults = Self::default();
        if !ACCENTS.contains(&self.accent.as_str()) && self.accent != "custom" {
            self.accent = defaults.accent;
        }
        if let Some(normalized) = normalize_hex(&self.last_custom_accent_hex) {
            self.last_custom_accent_hex = normalized;
        } else {
            self.last_custom_accent_hex = defaults.last_custom_accent_hex;
        }
        let mut seen_accents = HashSet::new();
        self.recent_accent_colors = self
            .recent_accent_colors
            .drain(..)
            .filter_map(|hex| normalize_hex(&hex))
            .filter(|hex| seen_accents.insert(hex.clone()))
            .take(MAX_RECENT_ACCENTS)
            .collect();
        if !BUBBLE_DENSITIES.contains(&self.bubble_density.as_str()) {
            self.bubble_density = defaults.bubble_density;
        }
        for (value, default) in [
            (&mut self.message_font_size, defaults.message_font_size),
            (&mut self.bubble_corner_radius, defaults.bubble_corner_radius),
            (&mut self.sidebar_width, defaults.sidebar_width),
        ] {
            if !(value.is_finite() && *value > 0.) {
                *value = default;
            }
        }
        let mut seen = HashSet::new();
        self.recent_emoji.retain(|emoji| seen.insert(emoji.clone()));
        self.recent_emoji.truncate(MAX_RECENT_EMOJI);
    }

    fn apply_language(&self) {
        let language = match self.language {
            LanguagePref::System => AppLanguage::System,
            LanguagePref::Vietnamese => AppLanguage::Vietnamese,
            LanguagePref::English => AppLanguage::English,
        };
        l10n::set_language(language.resolved());
    }

    /// Records a custom accent hex string at the front of `recent_accent_colors`.
    pub fn record_recent_accent_color(&mut self, hex: &str) {
        let Some(normalized) = normalize_hex(hex) else { return };
        self.recent_accent_colors.retain(|item| item != &normalized);
        self.recent_accent_colors.insert(0, normalized);
        self.recent_accent_colors.truncate(MAX_RECENT_ACCENTS);
    }
}

fn normalize_hex(input: &str) -> Option<String> {
    let trimmed = input.trim().strip_prefix('#').unwrap_or(input.trim());
    if trimmed.len() != 6 || !trimmed.bytes().all(|b| b.is_ascii_hexdigit()) {
        return None;
    }
    Some(format!("#{}", trimmed.to_ascii_uppercase()))
}

#[cfg(test)]
mod tests {
    // Not the `test` macro that `gpui_kit::*` brings in.
    use core::prelude::v1::test;

    use std::cell::Cell;
    use std::rc::Rc;

    use super::*;

    fn parse(json: &str) -> Settings {
        let mut settings: Settings = serde_json::from_str(json).unwrap();
        settings.repair();
        settings
    }

    #[test]
    fn round_trip_and_repair() {
        let settings = Settings {
            appearance: Appearance::Dark,
            accent: "rose".into(),
            message_font_size: 17.,
            language: LanguagePref::English,
            recent_emoji: vec!["👍".into()],
            ..Settings::default()
        };
        assert_eq!(parse(&serde_json::to_string(&settings).unwrap()), settings);
        assert_eq!(parse("{}"), Settings::default());
        let repaired = parse(
            r#"{"accent":"plaid","appearance":"Sepia","message_font_size":-1,"bubble_corner_radius":"x",
                "nav_rail_expanded":false,"recent_emoji":["a","b","a"],"future":1}"#,
        );
        let expected =
            Settings { nav_rail_expanded: false, recent_emoji: vec!["a".into(), "b".into()], ..Settings::default() };
        assert_eq!(repaired, expected);
    }

    #[gpui_kit::test]
    fn update_notifies_only_on_change(cx: &mut TestAppContext) {
        let count = Rc::new(Cell::new(0));
        cx.update(|cx| {
            cx.set_global(Settings::default());
            let count = count.clone();
            cx.observe_global::<Settings>(move |_| count.set(count.get() + 1)).detach();
        });
        let before = count.get();
        cx.update(|cx| Settings::update(cx, |s| s.recent_emoji = (0..30).map(|n| n.to_string()).collect()));
        cx.update(|cx| Settings::update(cx, |_| {}));
        assert_eq!(count.get(), before + 1);
        cx.update(|cx| assert_eq!(Settings::get(cx).recent_emoji.len(), 24));
    }
}
