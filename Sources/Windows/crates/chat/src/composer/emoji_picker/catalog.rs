//! The emoji catalogue as picker rows: skin tones folded into their base emoji, search, recents.
use std::collections::HashMap;
use std::sync::OnceLock;

use gpui_kit::SharedString;
use messenger_core::l10n::language;
use messenger_core::usecase::mentions::fold;
use messenger_ui::emoji_catalog;

pub(super) const COLUMNS: usize = 8;
const MAX_RECENT: usize = 24;
const RECENT: &str = "recent";

/// Unicode group, Vietnamese title, English title, icon.
const GROUPS: [(&str, &str, &str, &str); 9] = [
    ("Smileys & Emotion", "Mặt cười và cảm xúc", "Smileys & emotion", "😀"),
    ("People & Body", "Con người và cơ thể", "People & body", "👋"),
    ("Animals & Nature", "Động vật và thiên nhiên", "Animals & nature", "🐻"),
    ("Food & Drink", "Đồ ăn và thức uống", "Food & drink", "🍔"),
    ("Travel & Places", "Du lịch và địa điểm", "Travel & places", "🚗"),
    ("Activities", "Hoạt động", "Activities", "⚽"),
    ("Objects", "Đồ vật", "Objects", "💡"),
    ("Symbols", "Biểu tượng", "Symbols", "💯"),
    ("Flags", "Cờ", "Flags", "🏁"),
];

#[derive(Debug)]
pub(super) struct Entry {
    emoji: &'static str,
    name: &'static str,
    folded_name: String,
    /// Same emoji in the five skin tones, light to dark; empty when it has none.
    tones: Vec<&'static str>,
}

pub(super) struct Category {
    pub name: &'static str,
    titles: (&'static str, &'static str),
    pub icon: &'static str,
    entries: Vec<Entry>,
}

impl Category {
    pub fn title(&self) -> &'static str {
        language().pick(self.titles.0, self.titles.1)
    }
}

pub(super) struct Cell {
    pub emoji: SharedString,
    pub name: &'static str,
    pub tones: &'static [&'static str],
    base: &'static str,
}

impl Cell {
    fn new(entry: &'static Entry) -> Self {
        Self { emoji: entry.emoji.into(), name: entry.name, tones: &entry.tones, base: entry.emoji }
    }

    /// The default emoji followed by its skin tones.
    pub fn tone_options(&self) -> Vec<&'static str> {
        std::iter::once(self.base).chain(self.tones.iter().copied()).collect()
    }
}

pub(super) enum Row {
    Header { section: &'static str, title: &'static str },
    Cells { section: &'static str, cells: Vec<Cell> },
}

impl Row {
    pub fn is_header_of(&self, name: &str) -> bool {
        matches!(self, Self::Header { section, .. } if *section == name)
    }

    pub fn first(&self) -> Option<&Cell> {
        match self {
            Self::Header { .. } => None,
            Self::Cells { cells, .. } => cells.first(),
        }
    }
}

pub(super) fn categories() -> &'static [Category] {
    static CATEGORIES: OnceLock<Vec<Category>> = OnceLock::new();
    CATEGORIES.get_or_init(|| {
        GROUPS
            .iter()
            .map(|&(name, vi, en, icon)| {
                let items = emoji_catalog().iter().find(|group| group.name == name).map(|group| &*group.items);
                Category { name, titles: (vi, en), icon, entries: group_tones(items.unwrap_or_default()) }
            })
            .collect()
    })
}

/// Index of the Fitzpatrick modifier, 0 (light) to 4 (dark).
fn tone(c: char) -> Option<usize> {
    ('\u{1F3FB}'..='\u{1F3FF}').contains(&c).then(|| c as usize - 0x1F3FB)
}

/// Folds skin-tone variants into the emoji they belong to. Couples with two different tones are
/// left out: the panel offers one choice per tone.
fn group_tones(items: &[(&'static str, &'static str)]) -> Vec<Entry> {
    let mut entries = Vec::<Entry>::new();
    let mut by_key = HashMap::<String, usize>::new();
    for &(emoji, name) in items {
        let key = emoji.chars().filter(|&c| tone(c).is_none() && c != '\u{FE0F}').collect::<String>();
        let mut tones = emoji.chars().filter_map(tone);
        let Some(first) = tones.next() else {
            by_key.insert(key, entries.len());
            entries.push(Entry { emoji, name, folded_name: fold(name), tones: Vec::new() });
            continue;
        };
        // The catalogue lists tones from light to dark, so position equals tone.
        if tones.all(|other| other == first)
            && let Some(&ix) = by_key.get(&key)
            && entries[ix].tones.len() == first
        {
            entries[ix].tones.push(emoji);
        }
    }
    entries
}

/// Every emoji, including tone variants, with the entry it belongs to.
fn lookup(emoji: &str) -> Option<&'static Entry> {
    static INDEX: OnceLock<HashMap<&'static str, &'static Entry>> = OnceLock::new();
    INDEX
        .get_or_init(|| {
            let entries = categories().iter().flat_map(|category| &category.entries);
            entries.flat_map(|e| std::iter::once(e.emoji).chain(e.tones.iter().copied()).map(move |v| (v, e))).collect()
        })
        .get(emoji)
        .copied()
}

fn matches(entry: &Entry, query: &str) -> bool {
    entry.folded_name.contains(query) || entry.emoji.contains(query)
}

/// Picker rows for a search, or recents followed by every category when `query` is blank.
pub(super) fn rows(query: &str, recent: &[String]) -> Vec<Row> {
    let query = fold(query);
    let mut rows = Vec::new();
    if query.is_empty() {
        let cells = recent.iter().take(MAX_RECENT).filter_map(|emoji| {
            Some(Cell { emoji: emoji.clone().into(), ..Cell::new(lookup(emoji)?) })
        });
        push_section(&mut rows, RECENT, language().pick("Đã dùng gần đây", "Recently used"), cells.collect());
    }
    for category in categories() {
        let cells = category.entries.iter().filter(|entry| query.is_empty() || matches(entry, &query)).map(Cell::new);
        push_section(&mut rows, category.name, category.title(), cells.collect());
    }
    rows
}

fn push_section(rows: &mut Vec<Row>, section: &'static str, title: &'static str, cells: Vec<Cell>) {
    if cells.is_empty() {
        return;
    }
    rows.push(Row::Header { section, title });
    let mut cells = cells.into_iter().peekable();
    while cells.peek().is_some() {
        rows.push(Row::Cells { section, cells: cells.by_ref().take(COLUMNS).collect() });
    }
}

/// Moves `emoji` to the front of the recent list.
pub(super) fn remember(recent: &mut Vec<String>, emoji: &str) {
    recent.retain(|other| other != emoji);
    recent.insert(0, emoji.to_owned());
    recent.truncate(MAX_RECENT);
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn tones_fold_into_their_base() {
        let entries = group_tones(&[
            ("👋", "waving hand"),
            ("👋🏻", "waving hand: light skin tone"),
            ("👋🏼", "waving hand: medium-light skin tone"),
            ("✌️", "victory hand"),
            ("✌🏻", "victory hand: light skin tone"),
            ("🧑‍🤝‍🧑", "people holding hands"),
            ("🧑🏻‍🤝‍🧑🏻", "people holding hands: light skin tone"),
            ("🧑🏻‍🤝‍🧑🏼", "people holding hands: light skin tone, medium-light skin tone"),
            ("🐻", "bear"),
        ]);
        let folded: Vec<_> = entries.iter().map(|e| (e.emoji, e.tones.clone())).collect();
        assert_eq!(folded, [
            ("👋", vec!["👋🏻", "👋🏼"]),
            ("✌️", vec!["✌🏻"]),
            ("🧑‍🤝‍🧑", vec!["🧑🏻‍🤝‍🧑🏻"]),
            ("🐻", vec![]),
        ]);
    }

    #[test]
    fn search_ignores_case_and_marks() {
        let entries = group_tones(&[("🎅", "Santa Claus"), ("🪅", "piñata")]);
        let found = |query: &str| {
            entries.iter().filter(|e| matches(e, &fold(query))).map(|e| e.emoji).collect::<Vec<_>>()
        };
        assert_eq!(found("PINATA"), ["🪅"]);
        assert_eq!(found("claus"), ["🎅"]);
        assert_eq!(found("🎅"), ["🎅"]);
        assert!(found("zebra").is_empty());
    }

    #[test]
    fn recents_are_newest_first_unique_and_capped() {
        let mut recent = Vec::new();
        for emoji in ["a", "b", "c", "a"] {
            remember(&mut recent, emoji);
        }
        assert_eq!(recent, ["a", "c", "b"]);
        (0..30).for_each(|i| remember(&mut recent, &i.to_string()));
        assert_eq!((recent.len(), recent[0].as_str()), (24, "29"));
    }

    #[test]
    fn rows_are_split_per_section() {
        let cells = |count| (0..count).map(|_| Cell { emoji: "a".into(), name: "a", tones: &[], base: "a" }).collect();
        let mut rows = Vec::new();
        push_section(&mut rows, "one", "One", cells(9));
        push_section(&mut rows, "none", "None", cells(0));
        let shape: Vec<_> = rows
            .iter()
            .map(|row| match row {
                Row::Header { .. } => 0,
                Row::Cells { cells, .. } => cells.len(),
            })
            .collect();
        assert_eq!(shape, [0, 8, 1]);
        assert!(rows[0].is_header_of("one"));
    }
}
