import Foundation

extension MessengerStore {
    var nativeLoginGeneration: UUID {
        get { authService.nativeLoginGeneration }
        set { authService.nativeLoginGeneration = newValue }
        _modify { yield &authService.nativeLoginGeneration }
    }
    var nativeLoginError: String? {
        get { authService.nativeLoginError }
        set { authService.nativeLoginError = newValue }
        _modify { yield &authService.nativeLoginError }
    }
    var nativeLoginBusy: Bool {
        get { authService.nativeLoginBusy }
        set { authService.nativeLoginBusy = newValue }
        _modify { yield &authService.nativeLoginBusy }
    }
    var nativeLoginStep: NativeLoginStep? {
        get { authService.nativeLoginStep }
        set { authService.nativeLoginStep = newValue }
        _modify { yield &authService.nativeLoginStep }
    }
    public var authState: AuthState {
        get { authService.authState }
        set { authService.authState = newValue }
        _modify { yield &authService.authState }
    }
    public var isSubmittingAuth: Bool {
        get { authService.isSubmittingAuth }
        set { authService.isSubmittingAuth = newValue }
        _modify { yield &authService.isSubmittingAuth }
    }
    public var isGrabbingBrowserCookies: Bool {
        get { authService.isGrabbingBrowserCookies }
        set { authService.isGrabbingBrowserCookies = newValue }
        _modify { yield &authService.isGrabbingBrowserCookies }
    }
    public var browserGrabStatusMessage: String? {
        get { authService.browserGrabStatusMessage }
        set { authService.browserGrabStatusMessage = newValue }
        _modify { yield &authService.browserGrabStatusMessage }
    }
    public var browserGrabErrorMessage: String? {
        get { authService.browserGrabErrorMessage }
        set { authService.browserGrabErrorMessage = newValue }
        _modify { yield &authService.browserGrabErrorMessage }
    }
    var authTask: Task<Void, Never>? {
        get { authService.authTask }
        set { authService.authTask = newValue }
        _modify { yield &authService.authTask }
    }
    public var isE2EEPinChallengeDismissed: Bool {
        get { authService.isE2EEPinChallengeDismissed }
        set { authService.isE2EEPinChallengeDismissed = newValue }
        _modify { yield &authService.isE2EEPinChallengeDismissed }
    }
    public var showRestoreSheet: Bool {
        get { authService.showRestoreSheet }
        set { authService.showRestoreSheet = newValue }
        _modify { yield &authService.showRestoreSheet }
    }
    public var isSubmittingRestore: Bool {
        get { authService.isSubmittingRestore }
        set { authService.isSubmittingRestore = newValue }
        _modify { yield &authService.isSubmittingRestore }
    }
    public var restoreErrorMessage: String? {
        get { authService.restoreErrorMessage }
        set { authService.restoreErrorMessage = newValue }
        _modify { yield &authService.restoreErrorMessage }
    }
    var encryptedHistoryStatus: BackendHistoryStatus? {
        get { authService.encryptedHistoryStatus }
        set { authService.encryptedHistoryStatus = newValue }
        _modify { yield &authService.encryptedHistoryStatus }
    }
}
