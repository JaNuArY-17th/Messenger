//! Shared visual language: palette, fonts, icons, avatars, remote media and emoji.
//!
//! Feature crates take colours, icons and media from here. Plain controls (buttons, inputs, menus,
//! dialogs, scrollbars, tooltips) come straight from `gpui_kit::component`.
mod accent;
mod assets;
mod avatar;
mod backdrop;
mod emoji;
mod fonts;
mod lru;
mod mask;
mod media;
mod palette;
mod raster;
mod theme;

pub use accent::{AccentTheme, DEFAULT_CUSTOM_HEX, contrasting_text, normalize_hex_color, parse_hex_color};
pub use assets::{Assets, Glyph, GlyphIcon, glyph, provider_logo};
pub use avatar::Avatar;
pub use emoji::{EmojiGroup, EmojiText, emoji_catalog, emoji_image, skin_tone_variants};
pub use fonts::{FontChoice, font_choices, import_fonts, remove_font, ui_font};
pub use media::{MediaImage, clear_media_cache, media_bytes, media_size};
pub use palette::{Palette, glass, palette};

use gpui_kit::*;

/// Registers fonts, applies the saved appearance and accent, and keeps them in sync with settings.
/// Call after `gpui_kit::init` and `Settings::init`.
pub fn init(cx: &mut App) {
    fonts::init(cx);
    theme::init(cx);
}
