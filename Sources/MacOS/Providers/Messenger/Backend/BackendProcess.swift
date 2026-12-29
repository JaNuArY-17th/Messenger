import Foundation
import OSLog
import Darwin
import CryptoKit

@MainActor
final class BackendProcess {
    static let shared = BackendProcess()
    private(set) static var dataDirectoriesBySocket: [String: URL] = [:]
    private static let logger = Logger(subsystem: "com.local.messengernative", category: "Backend")
    private var process: Process?
    private var inputPipe: Pipe?
    private var logFileHandle: FileHandle?
    private(set) var socketPath: String?
    private(set) var stagingDirectory: URL?
    private(set) var activeAccountID: String?
    private let provider: MessagingProviderID
    private let helperURLOverride: URL?
    private let supportDirectoryOverride: URL?
    private let environmentOverrides: [String: String]
    private let databaseKeyProvider: @Sendable () throws -> Data
    private let databaseKeyTimeout: Duration
    private var databaseKeyTask: Task<Data, Error>?
    var isRunning: Bool { process?.isRunning == true }

    static func socketURL(for supportDirectory: URL, provider: MessagingProviderID) -> URL {
        let identity = "\(provider.rawValue):\(supportDirectory.standardizedFileURL.path)"
        let digest = SHA256.hash(data: Data(identity.utf8)).prefix(12)
            .map { String(format: "%02x", $0) }.joined()
        return FileManager.default.temporaryDirectory
            .appendingPathComponent("mn-ipc", isDirectory: true)
            .appendingPathComponent("s-\(digest).sock", isDirectory: false)
    }

    func setActiveAccountID(_ accountID: String?) {
        activeAccountID = accountID
    }

    init(
        provider: MessagingProviderID = .messenger,
        helperURL: URL? = nil,
        supportDirectory: URL? = nil,
        environmentOverrides: [String: String] = [:],
        databaseKeyProvider: @escaping @Sendable () throws -> Data = { try BackendDatabaseKeyStore.loadOrCreate() },
        databaseKeyTimeout: Duration = .seconds(15)
    ) {
        self.provider = provider
        self.helperURLOverride = helperURL
        self.supportDirectoryOverride = supportDirectory
        self.environmentOverrides = environmentOverrides
        self.databaseKeyProvider = databaseKeyProvider
        self.databaseKeyTimeout = databaseKeyTimeout
    }

    func resolvedSupportDirectory() throws -> URL {
        let supportDirectory: URL
        if let override = supportDirectoryOverride {
            supportDirectory = override
        } else {
            // The database key belongs to the bundle identifier, so Dev needs its own database and socket.
            let bundleID = Bundle.main.bundleIdentifier ?? ""
            let base: String
            if bundleID == "com.local.messengernative.dev" {
                base = "MessengerNative Dev"
            } else if bundleID.hasPrefix("com.local.messengernative.dev.") {
                base = "MessengerNative Dev " + String(bundleID.dropFirst("com.local.messengernative.dev.".count))
            } else {
                base = "MessengerNative"
            }
            let directory = switch provider {
            case .messenger: base
            case .instagram: base + "/Instagram"
            case .zalo: base + "/Zalo"
            case .telegram: base + "/Telegram"
            case .whatsapp: base + "/WhatsApp"
            }
            supportDirectory = try FileManager.default.url(
                for: .applicationSupportDirectory,
                in: .userDomainMask,
                appropriateFor: nil,
                create: true
            ).appendingPathComponent(directory, isDirectory: true)
        }
        return supportDirectory
    }

    func start() async throws {
        guard process?.isRunning != true else { return }
        let helperURL = helperURLOverride ?? Bundle.main.bundleURL
            .appendingPathComponent("Contents/Helpers/MessengerBackend", isDirectory: false)
        guard FileManager.default.isExecutableFile(atPath: helperURL.path) else {
            throw BackendError.helperMissing
        }

        let supportDirectory = try resolvedSupportDirectory()
        try FileManager.default.createDirectory(at: supportDirectory, withIntermediateDirectories: true)
        let stagingURL = supportDirectory.appendingPathComponent("Staging", isDirectory: true)
        try FileManager.default.createDirectory(at: stagingURL, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let socketURL = Self.socketURL(for: supportDirectory, provider: provider)
        guard socketURL.path.utf8.count < MemoryLayout.size(ofValue: sockaddr_un().sun_path) else {
            throw BackendTransportError.invalidSocketPath
        }
        let socketDirectory = socketURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: socketDirectory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        guard (try socketDirectory.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true else {
            throw BackendTransportError.invalidSocketPath
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: socketDirectory.path)
        Self.dataDirectoriesBySocket[socketURL.path] = supportDirectory
        let databaseURL = supportDirectory.appendingPathComponent("messenger.sqlite")
        socketPath = socketURL.path
        stagingDirectory = stagingURL

        let child = Process()
        let pipe = Pipe()
        try setCloseOnExec(pipe.fileHandleForReading.fileDescriptor)
        try setCloseOnExec(pipe.fileHandleForWriting.fileDescriptor)
        child.executableURL = helperURL
        if !environmentOverrides.isEmpty {
            child.environment = ProcessInfo.processInfo.environment.merging(environmentOverrides) { _, new in new }
        }
        child.arguments = ["-provider", provider.rawValue, "-socket", socketURL.path, "-database", databaseURL.path]
        child.standardInput = pipe.fileHandleForReading
        child.standardOutput = FileHandle.nullDevice
        let logURL = supportDirectory.appendingPathComponent("backend.log")
        let errorLogHandle = Self.openRotatingLogFile(at: logURL)
        self.logFileHandle = errorLogHandle
        child.standardError = errorLogHandle ?? FileHandle.nullDevice
        child.terminationHandler = { [weak self] child in
            Task { @MainActor in
                Self.logger.error("Backend helper exited with status \(child.terminationStatus)")
                if self?.process === child {
                    self?.process = nil
                    self?.inputPipe?.fileHandleForWriting.closeFile()
                    self?.inputPipe = nil
                    self?.logFileHandle?.closeFile()
                    self?.logFileHandle = nil
                }
            }
        }
        try child.run()
        process = child
        inputPipe = pipe
        do {
            let databaseKey = try await loadDatabaseKey()
            guard databaseKey.count == 32 else { throw BackendError.invalidDatabaseKey }
            try pipe.fileHandleForWriting.write(contentsOf: databaseKey)
        } catch {
            try? pipe.fileHandleForWriting.close()
            try? logFileHandle?.close()
            logFileHandle = nil
            child.terminate()
            process = nil
            inputPipe = nil
            throw error
        }
    }

    func stop() {
        closeInputPipe()
        logFileHandle?.closeFile()
        logFileHandle = nil
        guard let process, process.isRunning else { return }
        process.terminate()
        self.process = nil
    }

    func stopAndWait() async {
        closeInputPipe()
        guard let child = process else { return }
        // Retain the process until it really exits so another start cannot
        // overlap this helper's database access. Ignore caller cancellation
        // while shutting down: closing the account must finish cleanup.
        if child.isRunning { child.terminate() }
        let exited = await Task.detached(priority: .utility) {
            for _ in 0..<60 {
                if !child.isRunning { return true }
                try? await Task.sleep(for: .milliseconds(50))
            }
            if child.isRunning { _ = Darwin.kill(child.processIdentifier, SIGKILL) }
            for _ in 0..<40 {
                if !child.isRunning { return true }
                try? await Task.sleep(for: .milliseconds(50))
            }
            return !child.isRunning
        }.value
        if exited {
            if process === child {
                process = nil
                logFileHandle?.closeFile()
                logFileHandle = nil
            }
        } else {
            Self.logger.error("Backend helper did not exit after SIGKILL")
        }
    }

    private static func openRotatingLogFile(at url: URL) -> FileHandle? {
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) {
            fm.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
        } else {
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            if let attrs = try? fm.attributesOfItem(atPath: url.path),
               let size = attrs[.size] as? NSNumber,
               size.int64Value > 5 * 1024 * 1024 {
                try? Data().write(to: url, options: .atomic)
                try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            }
        }
        guard let handle = try? FileHandle(forWritingTo: url) else { return nil }
        _ = try? handle.seekToEnd()
        return handle
    }

    func closeInputPipe() {
        try? inputPipe?.fileHandleForWriting.close()
        inputPipe = nil
    }

    private func loadDatabaseKey() async throws -> Data {
        let timeout = databaseKeyTimeout
        let task: Task<Data, Error>
        if let existingTask = databaseKeyTask {
            task = existingTask
        } else {
            task = Task.detached(priority: .userInitiated, operation: databaseKeyProvider)
            databaseKeyTask = task
        }

        do {
            let key = try await withCheckedThrowingContinuation { continuation in
                let gate = DatabaseKeyContinuation(continuation)
                Task.detached(priority: .userInitiated) {
                    do {
                        gate.resume(with: .success(try await task.value))
                    } catch {
                        gate.resume(with: .failure(error))
                    }
                }
                Task.detached(priority: .utility) {
                    try? await Task.sleep(for: timeout)
                    gate.resume(with: .failure(BackendError.databaseKeyTimedOut))
                }
            }
            databaseKeyTask = nil
            return key
        } catch BackendError.databaseKeyTimedOut {
            throw BackendError.databaseKeyTimedOut
        } catch {
            databaseKeyTask = nil
            throw error
        }
    }

    func restart() async throws {
        let previous = process
        closeInputPipe()

        if let previous, previous.isRunning {
            for _ in 0..<100 {
                if !previous.isRunning { break }
                try await Task.sleep(for: .milliseconds(50))
            }
            if previous.isRunning {
                previous.terminate()
                for _ in 0..<60 {
                    if !previous.isRunning { break }
                    try await Task.sleep(for: .milliseconds(50))
                }
            }
            guard !previous.isRunning else { throw BackendError.helperDidNotStop }
        }

        if process === previous { process = nil }
        try await start()
    }

    private func setCloseOnExec(_ descriptor: Int32) throws {
        let flags = fcntl(descriptor, F_GETFD)
        guard flags >= 0, fcntl(descriptor, F_SETFD, flags | FD_CLOEXEC) >= 0 else {
            throw BackendError.couldNotSecurePipe
        }
    }
}

private final class DatabaseKeyContinuation: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Data, Error>?

    init(_ continuation: CheckedContinuation<Data, Error>) {
        self.continuation = continuation
    }

    func resume(with result: Result<Data, Error>) {
        lock.lock()
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume(with: result)
    }
}

enum BackendError: Error, LocalizedError {
    case helperMissing
    case helperDidNotStop
    case invalidDatabaseKey
    case couldNotSecurePipe
    case databaseKeyTimedOut

    var errorDescription: String? {
        switch self {
        case .databaseKeyTimedOut:
            return "MessengerNative could not read its local encryption key from Keychain. Check that your login keychain is unlocked, then retry."
        default:
            return nil
        }
    }
}
