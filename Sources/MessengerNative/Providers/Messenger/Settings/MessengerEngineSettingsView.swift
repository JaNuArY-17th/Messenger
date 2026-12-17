import SwiftUI

struct MessengerEngineSettingsView: View {
    @Bindable var store: MessengerStore
    let onRestore: @MainActor () -> Void
    @Environment(\.liquidGlassEnabled) private var glassIsEnabled
    @Environment(\.colorScheme) private var colorScheme
    @State private var backendHealth = "Not checked"
    @State private var isCheckingBackend = false
    private var accent: Color { store.accentTheme.color }

    var body: some View { engineContent }

    // MARK: - Engine Tab

    private var engineContent: some View {
        VStack(alignment: .leading, spacing: 18) {
            settingsCard(title: "Local Backend") {
                settingsRow(title: "Cached Threads") {
                    metricBadge("\(store.threads.count)")
                }

                rowDivider

                settingsRow(title: "Cached Messages") {
                    metricBadge("\(store.messagesByThread.values.reduce(0) { $0 + $1.count })")
                }

                rowDivider

                settingsRow(
                    title: "Thread Backfill Pages",
                    subtitle: "Status: \(store.threadBackfillStatus)\(store.threadBackfillPagesLoaded > 0 ? " (\(store.threadBackfillPagesLoaded) pages)" : "")"
                ) {
                    Picker("", selection: Binding(
                        get: { store.threadBackfillBatchCount },
                        set: { store.updateThreadBackfillSettings(batchCount: $0, batchDelayMs: store.threadBackfillDelayMs) }
                    )) {
                        Text("Unlimited (-1)").tag(-1)
                        Text("Off (0)").tag(0)
                        Text("5 pages").tag(5)
                        Text("10 pages").tag(10)
                        Text("25 pages").tag(25)
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(width: 140)
                }

                rowDivider

                settingsRow(
                    title: "Backfill Delay",
                    subtitle: "Pause between pages to avoid Meta rate limits"
                ) {
                    Picker("", selection: Binding(
                        get: { store.threadBackfillDelayMs },
                        set: { store.updateThreadBackfillSettings(batchCount: store.threadBackfillBatchCount, batchDelayMs: $0) }
                    )) {
                        Text("1s").tag(1000)
                        Text("2s (Default)").tag(2000)
                        Text("3s").tag(3000)
                        Text("5s").tag(5000)
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(width: 140)
                }

                rowDivider

                settingsRow(title: "Connection", subtitle: backendHealth) {
                    actionPill(isCheckingBackend ? "Checking…" : "Check Backend", emphasized: !isCheckingBackend) {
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

            settingsCard(title: "Session & Maintenance") {
                settingsRow(title: "Backend Actions") {
                    HStack(spacing: 8) {
                        actionPill("Force Sync") { store.forceSync() }
                        actionPill("Clear Image Cache") { NativeMediaCache.shared.clear() }
                    }
                }

                rowDivider

                settingsRow(title: "Encrypted History") {
                    actionPill("Restore Encrypted Messages", emphasized: true) {
                        onRestore()
                    }
                }

                rowDivider

                settingsRow(title: "Account Session") {
                    Button {
                        store.signOut()
                    } label: {
                        Text("Sign Out")
                            .font(.googleSans(size: 12, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 6)
                            .background(Color.red.opacity(0.88), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func settingsCard<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.googleSans(size: 12.5, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)

            VStack(spacing: 0) {
                content()
            }
            .background(
                Color.primary.opacity(colorScheme == .dark ? 0.055 : 0.035),
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
            .overlay {
                if glassIsEnabled {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color.white.opacity(colorScheme == .dark ? 0.10 : 0.32), lineWidth: 0.75)
                }
            }
        }
    }

    private func settingsRow<Control: View>(
        title: String,
        subtitle: String? = nil,
        badge: String? = nil,
        @ViewBuilder control: () -> Control
    ) -> some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(title)
                        .font(.googleSans(size: 13, weight: .medium))
                        .foregroundStyle(.primary)

                    if let badge {
                        Text(badge)
                            .font(.googleSans(size: 11, weight: .semibold))
                            .foregroundStyle(accent)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(accent.opacity(0.12), in: Capsule())
                    }
                }

                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.googleSans(size: 11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: 12)

            control()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }

    private var rowDivider: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.065))
            .frame(height: 0.5)
            .padding(.horizontal, 14)
    }

    private func metricBadge(_ value: String) -> some View {
        Text(value)
            .font(.googleSans(size: 12, weight: .semibold).monospacedDigit())
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.06), in: Capsule())
    }

    private func actionPill(_ title: String, emphasized: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.googleSans(size: 12, weight: .semibold))
                .foregroundStyle(emphasized ? accent : .primary.opacity(0.88))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(
                    emphasized
                        ? accent.opacity(colorScheme == .dark ? 0.18 : 0.12)
                        : Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.07),
                    in: Capsule()
                )
        }
        .buttonStyle(.plain)
    }
}
