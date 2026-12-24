//! Safe names for attachments saved to disk.

use uuid::Uuid;

/// Builds `<uuid>.<ext>`. The original name only supplies an extension, so captions, separators
/// and reserved names never reach the file system. The extension comes from the MIME type, then
/// the image data, then the original name.
pub fn attachment_file_name(mime_type: Option<&str>, original_name: Option<&str>, data: Option<&[u8]>) -> String {
    file_name_with_id(mime_type, original_name, data, Uuid::new_v4())
}

fn file_name_with_id(mime: Option<&str>, original: Option<&str>, data: Option<&[u8]>, id: Uuid) -> String {
    let extension = mime
        .and_then(mime_extension)
        .or_else(|| data.and_then(image_extension))
        .map(str::to_owned)
        .or_else(|| original.and_then(original_extension));
    match extension {
        Some(extension) => format!("{id}.{extension}"),
        None => id.to_string(),
    }
}

fn mime_extension(mime: &str) -> Option<&'static str> {
    let mime = mime.split(';').next()?.trim().to_ascii_lowercase();
    Some(match mime.as_str() {
        "image/jpeg" | "image/jpg" => "jpg",
        "image/png" => "png",
        "image/gif" => "gif",
        "image/webp" => "webp",
        "image/heic" => "heic",
        "image/heif" => "heif",
        "image/avif" => "avif",
        "image/bmp" => "bmp",
        "image/tiff" => "tiff",
        "image/svg+xml" => "svg",
        "video/mp4" => "mp4",
        "video/quicktime" => "mov",
        "video/webm" => "webm",
        "video/x-matroska" => "mkv",
        "video/3gpp" => "3gp",
        "audio/mpeg" | "audio/mp3" => "mp3",
        "audio/mp4" | "audio/x-m4a" | "audio/m4a" => "m4a",
        "audio/aac" => "aac",
        "audio/ogg" | "audio/opus" => "ogg",
        "audio/wav" | "audio/x-wav" | "audio/wave" => "wav",
        "audio/flac" | "audio/x-flac" => "flac",
        "application/pdf" => "pdf",
        "application/zip" => "zip",
        "application/json" => "json",
        "application/rtf" | "text/rtf" => "rtf",
        "application/msword" => "doc",
        "application/vnd.ms-excel" => "xls",
        "application/vnd.ms-powerpoint" => "ppt",
        "application/vnd.openxmlformats-officedocument.wordprocessingml.document" => "docx",
        "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet" => "xlsx",
        "application/vnd.openxmlformats-officedocument.presentationml.presentation" => "pptx",
        "text/plain" => "txt",
        "text/csv" => "csv",
        "text/html" => "html",
        _ => return None,
    })
}

fn image_extension(data: &[u8]) -> Option<&'static str> {
    match data {
        [0x89, b'P', b'N', b'G', ..] => Some("png"),
        [0xff, 0xd8, 0xff, ..] => Some("jpg"),
        [b'G', b'I', b'F', b'8', ..] => Some("gif"),
        [b'R', b'I', b'F', b'F', _, _, _, _, b'W', b'E', b'B', b'P', ..] => Some("webp"),
        [b'B', b'M', ..] => Some("bmp"),
        [_, _, _, _, b'f', b't', b'y', b'p', b'a', b'v', b'i', b'f', ..] => Some("avif"),
        [_, _, _, _, b'f', b't', b'y', b'p', b'h', b'e', b'i', b'c' | b'x', ..] => Some("heic"),
        _ => None,
    }
}

fn original_extension(name: &str) -> Option<String> {
    let (_, extension) = name.rsplit(['/', '\\']).next()?.rsplit_once('.')?;
    let valid = (1..=16).contains(&extension.len()) && extension.bytes().all(|b| b.is_ascii_alphanumeric());
    valid.then(|| extension.to_ascii_lowercase())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn name(mime: Option<&str>, original: Option<&str>, data: Option<&[u8]>) -> String {
        let id = Uuid::from_u128(7);
        file_name_with_id(mime, original, data, id).strip_prefix(&id.to_string()).unwrap().to_owned()
    }

    #[test]
    fn long_captions_never_enter_the_name() {
        let caption = "placebo buttons/ the crosswalk button, ".repeat(20);
        assert_eq!(name(Some("image/jpeg"), Some(&caption), None), ".jpg");
    }

    #[test]
    fn mime_is_normalized_and_wins() {
        assert_eq!(name(Some(" IMAGE/PNG; charset=binary "), Some("photo.exe"), None), ".png");
    }

    #[test]
    fn only_valid_original_extensions_are_used() {
        assert_eq!(name(None, Some("文書.PDF"), None), ".pdf");
        for original in ["", "no extension", "file.bad\\nname", "file.abcdefghijklmnopq", "file.💥", "file.", "a.b/c"] {
            assert_eq!(name(None, Some(original), None), "", "{original}");
        }
        assert_eq!(name(None, None, None), "");
    }

    #[test]
    fn image_data_fills_in_for_a_generic_mime() {
        for mime in [None, Some("application/octet-stream")] {
            assert_eq!(name(mime, Some("caption/with a misleading.pdf"), Some(b"\x89PNG\r\n")), ".png");
        }
    }

    #[test]
    fn names_are_unique() {
        assert_ne!(attachment_file_name(None, None, None), attachment_file_name(None, None, None));
    }
}
