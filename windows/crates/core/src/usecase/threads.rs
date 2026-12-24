//! Merges inbox pages. Map backend rows to [`Conversation`] first, for example with
//! [`crate::api::messenger::BackendThread::to_conversation`].

use std::cmp::Reverse;
use std::collections::{HashMap, HashSet};

use crate::model::{Conversation, ThreadId};

/// Whether the list is scrolled within 120 px of its end, so the next page should load.
pub fn is_near_end(offset: f32, max_offset: f32) -> bool {
    max_offset > 0.0 && offset >= max_offset - 120.0
}

/// Pinned threads in pin order, then the rest by newest activity.
pub fn sidebar_order(threads: &[Conversation], pinned_ids: &[ThreadId]) -> Vec<Conversation> {
    let mut rank: HashMap<&str, usize> = HashMap::new();
    for (index, id) in pinned_ids.iter().enumerate() {
        rank.entry(id).or_insert(index);
    }
    let mut ordered = threads.to_vec();
    ordered.sort_by_key(|thread| match rank.get(thread.id.as_str()) {
        Some(rank) => (*rank, Reverse(0)),
        None => (usize::MAX, Reverse(thread.last_activity_timestamp_ms.unwrap_or(0))),
    });
    ordered
}

/// Refreshes `existing` in place with `incoming`, keeping its order. Threads that were not
/// listed go to the end or the top.
pub fn merge_threads(
    existing: &[Conversation],
    incoming: &[Conversation],
    append_new_items: bool,
) -> Vec<Conversation> {
    let mut updates: HashMap<&str, &Conversation> = incoming.iter().map(|t| (t.id.as_str(), t)).collect();
    let refreshed: Vec<_> =
        existing.iter().map(|thread| (*updates.get(thread.id.as_str()).unwrap_or(&thread)).clone()).collect();
    for thread in existing {
        updates.remove(thread.id.as_str());
    }
    let new = incoming.iter().filter(|thread| updates.remove(thread.id.as_str()).is_some()).cloned();
    if append_new_items { refreshed.into_iter().chain(new).collect() } else { new.chain(refreshed).collect() }
}

#[derive(Clone, Debug, Default, PartialEq)]
pub struct FirstPageMerge {
    pub threads: Vec<Conversation>,
    /// Unmuted threads that just became unread or got a new message while unread.
    pub unread_notification_candidates: Vec<Conversation>,
}

/// Replaces the first inbox page. `retain_existing_pages` keeps older loaded threads below it.
pub fn replace_first_page(
    page: Vec<Conversation>,
    existing: &[Conversation],
    retain_existing_pages: bool,
) -> FirstPageMerge {
    let old: HashMap<&str, &Conversation> = existing.iter().rev().map(|t| (t.id.as_str(), t)).collect();
    let unread_notification_candidates = page
        .iter()
        .filter(|thread| {
            let changed =
                old.get(thread.id.as_str()).is_none_or(|old| !old.is_unread || old.snippet != thread.snippet);
            thread.is_unread && !thread.is_muted && changed
        })
        .cloned()
        .collect();
    let mut threads = page;
    if retain_existing_pages {
        let updated: HashSet<_> = threads.iter().map(|thread| thread.id.clone()).collect();
        threads.extend(existing.iter().filter(|thread| !updated.contains(&thread.id)).cloned());
    }
    FirstPageMerge { threads, unread_notification_candidates }
}

/// The threads of a later page that are not in `existing`; append them to it.
pub fn new_threads(page: Vec<Conversation>, existing: &[Conversation]) -> Vec<Conversation> {
    let mut known: HashSet<ThreadId> = existing.iter().map(|thread| thread.id.clone()).collect();
    page.into_iter().filter(|thread| known.insert(thread.id.clone())).collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn thread(id: &str, snippet: &str) -> Conversation {
        Conversation { id: id.into(), title: id.into(), snippet: snippet.into(), ..Default::default() }
    }

    fn unread(id: &str, snippet: &str) -> Conversation {
        Conversation { is_unread: true, ..thread(id, snippet) }
    }

    fn ids(threads: &[Conversation]) -> Vec<&str> {
        threads.iter().map(|thread| thread.id.as_str()).collect()
    }

    #[test]
    fn earliest_pin_first_then_activity() {
        let at = |id, ms| Conversation { last_activity_timestamp_ms: Some(ms), ..thread(id, "") };
        let threads = [at("new", 30), at("second", 40), at("old", 10), at("first", 20), at("tie", 10)];
        let order = |pins: &[&str]| {
            let pins: Vec<_> = pins.iter().map(|p| p.to_string()).collect();
            ids(&sidebar_order(&threads, &pins)).join(" ")
        };
        assert_eq!(order(&["first", "second"]), "first second new old tie");
        assert_eq!(order(&["second"]), "second new first old tie");
        assert_eq!(order(&["missing", "first", "first"]), "first second new old tie");
    }

    #[test]
    fn merging_keeps_order_and_refreshes() {
        let existing = [thread("a", "old"), thread("b", "")];
        let merged = merge_threads(&existing, &[thread("b", "updated"), thread("c", "")], true);
        assert_eq!(ids(&merged), ["a", "b", "c"]);
        assert_eq!(merged[1].snippet, "updated");
        assert_eq!(ids(&merge_threads(&existing, &[thread("new", ""), thread("a", "")], false)), ["new", "a", "b"]);
        assert_eq!(merge_threads(&existing, &[], true), existing);
        assert_eq!(ids(&merge_threads(&[], &existing, false)), ["a", "b"]);
    }

    #[test]
    fn near_end() {
        assert!(is_near_end(890.0, 1000.0));
        assert!(!is_near_end(879.0, 1000.0));
        assert!(!is_near_end(0.0, 0.0));
    }

    #[test]
    fn later_page_adds_only_new_ids() {
        let page = vec![thread("1", "first"), thread("2", ""), thread("3", "last"), thread("3", "duplicate")];
        let added = new_threads(page, &[thread("2", "")]);
        assert_eq!(ids(&added), ["1", "3"]);
        assert_eq!(added[1].snippet, "last");
        assert!(new_threads(vec![], &[thread("1", "")]).is_empty());
    }

    #[test]
    fn first_page_refresh_finds_new_unread() {
        let existing = [thread("1", ""), unread("older", "")];
        let muted = Conversation { is_muted: true, ..unread("muted", "hidden") };
        let result = replace_first_page(vec![unread("1", "new"), unread("new", "hello"), muted], &existing, true);
        assert_eq!(ids(&result.threads), ["1", "new", "muted", "older"]);
        assert_eq!(ids(&result.unread_notification_candidates), ["1", "new"]);
    }

    #[test]
    fn unchanged_unread_does_not_notify_again() {
        let existing = [unread("1", "same"), thread("other", "")];
        let result = replace_first_page(vec![unread("1", "same")], &existing, false);
        assert_eq!(ids(&result.threads), ["1"]);
        assert!(result.unread_notification_candidates.is_empty());
        let result = replace_first_page(vec![unread("1", "changed")], &existing, false);
        assert_eq!(result.unread_notification_candidates.len(), 1);
    }
}
