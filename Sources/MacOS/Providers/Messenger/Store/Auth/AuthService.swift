import Foundation
import Observation

@MainActor
@Observable
final class AuthService {
    var authState: AuthState = .loading
    var isSubmittingAuth: Bool = false
    var isGrabbingBrowserCookies: Bool = false
    var browserGrabStatusMessage: String?
    var browserGrabErrorMessage: String?
    var authTask: Task<Void, Never>?
    var isE2EEPinChallengeDismissed: Bool = false
    var showRestoreSheet: Bool = false
    var isSubmittingRestore: Bool = false
    var restoreErrorMessage: String?
    var encryptedHistoryStatus: BackendHistoryStatus?
    var nativeLoginStep: NativeLoginStep?
    var nativeLoginBusy = false
    var nativeLoginError: String?
    var nativeLoginGeneration = UUID()
}
