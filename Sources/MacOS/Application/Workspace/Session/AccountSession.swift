import Foundation

@MainActor
protocol AccountSession: AnyObject {
    var recoveryState: SessionConnectionState { get }
    var authState: AuthState { get set }
    var isE2EEPinChallengeActive: Bool { get }
    var latestRevision: Int { get set }
    var profile: MessagingProfile? { get set }
    var showRestoreSheet: Bool { get set }
    func dismissE2EEPinChallenge()
    func forceSync()
    func openRestoreMessagesSheet()
    func promptReauthentication()
    func signOut()
}

extension AccountSession {
    var recoveryState: SessionConnectionState { .online }
    func promptReauthentication() { signOut() }
}
