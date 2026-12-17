import XCTest
@testable import MessengerNative

@MainActor
final class StartupAuthTests: XCTestCase {
    func testStartupShowsLoadingUntilSessionIsResolved() async {
        let store = MessengerStore()
        XCTAssertEqual(store.authState, .loading)

        await store.runStartup {
            XCTAssertEqual(store.authState, .loading)
            store.authState = .ready
        }
        XCTAssertEqual(store.authState, .ready)
    }

    func testNoSessionAndRetryAfterStartupFailure() async {
        let store = MessengerStore()
        await store.runStartup { throw BackendAPIError.notReady }
        guard case .needsAuth(let error) = store.authState else {
            return XCTFail("Expected startup error")
        }
        XCTAssertEqual(error.stage, "startupError")

        await store.runStartup {
            XCTAssertEqual(store.authState, .loading)
            store.authState = .needsAuth(AuthPromptInfo(stage: "nativeLogin", title: "Sign in", message: ""))
        }
        guard case .needsAuth(let prompt) = store.authState else {
            return XCTFail("Expected sign-in")
        }
        XCTAssertEqual(prompt.stage, "nativeLogin")
    }
}
