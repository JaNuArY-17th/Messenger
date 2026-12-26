import AppKit
import Observation
import Sparkle

/// Check quietly for updates and show Sparkle's installer when the user selects one.
@MainActor
@Observable
final class AppUpdateController: NSObject, SPUUpdaterDelegate {
    private(set) var availableVersion: String?
    @ObservationIgnored private var controller: SPUStandardUpdaterController!
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var lastProbe: Date?

    override init() {
        super.init()
        controller = SPUStandardUpdaterController(
            startingUpdater: true, updaterDelegate: self, userDriverDelegate: nil
        )
        guard Bundle.main.bundleIdentifier == "com.local.messengernative" else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 6 * 60 * 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.probe() }
        }
        Task { @MainActor [weak self] in self?.probe() }
    }

    func probe() {
        guard let updater = controller?.updater, !updater.sessionInProgress else { return }
        if let lastProbe, Date().timeIntervalSince(lastProbe) < 15 * 60 { return }
        lastProbe = Date()
        updater.checkForUpdateInformation()
    }

    func checkForUpdates() { installUpdate() }

    func installUpdate() {
        guard controller.updater.canCheckForUpdates else { return }
        controller.checkForUpdates(nil)
    }

    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        availableVersion = item.displayVersionString
    }

    func updaterDidNotFindUpdate(_ updater: SPUUpdater, error: Error) {
        availableVersion = nil
    }

    func updaterWillRelaunchApplication(_ updater: SPUUpdater) {
        AppDelegate.shared?.prepareForTermination()
    }
}
