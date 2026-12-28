import AppKit
import Foundation

enum DefaultBrowserCookieImportService {
    enum ImportStatus: Sendable, Equatable {
        case reading
        case waiting
    }

    enum ImportError: LocalizedError, Equatable {
        case unsupportedProvider
        case helperNotFound
        case permissionDenied
        case keychainDenied
        case helperFailed(String)
        case invalidCookies

        var errorDescription: String? {
            switch self {
            case .unsupportedProvider:
                return "Browser cookie import is not supported for this provider."
            case .helperNotFound:
                return "The bundled Messenger backend helper was not found."
            case .permissionDenied:
                return "macOS blocked access to browser cookies. Grant Full Disk Access to Messenger in System Settings, then try again."
            case .keychainDenied:
                return "Keychain access to browser Safe Storage was denied or timed out. Click Allow on the macOS prompt and try again."
            case .helperFailed(let message):
                return message.isEmpty ? "Could not capture cookies from the default browser." : message
            case .invalidCookies:
                return "Browser cookies did not contain a valid session."
            }
        }
    }

    static func classifyHelperError(_ stderr: String) -> ImportError {
        let trimmed = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("permission_denied:") {
            return .permissionDenied
        }
        if trimmed.hasPrefix("keychain_denied:") {
            return .keychainDenied
        }
        return .helperFailed(trimmed)
    }

    @MainActor
    static func openFullDiskAccessSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
    }

    static func hasFullDiskAccess() -> Bool {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let probeDirs = [
            "\(home)/Library/Application Support/Microsoft Edge",
            "\(home)/Library/Application Support/Google/Chrome",
            "\(home)/Library/Application Support/BraveSoftware/Brave-Browser",
            "\(home)/Library/Containers/com.apple.Safari/Data/Library/Cookies",
        ]
        var sawProtectedDir = false
        for path in probeDirs {
            do {
                _ = try FileManager.default.contentsOfDirectory(atPath: path)
                return true
            } catch let error as NSError {
                if error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoPermissionError {
                    sawProtectedDir = true
                } else if error.domain == NSPOSIXErrorDomain && error.code == Int(EPERM) {
                    sawProtectedDir = true
                }
            }
        }
        return !sawProtectedDir
    }

    static func siteName(for provider: MessagingProviderID) -> String? {
        switch provider {
        case .messenger: "messenger"
        case .instagram: "instagram"
        case .zalo: nil
        case .telegram: nil
        case .whatsapp: nil
        }
    }

    static func siteURL(for provider: MessagingProviderID) -> URL? {
        switch provider {
        case .messenger: URL(string: "https://www.messenger.com/")
        case .instagram: URL(string: "https://www.instagram.com/")
        case .zalo: nil
        case .telegram: nil
        case .whatsapp: nil
        }
    }

    @MainActor
    static func resolveDefaultBrowserApp(for url: URL) -> URL? {
        NSWorkspace.shared.urlForApplication(toOpen: url)
    }

    static func buildHelperArguments(site: String, browserAppURL: URL?) -> [String] {
        var args = ["cookie-import", "--from-default-browser", "--site", site]
        if let path = browserAppURL?.path, !path.isEmpty {
            args.append(contentsOf: ["--browser-app", path])
        }
        return args
    }

    @MainActor
    static func validateCookies(from rawJSON: String, for provider: MessagingProviderID) -> [String: String]? {
        let parsed = AuthService.parseSessionCookies(from: rawJSON)
        switch provider {
        case .messenger:
            return AuthService.validatedMessengerCookies(parsed)
        case .instagram:
            return InstagramStore.validatedCookies(parsed)
        case .zalo:
            return nil
        case .telegram:
            return nil
        case .whatsapp:
            return nil
        }
    }

    @MainActor
    static func importCookies(
        for provider: MessagingProviderID,
        onStatus: @MainActor @escaping (ImportStatus) -> Void = { _ in }
    ) async throws -> [String: String] {
        guard let site = siteName(for: provider),
              let url = siteURL(for: provider) else {
            throw ImportError.unsupportedProvider
        }
        guard let helperURL = MessengerStore.locateBackendHelper() else {
            throw ImportError.helperNotFound
        }

        let browserAppURL = resolveDefaultBrowserApp(for: url)
        let args = buildHelperArguments(site: site, browserAppURL: browserAppURL)
        onStatus(.reading)

        let waitingTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(1500))
            guard !Task.isCancelled else { return }
            onStatus(.waiting)
        }
        defer { waitingTask.cancel() }

        let controller = MessengerStore.CookieGrabberProcessController()
        let result = await withTaskCancellationHandler {
            await Task.detached(priority: .userInitiated) { () -> (Int32, String, String) in
                MessengerStore.runCookieGrabberProcess(
                    helperURL: helperURL,
                    mode: "",
                    arguments: args,
                    controller: controller
                )
            }.value
        } onCancel: {
            controller.cancel()
        }

        try Task.checkCancellation()

        let (status, stdout, stderr) = result
        guard status == 0 else {
            throw classifyHelperError(stderr)
        }
        guard let valid = validateCookies(from: stdout, for: provider) else {
            throw ImportError.invalidCookies
        }
        return valid
    }
}
