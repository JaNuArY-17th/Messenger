//! Accent themes and contrast arithmetic.
use gpui_kit::*;

/// Default custom accent colour used before the user picks one.
pub const DEFAULT_CUSTOM_HEX: &str = "#FF5E5B";

/// The accent choices offered in settings; `id` is what `Settings::accent` stores.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Default)]
pub enum AccentTheme {
    #[default]
    MessengerBlue,
    /// The accent colour chosen in Windows settings.
    System,
    Indigo,
    Emerald,
    Rose,
    Graphite,
    /// A user-chosen hex colour stored in `Settings::last_custom_accent_hex`.
    Custom,
}

impl AccentTheme {
    pub const ALL: [Self; 7] = [
        Self::MessengerBlue,
        Self::System,
        Self::Indigo,
        Self::Emerald,
        Self::Rose,
        Self::Graphite,
        Self::Custom,
    ];

    pub fn id(self) -> &'static str {
        match self {
            Self::MessengerBlue => "messengerBlue",
            Self::System => "system",
            Self::Indigo => "indigo",
            Self::Emerald => "emerald",
            Self::Rose => "rose",
            Self::Graphite => "graphite",
            Self::Custom => "custom",
        }
    }

    /// Unknown ids give the default.
    pub fn from_id(id: &str) -> Self {
        Self::ALL.into_iter().find(|theme| theme.id() == id).unwrap_or_default()
    }

    /// The accent exactly as chosen, for swatches. Views use [`crate::Palette::accent`].
    pub fn color(self) -> Hsla {
        self.color_with_custom(DEFAULT_CUSTOM_HEX)
    }

    /// Like [`Self::color`], using `custom_hex` when `self` is [`Self::Custom`].
    pub fn color_with_custom(self, custom_hex: &str) -> Hsla {
        match self {
            Self::MessengerBlue => rgb(0x0085ff),
            Self::System => system_accent().unwrap_or(rgb(0x0078d4)),
            Self::Indigo => rgb(0x5856d6),
            Self::Emerald => rgb(0x14ad73),
            Self::Rose => rgb(0xeb477a),
            Self::Graphite => rgb(0x6b6b6b),
            Self::Custom => parse_hex_color(custom_hex)
                .unwrap_or_else(|| rgb(0xff5e5b)),
        }
        .into()
    }
}

/// Parses `#RRGGBB` or `RRGGBB` (case-insensitive) into an `Rgba` colour.
pub fn parse_hex_color(input: &str) -> Option<Rgba> {
    let trimmed = input.trim().strip_prefix('#').unwrap_or(input.trim());
    if trimmed.len() != 6 || !trimmed.bytes().all(|b| b.is_ascii_hexdigit()) {
        return None;
    }
    let value = u32::from_str_radix(trimmed, 16).ok()?;
    Some(rgb(value))
}

/// Returns a canonical `#RRGGBB` uppercase hex string when `input` is valid.
pub fn normalize_hex_color(input: &str) -> Option<String> {
    let trimmed = input.trim().strip_prefix('#').unwrap_or(input.trim());
    if trimmed.len() != 6 || !trimmed.bytes().all(|b| b.is_ascii_hexdigit()) {
        return None;
    }
    Some(format!("#{}", trimmed.to_ascii_uppercase()))
}

fn system_accent() -> Option<Rgba> {
    let key = windows_registry::CURRENT_USER.open(r"Software\Microsoft\Windows\DWM").ok()?;
    let [red, green, blue, _] = key.get_u32("AccentColor").ok()?.to_le_bytes();
    Some(rgb(u32::from_be_bytes([0, red, green, blue])))
}

fn luminance(color: Hsla) -> f32 {
    let linear = |c: f32| if c <= 0.04045 { c / 12.92 } else { ((c + 0.055) / 1.055).powf(2.4) };
    let color = color.to_rgb();
    0.2126 * linear(color.r) + 0.7152 * linear(color.g) + 0.0722 * linear(color.b)
}

/// WCAG contrast ratio of two opaque colours.
pub(crate) fn contrast(a: Hsla, b: Hsla) -> f32 {
    let (a, b) = (luminance(a), luminance(b));
    (a.max(b) + 0.05) / (a.min(b) + 0.05)
}

/// Black or white, whichever reads better on `background`.
pub fn contrasting_text(background: Hsla) -> Hsla {
    if contrast(background, white()) >= contrast(background, black()) { white() } else { black() }
}

/// `color`, made just light or dark enough to reach 4.5:1 against an opaque colour.
pub(crate) fn readable_against(mut color: Hsla, other: Hsla) -> Hsla {
    let step = if luminance(other) > 0.18 { -0.005 } else { 0.005 };
    while contrast(color, other) < 4.5 && (0.0..=1.0).contains(&(color.l + step)) {
        color.l += step;
    }
    color
}

#[cfg(test)]
mod tests {
    // Not the `test` macro that `gpui_kit::*` brings in.
    use core::prelude::v1::test;

    use super::*;

    #[test]
    fn accent_ids_round_trip() {
        for theme in AccentTheme::ALL {
            assert_eq!(AccentTheme::from_id(theme.id()), theme);
        }
        assert_eq!(AccentTheme::from_id("unknown"), AccentTheme::MessengerBlue);
    }

    #[test]
    fn custom_hex_round_trips() {
        assert_eq!(normalize_hex_color("0085ff").as_deref(), Some("#0085FF"));
        assert_eq!(normalize_hex_color("  #ab12cd ").as_deref(), Some("#AB12CD"));
        assert_eq!(normalize_hex_color("#12345"), None);
        assert_eq!(normalize_hex_color("#GGGGGG"), None);
        assert_eq!(AccentTheme::Custom.color_with_custom("#14ad73"), Hsla::from(rgb(0x14ad73)));
    }

    #[test]
    fn contrast_matches_wcag_examples() {
        assert!((contrast(black(), white()) - 21.).abs() < 0.01);
        assert!((contrast(rgb(0x777777).into(), white()) - 4.48).abs() < 0.01);
        assert_eq!(contrasting_text(rgb(0xffe066).into()), black());
        assert_eq!(contrasting_text(rgb(0x3b2fd0).into()), white());
    }
}
