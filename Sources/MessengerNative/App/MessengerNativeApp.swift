import AppKit
import SwiftUI

@main
struct MessengerApp: App {
    @State private var store = WorkspaceStore()
    @State private var calls = CallCoordinator()
    @State private var backendProcess = BackendProcess.shared
    @State private var updates = AppUpdateController()
    @State private var zaloFloatingChat = ZaloFloatingChatController()
    @AppStorage("zalo.floatingChat.enabled") private var zaloFloatingChatEnabled = false
    @AppStorage("messenger.appearance.colorScheme") private var appearanceColorScheme = AppearanceColorScheme.system.rawValue
    @AppStorage("messenger.appearance.liquidGlassEnabled") private var liquidGlassEnabled = false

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
                    await store.startSession()
                    NotificationManager.shared.updateDockBadge(unreadCount: store.totalUnreadCount)
                    updateZaloFloatingChat()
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
                Button("About Messenger") {
                    let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0.0"
                    let channel = Bundle.main.object(forInfoDictionaryKey: "MessengerReleaseChannel") as? String
                    var options: [NSApplication.AboutPanelOptionKey: Any] = [.applicationVersion: version]
                    if let channel { options[.applicationVersion] = "\(version) (\(channel))" }
                    NSApp.orderFrontStandardAboutPanel(options: options)
                }
                Button("Check for Updates…") { updates.checkForUpdates() }
            }
            CommandMenu("Calls") {
                ForEach(store.callAccounts, id: \.self) { account in
                    Button("\(account.provider.title) call session…") {
                        calls.reconcile(accounts: store.callAccounts)
                        NotificationManager.shared.requestAuthorizationIfNeeded()
                        calls.show(account)
                    }
                }
                if store.callAccounts.isEmpty {
                    Text("No connected call accounts")
                }
            }
            CommandGroup(after: .sidebar) {
                Button("Quick Switcher...") {
                    store.showQuickSwitcher = true
                }
                .keyboardShortcut("k", modifiers: .command)

                Button("Search Conversations") {
                    store.searchFocusTrigger += 1
                }
                .keyboardShortcut("f", modifiers: .command)

                Button("Sync Messages") {
                    store.syncConnectedProviders()
                }
                .keyboardShortcut("r", modifiers: .command)

                Divider()

                ForEach(1...9, id: \.self) { idx in
                    Button("Conversation \(idx)") {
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
}
