//! Cuts shapes out of avatar images, so that whatever is behind the avatar shows in the gaps.
use image::{Rgba, RgbaImage};
use messenger_core::model::ProviderId;

use crate::raster::logo;

/// A shape left transparent, in device pixels relative to the image's top-left corner.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub(crate) enum Cut {
    /// Doubled centre and diameter, so that odd sizes stay exact.
    Circle { x2: i32, y2: i32, diameter: i32 },
    /// A provider logo's silhouette, grown by `gap` on every side.
    Logo { provider: ProviderId, x: i32, y: i32, px: u32, gap: u32 },
}

/// Gradient pairs behind initials. White text has at least 4.5:1 contrast on each colour.
pub(crate) const TONES: [[u32; 2]; 8] = [
    [0x2f6fde, 0x7a4fd0],
    [0x7b52d6, 0xb0419f],
    [0xb8437f, 0xc7452f],
    [0xb5502a, 0x96610f],
    [0x2b7a4b, 0x17766f],
    [0x14757f, 0x2b6bb8],
    [0x5a5fd0, 0x3a72b8],
    [0x8f4bb8, 0x5a5fd0],
];

/// Dominant brand color per provider for solid initials fallback discs.
pub(crate) fn provider_disc_color(provider: ProviderId) -> u32 {
    match provider {
        ProviderId::Messenger => 0x0084ff,
        ProviderId::Instagram => 0xcc2b7d,
        ProviderId::Zalo => 0x0180c6,
        ProviderId::Telegram => 0x26a5e4,
        ProviderId::WhatsApp => 0x0f7a41,
    }
}

pub(crate) fn solid_disc(rgb: u32, px: u32) -> RgbaImage {
    let [_, r, g, b] = rgb.to_be_bytes();
    RgbaImage::from_pixel(px, px, Rgba([r, g, b, 255]))
}

pub(crate) fn disc(tone: u8, px: u32) -> RgbaImage {
    let [from, to] = TONES[tone as usize % TONES.len()].map(|color| color.to_be_bytes());
    let span = (2 * px.saturating_sub(1)).max(1);
    RgbaImage::from_fn(px, px, |x, y| {
        let mix = |channel: usize| {
            let (from, to) = (from[channel] as u32, to[channel] as u32);
            ((from * (span - x - y) + to * (x + y)) / span) as u8
        };
        Rgba([mix(1), mix(2), mix(3), 255])
    })
}

pub(crate) fn apply(image: &mut RgbaImage, cuts: &[Cut]) {
    for cut in cuts {
        match *cut {
            Cut::Circle { x2, y2, diameter } => {
                let (cx, cy, radius) = (x2 as f32 / 2., y2 as f32 / 2., diameter as f32 / 2.);
                for (x, y, pixel) in image.enumerate_pixels_mut() {
                    let distance = (x as f32 + 0.5 - cx).hypot(y as f32 + 0.5 - cy);
                    fade(pixel, (distance - radius + 0.5).clamp(0., 1.));
                }
            }
            Cut::Logo { provider, x, y, px, gap } => {
                let logo = logo(provider, px);
                let reach = gap as i32;
                for (image_x, image_y, pixel) in image.enumerate_pixels_mut() {
                    let (left, top) = (image_x as i32 - x, image_y as i32 - y);
                    let range = -reach - 1..px as i32 + reach + 1;
                    if range.contains(&left) && range.contains(&top) {
                        fade(pixel, 1. - grown_alpha(&logo, left, top, gap as f32));
                    }
                }
            }
        }
    }
}

/// The logo's strongest opacity within `radius` of a point.
fn grown_alpha(logo: &RgbaImage, x: i32, y: i32, radius: f32) -> f32 {
    let reach = radius.ceil() as i32;
    let mut strongest = 0f32;
    for dy in -reach..=reach {
        for dx in -reach..=reach {
            let coverage = (radius + 0.5 - (dx as f32).hypot(dy as f32)).clamp(0., 1.);
            let (Ok(x), Ok(y)) = (u32::try_from(x + dx), u32::try_from(y + dy)) else { continue };
            if let Some(pixel) = logo.get_pixel_checked(x, y) {
                strongest = strongest.max(pixel[3] as f32 / 255. * coverage);
            }
        }
    }
    strongest
}

pub(crate) fn round_corners(image: &mut RgbaImage, radius: f32) {
    let (width, height) = (image.width() as f32, image.height() as f32);
    for (x, y, pixel) in image.enumerate_pixels_mut() {
        let (x, y) = (x as f32 + 0.5, y as f32 + 0.5);
        let dx = (radius - x).max(x - (width - radius)).max(0.);
        let dy = (radius - y).max(y - (height - radius)).max(0.);
        fade(pixel, (radius - dx.hypot(dy) + 0.5).clamp(0., 1.));
    }
}

fn fade(pixel: &mut Rgba<u8>, opacity: f32) {
    pixel[3] = (pixel[3] as f32 * opacity).round() as u8;
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::accent::contrast;
    use gpui_kit::{rgb, white};

    #[test]
    fn initials_are_readable_on_every_tone() {
        for tone in TONES.as_flattened() {
            let ratio = contrast(white(), rgb(*tone).into());
            assert!(ratio >= 4.5, "{tone:06x}: {ratio:.2}");
        }
    }

    #[test]
    fn cuts_leave_a_gap_around_the_logo() {
        let mut image = disc(0, 40);
        apply(&mut image, &[Cut::Logo { provider: ProviderId::Zalo, x: 0, y: 0, px: 20, gap: 3 }]);
        assert_eq!(image.get_pixel(10, 10)[3], 0);
        assert_eq!(image.get_pixel(21, 10)[3], 0, "inside the gap");
        assert_eq!(image.get_pixel(24, 10)[3], 255, "beyond it");
    }

    #[test]
    fn a_circle_cut_removes_only_the_circle() {
        let mut image = disc(1, 20);
        apply(&mut image, &[Cut::Circle { x2: 40, y2: 40, diameter: 20 }]);
        assert_eq!(image.get_pixel(18, 18)[3], 0);
        assert_eq!(image.get_pixel(2, 2)[3], 255);
    }
}
