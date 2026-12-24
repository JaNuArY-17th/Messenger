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
    var isE2EEPinChallengeActive: Bool { session.isE2EEPinChallengeActive }
    var showRestoreSheet: Bool {
        get { session.showRestoreSheet }
        set { session.showRestoreSheet = newValue }
    }
    var latestRevision: Int {
        get { session.latestRevision }
        set { session.latestRevision = newValue }
    }
    func dismissE2EEPinChallenge() { session.dismissE2EEPinChallenge() }
    func forceSync() { session.forceSync() }
    func openRestoreMessagesSheet() { session.openRestoreMessagesSheet() }
    func promptReauthentication() { session.promptReauthentication() }
    func signOut() {
        session.signOut()
        if activeProviderID == .zalo { zaloAdapter?.selectConnectedAccountIfNeeded() }
    }
}
