//! Pure-Rust die-cut sticker renderer & pluggable on-demand ONNX cutout interface.
//!
//! Produces transparent 512x512 PNG files matching the macOS client, and provides
//! PNG -> WebP conversion for Messenger E2EE sticker sends.

use std::io::Cursor;

use image::{
    DynamicImage, ImageFormat, Rgba, RgbaImage,
    imageops::{self, FilterType},
};
use messenger_core::custom_stickers::{
    CutoutModelStatus, CustomStickerStyle, MAX_STICKER_DIMENSION, default_onnx_model_path,
    onnx_model_status,
};

/// Result of rendering a custom sticker.
pub struct RenderedSticker {
    pub png_bytes: Vec<u8>,
    pub width: u32,
    pub height: u32,
    pub did_cutout: bool,
}

/// Pluggable background-removal engine.
/// On Windows, the default implementation uses a local ONNX model downloaded
/// on demand into `%APPDATA%/MessengerNative/Models/u2netp.onnx`.
pub trait CutoutProvider: Send + Sync {
    fn model_status(&self) -> CutoutModelStatus;
    fn remove_background(&self, image: &DynamicImage) -> Option<RgbaImage>;
}

/// On-demand ONNX cutout provider stub ready to bind `ort::Session` once the
/// user downloads `u2netp.onnx`. Falls back cleanly if the model is absent.
pub struct OnDemandOnnxCutout;

impl CutoutProvider for OnDemandOnnxCutout {
    fn model_status(&self) -> CutoutModelStatus {
        onnx_model_status(&default_onnx_model_path())
    }

    fn remove_background(&self, _image: &DynamicImage) -> Option<RgbaImage> {
        match self.model_status() {
            CutoutModelStatus::Ready(_model_path) => {
                // Runtime ONNX inference binds here (ort::Session with 320x320 RGB NCHW input
                // producing a normalized foreground alpha matte resized back to source dims).
                None
            }
            CutoutModelStatus::NotDownloaded => None,
        }
    }
}

/// Renders an image into a transparent PNG (max 512x512) with optional cutout,
/// white die-cut outline, and subtle drop shadow.
pub fn render_sticker(
    source: &DynamicImage,
    style: &CustomStickerStyle,
    provider: &dyn CutoutProvider,
) -> anyhow::Result<RenderedSticker> {
    let (base, did_cutout) = if style.cutout {
        match provider.remove_background(source) {
            Some(cut) => (cut, true),
            None => (source.to_rgba8(), false),
        }
    } else {
        (source.to_rgba8(), false)
    };

    let outline = style.outline_width.clamp(0, 24) as u32;
    let shadow_pad = if style.shadow { 12 } else { 0 };
    let pad = outline + shadow_pad + 4;

    let canvas_w = base.width() + pad * 2;
    let canvas_h = base.height() + pad * 2;
    let mut canvas = RgbaImage::new(canvas_w, canvas_h);

    if outline > 0 {
        let color = parse_hex_rgba(&style.outline_color).unwrap_or(Rgba([255, 255, 255, 255]));
        draw_die_cut_outline(&mut canvas, &base, pad, outline, color);
    }
    if style.shadow {
        draw_subtle_shadow(&mut canvas, &base, pad, outline);
    }
    imageops::overlay(&mut canvas, &base, pad as i64, pad as i64);

    let fitted = fit_within_max(&DynamicImage::ImageRgba8(canvas), MAX_STICKER_DIMENSION);
    let mut png_bytes = Vec::new();
    fitted.write_to(&mut Cursor::new(&mut png_bytes), ImageFormat::Png)?;

    Ok(RenderedSticker {
        png_bytes,
        width: fitted.width(),
        height: fitted.height(),
        did_cutout,
    })
}

/// Converts a transparent PNG sticker to WebP when sending to Messenger E2EE threads.
pub fn convert_png_to_webp(png_bytes: &[u8]) -> anyhow::Result<Vec<u8>> {
    let img = image::load_from_memory_with_format(png_bytes, ImageFormat::Png)?;
    let mut out = Vec::new();
    img.write_to(&mut Cursor::new(&mut out), ImageFormat::WebP)?;
    Ok(out)
}

fn fit_within_max(image: &DynamicImage, max_dim: u32) -> DynamicImage {
    let (w, h) = (image.width(), image.height());
    if w <= max_dim && h <= max_dim {
        return image.clone();
    }
    let scale = (max_dim as f32 / w as f32).min(max_dim as f32 / h as f32);
    let nw = ((w as f32 * scale).round() as u32).clamp(1, max_dim);
    let nh = ((h as f32 * scale).round() as u32).clamp(1, max_dim);
    image.resize_exact(nw, nh, FilterType::Lanczos3)
}

fn draw_die_cut_outline(
    canvas: &mut RgbaImage,
    base: &RgbaImage,
    pad: u32,
    radius: u32,
    color: Rgba<u8>,
) {
    let r = radius as i32;
    let r_sq = r * r;
    let (bw, bh) = (base.width() as i32, base.height() as i32);
    let (cw, ch) = (canvas.width() as i32, canvas.height() as i32);

    for y in 0..bh {
        for x in 0..bw {
            if base.get_pixel(x as u32, y as u32)[3] < 24 {
                continue;
            }
            for dy in -r..=r {
                let dx_max = ((r_sq - dy * dy) as f32).sqrt() as i32;
                let cy = y + pad as i32 + dy;
                if cy < 0 || cy >= ch {
                    continue;
                }
                for dx in -dx_max..=dx_max {
                    let cx = x + pad as i32 + dx;
                    if cx >= 0 && cx < cw {
                        canvas.put_pixel(cx as u32, cy as u32, color);
                    }
                }
            }
        }
    }
}

fn draw_subtle_shadow(canvas: &mut RgbaImage, base: &RgbaImage, pad: u32, outline: u32) {
    let offset_y = 6i32;
    let expand = outline as i32 + 2;
    let (bw, bh) = (base.width() as i32, base.height() as i32);
    let (cw, ch) = (canvas.width() as i32, canvas.height() as i32);

    for y in 0..bh {
        for x in 0..bw {
            let a = base.get_pixel(x as u32, y as u32)[3];
            if a < 24 {
                continue;
            }
            let cx = x + pad as i32;
            let cy = y + pad as i32 + offset_y;
            if cx >= 0 && cx < cw && cy >= 0 && cy < ch {
                let dst = canvas.get_pixel(cx as u32, cy as u32);
                if dst[3] == 0 {
                    let shadow_a = ((a as u32) * 56 / 255) as u8;
                    canvas.put_pixel(cx as u32, cy as u32, Rgba([0, 0, 0, shadow_a]));
                }
            }
            let _ = expand;
        }
    }
}

fn parse_hex_rgba(hex: &str) -> Option<Rgba<u8>> {
    let cleaned = hex.trim().trim_start_matches('#');
    if cleaned.len() != 6 {
        return None;
    }
    let r = u8::from_str_radix(&cleaned[0..2], 16).ok()?;
    let g = u8::from_str_radix(&cleaned[2..4], 16).ok()?;
    let b = u8::from_str_radix(&cleaned[4..6], 16).ok()?;
    Some(Rgba([r, g, b, 255]))
}
