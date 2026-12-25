import Foundation

extension MessengerStore {
    var nativeBackendSocketPath: String? {
        get { sessionService.nativeBackendSocketPath }
        set { sessionService.nativeBackendSocketPath = newValue }
        _modify { yield &sessionService.nativeBackendSocketPath }
    }
    var nativeEventTask: Task<Void, Never>? {
        get { sessionService.nativeEventTask }
        set { sessionService.nativeEventTask = newValue }
        _modify { yield &sessionService.nativeEventTask }
    }
    var nativeEventCursor: Int64 {
        get { sessionService.nativeEventCursor }
        set { sessionService.nativeEventCursor = newValue }
        _modify { yield &sessionService.nativeEventCursor }
    }
    var historyStatusTask: Task<Void, Never>? {
        get { sessionService.historyStatusTask }
        set { sessionService.historyStatusTask = newValue }
        _modify { yield &sessionService.historyStatusTask }
    }
    var historyStatusLoadTask: Task<Void, Never>? {
        get { sessionService.historyStatusLoadTask }
        set { sessionService.historyStatusLoadTask = newValue }
        _modify { yield &sessionService.historyStatusLoadTask }
    }
    var typingPollTask: Task<Void, Never>? {
        get { sessionService.typingPollTask }
        set { sessionService.typingPollTask = newValue }
        _modify { yield &sessionService.typingPollTask }
    }
    var activeThreadLoadTask: Task<Void, Never>? {
        get { sessionService.activeThreadLoadTask }
        set { sessionService.activeThreadLoadTask = newValue }
        _modify { yield &sessionService.activeThreadLoadTask }
    }
    var activeThreadSelectionGeneration: UInt64 {
        get { sessionService.activeThreadSelectionGeneration }
        set { sessionService.activeThreadSelectionGeneration = newValue }
        _modify { yield &sessionService.activeThreadSelectionGeneration }
    }
    var startupTask: Task<Void, Never>? {
        get { sessionService.startupTask }
        set { sessionService.startupTask = newValue }
        _modify { yield &sessionService.startupTask }
    }
    var profileRefreshTask: Task<Void, Never>? {
        get { sessionService.profileRefreshTask }
        set { sessionService.profileRefreshTask = newValue }
        _modify { yield &sessionService.profileRefreshTask }
    }
    var lastAvatarRefresh: Date? {
        get { sessionService.lastAvatarRefresh }
        set { sessionService.lastAvatarRefresh = newValue }
        _modify { yield &sessionService.lastAvatarRefresh }
    }
    var sessionPersistenceTask: Task<Void, Never>? {
        get { sessionService.sessionPersistenceTask }
        set { sessionService.sessionPersistenceTask = newValue }
        _modify { yield &sessionService.sessionPersistenceTask }
    }
    var authSubmitResetTask: Task<Void, Never>? {
        get { sessionService.authSubmitResetTask }
        set { sessionService.authSubmitResetTask = newValue }
        _modify { yield &sessionService.authSubmitResetTask }
    }
    var uncertainSends: [UncertainSend] {
        get { sessionService.uncertainSends }
        set { sessionService.uncertainSends = newValue }
        _modify { yield &sessionService.uncertainSends }
    }
}
