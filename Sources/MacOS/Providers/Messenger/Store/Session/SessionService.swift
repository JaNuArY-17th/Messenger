import Foundation
import Observation

@MainActor
@Observable
final class SessionService {
    var networkAvailable: Bool?
    var backendConnectionStatus = "connected"
    var recoveryState: SessionConnectionState = .online
    var recoveryTask: Task<Void, Never>?
    var recoveryGeneration = UUID()
    var recoveryAttempt = UUID()
    var needsRecovery = false
    @ObservationIgnored let networkMonitor = NetworkAvailabilityMonitor()
    var activatedAccountID: String?
    var nativeBackendSocketPath: String?
    var nativeEventTask: Task<Void, Never>?
    var nativeEventCursor: Int64 = 0
    var historyStatusTask: Task<Void, Never>?
    var historyStatusLoadTask: Task<Void, Never>?
    var typingPollTask: Task<Void, Never>?
    var activeThreadLoadTask: Task<Void, Never>?
    var activeThreadSelectionGeneration: UInt64 = 0
    var startupTask: Task<Void, Never>?
    var profileRefreshTask: Task<Void, Never>?
    var lastAvatarRefresh: Date?
    var sessionPersistenceTask: Task<Void, Never>?
    var authSubmitResetTask: Task<Void, Never>?
    var uncertainSends: [UncertainSend] = []
    func runStartup(operation: @escaping @MainActor () async -> Void) async {
        if let startupTask {
            await startupTask.value
            return
        }
        let task = Task { @MainActor in await operation() }
        startupTask = task
        await task.value
        startupTask = nil
    }
}
