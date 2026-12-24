//! Merges backend pages with the loaded messages and local sends. All lists are oldest first.
//!
//! Local sends use id prefixes: `opt_` while pending, then `failed_` or `uncertain_` in front of
//! the old id. Text sends start with `opt_text_` and are settled by [`confirm_text`], never by
//! comparing text; other sends are matched to their echo by text for 12 seconds.

use std::collections::{HashMap, HashSet};
use std::time::{Duration, SystemTime};

use jiff::tz::TimeZone;

use crate::dates::{SECTION_GAP_MS, is_same_day_in};
use crate::model::{Message, MessageId};

/// How long a local send can be matched to its echo by text.
const ECHO_WINDOW: Duration = Duration::from_secs(12);
/// Only this many of the newest messages can be echoes.
const ECHO_ROWS: usize = 10;

fn normalize_text(text: &str) -> String {
    text.split_whitespace().collect::<Vec<_>>().join(" ")
}

/// Puts an older page before the loaded messages. On overlap the page wins.
pub fn prepend_older_page(older: Vec<Message>, existing: &[Message]) -> Vec<Message> {
    let mut merged = older;
    let ids: HashSet<MessageId> = merged.iter().map(|message| message.id.clone()).collect();
    merged.extend(existing.iter().filter(|message| !ids.contains(&message.id)).cloned());
    merged
}

/// [`prepend_older_page`] that also removes the time divider at the seam when both sides are
/// less than 20 minutes apart on the same day.
pub fn prepend_with_section_seam(older: Vec<Message>, existing: &[Message]) -> Vec<Message> {
    prepend_with_section_seam_in(older, existing, &TimeZone::system())
}

fn prepend_with_section_seam_in(older: Vec<Message>, existing: &[Message], zone: &TimeZone) -> Vec<Message> {
    let seam = older.len();
    let mut merged = prepend_older_page(older, existing);
    if seam > 0
        && let Some(before) = merged[seam - 1].timestamp_ms.filter(|ms| *ms > 0)
        && let Some(first) = merged.get_mut(seam)
        && let Some(after) = first.timestamp_ms.filter(|ms| *ms > 0)
        && (0..SECTION_GAP_MS).contains(&(after - before))
        && is_same_day_in(before, after, zone)
    {
        first.section_timestamp = None;
    }
    merged
}

/// Merges the newest page: older loaded messages stay, and local sends are reconciled.
pub fn merge_latest_page(fetched: Vec<Message>, existing: &[Message]) -> Vec<Message> {
    if existing.is_empty() {
        return fetched;
    }
    let ids: HashSet<&str> = fetched.iter().map(|message| message.id.as_str()).collect();
    let oldest_fetched = fetched.first().and_then(|message| message.timestamp_ms).unwrap_or(i64::MAX);
    let first_shared = existing.iter().position(|message| ids.contains(message.id.as_str()));
    let keeps = |index: usize, message: &Message| {
        let is_local =
            message.is_optimistic || message.id.starts_with("failed_") || message.id.starts_with("uncertain_");
        !is_local
            && !ids.contains(message.id.as_str())
            && match message.timestamp_ms {
                Some(ms) => ms <= oldest_fetched,
                None => first_shared.is_some_and(|shared| index < shared),
            }
    };
    let mut merged: Vec<Message> = if fetched.is_empty() {
        Vec::new()
    } else {
        existing.iter().enumerate().filter(|(index, message)| keeps(*index, message)).map(|(_, m)| m.clone()).collect()
    };
    merged.extend(fetched);
    reconcile_messages(existing, merged)
}

/// Combines `incoming`, the complete new window, with the local sends in `existing`.
pub fn reconcile_messages(existing: &[Message], incoming: Vec<Message>) -> Vec<Message> {
    reconcile_messages_at(existing, incoming, SystemTime::now())
}

pub(crate) fn reconcile_messages_at(
    existing: &[Message],
    incoming: Vec<Message>,
    now: SystemTime,
) -> Vec<Message> {
    let is_recent = |created: SystemTime| now.duration_since(created).is_ok_and(|age| age <= ECHO_WINDOW)
        || created > now;
    let is_tracked = |message: &&Message| {
        ["opt_text_", "failed_opt_text_", "uncertain_opt_text_"].iter().any(|prefix| message.id.starts_with(prefix))
    };
    let pending: Vec<&Message> = existing
        .iter()
        .filter(|m| m.is_optimistic && !m.id.starts_with("opt_text_") && m.optimistic_created_at.is_none_or(is_recent))
        .collect();

    // How many outgoing messages with the same text may exist, and when the last was sent.
    #[derive(Default)]
    struct Sends {
        confirmed: usize,
        pending: usize,
        pending_baseline: Option<usize>,
        latest: Option<SystemTime>,
    }
    impl Sends {
        fn expected(&self) -> usize {
            let pending = self.pending_baseline.unwrap_or(0) + self.pending;
            if self.pending > 0 { self.confirmed.max(pending) } else { self.confirmed }
        }
    }
    let mut sends: HashMap<String, Sends> = HashMap::new();
    for message in &pending {
        let entry = sends.entry(normalize_text(&message.text)).or_default();
        entry.pending += 1;
        entry.latest = entry.latest.max(message.optimistic_created_at);
        entry.pending_baseline = match (entry.pending_baseline, message.optimistic_baseline_count) {
            (Some(a), Some(b)) => Some(a.min(b)),
            (a, b) => a.or(b),
        };
    }
    for message in existing.iter().filter(|m| !m.is_optimistic) {
        if let (Some(baseline), Some(created)) = (message.optimistic_baseline_count, message.optimistic_created_at)
            && is_recent(created)
        {
            let entry = sends.entry(normalize_text(&message.text)).or_default();
            entry.confirmed = entry.confirmed.max(baseline + 1);
            entry.latest = entry.latest.max(Some(created));
        }
    }

    // One send can arrive more than once while sync sources converge, so cap the echoes.
    // Identical older messages are left alone.
    let recent_start = incoming.len().saturating_sub(ECHO_ROWS);
    let mut accepted: HashMap<String, usize> = HashMap::new();
    let mut result: Vec<Message> = Vec::with_capacity(incoming.len() + pending.len());
    let mut last_echo: HashMap<String, usize> = HashMap::new();
    for (index, mut message) in incoming.into_iter().enumerate() {
        if message.is_outgoing {
            let key = normalize_text(&message.text);
            if let Some(send) = sends.get(&key) {
                message.optimistic_created_at = None;
                message.optimistic_baseline_count = None;
                if index >= recent_start {
                    let count = accepted.entry(key.clone()).or_default();
                    if *count >= send.expected() {
                        continue;
                    }
                    *count += 1;
                    last_echo.insert(key, result.len());
                }
            }
        }
        result.push(message);
    }
    // The newest echo remembers the send, so the cap survives the next refresh.
    for (key, index) in &last_echo {
        let send = &sends[key];
        result[*index].optimistic_created_at = Some(send.latest.unwrap_or(now));
        result[*index].optimistic_baseline_count = Some(send.expected().saturating_sub(1));
    }

    // A pending send disappears once there is one more echo than before it was sent.
    let mut echoes: HashMap<String, usize> = HashMap::new();
    for message in result.iter().rev().take(ECHO_ROWS).filter(|m| m.is_outgoing) {
        *echoes.entry(normalize_text(&message.text)).or_default() += 1;
    }
    let mut consumed: HashMap<String, usize> = HashMap::new();
    for message in pending {
        let key = normalize_text(&message.text);
        let used = consumed.get(&key).copied().unwrap_or(0);
        let required = message.optimistic_baseline_count.unwrap_or(0).max(used) + 1;
        if echoes.get(&key).copied().unwrap_or(0) >= required {
            consumed.insert(key, required);
        } else {
            result.push(message.clone());
        }
    }
    result.extend(existing.iter().filter(is_tracked).cloned());
    result
}

/// Replaces a pending or uncertain text send with its confirmed message, or drops it when the
/// confirmed message is already listed.
pub fn confirm_text(messages: &[Message], optimistic_id: &str, server_id: &str) -> Vec<Message> {
    let already_synced = messages.iter().any(|message| message.id == server_id);
    messages
        .iter()
        .filter_map(|message| {
            if message.id != optimistic_id && message.id.strip_prefix("uncertain_") != Some(optimistic_id) {
                return Some(message.clone());
            }
            (!already_synced).then(|| Message {
                id: server_id.to_owned(),
                delivery_status: Some("sent".to_owned()),
                is_outgoing: true,
                is_optimistic: false,
                optimistic_created_at: None,
                optimistic_baseline_count: None,
                ..message.clone()
            })
        })
        .collect()
}

/// Marks a pending send as failed. Returns whether it was found.
pub fn mark_failed(messages: &mut [Message], id: &str) -> bool {
    settle(messages, id, "failed_", "Failed")
}

/// Marks a pending send as uncertain. Returns whether it was found.
pub fn mark_uncertain(messages: &mut [Message], id: &str) -> bool {
    settle(messages, id, "uncertain_", "Result unknown — check chat before retrying")
}

fn settle(messages: &mut [Message], id: &str, prefix: &str, status: &str) -> bool {
    let Some(message) = messages.iter_mut().find(|m| m.is_optimistic && m.id == id) else { return false };
    message.id.insert_str(0, prefix);
    message.delivery_status = Some(status.to_owned());
    message.is_optimistic = false;
    message.optimistic_created_at = None;
    message.optimistic_baseline_count = None;
    true
}

/// Merges a window that shares messages with the loaded ones: shared rows are refreshed and each
/// new run is placed next to its shared neighbor. Without a shared message the order cannot be
/// known, so the loaded messages are kept.
pub fn merge_message_window(existing: &[Message], incoming: &[Message]) -> Vec<Message> {
    let mut seen = HashSet::new();
    let confirmed: Vec<&Message> = existing.iter().filter(|m| !m.is_optimistic).collect();
    if confirmed.is_empty() {
        return incoming.iter().filter(|m| seen.insert(m.id.as_str())).cloned().collect();
    }
    let known: HashSet<&str> = confirmed.iter().map(|m| m.id.as_str()).collect();
    let updates: HashMap<&str, &Message> = incoming.iter().map(|m| (m.id.as_str(), m)).collect();
    let mut before: HashMap<&str, Vec<&Message>> = HashMap::new();
    let mut run: Vec<&Message> = Vec::new();
    let mut last_shared = None;
    for message in incoming.iter().filter(|m| seen.insert(m.id.as_str())) {
        if known.contains(message.id.as_str()) {
            before.insert(&message.id, std::mem::take(&mut run));
            last_shared = Some(message.id.as_str());
        } else {
            run.push(message);
        }
    }
    let mut merged = Vec::with_capacity(existing.len() + incoming.len());
    for message in confirmed {
        let id = message.id.as_str();
        merged.extend(before.remove(id).unwrap_or_default().into_iter().cloned());
        merged.push((*updates.get(id).unwrap_or(&message)).clone());
        if last_shared == Some(id) {
            merged.extend(std::mem::take(&mut run).into_iter().cloned());
        }
    }
    merged
}

/// [`merge_message_window`] for an older-history request. `None` unless `oldest_id` is in both
/// windows and `incoming` has messages before it.
pub fn merge_older_message_window(
    existing: &[Message],
    incoming: &[Message],
    oldest_id: &str,
) -> Option<Vec<Message>> {
    existing.iter().find(|m| m.id == oldest_id)?;
    incoming.iter().position(|m| m.id == oldest_id).filter(|index| *index > 0)?;
    Some(merge_message_window(existing, incoming))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn message(id: &str, text: &str) -> Message {
        Message { id: id.into(), sender_name: "A".into(), text: text.into(), ..Default::default() }
    }

    fn sent(id: &str, text: &str) -> Message {
        Message { is_outgoing: true, ..message(id, text) }
    }

    fn pending(id: &str, text: &str, age_seconds: u64, baseline: usize) -> Message {
        Message {
            is_optimistic: true,
            optimistic_created_at: Some(SystemTime::now() - Duration::from_secs(age_seconds)),
            optimistic_baseline_count: Some(baseline),
            ..sent(id, text)
        }
    }

    fn at(id: &str, ms: i64) -> Message {
        Message { timestamp_ms: Some(ms), ..message(id, id) }
    }

    fn ids(messages: &[Message]) -> Vec<&str> {
        messages.iter().map(|message| message.id.as_str()).collect()
    }

    #[test]
    fn older_page_wins_on_overlap() {
        let existing = [message("b", "stale b"), message("c", "new c")];
        let merged = prepend_older_page(vec![message("a", "old a"), message("b", "new b")], &existing);
        assert_eq!(ids(&merged), ["a", "b", "c"]);
        assert_eq!(merged[1].text, "new b");
        assert_eq!(prepend_older_page(vec![], &existing), existing);
    }

    #[test]
    fn seam_drops_a_redundant_divider() {
        let first = |ms| Message { section_timestamp: Some("10:00".into()), ..at("b", ms) };
        let minute = 60_000;
        // 1970-01-02 12:00 UTC, and one minute before midnight.
        let (noon, midnight) = (36 * 60 * minute, 48 * 60 * minute);
        let divider = |before, after| {
            prepend_with_section_seam_in(vec![at("a", before)], &[first(after)], &TimeZone::UTC)[1]
                .section_timestamp
                .is_some()
        };
        assert!(!divider(noon, noon + 19 * minute));
        assert!(divider(noon, noon + 20 * minute));
        assert!(divider(midnight - minute, midnight));
        assert!(divider(noon, noon - minute));
        assert!(divider(0, minute));
        let alone = prepend_with_section_seam(vec![], &[first(noon)]);
        assert!(alone[0].section_timestamp.is_some());
    }

    #[test]
    fn latest_page_keeps_older_history_and_pending_sends() {
        let optimistic = Message { is_optimistic: true, is_outgoing: true, ..at("opt_123", 4000) };
        let existing = [at("m1", 1000), at("m2", 2000), at("m3", 3000), optimistic];
        let merged = merge_latest_page(vec![at("m2", 2000), at("m3", 3000), at("m4", 3500)], &existing);
        assert_eq!(ids(&merged), ["m1", "m2", "m3", "m4", "opt_123"]);
        // A loaded message newer than the page start that the page omits was removed remotely.
        let merged = merge_latest_page(vec![at("m1", 1000), at("m3", 3000)], &[at("m1", 1000), at("m2", 2000)]);
        assert_eq!(ids(&merged), ["m1", "m3"]);
        let undated = [message("x", ""), at("m1", 1000), message("y", "")];
        assert_eq!(ids(&merge_latest_page(vec![at("m1", 1000)], &undated)), ["x", "m1"]);
    }

    #[test]
    fn repeated_text_settles_by_request_id() {
        let existing = [pending("opt_text_a", "hello", 20, 0), pending("opt_text_b", "hello", 20, 0)];
        let page = merge_latest_page(vec![sent("server_b", "hello")], &existing);
        let first = confirm_text(&page, "opt_text_b", "server_b");
        assert_eq!(ids(&first), ["server_b", "opt_text_a"]);
        let second = confirm_text(&first, "opt_text_a", "server_a");
        assert_eq!(ids(&second), ["server_b", "server_a"]);
        assert_eq!(second[1].delivery_status.as_deref(), Some("sent"));
        assert!(!second.iter().any(|m| m.is_optimistic));
    }

    #[test]
    fn uncertain_send_survives_reload_and_late_confirmation() {
        let unknown = sent("uncertain_opt_text_a", "x");
        let page = merge_latest_page(vec![], std::slice::from_ref(&unknown));
        assert_eq!(page, [unknown]);
        assert_eq!(ids(&confirm_text(&page, "opt_text_a", "ack")), ["ack"]);
    }

    #[test]
    fn echo_replaces_pending_send_and_duplicates_are_capped() {
        let existing = [sent("old", "hi"), pending("opt_1", "hi", 1, 1)];
        // The echo has not arrived yet.
        assert_eq!(ids(&reconcile_messages(&existing, vec![sent("old", "hi")])), ["old", "opt_1"]);
        // It arrives twice with different whitespace; only one copy is accepted.
        let echoed =
            reconcile_messages(&existing, vec![sent("old", "hi"), sent("s1", " hi "), sent("s2", "hi")]);
        assert_eq!(ids(&echoed), ["old", "s1"]);
        assert_eq!(echoed[1].optimistic_baseline_count, Some(1));
        assert_eq!(echoed[0].optimistic_baseline_count, None);
        // The cap still applies on the next refresh, then expires.
        let page = || vec![sent("old", "hi"), sent("s1", "hi"), sent("s2", "hi")];
        assert_eq!(ids(&reconcile_messages(&echoed, page())), ["old", "s1"]);
        let later = SystemTime::now() + Duration::from_secs(30);
        assert_eq!(ids(&reconcile_messages_at(&echoed, page(), later)), ["old", "s1", "s2"]);
    }

    #[test]
    fn stale_pending_send_is_dropped() {
        assert!(reconcile_messages(&[pending("opt_1", "hi", 20, 0)], vec![]).is_empty());
        let without_time = Message { optimistic_created_at: None, ..pending("opt_1", "hi", 0, 0) };
        assert_eq!(ids(&reconcile_messages(&[without_time], vec![])), ["opt_1"]);
    }

    #[test]
    fn unsettled_sends_are_relabeled() {
        let mut messages = [pending("opt_text_a", "x", 0, 0), pending("opt_text_b", "y", 0, 0), sent("s", "z")];
        assert!(mark_failed(&mut messages, "opt_text_a"));
        assert!(mark_uncertain(&mut messages, "opt_text_b"));
        assert!(!mark_failed(&mut messages, "s"));
        assert_eq!(ids(&messages), ["failed_opt_text_a", "uncertain_opt_text_b", "s"]);
        assert!(!messages[0].is_optimistic);
        assert_eq!(messages[0].delivery_status.as_deref(), Some("Failed"));
    }

    #[test]
    fn windows_merge_around_shared_messages() {
        let texts = |messages: &[Message]| messages.iter().map(|m| format!("{}{}", m.id, m.text)).collect::<Vec<_>>();
        let existing = [message("b", "1"), message("d", "1"), pending("opt", "", 0, 0)];
        let incoming = ["a", "b", "c", "d", "e", "e"].map(|id| message(id, "2"));
        assert_eq!(texts(&merge_message_window(&existing, &incoming)), ["a2", "b2", "c2", "d2", "e2"]);
        assert_eq!(ids(&merge_message_window(&existing, &[message("z", "")])), ["b", "d"]);
        assert_eq!(ids(&merge_message_window(&[], &incoming)), ["a", "b", "c", "d", "e"]);
        assert!(merge_older_message_window(&existing, &incoming, "b").is_some());
        assert!(merge_older_message_window(&existing, &incoming[1..], "b").is_none());
        assert!(merge_older_message_window(&existing, &incoming, "c").is_none());
    }
}
