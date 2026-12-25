//! Search matching that ignores case and Vietnamese diacritics.
use unicode_normalization::UnicodeNormalization;
use unicode_normalization::char::is_combining_mark;

/// Lowercase text without diacritics: "Đặng Hữu" becomes "dang huu".
pub fn fold(text: &str) -> String {
    text.to_lowercase()
        .nfd()
        .filter(|c| !is_combining_mark(*c))
        .map(|c| if c == 'đ' { 'd' } else { c })
        .collect()
}

/// Whether every word of `query` occurs in `folded`, which must come from [`fold`].
pub fn matches(folded: &str, query: &str) -> bool {
    fold(query).split_whitespace().all(|word| folded.contains(word))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn ignores_case_and_vietnamese_marks() {
        let name = fold("Đặng Hữu Nghĩa");
        assert_eq!(name, "dang huu nghia");
        for query in ["", "dang", "ĐẶNG", "đặng", "nghia dang", "  huu  "] {
            assert!(matches(&name, query), "{query}");
        }
        assert!(!matches(&name, "dang x"));
    }

    #[test]
    fn composed_and_decomposed_text_agree() {
        assert_eq!(fold("Tie\u{302}\u{301}ng"), fold("Tiếng"));
    }
}
