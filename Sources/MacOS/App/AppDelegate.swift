import AppKit
import Foundation

enum BackgroundTerminationDecision: Equatable, Sendable {
    case allowTermination
    case hideToBackground
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    static weak var shared: AppDelegate?

    static let keepRunningKey = "messenger.background.keepRunning"
    static let hideDockIconKey = "messenger.background.hideDockIcon"
    static let mainWindowToolbarIdentifier = NSToolbar.Identifier("MessengerMainWindowToolbar")

    static var keepRunningInBackground: Bool {
        if UserDefaults.standard.object(forKey: keepRunningKey) == nil {
            return true
        }
        return UserDefaults.standard.bool(forKey: keepRunningKey)
    }

    static var hideDockIconInBackground: Bool {
        if UserDefaults.standard.object(forKey: hideDockIconKey) == nil {
            return true
        }
        return UserDefaults.standard.bool(forKey: hideDockIconKey)
    }

    static func terminationDecision(
        keepRunningInBackground: Bool,
        allowTermination: Bool,
        isSystemPowerOff: Bool
    ) -> BackgroundTerminationDecision {
        if allowTermination || isSystemPowerOff || !keepRunningInBackground {
            return .allowTermination
        }
        return .hideToBackground
    }

    var onOpenMainWindow: (@MainActor () -> Void)?

    private weak var mainWindow: NSWindow?
    private var mainWindowCloseObserver: NSObjectProtocol?
    private var allowTermination = false
    private var isSystemPowerOff = false
    private var powerOffObserver: NSObjectProtocol?

    override init() {
        super.init()
        Self.shared = self
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Self.shared = self
        powerOffObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willPowerOffNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.isSystemPowerOff = true
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let powerOffObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(powerOffObserver)
            self.powerOffObserver = nil
        }
        if let mainWindowCloseObserver {
            NotificationCenter.default.removeObserver(mainWindowCloseObserver)
            self.mainWindowCloseObserver = nil
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let decision = Self.terminationDecision(
            keepRunningInBackground: Self.keepRunningInBackground,
            allowTermination: allowTermination,
            isSystemPowerOff: isSystemPowerOff
        )
        switch decision {
        case .hideToBackground:
            enterBackgroundMode()
            return .terminateCancel
        case .allowTermination:
            return .terminateNow
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        exitBackgroundMode(openWindowIfNeeded: true)
        return false
    }

    func registerMainWindow(_ window: NSWindow) {
        if mainWindow === window { return }
        if let mainWindowCloseObserver {
            NotificationCenter.default.removeObserver(mainWindowCloseObserver)
            self.mainWindowCloseObserver = nil
        }
        mainWindow = window
        mainWindowCloseObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: window,
            queue: .main
        ) { [weak self, weak window] _ in
            MainActor.assumeIsolated {
                guard let self, let window else { return }
                self.unregisterMainWindow(window)
            }
        }
    }

    func unregisterMainWindow(_ window: NSWindow) {
        guard mainWindow === window else { return }
        if let mainWindowCloseObserver {
            NotificationCenter.default.removeObserver(mainWindowCloseObserver)
            self.mainWindowCloseObserver = nil
        }
        mainWindow = nil
    }

    static func isMainWorkspaceWindow(_ window: NSWindow) -> Bool {
        window.toolbar?.identifier == mainWindowToolbarIdentifier
    }

    static func resolveMainWindow(
        from windows: [NSWindow],
        registered: NSWindow? = nil
    ) -> NSWindow? {
        if let registered, windows.contains(where: { $0 === registered }) {
            return registered
        }
        return windows.first(where: { $0.isVisible && isMainWorkspaceWindow($0) })
    }

    func prepareForTermination() {
        allowTermination = true
    }

    func requestFullQuit() {
        allowTermination = true
        NSApp.terminate(nil)
    }

    func enterBackgroundMode() {
        for window in NSApp.windows where window.canBecomeMain || window.title == "Settings" {
            window.orderOut(nil)
        }
        if Self.hideDockIconInBackground, NSApp.activationPolicy() != .accessory {
            NSApp.setActivationPolicy(.accessory)
        }
    }

    func exitBackgroundMode(openWindowIfNeeded: Bool = true) {
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
        }
        NSApp.activate(ignoringOtherApps: true)
        if let window = Self.resolveMainWindow(from: NSApp.windows, registered: mainWindow) {
            if window.isMiniaturized {
                window.deminiaturize(nil)
            }
            window.makeKeyAndOrderFront(nil)
        } else if openWindowIfNeeded {
            onOpenMainWindow?()
        }
    }
}
