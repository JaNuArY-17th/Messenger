import Foundation

extension WorkspaceStore {
    var recoveryState: SessionConnectionState { session.recoveryState }
    var authState: AuthState {
        get { session.authState }
        set { session.authState = newValue }
    }
    var profile: MessagingProfile? {
        get { session.profile }
        set { session.profile = newValue }
    }
    var showRestoreSheet: Bool {
        get { session.showRestoreSheet }
        set { session.showRestoreSheet = newValue }
    }
    var latestRevision: Int {
        get { session.latestRevision }
        set { session.latestRevision = newValue }
    }
    func forceSync() { session.forceSync() }
    func openRestoreMessagesSheet() { session.openRestoreMessagesSheet() }
    func promptReauthentication() { session.promptReauthentication() }
    func signOut() {
        session.signOut()
        if activeProviderID == .zalo { zaloAdapter?.selectConnectedAccountIfNeeded() }
    }
}
