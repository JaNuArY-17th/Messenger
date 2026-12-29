import Foundation
import XCTest
@testable import MessengerNative

@MainActor
final class SessionLifecycleTests: XCTestCase {
    func testLoginWaitsForConcurrentRestore() async throws {
        let store = ZaloStore()
        store.backendStartTask = Task {
            await Task.yield()
            store.account = "restored"
            store.authState = .ready
        }
        defer { store.backendStartTask = nil }
        try await store.signInQR()
        XCTAssertFalse(store.needsPostLoginImportPrompt)
        try await store.signInPassword(phone: "", password: "", iso: "VN")
        XCTAssertFalse(store.needsPostLoginImportPrompt)
        XCTAssertEqual(store.account, "restored")
        XCTAssertEqual(store.qrImage, "")
        XCTAssertFalse(store.process.isRunning)
    }

    func testCancelDuringHealthCheckStopsOnlyAfterLastWaiterLeaves() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let helper = root.appendingPathComponent("helper")
        let marker = root.appendingPathComponent("started")
        // Accept the database key, but never open a socket.
        try Data("""
        #!/bin/sh
        dd bs=32 count=1 of=/dev/null 2>/dev/null
        touch "$(dirname "$0")/started"
        exec cat >/dev/null
        """.utf8).write(to: helper)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)
        let process = BackendProcess(provider: .zalo, helperURL: helper, supportDirectory: root,
                                     databaseKeyProvider: { Data(repeating: 1, count: 32) })
        defer { process.stop() }
        let store = ZaloStore()
        store.accountSlots = [ZaloAccountSlot(id: "default", name: "Zalo")]
        let first = Task { await store.start { _, _ in process } }
        defer { first.cancel() }
        for _ in 0..<200 where !FileManager.default.fileExists(atPath: marker.path) {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path))
        let second = Task { await store.start { _, _ in
            XCTFail("Unexpected second helper")
            return process
        } }
        defer { second.cancel() }
        for _ in 0..<100 where store.backendStartWaiters.count != 2 { await Task.yield() }
        XCTAssertEqual(store.backendStartWaiters.count, 2)
        first.cancel()
        for _ in 0..<100 where store.backendStartWaiters.count != 1 { await Task.yield() }
        XCTAssertEqual(store.backendStartWaiters.count, 1)
        XCTAssertFalse(try XCTUnwrap(store.backendStartTask).isCancelled)
        XCTAssertTrue(process.isRunning)
        second.cancel()
        await first.value
        await second.value
        XCTAssertFalse(process.isRunning)
        XCTAssertNil(store.backendStartTask)
        XCTAssertTrue(store.backendStartWaiters.isEmpty)
        XCTAssertEqual(store.authState, .loading)
    }

    func testDefaultSlotLogoutStopsHelperWithoutReplacement() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = "session-lifecycle-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let accounts = ZaloAccountCoordinator(userDefaults: defaults)
        let store = accounts.store
        let helper = root.appendingPathComponent("helper")
        try Data("#!/bin/sh\nexec cat >/dev/null\n".utf8).write(to: helper)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)
        let process = BackendProcess(provider: .zalo, helperURL: helper, supportDirectory: root,
                                     databaseKeyProvider: { Data(repeating: 1, count: 32) })
        defer { process.stop() }
        store.process = process
        try await process.start()
        XCTAssertTrue(process.isRunning)
        store.account = "fixture"
        try await accounts.signOut(slot: "default", performLogout: { _ in })
        XCTAssertFalse(process.isRunning)
        XCTAssertTrue(store.process === process)
        XCTAssertNil(store.account)
    }
}

extension SessionLifecycleTests {
    func testStaleInstagramReadCannotReplaceNewSession() async {
        for fails in [false, true] {
            let store = InstagramStore()
            let gate = DispatchSemaphore(value: 0)
            let (started, signal) = AsyncStream<Void>.makeStream()
            let load = Task {
                await store.start {
                    signal.yield(())
                    gate.wait()
                    if fails { throw BackendAPIError.notReady }
                    return nil
                }
            }
            for await _ in started { break }
            store.generation = UUID()
            store.account = "new"
            store.authState = .ready
            gate.signal()
            await load.value
            XCTAssertEqual(store.authState, .ready)
            XCTAssertEqual(store.account, "new")
        }
    }

    func testLateZaloStatusCannotActivateClosedSlot() async throws {
        for cancel in [false, true] {
            let store = ZaloStore()
            let attempt = Task {
                try await store.waitForZaloLogin(generation: store.generation) {
                    if cancel { withUnsafeCurrentTask { $0?.cancel() } }
                    else { store.generation = UUID() }
                    return ZaloLogin(state: "connected", userID: "fixture", name: "", avatarURL: "", image: "", error: nil)
                }
            }
            do {
                try await attempt.value
                XCTFail("Late login result should be ignored")
            } catch is CancellationError {}
            XCTAssertNil(store.account)
            XCTAssertFalse(store.needsPostLoginImportPrompt)
        }
    }
}
