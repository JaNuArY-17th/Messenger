import Foundation
import Network

enum SessionConnectionState: Equatable {
    case online, offline, reconnecting, syncing, failed, expired
}

@MainActor
final class NetworkAvailabilityMonitor {
    private var monitor: NWPathMonitor?

    func start(onChange: @escaping @MainActor @Sendable (Bool) -> Void) {
        stop()
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { path in
            let available = path.status == .satisfied
            Task { @MainActor in onChange(available) }
        }
        self.monitor = monitor
        monitor.start(queue: DispatchQueue(label: "com.local.messenger.network"))
    }

    func stop() {
        monitor?.cancel()
        monitor = nil
    }
}

func recoveryDelay(_ backoff: inout RetryBackoff, jitter: Double) -> Double {
    min(30, backoff.nextDelay() * (1 + 0.2 * min(1, max(0, jitter))))
}

enum NetworkTransition: Equatable {
    case offline, recovered, unchanged

    static func evaluate(previous: Bool?, available: Bool) -> Self {
        if !available, previous != false { return .offline }
        if available, previous == false { return .recovered }
        return .unchanged
    }
}

enum BackendConnectionAction: Equatable {
    case setOnline
    case setReconnecting
    case refreshLocal
    case scheduleForceSync
}

enum BackendConnectionTransition {
    static func evaluate(previous: String, current: String, needsRecovery: Bool) -> BackendConnectionAction {
        switch current {
        case "connected":
            return needsRecovery ? .refreshLocal : .setOnline
        case "error", "disconnected":
            return previous == current ? .setReconnecting : .scheduleForceSync
        default:
            return .setReconnecting
        }
    }
}

// Call only after the corresponding local refresh has completed.
func committedEventCursor(previous: Int64, received: Int64, reset: Bool) -> Int64 {
    reset ? max(0, received) : max(previous, received)
}
