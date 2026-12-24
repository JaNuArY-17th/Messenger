//! Interface fonts: the bundled Google Sans Text, Segoe UI and fonts imported by the user.
use std::borrow::Cow;
use std::fs;
use std::path::{Path, PathBuf};

use anyhow::Context as _;
use gpui_kit::*;
use messenger_core::process::data_root;
use messenger_store::Settings;

const DEFAULT_FAMILY: &str = "Google Sans Text";
const SYSTEM_ID: &str = "system.segoe-ui";
const SYSTEM_FAMILY: &str = "Segoe UI";
const CUSTOM_PREFIX: &str = "custom.";

/// Letters with stacked diacritics; a font that has these covers Vietnamese.
const VIETNAMESE_SAMPLE: &str = "ăâđêôơưĂÂĐÊÔƠƯấầẩẫậắằẳẵặếềểễệỉĩịỏõọốồổỗộớờởỡợủũụứừửữựỳỷỹỵẤẦẨẪẬẮẰẲẴẶẾỀỂỄỆỐỒỔỖỘỚỜỞỠỢỨỪỬỮỰỲỶỸỴ";

/// A font offered in settings; `id` is what `Settings::font_id` stores.
#[derive(Clone, Debug, PartialEq)]
pub struct FontChoice {
    pub id: String,
    pub family: SharedString,
    /// Whether [`remove_font`] can delete it.
    pub imported: bool,
    /// Without it, Vietnamese letters are drawn with Google Sans Text.
    pub supports_vietnamese: bool,
}

#[derive(Default)]
struct Imported(Vec<(PathBuf, SharedString)>);

impl Global for Imported {}

/// Fonts the user can choose from, the default first.
pub fn font_choices(cx: &App) -> Vec<FontChoice> {
    let mut choices = vec![
        FontChoice { id: String::new(), family: DEFAULT_FAMILY.into(), imported: false, supports_vietnamese: true },
        FontChoice { id: SYSTEM_ID.into(), family: SYSTEM_FAMILY.into(), imported: false, supports_vietnamese: true },
    ];
    for (_, family) in &cx.global::<Imported>().0 {
        let id = custom_id(family);
        if choices.iter().all(|choice| choice.id != id) {
            let supports_vietnamese = supports_vietnamese(family, cx);
            choices.push(FontChoice { id, family: family.clone(), imported: true, supports_vietnamese });
        }
    }
    choices
}

/// Copies TrueType or OpenType files into the app's data folder and selects the first one's family.
pub fn import_fonts(paths: &[PathBuf], cx: &mut App) -> anyhow::Result<()> {
    let folder = folder()?;
    fs::create_dir_all(&folder)?;
    let mut first = None;
    for source in paths {
        let name = source.file_name().context("not a file")?;
        let bytes = fs::read(source)?;
        let family = family_name(&bytes).with_context(|| format!("{} is not a font", name.display()))?;
        let mut target = folder.join(name);
        let mut copy = 1;
        while target.exists() && fs::read(&target)? != bytes {
            target = folder.join(format!("{copy}-{}", name.display()));
            copy += 1;
        }
        fs::write(&target, &bytes)?;
        cx.text_system().add_fonts(vec![Cow::Owned(bytes)])?;
        let imported = &mut cx.global_mut::<Imported>().0;
        if imported.iter().all(|(path, _)| *path != target) {
            imported.push((target, family.clone()));
        }
        first.get_or_insert(family);
    }
    if let Some(family) = first {
        Settings::update(cx, |settings| settings.font_id = custom_id(&family));
    }
    Ok(())
}

/// Deletes an imported font. Falls back to the default if it was in use.
pub fn remove_font(id: &str, cx: &mut App) {
    cx.global_mut::<Imported>().0.retain(|(path, family)| {
        let keep = custom_id(family) != id;
        if !keep {
            let _ = fs::remove_file(path);
        }
        keep
    });
    if Settings::get(cx).font_id == id {
        Settings::update(cx, |settings| settings.font_id.clear());
    }
}

/// The chosen interface font. Set it on a window's root view so that letters the chosen font lacks
/// come from Google Sans Text and emoji from Segoe UI Emoji.
pub fn ui_font(cx: &App) -> Font {
    Font {
        fallbacks: Some(FontFallbacks::from_fonts(vec![DEFAULT_FAMILY.into(), "Segoe UI Emoji".into()])),
        ..font(family(cx))
    }
}

pub(crate) fn family(cx: &App) -> SharedString {
    let id = &Settings::get(cx).font_id;
    if id == SYSTEM_ID {
        return SYSTEM_FAMILY.into();
    }
    let imported = cx.try_global::<Imported>().and_then(|fonts| fonts.0.iter().find(|(_, f)| custom_id(f) == *id));
    imported.map_or(DEFAULT_FAMILY.into(), |(_, family)| family.clone())
}

pub(crate) fn init(cx: &mut App) {
    let mut fonts: Vec<Cow<'static, [u8]>> = vec![
        Cow::Borrowed(crate::assets::resource!("Fonts/GoogleSansText-Regular.ttf")),
        Cow::Borrowed(crate::assets::resource!("Fonts/GoogleSansText-Medium.ttf")),
        Cow::Borrowed(crate::assets::resource!("Fonts/GoogleSansText-Bold.ttf")),
    ];
    let mut imported = Imported::default();
    for entry in folder().and_then(|folder| Ok(fs::read_dir(folder)?)).into_iter().flatten().flatten() {
        let Ok(bytes) = fs::read(entry.path()) else { continue };
        if let Some(family) = family_name(&bytes) {
            imported.0.push((entry.path(), family));
            fonts.push(Cow::Owned(bytes));
        }
    }
    cx.set_global(imported);
    if let Err(error) = cx.text_system().add_fonts(fonts) {
        eprintln!("could not register fonts: {error:#}");
    }
}

fn folder() -> anyhow::Result<PathBuf> {
    Ok(Path::new(&data_root()?).join("Fonts"))
}

fn custom_id(family: &str) -> String {
    format!("{CUSTOM_PREFIX}{}", family.to_lowercase())
}

fn supports_vietnamese(family: &SharedString, cx: &App) -> bool {
    let fonts = cx.text_system();
    let id = fonts.resolve_font(&font(family.clone()));
    VIETNAMESE_SAMPLE.chars().all(|letter| fonts.advance(id, px(14.), letter).is_ok())
}

/// The typographic family from the `name` table of a TrueType or OpenType file.
fn family_name(font: &[u8]) -> Option<SharedString> {
    let u16_at = |at: usize| Some(u16::from_be_bytes(font.get(at..at + 2)?.try_into().ok()?) as usize);
    let u32_at = |at: usize| Some(u32::from_be_bytes(font.get(at..at + 4)?.try_into().ok()?) as usize);
    if !matches!(font.get(..4)?, [0, 1, 0, 0] | b"OTTO" | b"true") {
        return None;
    }
    let record = (0..u16_at(4)?).map(|table| 12 + table * 16).find(|&at| font.get(at..at + 4) == Some(b"name"))?;
    let table = u32_at(record + 8)?;
    let strings = table + u16_at(table + 4)?;
    let mut found = None;
    for entry in (0..u16_at(table + 2)?).map(|entry| table + 6 + entry * 12) {
        let (platform, name) = (u16_at(entry)?, u16_at(entry + 6)?);
        // 16 is the typographic family; 1 also names the weight in fonts with more than four styles.
        if platform != 3 || !(name == 16 || name == 1 && found.is_none()) {
            continue;
        }
        let start = strings + u16_at(entry + 10)?;
        let units = font.get(start..start + u16_at(entry + 8)?)?.chunks_exact(2);
        found = String::from_utf16(&units.map(|unit| u16::from_be_bytes([unit[0], unit[1]])).collect::<Vec<_>>()).ok();
    }
    found.filter(|name| !name.trim().is_empty()).map(Into::into)
}

#[cfg(test)]
mod tests {
    // Not the `test` macro that `gpui_kit::*` brings in.
    use core::prelude::v1::test;

    use super::*;

    #[test]
    fn reads_the_typographic_family() {
        let medium = crate::assets::resource!("Fonts/GoogleSansText-Medium.ttf");
        assert_eq!(family_name(medium).as_deref(), Some(DEFAULT_FAMILY));
        assert_eq!(family_name(b"not a font at all"), None);
        assert_eq!(family_name(&medium[..200]), None);
    }
}
