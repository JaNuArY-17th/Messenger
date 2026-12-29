//! Small bundled or generated images, drawn at the exact pixel size they are shown.
//!
//! The GPU scales without mipmaps, which makes artwork shrunk by more than half look jagged, so
//! logos and emoji are resampled here instead.
use std::io::Cursor;
use std::sync::Arc;

use gpui_kit::*;
use image::imageops::{self, FilterType};
use image::{Frame, RgbaImage};
use messenger_core::model::ProviderId;

use crate::assets::resource;
use crate::emoji::sheet;
use crate::lru::ByteLru;
use crate::mask::{self, Cut};

const CACHE_BYTES: usize = 8 * 1024 * 1024;

#[derive(Clone, Debug, PartialEq, Eq, Hash)]
pub(crate) enum RasterKey {
    Logo(ProviderId, u32),
    /// Index in the emoji sheet and size.
    Emoji(u16, u32),
    /// Disc behind initials: tone, size and the parts left out of it.
    Disc(u8, u32, Vec<Cut>),
    /// Solid provider-themed disc behind initials.
    ProviderDisc(ProviderId, u32, Vec<Cut>),
}

struct RasterCache(ByteLru<RasterKey, Arc<RenderImage>>);

impl Default for RasterCache {
    fn default() -> Self {
        Self(ByteLru::new(CACHE_BYTES))
    }
}

impl Global for RasterCache {}

/// A square element showing the image `key` names for its size in device pixels.
pub(crate) fn raster(size: Pixels, key: impl Fn(u32) -> RasterKey + 'static) -> Canvas<()> {
    canvas(|_, _, _| (), move |bounds, _, window, cx| paint(bounds, &key, window, cx)).size(size).flex_none()
}

/// Draws nothing while the emoji sheet is still loading; its arrival refreshes the window.
pub(crate) fn paint(bounds: Bounds<Pixels>, key: impl Fn(u32) -> RasterKey, window: &mut Window, cx: &mut App) {
    paint_rounded(bounds, px(0.), key, window, cx);
}

pub(crate) fn paint_round(bounds: Bounds<Pixels>, key: impl Fn(u32) -> RasterKey, window: &mut Window, cx: &mut App) {
    paint_rounded(bounds, bounds.size.width / 2., key, window, cx);
}

fn paint_rounded(
    bounds: Bounds<Pixels>,
    radius: Pixels,
    key: impl Fn(u32) -> RasterKey,
    window: &mut Window,
    cx: &mut App,
) {
    let px = device_px(bounds.size.width, window);
    if let Some(image) = image(key(px), window, cx) {
        let _ = window.paint_image(bounds, bounds, Corners::all(radius), image, 0, false);
    }
}

pub(crate) fn device_px(size: Pixels, window: &Window) -> u32 {
    (f32::from(size) * window.scale_factor()).round().max(1.) as u32
}

fn image(key: RasterKey, window: &mut Window, cx: &mut App) -> Option<Arc<RenderImage>> {
    if let Some(image) = cx.default_global::<RasterCache>().0.get(&key) {
        return Some(image);
    }
    let pixels = match &key {
        RasterKey::Logo(provider, px) => logo(*provider, *px),
        RasterKey::Emoji(sprite, px) => {
            let sprite = sheet::sprite(*sprite, cx)?;
            if sprite.width() == *px { sprite } else { resized(&sprite, *px, *px) }
        }
        RasterKey::Disc(tone, px, cuts) => {
            let mut disc = mask::disc(*tone, *px);
            mask::apply(&mut disc, cuts);
            disc
        }
        RasterKey::ProviderDisc(provider, px, cuts) => {
            let mut disc = mask::solid_disc(mask::provider_disc_color(*provider), *px);
            mask::apply(&mut disc, cuts);
            disc
        }
    };
    let bytes = pixels.len();
    let image = to_render_image([Frame::new(pixels)]);
    for old in cx.default_global::<RasterCache>().0.insert(key, image.clone(), bytes) {
        cx.drop_image(old, Some(window));
    }
    Some(image)
}

/// The provider's logo, `px` device pixels wide.
pub(crate) fn logo(provider: ProviderId, px: u32) -> RgbaImage {
    // The PNG sizes are filtered for small displays: start from the nearest larger one.
    macro_rules! nearest {
        ($name:literal) => {
            match px {
                ..=32 => resource!("Icons/", $name, "-32.png"),
                ..=64 => resource!("Icons/", $name, "-64.png"),
                ..=128 => resource!("Icons/", $name, "-128.png"),
                ..=256 => resource!("Icons/", $name, "-256.png"),
                _ => resource!("Icons/", $name, "-512.png"),
            }
        };
    }
    let png = match provider {
        ProviderId::Messenger => resource!("Icons/messenger-logo.png"),
        ProviderId::Instagram => nearest!("provider-instagram-color"),
        ProviderId::Zalo => nearest!("zalo-logo"),
        ProviderId::Telegram => nearest!("telegram-logo"),
        ProviderId::WhatsApp => nearest!("whatsapp-logo"),
    };
    let source = image::ImageReader::new(Cursor::new(png)).with_guessed_format().ok().and_then(|r| r.decode().ok());
    let mut logo = resized(&source.expect("bundled logos are valid").into_rgba8(), px, px);
    if provider == ProviderId::Zalo {
        mask::round_corners(&mut logo, px as f32 * 0.22);
    }
    logo
}

/// Resamples with premultiplied alpha, so transparent pixels don't tint the edges.
pub(crate) fn resized(source: &RgbaImage, width: u32, height: u32) -> RgbaImage {
    if source.pixels().all(|pixel| pixel[3] == 255) {
        return imageops::resize(source, width, height, FilterType::CatmullRom);
    }
    let mut premultiplied = source.clone();
    for pixel in premultiplied.pixels_mut() {
        let alpha = pixel[3] as u16;
        for channel in &mut pixel.0[..3] {
            *channel = ((*channel as u16 * alpha + 127) / 255) as u8;
        }
    }
    let mut result = imageops::resize(&premultiplied, width, height, FilterType::CatmullRom);
    for pixel in result.pixels_mut() {
        let alpha = pixel[3].max(1) as u16;
        for channel in &mut pixel.0[..3] {
            *channel = ((*channel as u16 * 255 + alpha / 2) / alpha).min(255) as u8;
        }
    }
    result
}

/// Converts RGBA frames to the BGRA that GPUI draws.
pub(crate) fn to_render_image(frames: impl IntoIterator<Item = Frame>) -> Arc<RenderImage> {
    let frames = frames.into_iter().map(|mut frame| {
        for pixel in frame.buffer_mut().pixels_mut() {
            pixel.0.swap(0, 2);
        }
        frame
    });
    Arc::new(RenderImage::new(frames.collect::<Vec<_>>()))
}

#[cfg(test)]
mod tests {
    // Not the `test` macro that `gpui_kit::*` brings in.
    use core::prelude::v1::test;

    use super::*;
    use image::Rgba;

    #[test]
    fn shrinking_keeps_the_colour_of_transparent_edges() {
        // Red pixels beside fully transparent green ones must not turn yellow.
        let source = RgbaImage::from_fn(64, 64, |x, _| {
            if x < 30 { Rgba([255, 0, 0, 255]) } else { Rgba([0, 255, 0, 0]) }
        });
        for pixel in resized(&source, 16, 16).pixels().filter(|pixel| pixel[3] > 8) {
            assert!(pixel[0] > 240 && pixel[1] < 16, "{pixel:?}");
        }
    }

    #[test]
    fn every_logo_decodes_at_every_size() {
        for provider in ProviderId::ALL {
            for px in [14, 32, 50, 100, 200, 400] {
                let logo = logo(provider, px);
                assert_eq!(logo.dimensions(), (px, px));
                assert!(logo.get_pixel(px / 2, px / 2)[3] > 200);
            }
        }
    }
}
