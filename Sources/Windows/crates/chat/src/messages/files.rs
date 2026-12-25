//! Opens and saves attachments through the system. Playable media goes to a temporary folder that
//! lives as long as the app; other files are saved to Downloads and shown, never launched.
use std::path::{Path, PathBuf};
use std::sync::OnceLock;

use anyhow::Context as _;
use gpui_kit::App;
use messenger_core::model::MessageAttachment;
use messenger_core::usecase::files::attachment_file_name;

/// Where an attachment was stored, and so how to present it.
pub(super) enum Stored {
    Playable(PathBuf),
    Download(PathBuf),
}

/// Extensions handed to the default player. Anything else could be a program or a script.
const PLAYABLE: [&str; 15] =
    ["mp4", "m4v", "mov", "webm", "mkv", "avi", "3gp", "mp3", "m4a", "aac", "ogg", "oga", "opus", "wav", "flac"];

fn is_playable(name: &str) -> bool {
    Path::new(name)
        .extension()
        .and_then(|ext| ext.to_str())
        .is_some_and(|ext| PLAYABLE.contains(&ext.to_ascii_lowercase().as_str()))
}

fn temp_root() -> PathBuf {
    std::env::temp_dir().join("MessengerNative").join("media")
}

/// The session's temporary folder. The first use also removes what a crashed run left behind.
fn temp_dir() -> &'static Path {
    static DIR: OnceLock<PathBuf> = OnceLock::new();
    DIR.get_or_init(|| {
        remove_temp_files();
        temp_root()
    })
}

pub(super) fn remove_temp_files() {
    let _ = std::fs::remove_dir_all(temp_root());
}

pub(super) fn store(attachment: &MessageAttachment, data: &[u8]) -> anyhow::Result<Stored> {
    let name = attachment_file_name(attachment.mime_type.as_deref(), attachment.title.as_deref(), Some(data));
    if matches!(attachment.kind.as_str(), "video" | "audio") && is_playable(&name) {
        let path = temp_dir().join(name);
        write(&path, data)?;
        return Ok(Stored::Playable(path));
    }
    let path = downloads_dir()?.join("MessengerNative").join(name);
    save(&path, data)?;
    Ok(Stored::Download(path))
}

pub(super) fn downloads_dir() -> anyhow::Result<PathBuf> {
    Ok(std::env::home_dir().context("no home folder")?.join("Downloads"))
}

/// `name` in `dir`, numbered like Explorer does when it is taken.
pub(super) fn free_path(dir: &Path, name: &str) -> PathBuf {
    let path = Path::new(name);
    let stem = path.file_stem().unwrap_or_default().to_string_lossy();
    let extension = path.extension().map(|ext| format!(".{}", ext.to_string_lossy())).unwrap_or_default();
    std::iter::once(dir.join(name))
        .chain((2..).map(|n| dir.join(format!("{stem} ({n}){extension}"))))
        .find(|candidate| !candidate.exists())
        .unwrap_or_else(|| dir.join(name))
}

pub(super) fn present(stored: &Stored, cx: &App) {
    match stored {
        Stored::Playable(path) => cx.open_with_system(path),
        Stored::Download(path) => cx.reveal_path(path),
    }
}

/// Writes a file the user keeps.
pub(super) fn save(path: &Path, data: &[u8]) -> anyhow::Result<()> {
    write(path, data)?;
    // Mark of the web, so SmartScreen and Office treat the file as downloaded. FAT drives have no
    // such stream; the file is still saved there.
    let mut stream = path.as_os_str().to_owned();
    stream.push(":Zone.Identifier");
    let _ = std::fs::write(stream, "[ZoneTransfer]\r\nZoneId=3\r\n");
    Ok(())
}

fn write(path: &Path, data: &[u8]) -> anyhow::Result<()> {
    if let Some(parent) = path.parent() {
        std::fs::create_dir_all(parent)?;
    }
    Ok(std::fs::write(path, data)?)
}

/// Name proposed in the save dialog: the original one when Windows accepts it.
pub(super) fn suggested_name(attachment: &MessageAttachment) -> String {
    let title = attachment.title.as_deref().unwrap_or_default().trim();
    let valid = title.len() <= 200
        && !title.ends_with('.')
        && Path::new(title).extension().is_some()
        && !title.contains(|c: char| c.is_control() || r#"\/:*?"<>|"#.contains(c));
    if valid {
        title.to_owned()
    } else {
        attachment_file_name(attachment.mime_type.as_deref(), attachment.title.as_deref(), None)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_media_reaches_the_default_app() {
        assert!(is_playable("a.MP4") && is_playable("b.opus"));
        for name in ["a.exe", "a.mp4.bat", "a.lnk", "a.hta", "mp4", ""] {
            assert!(!is_playable(name), "{name}");
        }
    }

    #[test]
    fn suggests_safe_names() {
        let named = |title: &str| {
            suggested_name(&MessageAttachment {
                title: Some(title.into()),
                mime_type: Some("application/pdf".into()),
                ..Default::default()
            })
        };
        assert_eq!(named("Báo cáo.pdf"), "Báo cáo.pdf");
        for bad in ["..\\evil.pdf", "a:b.pdf", "no extension", "dot.", ""] {
            assert_ne!(named(bad), bad);
        }
    }

    #[test]
    fn numbers_names_that_are_taken() {
        let dir = std::env::temp_dir().join(format!("messenger-chat-names-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        assert_eq!(free_path(&dir, "a.jpg"), dir.join("a.jpg"));
        std::fs::write(dir.join("a.jpg"), b"").unwrap();
        assert_eq!(free_path(&dir, "a.jpg"), dir.join("a (2).jpg"));
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn saved_files_carry_the_mark_of_the_web() {
        let path = std::env::temp_dir().join(format!("messenger-chat-test-{}.txt", std::process::id()));
        save(&path, b"data").unwrap();
        let data = std::fs::read(&path).unwrap();
        let zone = std::fs::read_to_string(format!("{}:Zone.Identifier", path.display()));
        std::fs::remove_file(&path).unwrap();
        assert_eq!(data, b"data");
        assert!(zone.unwrap().contains("ZoneId=3"));
    }
}
