//! `@` mentions: suggestions, tracking while editing, and UTF-16 offsets.

use std::cmp::Reverse;
use std::collections::HashSet;
use std::ops::Range;

use unicode_normalization::{UnicodeNormalization, char::is_combining_mark};

use crate::l10n::Language;
use crate::model::{MentionKind, MessageMention, ThreadParticipant, UserId};

// ---------------------------------------------------------------------------------------------
// UTF-16 offsets

/// Length of `text` in UTF-16 code units.
pub fn utf16_len(text: &str) -> usize {
    text.chars().map(char::len_utf16).sum()
}

/// UTF-16 offset of a byte offset. `None` if `byte` is not on a character boundary.
pub fn byte_to_utf16(text: &str, byte: usize) -> Option<usize> {
    text.get(..byte).map(utf16_len)
}

/// Byte offset of a UTF-16 offset. `None` past the end or inside a surrogate pair.
pub fn utf16_to_byte(text: &str, utf16: usize) -> Option<usize> {
    let mut units = 0;
    for (byte, character) in text.char_indices() {
        if units >= utf16 {
            return (units == utf16).then_some(byte);
        }
        units += character.len_utf16();
    }
    (units == utf16).then_some(text.len())
}

/// Byte range of a mention, for slicing the message text. `None` if it does not fit the text.
pub fn mention_byte_range(text: &str, mention: &MessageMention) -> Option<Range<usize>> {
    let start = usize::try_from(mention.offset).ok()?;
    let length = usize::try_from(mention.length).ok().filter(|length| *length > 0)?;
    Some(utf16_to_byte(text, start)?..utf16_to_byte(text, start.checked_add(length)?)?)
}

// ---------------------------------------------------------------------------------------------
// Mentions in the composer

/// A mention token in the draft.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ComposerMention {
    pub user_id: UserId,
    pub kind: MentionKind,
    /// Text of the token, including the `@`.
    pub inserted_text: String,
    pub utf16_range: Range<usize>,
}

impl ComposerMention {
    /// The form sent to the backend.
    pub fn payload(&self) -> MessageMention {
        MessageMention {
            user_id: self.user_id.clone(),
            offset: self.utf16_range.start as i64,
            length: self.utf16_range.len() as i64,
            kind: self.kind,
        }
    }
}

/// Updates mentions after `edited` (UTF-16, in the old text) was replaced by
/// `replacement_len` UTF-16 units. Later mentions shift; mentions the edit touches are dropped.
pub fn adjusted_mentions(
    mentions: &[ComposerMention],
    edited: Range<usize>,
    replacement_len: usize,
) -> Vec<ComposerMention> {
    let mut updated = Vec::with_capacity(mentions.len());
    for mention in mentions {
        let mut mention = mention.clone();
        if edited.end <= mention.utf16_range.start {
            let shift = |offset: usize| offset - edited.len() + replacement_len;
            mention.utf16_range = shift(mention.utf16_range.start)..shift(mention.utf16_range.end);
            updated.push(mention);
        } else if edited.start >= mention.utf16_range.end {
            updated.push(mention);
        }
    }
    updated
}

// ---------------------------------------------------------------------------------------------
// Suggestions

/// A row in the mention list.
#[derive(Clone, Debug, PartialEq)]
pub enum MentionCandidate {
    Participant { participant: ThreadParticipant, insert_name: String, score: u32 },
    Everyone { title: String, subtitle: String, score: u32 },
}

impl MentionCandidate {
    /// Stable row id.
    pub fn id(&self) -> String {
        match self {
            Self::Participant { participant, .. } => format!("p:{}", participant.contact_id),
            Self::Everyone { .. } => "everyone".to_owned(),
        }
    }

    pub fn user_id(&self) -> &str {
        match self {
            Self::Participant { participant, .. } => &participant.contact_id,
            Self::Everyone { .. } => "-1",
        }
    }

    pub fn kind(&self) -> MentionKind {
        match self {
            Self::Participant { .. } => MentionKind::Person,
            Self::Everyone { .. } => MentionKind::Everyone,
        }
    }

    pub fn primary_title(&self) -> &str {
        match self {
            Self::Participant { participant, .. } if participant.name.is_empty() => participant.display_name(),
            Self::Participant { participant, .. } => &participant.name,
            Self::Everyone { title, .. } => title,
        }
    }

    pub fn secondary_subtitle(&self) -> Option<&str> {
        match self {
            Self::Participant { participant, .. } => {
                Some(participant.nickname.as_str()).filter(|nick| !nick.is_empty() && *nick != self.primary_title())
            }
            Self::Everyone { subtitle, .. } => Some(subtitle),
        }
    }

    /// Text to insert after the `@`.
    pub fn insert_display_name(&self) -> &str {
        match self {
            Self::Participant { insert_name, .. } => insert_name,
            Self::Everyone { title, .. } => title,
        }
    }

    pub fn score(&self) -> u32 {
        match self {
            Self::Participant { score, .. } | Self::Everyone { score, .. } => *score,
        }
    }
}

/// Lowercases and removes diacritics, including `đ`, so `duc` finds `Đức`.
pub fn fold(text: &str) -> String {
    let folded: String = text
        .nfd()
        .filter(|c| !is_combining_mark(*c))
        .flat_map(char::to_lowercase)
        .map(|c| if c == 'đ' { 'd' } else { c })
        .collect();
    folded.trim().to_owned()
}

/// 0 is no match. An exact match beats a prefix, a word prefix and a substring, in that order.
fn match_score(target: &str, folded_query: &str) -> u32 {
    let target = fold(target);
    if target.is_empty() {
        0
    } else if folded_query.is_empty() {
        10
    } else if target == folded_query {
        100
    } else if target.starts_with(folded_query) {
        80
    } else if target.split_whitespace().any(|word| word.starts_with(folded_query)) {
        60
    } else if target.contains(folded_query) {
        30
    } else {
        0
    }
}

/// People, and everyone in groups, that match the text after `@`. The real name is inserted
/// unless the query matches the nickname better.
pub fn mention_candidates(
    participants: &[ThreadParticipant],
    is_group: bool,
    query: &str,
    language: Language,
) -> Vec<MentionCandidate> {
    let query = fold(query);
    let mut seen = HashSet::new();
    let mut candidates = Vec::new();
    for participant in participants.iter().filter(|p| !p.is_self) {
        if !seen.insert(participant.contact_id.as_str()) {
            continue;
        }
        let (name, nickname) = (participant.name.trim(), participant.nickname.trim());
        let (name_score, nickname_score) = (match_score(name, &query), match_score(nickname, &query));
        let score = if query.is_empty() { 10 } else { name_score.max(nickname_score) };
        if score == 0 {
            continue;
        }
        let insert_name = match (name.is_empty(), nickname.is_empty()) {
            (true, true) => &participant.contact_id,
            (true, false) => nickname,
            (false, false) if nickname_score > name_score => nickname,
            (false, _) => name,
        };
        candidates.push(MentionCandidate::Participant {
            participant: participant.clone(),
            insert_name: insert_name.to_owned(),
            score,
        });
    }
    candidates.sort_by_cached_key(|c| (Reverse(c.score()), fold(c.primary_title()), c.primary_title().to_owned()));

    if is_group {
        let title = language.pick("mọi người", "everyone");
        let score = ["mọi người", "everyone", "all"].iter().map(|name| match_score(name, &query)).max();
        let score = if query.is_empty() { Some(5) } else { score.filter(|score| *score > 0) };
        if let Some(score) = score {
            let subtitle = language.pick("Nhắc đến mọi người trong cuộc trò chuyện này", "Mention everyone in this chat");
            candidates.push(MentionCandidate::Everyone { title: title.into(), subtitle: subtitle.into(), score });
        }
    }
    candidates
}

#[cfg(test)]
mod tests {
    use super::*;

    fn participants() -> Vec<ThreadParticipant> {
        let person = |id: &str, name: &str, nickname: &str, is_self| ThreadParticipant {
            contact_id: id.into(),
            name: name.into(),
            nickname: nickname.into(),
            is_self,
            ..Default::default()
        };
        vec![
            person("1", "Hùng Nguyễn", "Mới xem Mordekaiser trên tiktok", false),
            person("2", "Nguyễn Hoàng Linh", "Tồ", false),
            person("3", "Self User", "Me", true),
        ]
    }

    fn names(query: &str) -> Vec<String> {
        mention_candidates(&participants(), false, query, Language::Vi)
            .iter()
            .map(|c| c.insert_display_name().to_owned())
            .collect()
    }

    #[test]
    fn real_name_by_default() {
        assert_eq!(names(""), ["Hùng Nguyễn", "Nguyễn Hoàng Linh"]);
        assert_eq!(names("Hùng"), ["Hùng Nguyễn"]);
        assert_eq!(names("nguyen"), ["Nguyễn Hoàng Linh", "Hùng Nguyễn"]);
        assert!(names("self").is_empty());
    }

    #[test]
    fn nickname_when_it_matches_better() {
        assert_eq!(names("Mới"), ["Mới xem Mordekaiser trên tiktok"]);
        assert_eq!(names("to")[0], "Tồ");
    }

    #[test]
    fn everyone_only_in_groups() {
        let has_everyone = |is_group, query| {
            mention_candidates(&participants(), is_group, query, Language::En)
                .iter()
                .any(|c| c.kind() == MentionKind::Everyone && c.user_id() == "-1")
        };
        assert!(!has_everyone(false, "moi"));
        assert!(has_everyone(true, "moi") && has_everyone(true, "") && has_everyone(true, "ALL"));
        assert!(!has_everyone(true, "zzz"));
    }

    #[test]
    fn folding_removes_vietnamese_marks() {
        assert_eq!(fold(" Đặng Thị Ước "), "dang thi uoc");
    }

    #[test]
    fn edits_shift_or_drop_mentions() {
        let mention = |id: &str, text: &str, utf16_range| ComposerMention {
            user_id: id.into(),
            kind: MentionKind::Person,
            inserted_text: text.into(),
            utf16_range,
        };
        let mentions = [mention("1", "@Hùng Nguyễn", 0..12), mention("2", "@Tồ", 13..16)];
        let ranges = |edited, len| {
            adjusted_mentions(&mentions, edited, len).into_iter().map(|m| (m.user_id, m.utf16_range)).collect::<Vec<_>>()
        };
        assert_eq!(ranges(0..0, 3), [("1".into(), 3..15), ("2".into(), 16..19)]);
        assert_eq!(ranges(5..6, 0), [("2".into(), 12..15)]);
        assert_eq!(ranges(12..13, 0), [("1".into(), 0..12), ("2".into(), 12..15)]);
        assert_eq!(ranges(16..16, 5), [("1".into(), 0..12), ("2".into(), 13..16)]);
        assert_eq!(ranges(0..16, 0), []);
        assert_eq!((mentions[1].payload().offset, mentions[1].payload().length), (13, 3));
    }

    #[test]
    fn utf16_and_byte_offsets() {
        let text = "👍 @Tồ!";
        assert_eq!(utf16_len(text), 7);
        assert_eq!(byte_to_utf16(text, 5), Some(3));
        assert_eq!(byte_to_utf16(text, 1), None);
        assert_eq!(utf16_to_byte(text, 3), Some(5));
        assert_eq!(utf16_to_byte(text, 1), None);
        assert_eq!(utf16_to_byte(text, 7), Some(text.len()));
        assert_eq!(utf16_to_byte(text, 8), None);

        let range = |offset, length| {
            mention_byte_range(text, &MessageMention { offset, length, ..Default::default() }).map(|r| &text[r])
        };
        assert_eq!(range(3, 3), Some("@Tồ"));
        for (offset, length) in [(-1, 2), (3, 0), (3, 40), (1, 2), (i64::MAX, i64::MAX)] {
            assert_eq!(range(offset, length), None);
        }
    }
}
