//! Meta-style emoji artwork from the bundled sprite sheet, plus the picker catalogue.
mod catalog;
pub(crate) mod sheet;
mod text;

pub use catalog::{EmojiGroup, emoji_catalog, skin_tone_variants};
pub use text::EmojiText;

use gpui_kit::*;

use crate::raster::{RasterKey, raster};

/// One emoji at `size`. Falls back to the system glyph when the sheet has no artwork.
pub fn emoji_image(emoji: &str, size: impl Into<Pixels>) -> AnyElement {
    let size = size.into();
    if let Some(sprite) = sheet::find(emoji) {
        return raster(size, move |px| RasterKey::Emoji(sprite, px)).into_any_element();
    }
    // Segoe UI Emoji draws about 1.36 em wide.
    let glyph = div().text_size(size * 0.73).line_height(size).child(emoji.to_string());
    div().size(size).flex_none().flex().items_center().justify_center().child(glyph).into_any_element()
}
