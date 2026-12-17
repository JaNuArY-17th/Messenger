import Foundation

/// Actions the chat UI should dispatch for outgoing typing indicators.
enum OutgoingTypingAction: Equatable, Sendable {
    case start
    case stop
}

/// Pure state machine deciding when to emit outgoing typing indicators.
///
/// The pinned mautrix-meta layer exposes outgoing typing only as a client
/// action (`socket.UpdatePresenceTask` for plain threads, `SendChatPresence`
/// for E2EE threads); nothing is persisted server-side, so the client must
/// send `typing: true` while the user composes and `typing: false` when
/// composition ends (draft cleared, message sent, thread switched, sign-out).
///
/// Consecutive start signals are throttled to `refreshInterval` so long
/// composing sessions do not flood the local backend; the receiver-side
/// indicator expires after 8s (Backend sync_store typing TTL), so a refresh
/// cadence below that keeps the remote bubble alive while composing.
///
/// The clock is injectable so tests stay deterministic. All methods are
/// expected to be called from the main actor.
struct OutgoingTypingCoordinator {
    /// Minimum interval between consecutive start signals while composing.
    let refreshInterval: TimeInterval

    private let now: () -> Date
    private var indicatorSent = false
    private var lastStartAt: Date?

    init(refreshInterval: TimeInterval = 4, now: @escaping () -> Date = Date.init) {
        self.refreshInterval = refreshInterval
        self.now = now
    }

    /// Call on every draft change with whether the draft has content.
    /// Returns the action to dispatch, or nil when nothing should change.
    mutating func draftChanged(isTyping: Bool, at timestamp: Date? = nil) -> OutgoingTypingAction? {
        let moment = timestamp ?? now()
        guard isTyping else {
            return stopIfNeeded()
        }
        if !indicatorSent {
            indicatorSent = true
            lastStartAt = moment
            return .start
        }
        if let previousStart = lastStartAt, moment.timeIntervalSince(previousStart) >= refreshInterval {
            lastStartAt = moment
            return .start
        }
        return nil
    }

    /// Call when composition ends for reasons other than an empty draft:
    /// thread switched, session reset. Only emits when an indicator is active.
    mutating func forcedStop() -> OutgoingTypingAction? {
        return stopIfNeeded()
    }

    /// Discard all state without emitting (sign-out / session re-activation,
    /// where the previous backend session is already gone).
    mutating func reset() {
        indicatorSent = false
        lastStartAt = nil
    }

    private mutating func stopIfNeeded() -> OutgoingTypingAction? {
        guard indicatorSent else { return nil }
        indicatorSent = false
        lastStartAt = nil
        return .stop
    }
}
