import Foundation
import Observation
import ServiceManagement

@MainActor
@Observable
final class LoginItemManager {
    static let shared = LoginItemManager()

    let isBundledApp: Bool
    private(set) var isEnabled: Bool = false
    private(set) var requiresApproval: Bool = false
    private(set) var lastError: String?

    private init() {
        self.isBundledApp = Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
        refresh()
    }

    func refresh() {
        guard isBundledApp else {
            isEnabled = false
            requiresApproval = false
            return
        }
        let status = SMAppService.mainApp.status
        isEnabled = (status == .enabled)
        requiresApproval = (status == .requiresApproval)
    }

    func setEnabled(_ enabled: Bool) {
        guard isBundledApp else { return }
        lastError = nil
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            lastError = error.localizedDescription
        }
        refresh()
    }
}
