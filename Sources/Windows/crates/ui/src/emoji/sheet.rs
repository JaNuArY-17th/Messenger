//! The bundled emoji sprite sheet: which emoji it has, and their pixels.
use std::collections::HashMap;
use std::io::Cursor;
use std::sync::LazyLock;

use anyhow::Context as _;
use gpui_kit::*;
use image::{GenericImageView as _, ImageFormat, RgbaImage};
use serde::Deserialize;

use crate::assets::resource;

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct SheetMap {
    cell_size: u32,
    image_size: u32,
    padding: u32,
    rows: u32,
    entries: HashMap<String, [u32; 2]>,
}

struct Index {
    map: SheetMap,
    /// Cell number by emoji without variation selectors.
    sprites: HashMap<String, u16>,
}

static INDEX: LazyLock<Index> = LazyLock::new(|| {
    let mut map: SheetMap =
        serde_json::from_slice(resource!("Emoji/emoji_facebook_map.json")).expect("the bundled emoji map is valid");
    let sprites = std::mem::take(&mut map.entries).into_iter().filter_map(|(name, [x, y])| {
        let codes = name.split('-').map(|code| u32::from_str_radix(code, 16).ok().and_then(char::from_u32));
        let emoji: String = codes.collect::<Option<_>>()?;
        Some((emoji.replace('\u{FE0F}', ""), (x * map.rows + y) as u16))
    });
    let sprites = sprites.collect();
    Index { map, sprites }
});

/// The sprite for exactly this emoji, if there is artwork for it.
pub(crate) fn find(emoji: &str) -> Option<u16> {
    // Skips the lookup for the letters, digits and punctuation that make up most text.
    if emoji.len() < 3 {
        return None;
    }
    let sprites = &INDEX.sprites;
    if emoji.contains('\u{FE0F}') { sprites.get(&emoji.replace('\u{FE0F}', "")) } else { sprites.get(emoji) }.copied()
}

/// Decoding the sheet takes 67 MB, so it happens once, in the background, and leaves each sprite
/// lightly compressed.
#[derive(Default)]
enum Sheet {
    #[default]
    Unloaded,
    Loading,
    Ready(HashMap<u16, Box<[u8]>>),
}

impl Global for Sheet {}

/// The sprite's pixels. The first call starts loading the sheet and windows are redrawn once it is
/// there; until then the result is `None`.
pub(crate) fn sprite(index: u16, cx: &mut App) -> Option<RgbaImage> {
    match cx.default_global::<Sheet>() {
        Sheet::Ready(sprites) => {
            let sprite = sprites.get(&index)?;
            image::load_from_memory_with_format(sprite, ImageFormat::Qoi).ok().map(|sprite| sprite.into_rgba8())
        }
        Sheet::Loading => None,
        Sheet::Unloaded => {
            cx.set_global(Sheet::Loading);
            let sprites = cx.background_spawn(async { load() });
            cx.spawn(async move |cx| {
                let sprites = sprites.await.unwrap_or_else(|error| {
                    eprintln!("could not load the emoji sheet: {error:#}");
                    HashMap::new()
                });
                cx.update(|cx| {
                    cx.set_global(Sheet::Ready(sprites));
                    cx.refresh_windows();
                });
            })
            .detach();
            None
        }
    }
}

fn load() -> anyhow::Result<HashMap<u16, Box<[u8]>>> {
    let webp = resource!("Emoji/sheet_facebook_64.webp");
    let sheet = image::load_from_memory_with_format(webp, ImageFormat::WebP)?;
    let Index { map, sprites } = &*INDEX;
    let mut packed = HashMap::with_capacity(sprites.len());
    for &index in sprites.values() {
        let (column, row) = (index as u32 / map.rows, index as u32 % map.rows);
        let origin = |cell: u32| cell * map.cell_size + map.padding;
        let sprite = sheet.try_view(origin(column), origin(row), map.image_size, map.image_size);
        let mut bytes = Vec::new();
        sprite.context("a sprite lies outside the sheet")?.to_image().write_to(&mut Cursor::new(&mut bytes), ImageFormat::Qoi)?;
        packed.insert(index, bytes.into_boxed_slice());
    }
    Ok(packed)
}

#[cfg(test)]
mod tests {
    // Not the `test` macro that `gpui_kit::*` brings in.
    use core::prelude::v1::test;

    use super::*;

    #[test]
    fn finds_sequences_with_and_without_variation_selectors() {
        for emoji in ["😀", "❤️", "❤", "👩‍💻", "👍🏽", "🇻🇳", "🏳️‍🌈", "👨‍👩‍👧‍👦"] {
            assert!(find(emoji).is_some(), "{emoji}");
        }
        assert_eq!(find("❤️"), find("❤"));
        // The sheet has no keycaps or ©; those use the system font.
        for text in ["1️⃣", "©️", "a", "1", "ệ", "Ư", "漢", "🇻", ""] {
            assert!(find(text).is_none(), "{text}");
        }
    }

    #[test]
    fn packs_every_sprite() {
        let sprites = load().unwrap();
        let bytes: usize = sprites.values().map(|sprite| sprite.len()).sum();
        println!("{} sprites, {} KB", sprites.len(), bytes / 1024);
        assert!(bytes < 36 * 1024 * 1024);
        let smile = &sprites[&find("😀").unwrap()];
        let smile = image::load_from_memory_with_format(smile, ImageFormat::Qoi).unwrap().into_rgba8();
        let center = smile.get_pixel(32, 20);
        assert!(center[3] == 255 && center[0] > 200 && center[2] < 160, "{center:?} is not yellow");
    }
}
