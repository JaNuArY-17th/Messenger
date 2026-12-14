import Foundation

/// Transport-agnostic backend contract for MessengerNative.
/// Today backed by `MessengerWebEngine` (WKWebView + Lightspeed IndexedDB + DOM fallback);
/// can be swapped to a pure native protocol backend without changing SwiftUI views.
@MainActor
public protocol MessengerBackend: AnyObject {
    var onPayload: (@MainActor (BridgePayload) -> Void)? { get set }
    var onCookiesUpdated: (@MainActor ([HTTPCookie]) -> Void)? { get set }

    func start()
    func startWithFacebookLogin()
    func importSessionCookies(_ cookies: [ParsedCookie])
    func reload()
    func clearSessionData()
    func setAuthenticated(_ isReady: Bool)
    func setUltraLite(_ enabled: Bool)
    func setLightspeedActive(_ active: Bool)
    func forceSync()
    func returnToMessengerHome()

    func submitLogin(email: String, password: String)
    func clickContinueAs()
    func clickSwitchAccount()
    func submitTwoFactorCode(_ code: String)
    func submitE2EEPin(_ pin: String)
    func openE2EERestore()
    func submitRestoreCode(_ code: String, completion: (@MainActor (Bool) -> Void)?)
    func switchRestoreMethod(_ method: String)

    func selectThread(href: String)
    func loadThreadURL(href: String)
    func switchFolder(_ folder: InboxFolder)
    func searchThreads(_ query: String)
    func selectSearchResult(index: Int)
    func sendQuickReaction()
    func toggleMuteThread(threadID: String, completion: (@MainActor (Bool) -> Void)?)
    func startCall(video: Bool)
    func probeLightspeedSchema()
}
