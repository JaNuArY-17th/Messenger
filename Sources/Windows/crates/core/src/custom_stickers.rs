//! Shared custom sticker library and on-demand ONNX cutout model metadata.
//!
//! Uses the exact same `index.json` schema (`schemaVersion: 1`) and transparent
//! 512x512 PNG asset layout as the macOS client so stickers are portable across
//! macOS, Windows, Messenger, Instagram, and Zalo.

use std::{
    fs,
    io,
    path::{Path, PathBuf},
    time::{SystemTime, UNIX_EPOCH},
};

use serde::{Deserialize, Serialize};
use uuid::Uuid;

pub const CURRENT_SCHEMA_VERSION: u32 = 1;
pub const MAX_STICKER_DIMENSION: u32 = 512;

/// Default on-demand ONNX background removal model metadata.
/// The model is NOT bundled in the installer; it is downloaded into
/// `%APPDATA%/MessengerNative/Models/` only when the user enables AI cutout.
pub const DEFAULT_ONNX_MODEL_ID: &str = "u2netp";
pub const DEFAULT_ONNX_MODEL_FILENAME: &str = "u2netp.onnx";
pub const DEFAULT_ONNX_MODEL_URL: &str =
    "https://huggingface.co/BritishWerewolf/U-2-Netp/resolve/main/model.onnx";
pub const DEFAULT_ONNX_MODEL_APPROX_BYTES: u64 = 4_600_000;

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CustomStickerStyle {
    pub cutout: bool,
    pub outline_width: i32,
    pub outline_color: String,
    pub shadow: bool,
}

impl Default for CustomStickerStyle {
    fn default() -> Self {
        Self {
            cutout: true,
            outline_width: 10,
            outline_color: "#FFFFFF".to_string(),
            shadow: true,
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CustomSticker {
    pub id: Uuid,
    pub name: String,
    pub tags: Vec<String>,
    pub filename: String,
    pub thumb_filename: String,
    pub width: u32,
    pub height: u32,
    pub style: CustomStickerStyle,
    pub created_at: i64,
    pub last_used_at: i64,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CustomStickerLibraryIndex {
    pub schema_version: u32,
    pub stickers: Vec<CustomSticker>,
}

impl Default for CustomStickerLibraryIndex {
    fn default() -> Self {
        Self {
            schema_version: CURRENT_SCHEMA_VERSION,
            stickers: Vec::new(),
        }
    }
}

/// Persistent workspace-level custom sticker store at `%APPDATA%/MessengerNative/CustomStickers/`.
#[derive(Clone, Debug)]
pub struct CustomStickerStore {
    root: PathBuf,
}

impl CustomStickerStore {
    pub fn new(root: PathBuf) -> Self {
        Self { root }
    }

    pub fn default_location() -> Self {
        let base = std::env::var_os("APPDATA")
            .map(PathBuf::from)
            .unwrap_or_else(|| PathBuf::from("."));
        Self::new(base.join("MessengerNative").join("CustomStickers"))
    }

    pub fn root(&self) -> &Path {
        &self.root
    }

    pub fn assets_dir(&self) -> PathBuf {
        self.root.join("assets")
    }

    pub fn thumbs_dir(&self) -> PathBuf {
        self.root.join("thumbs")
    }

    pub fn index_path(&self) -> PathBuf {
        self.root.join("index.json")
    }

    pub fn asset_path(&self, sticker: &CustomSticker) -> PathBuf {
        self.assets_dir().join(&sticker.filename)
    }

    pub fn thumb_path(&self, sticker: &CustomSticker) -> PathBuf {
        self.thumbs_dir().join(&sticker.thumb_filename)
    }

    pub fn load_all(&self) -> Vec<CustomSticker> {
        let mut stickers = self.load_index().stickers;
        stickers.sort_by(|a, b| {
            b.last_used_at
                .cmp(&a.last_used_at)
                .then_with(|| b.created_at.cmp(&a.created_at))
        });
        stickers
    }

    pub fn save_png(
        &self,
        png_bytes: &[u8],
        width: u32,
        height: u32,
        name: &str,
        tags: Vec<String>,
        style: CustomStickerStyle,
        existing_id: Option<Uuid>,
    ) -> io::Result<CustomSticker> {
        if png_bytes.is_empty() {
            return Err(io::Error::new(io::ErrorKind::InvalidInput, "empty PNG data"));
        }
        self.ensure_dirs()?;

        let mut index = self.load_index();
        let now = now_millis();
        let id = existing_id.unwrap_or_else(Uuid::new_v4);
        let filename = format!("{}.png", id.hyphenated());

        atomic_write(&self.assets_dir().join(&filename), png_bytes)?;
        atomic_write(&self.thumbs_dir().join(&filename), png_bytes)?;

        let clean_name = name.trim();
        let clean_tags: Vec<String> = tags
            .into_iter()
            .map(|t| t.trim().to_string())
            .filter(|t| !t.is_empty())
            .collect();

        let sticker = if let Some(entry) = index.stickers.iter_mut().find(|s| s.id == id) {
            if !clean_name.is_empty() {
                entry.name = clean_name.to_string();
            }
            entry.tags = clean_tags;
            entry.filename = filename.clone();
            entry.thumb_filename = filename;
            entry.width = width.max(1);
            entry.height = height.max(1);
            entry.style = style;
            entry.last_used_at = now;
            entry.clone()
        } else {
            let created = CustomSticker {
                id,
                name: if clean_name.is_empty() {
                    "Sticker".to_string()
                } else {
                    clean_name.to_string()
                },
                tags: clean_tags,
                filename: filename.clone(),
                thumb_filename: filename,
                width: width.max(1),
                height: height.max(1),
                style,
                created_at: now,
                last_used_at: now,
            };
            index.stickers.insert(0, created.clone());
            created
        };

        self.persist_index(&index)?;
        Ok(sticker)
    }

    pub fn mark_used(&self, id: Uuid) -> io::Result<()> {
        let mut index = self.load_index();
        if let Some(entry) = index.stickers.iter_mut().find(|s| s.id == id) {
            entry.last_used_at = now_millis();
            self.persist_index(&index)?;
        }
        Ok(())
    }

    pub fn delete(&self, id: Uuid) -> io::Result<()> {
        let mut index = self.load_index();
        if let Some(pos) = index.stickers.iter().position(|s| s.id == id) {
            let removed = index.stickers.remove(pos);
            let _ = fs::remove_file(self.asset_path(&removed));
            let _ = fs::remove_file(self.thumb_path(&removed));
            self.persist_index(&index)?;
        }
        Ok(())
    }

    fn load_index(&self) -> CustomStickerLibraryIndex {
        let Ok(bytes) = fs::read(self.index_path()) else {
            return CustomStickerLibraryIndex::default();
        };
        serde_json::from_slice(&bytes).unwrap_or_default()
    }

    fn persist_index(&self, index: &CustomStickerLibraryIndex) -> io::Result<()> {
        self.ensure_dirs()?;
        let bytes = serde_json::to_vec_pretty(index)
            .map_err(|e| io::Error::new(io::ErrorKind::InvalidData, e))?;
        atomic_write(&self.index_path(), &bytes)
    }

    fn ensure_dirs(&self) -> io::Result<()> {
        fs::create_dir_all(&self.root)?;
        fs::create_dir_all(self.assets_dir())?;
        fs::create_dir_all(self.thumbs_dir())?;
        Ok(())
    }
}

/// On-demand local ONNX model storage status for Windows AI subject cutout.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum CutoutModelStatus {
    NotDownloaded,
    Ready(PathBuf),
}

pub fn default_onnx_model_path() -> PathBuf {
    let base = std::env::var_os("APPDATA")
        .map(PathBuf::from)
        .unwrap_or_else(|| PathBuf::from("."));
    base.join("MessengerNative")
        .join("Models")
        .join(DEFAULT_ONNX_MODEL_FILENAME)
}

pub fn onnx_model_status(path: &Path) -> CutoutModelStatus {
    if path.is_file() {
        CutoutModelStatus::Ready(path.to_path_buf())
    } else {
        CutoutModelStatus::NotDownloaded
    }
}

/// Downloads the default `u2netp.onnx` model on demand into
/// `%APPDATA%/MessengerNative/Models/u2netp.onnx` using Windows' built-in
/// `curl.exe`, with atomic rename and size verification.
pub fn download_default_onnx_model() -> io::Result<PathBuf> {
    download_onnx_model(&default_onnx_model_path(), DEFAULT_ONNX_MODEL_URL)
}

pub fn download_onnx_model(target: &Path, url: &str) -> io::Result<PathBuf> {
    if !url.starts_with("https://") {
        return Err(io::Error::new(
            io::ErrorKind::InvalidInput,
            "model URL must use HTTPS",
        ));
    }
    if let Some(parent) = target.parent() {
        fs::create_dir_all(parent)?;
    }
    let tmp = target.with_extension(format!("part-{}", Uuid::new_v4().simple()));
    let status = std::process::Command::new("curl.exe")
        .arg("-fsSL")
        .arg("--retry")
        .arg("2")
        .arg("--output")
        .arg(&tmp)
        .arg("--")
        .arg(url)
        .status();

    let ok = match status {
        Ok(s) if s.success() => true,
        Ok(s) => {
            let _ = fs::remove_file(&tmp);
            return Err(io::Error::new(
                io::ErrorKind::Other,
                format!("model download exited with status {s}"),
            ));
        }
        Err(err) => {
            let _ = fs::remove_file(&tmp);
            return Err(err);
        }
    };
    if !ok {
        let _ = fs::remove_file(&tmp);
        return Err(io::Error::new(io::ErrorKind::Other, "model download failed"));
    }

    let size = fs::metadata(&tmp)?.len();
    if size < 1_000_000 {
        let _ = fs::remove_file(&tmp);
        return Err(io::Error::new(
            io::ErrorKind::InvalidData,
            "downloaded ONNX model is unexpectedly small",
        ));
    }
    fs::rename(&tmp, target)?;
    Ok(target.to_path_buf())
}

fn atomic_write(path: &Path, data: &[u8]) -> io::Result<()> {
    let tmp = path.with_extension(format!("tmp-{}", Uuid::new_v4().simple()));
    fs::write(&tmp, data)?;
    fs::rename(&tmp, path)?;
    Ok(())
}

fn now_millis() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn round_trip_index_schema() {
        let dir = std::env::temp_dir().join(format!("cs-test-{}", Uuid::new_v4().simple()));
        let store = CustomStickerStore::new(dir.clone());
        let saved = store
            .save_png(
                b"\x89PNG\r\n\x1a\n",
                512,
                512,
                "Cat",
                vec!["cute".into()],
                CustomStickerStyle::default(),
                None,
            )
            .expect("save_png");
        let list = store.load_all();
        assert_eq!(list.len(), 1);
        assert_eq!(list[0].id, saved.id);
        assert_eq!(list[0].name, "Cat");
        assert!(store.asset_path(&saved).exists());

        store.delete(saved.id).expect("delete");
        assert!(store.load_all().is_empty());
        let _ = fs::remove_dir_all(dir);
    }
}
