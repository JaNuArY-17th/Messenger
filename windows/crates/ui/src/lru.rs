//! Least-recently-used cache bounded by the bytes its values occupy.
use std::borrow::Borrow;
use std::collections::HashMap;
use std::hash::Hash;

pub(crate) struct ByteLru<K, V> {
    entries: HashMap<K, Entry<V>>,
    budget: usize,
    used: usize,
    clock: u64,
}

struct Entry<V> {
    value: V,
    bytes: usize,
    last_used: u64,
}

impl<K: Eq + Hash + Clone, V: Clone> ByteLru<K, V> {
    pub fn new(budget: usize) -> Self {
        Self { entries: HashMap::new(), budget, used: 0, clock: 0 }
    }

    pub fn get<Q: Eq + Hash + ?Sized>(&mut self, key: &Q) -> Option<V>
    where
        K: Borrow<Q>,
    {
        self.clock += 1;
        let entry = self.entries.get_mut(key)?;
        entry.last_used = self.clock;
        Some(entry.value.clone())
    }

    /// Adds a value and returns those that had to go. A value over the whole budget still stays
    /// until the next insertion, so that what was just asked for can be shown.
    pub fn insert(&mut self, key: K, value: V, bytes: usize) -> Vec<V> {
        self.clock += 1;
        let replaced = self.entries.insert(key, Entry { value, bytes, last_used: self.clock });
        self.used += bytes;
        let mut removed = Vec::new();
        if let Some(old) = replaced {
            self.used -= old.bytes;
            removed.push(old.value);
        }
        if self.used <= self.budget {
            return removed;
        }
        let mut oldest: Vec<_> = self.entries.iter().map(|(key, entry)| (entry.last_used, key.clone())).collect();
        oldest.sort_unstable_by_key(|(last_used, _)| *last_used);
        oldest.pop();
        // Going a little below the budget keeps a full cache from sorting on every insertion.
        let target = self.budget - self.budget / 8;
        for (_, key) in oldest {
            if self.used <= target {
                break;
            }
            if let Some(entry) = self.entries.remove(&key) {
                self.used -= entry.bytes;
                removed.push(entry.value);
            }
        }
        removed
    }

    pub fn drain(&mut self) -> Vec<V> {
        self.used = 0;
        self.entries.drain().map(|(_, entry)| entry.value).collect()
    }

    #[cfg(test)]
    pub fn used(&self) -> usize {
        self.used
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn evicts_the_least_recently_used_first() {
        let mut cache = ByteLru::new(100);
        for key in ["a", "b", "c"] {
            assert!(cache.insert(key, key, 33).is_empty());
        }
        cache.get("a");
        assert_eq!(cache.insert("d", "d", 33), ["b", "c"]);
        assert_eq!(cache.get("a"), Some("a"));
        assert_eq!(cache.used(), 66);
    }

    #[test]
    fn stays_within_budget_and_keeps_the_newest() {
        let mut cache = ByteLru::new(100);
        for key in 0..1000 {
            cache.insert(key, key, 7);
            assert!(cache.used() <= 100);
        }
        cache.insert(-1, -1, 500);
        assert_eq!((cache.get(&-1), cache.used()), (Some(-1), 500));
        cache.insert(-2, -2, 1);
        assert_eq!((cache.get(&-1), cache.used()), (None, 1));
    }

    #[test]
    fn replacing_a_value_does_not_count_twice() {
        let mut cache = ByteLru::new(100);
        cache.insert("a", 1, 40);
        assert_eq!(cache.insert("a", 2, 50), [1]);
        assert_eq!(cache.used(), 50);
        assert_eq!(cache.drain(), [2]);
        assert_eq!(cache.used(), 0);
    }
}
