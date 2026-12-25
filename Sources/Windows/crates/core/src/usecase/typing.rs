//! Decides when to send outgoing typing indicators.

use std::time::{Duration, Instant};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum OutgoingTypingAction {
    Start,
    Stop,
}

/// Emits a start when composing begins and a stop when it ends. Starts repeat at most every
/// `refresh_interval`, which must stay below the 8 s after which receivers hide the indicator.
#[derive(Clone, Debug)]
pub struct OutgoingTypingCoordinator {
    refresh_interval: Duration,
    /// Set while the indicator is showing on the other side.
    last_start: Option<Instant>,
}

impl Default for OutgoingTypingCoordinator {
    fn default() -> Self {
        Self::new(Duration::from_secs(4))
    }
}

impl OutgoingTypingCoordinator {
    pub fn new(refresh_interval: Duration) -> Self {
        Self { refresh_interval, last_start: None }
    }

    /// Call on every draft change. `is_typing` is whether the draft has content.
    pub fn draft_changed(&mut self, is_typing: bool, now: Instant) -> Option<OutgoingTypingAction> {
        if !is_typing {
            return self.forced_stop();
        }
        if self.last_start.is_some_and(|start| now.saturating_duration_since(start) < self.refresh_interval) {
            return None;
        }
        self.last_start = Some(now);
        Some(OutgoingTypingAction::Start)
    }

    /// Call when composing ends another way: message sent, thread switched or session reset.
    pub fn forced_stop(&mut self) -> Option<OutgoingTypingAction> {
        self.last_start.take().map(|_| OutgoingTypingAction::Stop)
    }

    /// Forgets everything without emitting, for when the old session is already gone.
    pub fn reset(&mut self) {
        self.last_start = None;
    }
}

#[cfg(test)]
mod tests {
    use super::OutgoingTypingAction::{Start, Stop};
    use super::*;

    /// Runs `(milliseconds since start, is_typing)` steps on a new coordinator.
    fn run(steps: &[(u64, bool)]) -> Vec<Option<OutgoingTypingAction>> {
        let start = Instant::now();
        let mut coordinator = OutgoingTypingCoordinator::default();
        steps.iter().map(|(ms, typing)| coordinator.draft_changed(*typing, start + Duration::from_millis(*ms))).collect()
    }

    #[test]
    fn empty_draft_is_silent() {
        assert_eq!(run(&[(0, false), (0, false)]), [None, None]);
    }

    #[test]
    fn starts_are_throttled_and_refreshed() {
        assert_eq!(
            run(&[(0, true), (1000, true), (3000, true), (4500, true), (5500, true)]),
            [Some(Start), None, None, Some(Start), None]
        );
    }

    #[test]
    fn clearing_stops_once_and_typing_starts_again() {
        assert_eq!(run(&[(0, true), (0, false), (0, false), (0, true)]), [Some(Start), Some(Stop), None, Some(Start)]);
    }

    #[test]
    fn a_new_start_resets_the_interval() {
        assert_eq!(
            run(&[(0, true), (2000, false), (3000, true), (5000, true), (7000, true)]),
            [Some(Start), Some(Stop), Some(Start), None, Some(Start)]
        );
    }

    #[test]
    fn forced_stop_only_when_active() {
        let now = Instant::now();
        let mut coordinator = OutgoingTypingCoordinator::default();
        assert_eq!(coordinator.forced_stop(), None);
        assert_eq!(coordinator.draft_changed(true, now), Some(Start));
        assert_eq!(coordinator.forced_stop(), Some(Stop));
        assert_eq!(coordinator.forced_stop(), None);
        assert_eq!(coordinator.draft_changed(true, now), Some(Start));
    }

    #[test]
    fn reset_is_silent() {
        let now = Instant::now();
        let mut coordinator = OutgoingTypingCoordinator::default();
        coordinator.draft_changed(true, now);
        coordinator.reset();
        assert_eq!(coordinator.draft_changed(false, now), None);
        assert_eq!(coordinator.draft_changed(true, now), Some(Start));
    }
}
