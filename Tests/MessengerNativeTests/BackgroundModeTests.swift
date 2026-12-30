import AppKit
import Testing
@testable import MessengerNative

struct BackgroundModeTests {
    @Test @MainActor func hidesToBackgroundOnNormalQuitWhenEnabled() {
        #expect(
            AppDelegate.terminationDecision(
                keepRunningInBackground: true,
                allowTermination: false,
                isSystemPowerOff: false
            ) == .hideToBackground
        )
    }

    @Test @MainActor func terminatesWhenExplicitlyRequestedOrDisabledOrShuttingDown() {
        #expect(
            AppDelegate.terminationDecision(
                keepRunningInBackground: true,
                allowTermination: true,
                isSystemPowerOff: false
            ) == .allowTermination
        )
        #expect(
            AppDelegate.terminationDecision(
                keepRunningInBackground: true,
                allowTermination: false,
                isSystemPowerOff: true
            ) == .allowTermination
        )
        #expect(
            AppDelegate.terminationDecision(
                keepRunningInBackground: false,
                allowTermination: false,
                isSystemPowerOff: false
            ) == .allowTermination
        )
    }

    @Test @MainActor func callPanelWindowCannotBecomeMain() {
        let callWindow = CallPanelWindow(
            contentRect: NSRect(x: 0, y: 0, width: 440, height: 320),
            styleMask: [.borderless, .resizable, .miniaturizable],
            backing: .buffered,
            defer: true
        )
        #expect(callWindow.canBecomeKey)
        #expect(!callWindow.canBecomeMain)
    }

    @Test @MainActor func resolveMainWindowIgnoresCallAndAuxiliaryWindows() {
        let callWindow = CallPanelWindow(
            contentRect: NSRect(x: 0, y: 0, width: 440, height: 320),
            styleMask: [.borderless, .resizable, .miniaturizable],
            backing: .buffered,
            defer: true
        )
        let settingsWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 420),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: true
        )
        settingsWindow.title = "Settings"

        let mainWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1200, height: 760),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: true
        )
        mainWindow.toolbar = NSToolbar(identifier: AppDelegate.mainWindowToolbarIdentifier)

        // When no main window is registered and none is visible, auxiliary windows are never returned.
        #expect(AppDelegate.resolveMainWindow(from: [callWindow, settingsWindow], registered: nil) == nil)
        #expect(AppDelegate.resolveMainWindow(from: [callWindow, settingsWindow, mainWindow], registered: nil) == nil)

        // When registered (e.g. ordered out in background mode), the exact main window is resolved
        // even when CallPanelWindow and Settings appear earlier in NSApp.windows.
        let resolved = AppDelegate.resolveMainWindow(
            from: [callWindow, settingsWindow, mainWindow],
            registered: mainWindow
        )
        #expect(resolved === mainWindow)

        // Once unregistered/closed (not present in windows), nil is returned so a fresh window opens.
        #expect(AppDelegate.resolveMainWindow(from: [callWindow, settingsWindow], registered: mainWindow) == nil)
    }

    @Test @MainActor func applicationShouldHandleReopenReturnsFalseAndOpensMainWindowOnce() {
        let delegate = AppDelegate()
        var openCount = 0
        delegate.onOpenMainWindow = {
            openCount += 1
        }

        let shouldPerformDefaultReopen = delegate.applicationShouldHandleReopen(
            NSApplication.shared,
            hasVisibleWindows: false
        )

        #expect(!shouldPerformDefaultReopen)
        #expect(openCount == 1)
    }
}
