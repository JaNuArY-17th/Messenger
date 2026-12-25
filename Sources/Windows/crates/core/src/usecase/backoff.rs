//! Delay between reconnect attempts.

use std::time::Duration;

/// Doubles the delay up to a cap.
#[derive(Clone, Debug)]
pub struct RetryBackoff {
    current: Duration,
    initial: Duration,
    maximum: Duration,
}

impl Default for RetryBackoff {
    /// 1 s, doubling to 30 s.
    fn default() -> Self {
        Self::new(Duration::from_secs(1), Duration::from_secs(30))
    }
}

impl RetryBackoff {
    pub fn new(initial: Duration, maximum: Duration) -> Self {
        let initial = initial.max(Duration::from_millis(100));
        Self { current: initial, initial, maximum: maximum.max(initial) }
    }

    /// The delay to wait now; the next one is longer.
    pub fn next_delay(&mut self) -> Duration {
        let delay = self.current;
        self.current = (delay * 2).min(self.maximum);
        delay
    }

    /// Call after a success.
    pub fn reset(&mut self) {
        self.current = self.initial;
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn grows_to_cap_and_resets() {
        let mut backoff = RetryBackoff::default();
        let delays: Vec<_> = (0..7).map(|_| backoff.next_delay().as_secs()).collect();
        assert_eq!(delays, [1, 2, 4, 8, 16, 30, 30]);
        backoff.reset();
        assert_eq!(backoff.next_delay().as_secs(), 1);
    }
}
