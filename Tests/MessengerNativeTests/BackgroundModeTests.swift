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
}
