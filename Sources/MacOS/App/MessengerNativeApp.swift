import AppKit
import SwiftUI

@main
struct MessengerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @Environment(\.openWindow) private var openWindow
    @State private var store = WorkspaceStore()
    @State private var calls = CallCoordinator()
    @State private var backendProcess = BackendProcess.shared
    @State private var updates = AppUpdateController()
    @State private var zaloFloatingChat = ZaloFloatingChatController()
    @AppStorage("zalo.floatingChat.enabled") private var zaloFloatingChatEnabled = false
    @AppStorage("messenger.appearance.colorScheme") private var appearanceColorScheme = AppearanceColorScheme.system.rawValue
    @AppStorage("messenger.appearance.liquidGlassEnabled") private var liquidGlassEnabled = false
    @AppStorage("messenger.notifications.onboardingShown") private var hasShownNotificationPrompt = false
    @AppStorage("messenger.fullDiskAccess.onboardingShown") private var hasShownFullDiskAccessPrompt = false
    @State private var showNotificationPermissionPrompt = false
    @State private var showFullDiskAccessPrompt = false

    private var preferredColorScheme: ColorScheme? {
        AppearanceColorScheme(rawValue: appearanceColorScheme)?.preferredColorScheme
    }

    init() {
        #if DEBUG && INJECTION
        InjectionObserver.start()
        #endif
        GoogleSansFont.registerBundledFaces()
        AppFontManager.shared.registerAllStoredFonts()
        MetaEmojiStore.preloadInBackground()
    }

    var body: some Scene {
        WindowGroup("Messenger", id: "main") {
            MainSplitView(
                store: store,
                appearanceColorScheme: $appearanceColorScheme,
                liquidGlassEnabled: $liquidGlassEnabled
            )
                .frame(minWidth: 1060, minHeight: 580)
                .environment(calls)
                .environment(updates)
                .tint(store.accentTheme.color)
                .environment(\.font, .googleSans(size: 13))
                .environment(\.liquidGlassEnabled, liquidGlassEnabled)
                .preferredColorScheme(preferredColorScheme)
                .task {
                    await VideoDiskCache.shared.cleanupOrphanedTempFiles()
                    await VideoDiskCache.shared.pruneIfNeeded()
                }
                .task {
                    await checkFirstLaunchNotificationPrompt()
                }
                .task {
                    appDelegate.onOpenMainWindow = { [openWindow] in
                        openWindow(id: "main")
                    }
                    await store.startSession()
                    NotificationManager.shared.updateDockBadge(unreadCount: store.totalUnreadCount)
                    updateZaloFloatingChat()
                }
                .sheet(isPresented: $showNotificationPermissionPrompt, onDismiss: {
                    checkFirstLaunchFullDiskAccessPrompt()
                }) {
                    NotificationPermissionPromptSheet(
                        l10n: store.l10n,
                        accent: store.accentTheme.color,
                        onAllow: {
                            hasShownNotificationPrompt = true
                            showNotificationPermissionPrompt = false
                            Task { @MainActor in
                                NSApp.activate(ignoringOtherApps: true)
                                _ = await NotificationManager.shared.requestAuthorizationFromUser()
                            }
                        },
                        onLater: {
                            hasShownNotificationPrompt = true
                            showNotificationPermissionPrompt = false
                        }
                    )
                    .environment(\.font, .googleSans(size: 13))
                    .preferredColorScheme(preferredColorScheme)
                }
                .sheet(isPresented: $showFullDiskAccessPrompt) {
                    FullDiskAccessPermissionPromptSheet(
                        l10n: store.l10n,
                        accent: store.accentTheme.color,
                        onOpenSettings: {
                            hasShownFullDiskAccessPrompt = true
                            showFullDiskAccessPrompt = false
                            DefaultBrowserCookieImportService.openFullDiskAccessSettings()
                        },
                        onLater: {
                            hasShownFullDiskAccessPrompt = true
                            showFullDiskAccessPrompt = false
                        }
                    )
                    .environment(\.font, .googleSans(size: 13))
                    .preferredColorScheme(preferredColorScheme)
                }
                .onChange(of: zaloFloatingChatEnabled) { _, _ in updateZaloFloatingChat() }
                .onChange(of: store.zaloSession?.account) { _, _ in updateZaloFloatingChat() }
                .onChange(of: store.callAccounts, initial: true) { _, accounts in
                    calls.reconcile(accounts: accounts)
                }
                .onChange(of: store.totalUnreadCount, initial: true) { _, count in
                    NotificationManager.shared.updateDockBadge(unreadCount: count)
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    NotificationManager.shared.updateDockBadge(unreadCount: store.totalUnreadCount)
                    Task { await NotificationManager.shared.refreshAuthorizationStatus() }
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                    calls.stop()
                    zaloFloatingChat.close()
                    store.stopProviders()
                    backendProcess.stop()
                }
                .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)) { _ in
                    updates.probe()
                    // Resume the Messenger connection promptly after macOS wakes.
                    store.syncConnectedProviders()
                    calls.reconcile(accounts: store.callAccounts)
                }
        }
        .windowStyle(.hiddenTitleBar)
        .windowToolbarStyle(.unifiedCompact)
        .defaultSize(width: 1260, height: 760)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button(store.l10n.menu.aboutMessenger) {
                    let options: [NSApplication.AboutPanelOptionKey: Any] = [.applicationVersion: AppVersion.displayName]
                    NSApp.orderFrontStandardAboutPanel(options: options)
                }
                Button(store.l10n.menu.checkForUpdates) { updates.checkForUpdates() }
            }
            CommandMenu(store.l10n.menu.calls) {
                ForEach(store.callAccounts, id: \.self) { account in
                    Button(store.l10n.menu.callSession(account.provider.title)) {
                        calls.reconcile(accounts: store.callAccounts)
                        NotificationManager.shared.requestAuthorizationIfNeeded()
                        calls.show(account)
                    }
                }
                if store.callAccounts.isEmpty {
                    Text(store.l10n.menu.noConnectedCallAccounts)
                }
            }
            CommandGroup(after: .sidebar) {
                Button(store.l10n.menu.quickSwitcher) {
                    store.showQuickSwitcher = true
                }
                .keyboardShortcut("k", modifiers: .command)

                Button(store.l10n.menu.searchConversations) {
                    store.searchFocusTrigger += 1
                }
                .keyboardShortcut("f", modifiers: .command)

                Button(store.l10n.menu.syncMessages) {
                    store.syncConnectedProviders()
                }
                .keyboardShortcut("r", modifiers: .command)

                Divider()

                ForEach(1...9, id: \.self) { idx in
                    Button(store.l10n.menu.conversationIndex(idx)) {
                        store.selectThreadByIndex(idx - 1)
                    }
                    .keyboardShortcut(KeyEquivalent(Character("\(idx)")), modifiers: .command)
                }
            }
        }

        Settings {
            SettingsView(
                store: store,
                appearanceColorScheme: $appearanceColorScheme,
                liquidGlassEnabled: $liquidGlassEnabled
            )
                .environment(\.font, .googleSans(size: 13))
                .environment(\.liquidGlassEnabled, liquidGlassEnabled)
                .preferredColorScheme(preferredColorScheme)
        }

        MenuBarExtra {
            MenuBarContentView(store: store)
                .environment(\.font, .googleSans(size: 13))
                .environment(\.liquidGlassEnabled, liquidGlassEnabled)
                .preferredColorScheme(preferredColorScheme)
        } label: {
            HStack(spacing: 3) {
                SolarIcon(name: store.totalUnreadCount > 0 ? .chatRoundUnread : .chatRound, size: 16)
                if store.totalUnreadCount > 0 {
                    Text("\(store.totalUnreadCount)")
                        .font(.googleSans(size: 11).monospacedDigit())
                }
            }
        }
        .menuBarExtraStyle(.window)
    }

    private func updateZaloFloatingChat() {
        zaloFloatingChat.update(enabled: zaloFloatingChatEnabled, store: store, calls: calls, liquidGlass: liquidGlassEnabled)
    }

    @MainActor
    private func checkFirstLaunchNotificationPrompt() async {
        guard NotificationManager.shared.isBundledApp else { return }
        let status = await NotificationManager.shared.refreshAuthorizationStatus()
        if !hasShownNotificationPrompt && status == .notDetermined {
            showNotificationPermissionPrompt = true
        } else {
            if !hasShownNotificationPrompt {
                hasShownNotificationPrompt = true
            }
            checkFirstLaunchFullDiskAccessPrompt()
        }
    }

    @MainActor
    private func checkFirstLaunchFullDiskAccessPrompt() {
        guard NotificationManager.shared.isBundledApp else { return }
        guard !hasShownFullDiskAccessPrompt else { return }
        if DefaultBrowserCookieImportService.hasFullDiskAccess() {
            hasShownFullDiskAccessPrompt = true
        } else {
            showFullDiskAccessPrompt = true
        }
    }
}

private struct FullDiskAccessPermissionPromptSheet: View {
    let l10n: L10n
    let accent: Color
    let onOpenSettings: () -> Void
    let onLater: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            ZStack {
                Circle()
                    .fill(accent.opacity(0.14))
                    .frame(width: 56, height: 56)
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(accent)
            }
            .padding(.top, 4)

            VStack(spacing: 6) {
                Text(l10n.auth.fdaPromptTitle)
                    .font(.googleSans(size: 17, weight: .semibold))
                    .multilineTextAlignment(.center)
                Text(l10n.auth.fdaPromptMessage)
                    .font(.googleSans(size: 13))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 10) {
                Button(l10n.auth.fdaPromptLater) {
                    onLater()
                }
                .keyboardShortcut(.cancelAction)
                .controlSize(.large)

                Button(l10n.auth.fdaPromptOpenSettings) {
                    onOpenSettings()
                }
                .buttonStyle(.borderedProminent)
                .tint(accent)
                .keyboardShortcut(.defaultAction)
                .controlSize(.large)
            }
            .padding(.top, 4)
        }
        .padding(24)
        .frame(width: 380)
        .interactiveDismissDisabled()
    }
}

private struct NotificationPermissionPromptSheet: View {
    let l10n: L10n
    let accent: Color
    let onAllow: () -> Void
    let onLater: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            ZStack {
                Circle()
                    .fill(accent.opacity(0.14))
                    .frame(width: 56, height: 56)
                Image(systemName: "bell.badge.fill")
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(accent)
            }
            .padding(.top, 4)

            VStack(spacing: 6) {
                Text(l10n.notificationPromptTitle)
                    .font(.googleSans(size: 17, weight: .semibold))
                    .multilineTextAlignment(.center)
                Text(l10n.notificationPromptMessage)
                    .font(.googleSans(size: 13))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 10) {
                Button(l10n.notificationPromptLaterButton) {
                    onLater()
                }
                .keyboardShortcut(.cancelAction)
                .controlSize(.large)

                Button(l10n.requestNotificationPermissionButton) {
                    onAllow()
                }
                .buttonStyle(.borderedProminent)
                .tint(accent)
                .keyboardShortcut(.defaultAction)
                .controlSize(.large)
            }
            .padding(.top, 4)
        }
        .padding(24)
        .frame(width: 380)
        .interactiveDismissDisabled()
    }
}
