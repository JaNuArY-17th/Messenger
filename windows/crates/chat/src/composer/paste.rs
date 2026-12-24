//! Images from the clipboard, as PNG or JPEG.
use std::io::Cursor;
use std::path::{Path, PathBuf};

use gpui_kit::{ClipboardEntry, ClipboardItem};
use messenger_core::model::PastedChatImage;

pub(super) enum Source {
    Bytes(Vec<u8>),
    File(PathBuf),
}

/// Images in the clipboard. Empty when it holds text or other files, which paste normally.
pub(super) fn sources(item: &ClipboardItem) -> Vec<Source> {
    let mut sources = Vec::new();
    for entry in item.entries() {
        match entry {
            ClipboardEntry::Image(image) => sources.push(Source::Bytes(image.bytes.clone())),
            ClipboardEntry::ExternalPaths(paths) => {
                sources.extend(paths.paths().iter().filter(|path| is_image(path)).cloned().map(Source::File));
            }
            ClipboardEntry::String(_) => {}
        }
    }
    sources
}

fn is_image(path: &Path) -> bool {
    let extension = path.extension().and_then(|e| e.to_str()).unwrap_or_default().to_ascii_lowercase();
    matches!(extension.as_str(), "png" | "jpg" | "jpeg" | "gif" | "webp" | "bmp")
}

/// Reads and converts an image. Slow: call it off the main thread.
pub(super) fn load(source: Source) -> Option<PastedChatImage> {
    let bytes = match source {
        Source::Bytes(bytes) => bytes,
        Source::File(path) => std::fs::read(path).ok()?,
    };
    let (bytes, mime, extension) = match image::guess_format(&bytes).ok()? {
        image::ImageFormat::Png => (bytes, "image/png", "png"),
        image::ImageFormat::Jpeg => (bytes, "image/jpeg", "jpg"),
        format => {
            let mut png = Vec::new();
            image::load_from_memory_with_format(&bytes, format)
                .ok()?
                .write_to(&mut Cursor::new(&mut png), image::ImageFormat::Png)
                .ok()?;
            (png, "image/png", "png")
        }
    };
    Some(PastedChatImage::new(bytes, mime, format!("pasted-{}.{extension}", uuid::Uuid::new_v4())))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn bitmaps_become_png() {
        let mut bmp = Vec::new();
        image::DynamicImage::new_rgb8(2, 2).write_to(&mut Cursor::new(&mut bmp), image::ImageFormat::Bmp).unwrap();
        let image = load(Source::Bytes(bmp)).unwrap();
        assert_eq!(image.mime_type, "image/png");
        assert_eq!(image::guess_format(&image.data).unwrap(), image::ImageFormat::Png);
        assert!(load(Source::Bytes(b"text".to_vec())).is_none());
    }
}
