//! Reaction badges and taps.

use std::cmp::Reverse;

use crate::model::{Message, MessageReaction};

/// Drops the emoji variation selector, which providers add inconsistently.
pub fn normalize_emoji(emoji: &str) -> String {
    emoji.replace('\u{FE0F}', "")
}

/// What the badge under a bubble shows.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct ReactionSummary {
    /// Up to three different emoji, most used first.
    pub displayed_emojis: Vec<String>,
    pub total_count: i64,
}

impl ReactionSummary {
    pub fn new(reactions: &[MessageReaction]) -> Self {
        let mut sorted: Vec<_> = reactions.iter().collect();
        sorted.sort_by_key(|reaction| Reverse(reaction.count));
        let mut displayed: Vec<String> = Vec::new();
        for reaction in sorted {
            let normalized = normalize_emoji(&reaction.emoji);
            if displayed.len() < 3 && !displayed.iter().any(|emoji| normalize_emoji(emoji) == normalized) {
                displayed.push(reaction.emoji.clone());
            }
        }
        Self { displayed_emojis: displayed, total_count: reactions.iter().map(|r| r.count.max(1)).sum() }
    }
}

/// Whether `self_id` already reacted with `emoji`. Unknown ownership counts as no.
pub fn has_own_reaction(message: &Message, emoji: &str, self_id: Option<&str>) -> bool {
    let target = normalize_emoji(emoji);
    self_id.filter(|id| !id.is_empty()).is_some_and(|id| {
        message.reactions.iter().any(|r| normalize_emoji(&r.emoji) == target && r.actor_ids.iter().any(|a| a == id))
    })
}

/// Emoji to send to Messenger for a tap: empty removes the user's own reaction.
pub fn reaction_to_send<'a>(tapped: &'a str, message: &Message, self_id: Option<&str>) -> &'a str {
    if has_own_reaction(message, tapped, self_id) { "" } else { tapped }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn reaction(emoji: &str, count: i64, actors: &[&str]) -> MessageReaction {
        MessageReaction { emoji: emoji.into(), count, actor_ids: actors.iter().map(|a| a.to_string()).collect() }
    }

    fn tap(tapped: &'static str, stored: &str, actors: &[&str], self_id: Option<&str>) -> &'static str {
        let message = Message { reactions: vec![reaction(stored, 1, actors)], ..Default::default() };
        reaction_to_send(tapped, &message, self_id)
    }

    #[test]
    fn tapping_own_reaction_removes_it() {
        assert_eq!(tap("🔥", "🔥", &["100"], Some("100")), "");
        assert_eq!(tap("👍", "👍", &["100", "200"], Some("100")), "");
    }

    #[test]
    fn anything_else_sends_the_emoji() {
        assert_eq!(tap("🔥", "🔥", &["200"], Some("100")), "🔥");
        assert_eq!(tap("❤", "🔥", &["100"], Some("100")), "❤");
        assert_eq!(tap("🔥", "🔥", &[], Some("100")), "🔥");
        assert_eq!(tap("🔥", "🔥", &["100"], None), "🔥");
        assert_eq!(tap("🔥", "🔥", &["", "100"], Some("")), "🔥");
    }

    #[test]
    fn variation_selector_is_ignored() {
        assert_eq!(tap("❤", "❤\u{FE0F}", &["100"], Some("100")), "");
        assert_eq!(tap("❤\u{FE0F}", "❤", &["100"], Some("100")), "");
    }

    #[test]
    fn summary_shows_three_distinct_emoji_by_count() {
        let summary = ReactionSummary::new(&[
            reaction("😮", 1, &[]),
            reaction("❤\u{FE0F}", 5, &[]),
            reaction("❤", 2, &[]),
            reaction("👍", 0, &[]),
            reaction("😂", 1, &[]),
        ]);
        assert_eq!(summary.displayed_emojis, ["❤\u{FE0F}", "😮", "😂"]);
        assert_eq!(summary.total_count, 10);
    }
}
