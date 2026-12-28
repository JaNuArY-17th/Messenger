import SwiftUI

@MainActor
final class WhatsAppAdapter: MessagingProvider {
    let id = MessagingProviderID.whatsapp
    let store = WhatsAppStore()
    var session: any MessagingSession { store }
    var capabilities: MessagingCapabilities { .whatsapp }
    var inboxConversations: [Conversation] { store.threads }
    var accountID: MessagingAccountID? {
        store.account.map { MessagingAccountID(provider: id, value: $0) }
    }

    func conversationURL(for href: String) -> URL? {
        guard let url = URL(string: href) else { return nil }
        if url.scheme == "whatsapp" { return url }
        if url.scheme == "https", (url.host == "wa.me" || url.host == "chat.whatsapp.com") { return url }
        return nil
    }

    func profileURL(for href: String) -> URL? { conversationURL(for: href) }

    func stop() { store.stop() }
    func start() async { await store.start() }

    func authenticationView() -> AnyView {
        AnyView(WhatsAppConnectView(store: store))
    }

    func settingsView(onRestore: @escaping @MainActor () -> Void) -> AnyView? {
        AnyView(WhatsAppEngineSettingsView(store: store))
    }

    func restoreView() -> AnyView { AnyView(EmptyView()) }
}

private struct WhatsAppEngineSettingsView: View {
    @Bindable var store: WhatsAppStore
    @AppStorage(SettingsService.PrefKey.appLanguage) private var appLanguageRaw = AppLanguage.system.rawValue
    @Environment(\.colorScheme) private var colorScheme
    @State private var showUnlinkConfirm = false

    private var l10n: L10n { L10n(language: AppLanguage(rawValue: appLanguageRaw) ?? .system) }
    private var wa: L10n.WhatsApp { l10n.whatsapp }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            SettingsCard(title: "WhatsApp") {
                SettingsRow(
                    title: l10n.common.account,
                    subtitle: store.profile?.name ?? store.phone ?? store.account ?? wa.settingsAccountSubtitleDefault
                ) {
                    SettingsMetricBadge(
                        value: store.threads.isEmpty
                            ? wa.settingsActive
                            : wa.settingsChatsCount(store.threads.count)
                    )
                }

                if let sync = store.historySync {
                    SettingsRowDivider()
                    SettingsRow(
                        title: wa.settingsHistorySync,
                        subtitle: "\(wa.syncStatus(sync.phase)) • \(wa.syncChatsCount(sync.syncedChats ?? 0)), \(wa.syncMessagesCount(sync.syncedMessages ?? 0))"
                    ) {
                        SettingsActionPill(title: wa.settingsRefresh, accent: WhatsAppConnectView.accentText(for: colorScheme)) {
                            Task { await store.refreshSyncStatus() }
                        }
                    }
                }

                SettingsRowDivider()

                SettingsRow(
                    title: wa.settingsDefaultTimer,
                    subtitle: wa.settingsDefaultTimerSubtitle
                ) {
                    SettingsMenuPill(
                        options: WhatsAppDisappearingTimer.allCases.map { ($0, $0.localizedTitle(wa)) },
                        selection: WhatsAppDisappearingTimer.closest(to: store.defaultEphemeralSeconds),
                        accent: WhatsAppConnectView.accentText(for: colorScheme)
                    ) { timer in
                        Task { await store.updateDefaultDisappearing(seconds: timer.rawValue) }
                    }
                }

                SettingsRowDivider()

                SettingsRow(
                    title: wa.settingsLabels,
                    subtitle: wa.settingsLabelsCount(store.labels.count)
                ) {
                    SettingsActionPill(title: wa.settingsRefresh, accent: WhatsAppConnectView.accentText(for: colorScheme)) {
                        Task { await store.refreshLabels() }
                    }
                }

                SettingsRowDivider()

                SettingsRow(title: wa.settingsLinkedSession) {
                    SettingsDestructivePill(title: wa.settingsUnlink) {
                        showUnlinkConfirm = true
                    }
                }
            }

            SettingsCard(title: wa.settingsLinkedDevices(store.linkedDevices.count)) {
                if store.linkedDevices.isEmpty {
                    SettingsRow(
                        title: wa.settingsNoDevices,
                        subtitle: wa.settingsNoDevicesSubtitle
                    ) {
                        SettingsActionPill(title: wa.settingsRefresh, accent: WhatsAppConnectView.accentText(for: colorScheme)) {
                            Task { await store.refreshPrivacyAndDirectory() }
                        }
                    }
                } else {
                    ForEach(Array(store.linkedDevices.enumerated()), id: \.element.id) { index, device in
                        if index > 0 { SettingsRowDivider() }
                        SettingsRow(
                            title: wa.settingsDeviceTitle(Int(device.deviceId)),
                            subtitle: device.jid
                        ) {
                            SettingsMetricBadge(value: device.server)
                        }
                    }
                }
            }

            WhatsAppPrivacyDirectoryView(store: store)
        }
        .alert(wa.settingsUnlinkTitle, isPresented: $showUnlinkConfirm) {
            Button(l10n.common.cancel, role: .cancel) {}
            Button(wa.settingsUnlink, role: .destructive) {
                store.signOut()
            }
        } message: {
            Text(wa.settingsUnlinkMessage)
        }
        .task {
            await store.refreshPrivacyAndDirectory()
            await store.refreshDefaultDisappearing()
        }
    }
}
