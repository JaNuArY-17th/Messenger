//! Pure functions and small state machines behind the UI. No I/O happens here.

pub mod backoff;
pub mod cookies;
pub mod files;
pub mod grouping;
pub mod media_url;
pub mod mentions;
pub mod nicknames;
pub mod reactions;
pub mod reconciler;
pub mod shared_page;
pub mod threads;
pub mod typing;
pub mod workspace;

/// The conversation's quick emoji, or 👍 when it has none.
pub fn quick_emoji(value: Option<&str>) -> &str {
    value.map(str::trim).filter(|emoji| !emoji.is_empty()).unwrap_or("👍")
}

#[cfg(test)]
mod tests {
    #[test]
    fn quick_emoji_falls_back_to_thumbs_up() {
        use super::quick_emoji;
        assert_eq!(quick_emoji(None), "👍");
        assert_eq!(quick_emoji(Some("  ")), "👍");
        assert_eq!(quick_emoji(Some(" 🍄 ")), "🍄");
        assert_eq!(quick_emoji(Some("❤️")), "❤️");
    }
}
