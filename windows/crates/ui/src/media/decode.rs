//! Decodes image files no larger than they are shown.
use std::io::Cursor;
use std::sync::{Arc, Mutex, PoisonError};
use std::time::Duration;

use anyhow::ensure;
use gpui_kit::{RenderImage, SharedString};
use image::codecs::{gif::GifDecoder, png::PngDecoder, webp::WebPDecoder};
use image::imageops::{self, FilterType};
use image::{AnimationDecoder as _, Delay, DynamicImage, Frame, Frames, ImageDecoder as _, ImageFormat, RgbaImage};

use crate::mask::{self, Cut};
use crate::raster::{resized, to_render_image};

const MAX_FRAMES: usize = 120;
/// One animation may use this much memory; beyond it, its frames shrink.
const MAX_ANIMATION_BYTES: usize = 16 * 1024 * 1024;
const MAX_DECODE_BYTES: u64 = 256 * 1024 * 1024;
const LARGE_PIXELS: u64 = 3_000_000;

/// An image as shown somewhere: what to load and how to prepare it.
#[derive(Clone, Debug, PartialEq, Eq, Hash)]
pub(crate) struct Variant {
    pub url: SharedString,
    pub shape: Shape,
}

#[derive(Clone, Debug, PartialEq, Eq, Hash)]
pub(crate) enum Shape {
    /// Shown in a box of this many device pixels.
    Fit { width: u32, height: u32, cover: bool, animate: bool },
    /// A square avatar face with parts left out.
    Face { px: u32, cuts: Vec<Cut> },
}

#[derive(Clone)]
pub(crate) struct Decoded {
    pub image: Arc<RenderImage>,
    pub bytes: usize,
    /// Pixel size of the original.
    pub natural: (u32, u32),
}

pub(crate) fn decode(file: &[u8], shape: &Shape) -> anyhow::Result<Decoded> {
    if let Shape::Fit { animate: true, .. } = shape
        && let Some(frames) = animation(file)
        && let Some(decoded) = decode_animation(frames, shape)
    {
        return Ok(decoded);
    }
    let mut reader = image::ImageReader::new(Cursor::new(file)).with_guessed_format()?;
    let mut limits = image::Limits::default();
    limits.max_alloc = Some(MAX_DECODE_BYTES);
    reader.limits(limits);
    let mut decoder = reader.into_decoder()?;
    let (width, height) = decoder.dimensions();
    ensure!(width > 0 && height > 0 && decoder.total_bytes() <= MAX_DECODE_BYTES, "unsupported image size");

    // Camera photos take tens of megabytes at full size, so decode only one of them at a time.
    static LARGE: Mutex<()> = Mutex::new(());
    let _turn = (width as u64 * height as u64 > LARGE_PIXELS).then(|| LARGE.lock().unwrap_or_else(PoisonError::into_inner));
    let orientation = decoder.orientation()?;
    let mut image = DynamicImage::from_decoder(decoder)?;
    image.apply_orientation(orientation);
    let natural = (image.width(), image.height());
    let pixels = prepare(image, shape);
    let bytes = pixels.len();
    Ok(Decoded { image: to_render_image([Frame::new(pixels)]), bytes, natural })
}

fn prepare(image: DynamicImage, shape: &Shape) -> RgbaImage {
    match shape {
        Shape::Fit { .. } => {
            let (width, height) = target_size((image.width(), image.height()), shape);
            scale(image, width, height)
        }
        Shape::Face { px, cuts } => {
            let side = image.width().min(image.height());
            let (x, y) = ((image.width() - side) / 2, (image.height() - side) / 2);
            let mut face = scale(image.crop_imm(x, y, side, side), *px, *px);
            mask::apply(&mut face, cuts);
            face
        }
    }
}

fn scale(image: DynamicImage, width: u32, height: u32) -> RgbaImage {
    if (image.width(), image.height()) == (width, height) {
        image.into_rgba8()
    } else if image.color().has_alpha() {
        resized(&image.into_rgba8(), width, height)
    } else {
        image.resize_exact(width, height, FilterType::CatmullRom).into_rgba8()
    }
}

/// The size to keep of an image: enough for its box, never more than the original.
fn target_size((width, height): (u32, u32), shape: &Shape) -> (u32, u32) {
    let Shape::Fit { width: box_width, height: box_height, cover, .. } = *shape else { return (width, height) };
    let (x, y) = (box_width as f64 / width as f64, box_height as f64 / height as f64);
    let scale = if cover { x.max(y) } else { x.min(y) };
    let scaled = |side: u32| ((side as f64 * scale).round() as u32).max(1);
    if scale < 1. { (scaled(width), scaled(height)) } else { (width, height) }
}

/// Frames of an animated file; `None` for still images.
fn animation(file: &[u8]) -> Option<Frames<'_>> {
    let data = Cursor::new(file);
    match image::guess_format(file).ok()? {
        ImageFormat::Gif => Some(GifDecoder::new(data).ok()?.into_frames()),
        ImageFormat::WebP => {
            let decoder = WebPDecoder::new(data).ok()?;
            decoder.has_animation().then(|| decoder.into_frames())
        }
        ImageFormat::Png => {
            let decoder = PngDecoder::new(data).ok()?;
            decoder.is_apng().ok()?.then(|| decoder.apng().ok())?.map(|decoder| decoder.into_frames())
        }
        _ => None,
    }
}

/// `None` when there are fewer than two usable frames.
fn decode_animation(source: Frames<'_>, shape: &Shape) -> Option<Decoded> {
    let mut natural = (0, 0);
    let mut target = (0, 0);
    let mut frames: Vec<(RgbaImage, Delay)> = Vec::new();
    let mut bytes = 0;
    for frame in source.take(MAX_FRAMES) {
        // A damaged end still leaves the frames before it.
        let Ok(frame) = frame else { break };
        let delay = frame_delay(frame.delay());
        let image = frame.into_buffer();
        if frames.is_empty() {
            natural = image.dimensions();
            target = target_size(natural, shape);
        }
        let image = if image.dimensions() == target { image } else { resized(&image, target.0, target.1) };
        bytes += image.len();
        frames.push((image, delay));
        if bytes > MAX_ANIMATION_BYTES {
            target = ((target.0 * 7 / 10).max(1), (target.1 * 7 / 10).max(1));
            for (image, _) in &mut frames {
                *image = imageops::resize(image, target.0, target.1, FilterType::Triangle);
            }
            bytes = frames.iter().map(|(image, _)| image.len()).sum();
        }
    }
    if frames.len() < 2 {
        return None;
    }
    let frames = frames.into_iter().map(|(image, delay)| Frame::from_parts(image, 0, 0, delay));
    Some(Decoded { image: to_render_image(frames), bytes, natural })
}

/// Files without a delay play at 10 frames per second, others at no more than 50.
fn frame_delay(delay: Delay) -> Delay {
    let delay = Duration::from(delay);
    let delay = if delay.is_zero() { Duration::from_millis(100) } else { delay.max(Duration::from_millis(20)) };
    Delay::from_saturating_duration(delay)
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;
    use image::Rgba;
    use image::codecs::gif::GifEncoder;

    pub(crate) fn png(width: u32, height: u32) -> Vec<u8> {
        let mut file = Cursor::new(Vec::new());
        let image = RgbaImage::from_fn(width, height, |x, _| Rgba([200, (x % 256) as u8, 40, 255]));
        image.write_to(&mut file, ImageFormat::Png).unwrap();
        file.into_inner()
    }

    fn gif(frames: usize, side: u32, delay_ms: u32) -> Vec<u8> {
        let mut file = Vec::new();
        let frame = |ix: usize| {
            let image = RgbaImage::from_pixel(side, side, Rgba([(ix * 40) as u8, 90, 200, 255]));
            Frame::from_parts(image, 0, 0, Delay::from_numer_denom_ms(delay_ms, 1))
        };
        GifEncoder::new_with_speed(&mut file, 30).encode_frames((0..frames).map(frame)).unwrap();
        file
    }

    fn fit(width: u32, height: u32, cover: bool) -> Shape {
        Shape::Fit { width, height, cover, animate: true }
    }

    #[test]
    fn photos_are_kept_at_the_size_shown() {
        let file = png(800, 400);
        let cover = decode(&file, &fit(100, 100, true)).unwrap();
        assert_eq!((cover.bytes, cover.natural), (200 * 100 * 4, (800, 400)));
        let contain = decode(&file, &fit(100, 100, false)).unwrap();
        assert_eq!(contain.bytes, 100 * 50 * 4);
        let larger = decode(&file, &fit(4000, 4000, true)).unwrap();
        assert_eq!(larger.bytes, 800 * 400 * 4, "never enlarged");
    }

    #[test]
    fn animations_keep_frames_and_delays() {
        let decoded = decode(&gif(4, 64, 50), &fit(32, 32, true)).unwrap();
        assert_eq!((decoded.image.frame_count(), decoded.bytes), (4, 4 * 32 * 32 * 4));
        assert_eq!(Duration::from(decoded.image.delay(1)), Duration::from_millis(50));
        let unspecified = decode(&gif(2, 8, 0), &fit(8, 8, true)).unwrap();
        assert_eq!(Duration::from(unspecified.image.delay(0)), Duration::from_millis(100));
        let still = Shape::Fit { width: 32, height: 32, cover: true, animate: false };
        assert_eq!(decode(&gif(4, 64, 50), &still).unwrap().image.frame_count(), 1);
    }

    #[test]
    fn long_animations_stay_within_their_limit() {
        let decoded = decode(&gif(130, 300, 40), &fit(300, 300, true)).unwrap();
        assert_eq!(decoded.image.frame_count(), MAX_FRAMES);
        assert!(decoded.bytes <= MAX_ANIMATION_BYTES);
    }

    #[test]
    fn faces_are_square_and_damaged_files_fail() {
        let face = decode(&png(90, 60), &Shape::Face { px: 48, cuts: Vec::new() }).unwrap();
        assert_eq!(face.bytes, 48 * 48 * 4);
        assert!(decode(b"<html>not found</html>", &fit(10, 10, true)).is_err());
        assert!(decode(&png(90, 60)[..60], &fit(10, 10, true)).is_err());
    }
}
