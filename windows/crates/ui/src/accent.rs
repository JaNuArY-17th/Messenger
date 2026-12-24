//! Accent themes and contrast arithmetic.
use gpui_kit::*;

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
}

impl AccentTheme {
    pub const ALL: [Self; 6] =
        [Self::MessengerBlue, Self::System, Self::Indigo, Self::Emerald, Self::Rose, Self::Graphite];

    pub fn id(self) -> &'static str {
        match self {
            Self::MessengerBlue => "messengerBlue",
            Self::System => "system",
            Self::Indigo => "indigo",
            Self::Emerald => "emerald",
            Self::Rose => "rose",
            Self::Graphite => "graphite",
        }
    }

    /// Unknown ids give the default.
    pub fn from_id(id: &str) -> Self {
        Self::ALL.into_iter().find(|theme| theme.id() == id).unwrap_or_default()
    }

    /// The accent exactly as chosen, for swatches. Views use [`crate::Palette::accent`].
    pub fn color(self) -> Hsla {
        match self {
            Self::MessengerBlue => rgb(0x0085ff),
            Self::System => system_accent().unwrap_or(rgb(0x0078d4)),
            Self::Indigo => rgb(0x5856d6),
            Self::Emerald => rgb(0x14ad73),
            Self::Rose => rgb(0xeb477a),
            Self::Graphite => rgb(0x6b6b6b),
        }
        .into()
    }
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
    fn contrast_matches_wcag_examples() {
        assert!((contrast(black(), white()) - 21.).abs() < 0.01);
        assert!((contrast(rgb(0x777777).into(), white()) - 4.48).abs() < 0.01);
        assert_eq!(contrasting_text(rgb(0xffe066).into()), black());
        assert_eq!(contrasting_text(rgb(0x3b2fd0).into()), white());
    }
}
