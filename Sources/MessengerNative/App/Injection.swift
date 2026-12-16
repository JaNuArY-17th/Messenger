#if DEBUG && INJECTION
import SwiftUI

/// Invalidate mounted views without replacing the window or its model.
@MainActor
final class InjectionObserver: ObservableObject {
    static let shared = InjectionObserver()

    private init() {
        NotificationCenter.default.addObserver(
            self, selector: #selector(didInject),
            name: Notification.Name("INJECTION_BUNDLE_NOTIFICATION"), object: nil
        )
    }

    @objc private nonisolated func didInject() {
        Task { @MainActor in
            self.objectWillChange.send()
        }
    }

    static func start() {
        _ = shared
        let path = "/Applications/InjectionIII.app/Contents/Resources/macOSInjection.bundle"
        guard Bundle(path: path)?.load() == true else {
            NSLog("Could not load InjectionIII at %@", path)
            return
        }
    }
}
#endif
