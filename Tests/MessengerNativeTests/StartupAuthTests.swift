import XCTest
@testable import MessengerNative

@MainActor
final class StartupAuthTests: XCTestCase {
    func testInstagramReadsCredentialsOffMainThread() async {
        let store = InstagramStore()
        await store.start(loadSession: {
            XCTAssertFalse(Thread.isMainThread)
            return nil
        })
        XCTAssertFalse(store.process.isRunning)
    }

    func testEmptySessionsDoNotLaunchHelpers() async {
        let messenger = MessengerStore()
        let instagram = InstagramStore()
        let zalo = ZaloStore()
        let empty = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        zalo.process = BackendProcess(provider: .zalo, supportDirectory: empty)
        await messenger.restoreNativeSession(loadSession: { nil })
        await instagram.start(loadSession: { nil })
        await zalo.restoreAtLaunch()
        for (state, expected) in [(messenger.authState, "nativeLogin"), (instagram.authState, "instagram"), (zalo.authState, "zalo")] {
            guard case .needsAuth(let prompt) = state else { return XCTFail("Expected sign-in for \(expected)") }
            XCTAssertEqual(prompt.stage, expected)
        }
        XCTAssertFalse(BackendProcess.shared.isRunning)
        XCTAssertFalse(instagram.process.isRunning)
        XCTAssertFalse(zalo.process.isRunning)
        XCTAssertFalse(FileManager.default.fileExists(atPath: empty.path))
    }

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
