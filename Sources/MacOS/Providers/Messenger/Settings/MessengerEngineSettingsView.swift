import SwiftUI

struct MessengerEngineSettingsView: View {
    @Bindable var store: MessengerStore
    let onRestore: @MainActor () -> Void
    @State private var backendHealth = "Not checked"
    @State private var isCheckingBackend = false
    private var accent: Color { store.accentTheme.color }

    var body: some View { engineContent }

    // MARK: - Engine Tab

    private var engineContent: some View {
        VStack(alignment: .leading, spacing: 18) {
            SettingsCard(title: "Local Backend") {
                SettingsRow(title: "Cached Threads") {
                    SettingsMetricBadge(value: "\(store.threads.count)")
                }

                SettingsRowDivider()

                SettingsRow(title: "Cached Messages") {
                    SettingsMetricBadge(value: "\(store.messagesByThread.values.reduce(0) { $0 + $1.count })")
                }

                SettingsRowDivider()

                SettingsRow(
                    title: "Thread Backfill Pages",
                    subtitle: "Status: \(store.threadBackfillStatus)\(store.threadBackfillPagesLoaded > 0 ? " (\(store.threadBackfillPagesLoaded) pages)" : "")"
                ) {
                    SettingsMenuPill(
                        options: [
                            (-1, "Unlimited (-1)"),
                            (0, "Off (0)"),
                            (5, "5 pages"),
                            (10, "10 pages"),
                            (25, "25 pages")
                        ],
                        selection: store.threadBackfillBatchCount,
                        accent: accent
                    ) { batchCount in
                        store.updateThreadBackfillSettings(batchCount: batchCount, batchDelayMs: store.threadBackfillDelayMs)
                    }
                }

                SettingsRowDivider()

                SettingsRow(
                    title: "Backfill Delay",
                    subtitle: "Pause between pages to avoid Meta rate limits"
                ) {
                    SettingsMenuPill(
                        options: [
                            (1000, "1s"),
                            (2000, "2s (Default)"),
                            (3000, "3s"),
                            (5000, "5s")
                        ],
                        selection: store.threadBackfillDelayMs,
                        accent: accent
                    ) { delayMs in
                        store.updateThreadBackfillSettings(batchCount: store.threadBackfillBatchCount, batchDelayMs: delayMs)
                    }
                }

                SettingsRowDivider()

                SettingsRow(title: "Connection", subtitle: backendHealth) {
                    SettingsActionPill(
                        title: isCheckingBackend ? "Checking…" : "Check Backend",
                        emphasized: !isCheckingBackend,
                        accent: accent
                    ) {
                        guard !isCheckingBackend else { return }
                        isCheckingBackend = true
                        Task { @MainActor in
                            backendHealth = await store.backendHealthSummary()
                            store.refreshThreadBackfillSettings()
                            isCheckingBackend = false
                        }
                    }
                    .disabled(isCheckingBackend)
                }
            }
            .onAppear {
                store.refreshThreadBackfillSettings()
            }

            SettingsCard(title: "Session & Maintenance") {
                SettingsRow(title: "Backend Actions") {
                    HStack(spacing: 8) {
                        SettingsActionPill(title: "Force Sync", accent: accent) { store.forceSync() }
                        SettingsActionPill(title: "Clear Image Cache", accent: accent) { NativeMediaCache.shared.clear() }
                    }
                }

                SettingsRowDivider()

                SettingsRow(title: "Encrypted History") {
                    SettingsActionPill(title: "Restore Encrypted Messages", emphasized: true, accent: accent) {
                        onRestore()
                    }
                }

                SettingsRowDivider()

                SettingsRow(title: "Account Session") {
                    SettingsDestructivePill(title: "Sign Out") {
                        store.signOut()
                    }
                }
            }
        }
    }
}
