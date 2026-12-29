import Foundation
import Darwin
import XCTest
@testable import MessengerNative

@MainActor
final class BackendProcessTests: XCTestCase {
    func testRetryBackoffGrowsToCapAndResetsAfterRecovery() {
        var backoff = RetryBackoff()
        XCTAssertEqual((0..<7).map { _ in backoff.nextDelay() }, [1, 2, 4, 8, 16, 30, 30])
        backoff.reset()
        XCTAssertEqual(backoff.nextDelay(), 1)
    }

    func testZaloAccountSocketPathFitsUnixSocketLimit() throws {
        let root = URL(fileURLWithPath: "/Users/example/Library/Application Support/MessengerNative/Zalo/Accounts/12345678-1234-1234-1234-123456789012", isDirectory: true)
        let path = BackendProcess.socketURL(for: root, provider: .zalo).path
        XCTAssertLessThan(path.utf8.count, MemoryLayout.size(ofValue: sockaddr_un().sun_path))
        XCTAssertTrue(path.hasSuffix(".sock"))
        let unicode = root.appendingPathComponent(String(repeating: "Tài khoản 🔐", count: 40))
        let unicodePath = BackendProcess.socketURL(for: unicode, provider: .zalo).path
        XCTAssertLessThan(unicodePath.utf8.count, MemoryLayout.size(ofValue: sockaddr_un().sun_path))
        XCTAssertNotEqual(path, unicodePath)
        XCTAssertNotEqual(unicodePath, BackendProcess.socketURL(for: unicode, provider: .instagram).path)
    }

    func testTwoZaloAccountBackendsUseDistinctShortSockets() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("MessengerZaloMultiAccount-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let helper = root.appendingPathComponent("fake-helper")
        try Data("#!/bin/sh\ndd bs=1 count=32 of=/dev/null 2>/dev/null\ncat >/dev/null\n".utf8).write(to: helper)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)

        let first = BackendProcess(provider: .zalo, helperURL: helper,
            supportDirectory: root.appendingPathComponent("Accounts/one"),
            databaseKeyProvider: { Data(repeating: 1, count: 32) })
        let second = BackendProcess(provider: .zalo, helperURL: helper,
            supportDirectory: root.appendingPathComponent("Accounts/two"),
            databaseKeyProvider: { Data(repeating: 2, count: 32) })
        defer { first.stop(); second.stop() }
        try await first.start()
        try await second.start()
        XCTAssertNotEqual(first.socketPath, second.socketPath)
        XCTAssertLessThan(first.socketPath?.utf8.count ?? .max, MemoryLayout.size(ofValue: sockaddr_un().sun_path))
        XCTAssertLessThan(second.socketPath?.utf8.count ?? .max, MemoryLayout.size(ofValue: sockaddr_un().sun_path))
        XCTAssertTrue(first.isRunning)
        XCTAssertTrue(second.isRunning)
    }

    func testRestartStopsPreviousHelperAndStartsReplacement() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("MessengerBackendProcessTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let helper = root.appendingPathComponent("fake-helper")
        let launches = root.appendingPathComponent("launches")
        let script = """
        #!/bin/sh
        printf x >> "$(dirname "$0")/launches"
        dd bs=1 count=32 of=/dev/null 2>/dev/null
        cat >/dev/null
        """
        try Data(script.utf8).write(to: helper)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)

        let process = BackendProcess(
            helperURL: helper,
            supportDirectory: root.appendingPathComponent("support", isDirectory: true),
            databaseKeyProvider: { Data(repeating: 0xA5, count: 32) }
        )
        try await process.start()
        try await waitForLaunchCount(1, at: launches)
        XCTAssertTrue(process.isRunning)

        try await process.restart()
        try await waitForLaunchCount(2, at: launches)
        XCTAssertTrue(process.isRunning)

        process.closeInputPipe()
        try await waitForExit(process)
        XCTAssertFalse(process.isRunning, "helper should exit naturally when its parent closes the key pipe")
    }

    func testStartDoesNotBlockMainActorWhileLoadingDatabaseKey() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("MessengerBackendKeychainResponsiveness-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let helper = root.appendingPathComponent("fake-helper")
        let script = """
        #!/bin/sh
        dd bs=1 count=32 of=/dev/null 2>/dev/null
        cat >/dev/null
        """
        try Data(script.utf8).write(to: helper)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)

        let process = BackendProcess(
            helperURL: helper,
            supportDirectory: root.appendingPathComponent("support", isDirectory: true),
            databaseKeyProvider: {
                Thread.sleep(forTimeInterval: 0.3)
                return Data(repeating: 0x5A, count: 32)
            }
        )
        defer { process.stop() }

        let startedAt = Date()
        let startTask = Task { try await process.start() }
        try await Task.sleep(for: .milliseconds(25))
        XCTAssertLessThan(Date().timeIntervalSince(startedAt), 0.15, "database Keychain reads must not block the main actor")
        try await startTask.value
        XCTAssertTrue(process.isRunning)

        process.closeInputPipe()
        try await waitForExit(process)
        XCTAssertFalse(process.isRunning)
    }

    func testStopAndWaitEscalatesUnresponsiveHelper() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("MessengerBackendStop-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let helper = root.appendingPathComponent("fake-helper")
        let ready = root.appendingPathComponent("launches")
        let script = """
        #!/bin/sh
        trap '' TERM
        printf x > "$(dirname "$0")/launches"
        dd bs=1 count=32 of=/dev/null 2>/dev/null
        # Self-exit is a watchdog for the regression test on unfixed code.
        end=$((SECONDS + 7))
        while [ "$SECONDS" -lt "$end" ]; do sleep 0.1; done
        """
        try Data(script.utf8).write(to: helper)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)
        let process = BackendProcess(helperURL: helper, supportDirectory: root.appendingPathComponent("support"),
                                     databaseKeyProvider: { Data(repeating: 1, count: 32) })
        defer { process.stop() }
        try await process.start()
        try await waitForLaunchCount(1, at: ready)
        let start = ContinuousClock.now
        await process.stopAndWait()
        XCTAssertFalse(process.isRunning)
        XCTAssertLessThan(start.duration(to: .now), .seconds(6))
    }

    private func waitForLaunchCount(_ expected: Int, at url: URL) async throws {
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline {
            if let contents = try? String(contentsOf: url, encoding: .utf8), contents.count >= expected {
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        let contents = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        XCTFail("fake helper launch count = \(contents.count), expected at least \(expected)")
    }

    private func waitForExit(_ process: BackendProcess) async throws {
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline {
            if !process.isRunning { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("helper did not exit after stdin reached EOF")
    }
}
