import AppKit
import Foundation

enum SafeURLOpener {
    static func isAllowedExternalURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty else {
            return false
        }
        return true
    }

    @discardableResult
    static func open(_ url: URL) -> Bool {
        guard isAllowedExternalURL(url) else { return false }
        return NSWorkspace.shared.open(url)
    }
}
