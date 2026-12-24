//! The emoji picker's catalogue, parsed once from `emoji-test.txt`.
use std::collections::HashMap;
use std::sync::LazyLock;

use super::sheet;

const SKIN_TONES: [char; 5] = ['\u{1F3FB}', '\u{1F3FC}', '\u{1F3FD}', '\u{1F3FE}', '\u{1F3FF}'];

pub struct EmojiGroup {
    pub name: &'static str,
    /// `(emoji, english name)` in catalogue order.
    pub items: Vec<(&'static str, &'static str)>,
}

struct Catalog {
    groups: Vec<EmojiGroup>,
    /// Variants from light to dark, by the emoji without a skin tone.
    variants: HashMap<&'static str, Vec<&'static str>>,
}

static CATALOG: LazyLock<Catalog> = LazyLock::new(|| {
    let source = include_str!(concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../../../Sources/MessengerNative/Resources/emoji-test.txt"
    ));
    parse(source, |emoji| sheet::find(emoji).is_some())
});

/// Groups in catalogue order, without skin tone variants. Emoji too new for the bundled artwork are
/// left out, because Windows has no glyph for them either.
pub fn emoji_catalog() -> &'static [EmojiGroup] {
    &CATALOG.groups
}

/// The five skin tones of an emoji from the catalogue, light to dark; empty if it has none.
pub fn skin_tone_variants(emoji: &str) -> &'static [&'static str] {
    CATALOG.variants.get(emoji).map_or(&[], Vec::as_slice)
}

fn parse(source: &'static str, available: impl Fn(&str) -> bool) -> Catalog {
    let mut catalog = Catalog { groups: Vec::new(), variants: HashMap::new() };
    let mut bases = HashMap::new();
    for line in source.lines() {
        if let Some(name) = line.strip_prefix("# group: ") {
            catalog.groups.push(EmojiGroup { name, items: Vec::new() });
            continue;
        }
        let Some((_, detail)) = line.split_once("; fully-qualified") else { continue };
        // "# <emoji> E<version> <name>"
        let mut parts = detail.trim_start_matches([' ', '#']).splitn(3, ' ');
        let (Some(emoji), Some(_), Some(name)) = (parts.next(), parts.next(), parts.next()) else { continue };
        let Some(group) = catalog.groups.last_mut() else { continue };
        if !available(emoji) {
            continue;
        }
        let key: String = emoji.chars().filter(|c| *c != '\u{FE0F}' && !SKIN_TONES.contains(c)).collect();
        let mut tones = emoji.chars().filter(|c| SKIN_TONES.contains(c));
        let Some(tone) = tones.next() else {
            group.items.push((emoji, name));
            bases.insert(key, emoji);
            continue;
        };
        // Couples also come in mixed tones, which the picker does not offer.
        if tones.all(|other| other == tone)
            && let Some(base) = bases.get(&key)
        {
            catalog.variants.entry(base).or_insert_with(Vec::new).push(emoji);
        }
    }
    catalog.groups.retain(|group| !group.items.is_empty());
    catalog.variants.retain(|_, variants| variants.len() == SKIN_TONES.len());
    catalog
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn catalogue_has_the_nine_groups_in_order() {
        let names: Vec<_> = emoji_catalog().iter().map(|group| group.name).collect();
        let expected = [
            "Smileys & Emotion", "People & Body", "Animals & Nature", "Food & Drink", "Travel & Places",
            "Activities", "Objects", "Symbols", "Flags",
        ];
        assert_eq!(names, expected);
        assert_eq!(emoji_catalog()[0].items[0], ("😀", "grinning face"));
        assert!(emoji_catalog()[8].items.contains(&("🇻🇳", "flag: Vietnam")));
        let count: usize = emoji_catalog().iter().map(|group| group.items.len()).sum();
        assert!((1700..2100).contains(&count), "{count}");
    }

    #[test]
    fn skin_tones_run_from_light_to_dark() {
        assert_eq!(skin_tone_variants("👍"), ["👍🏻", "👍🏼", "👍🏽", "👍🏾", "👍🏿"]);
        assert_eq!(skin_tone_variants("👩‍💻").len(), 5);
        assert!(skin_tone_variants("😀").is_empty());
        let toned = |emoji: &str| emoji.chars().any(|c| SKIN_TONES.contains(&c));
        assert!(!emoji_catalog().iter().flat_map(|group| &group.items).any(|(emoji, _)| toned(emoji)));
    }
}
