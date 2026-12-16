import AppKit
import SwiftUI

@main
struct MessengerNativeApp: App {
    @State private var store = MessengerStore()
    @State private var backendProcess = BackendProcess.shared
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
    }

    var body: some Scene {
        WindowGroup("Messenger", id: "main") {
            MainSplitView(
                store: store,
                appearanceColorScheme: $appearanceColorScheme,
                liquidGlassEnabled: $liquidGlassEnabled
            )
                .frame(minWidth: 800, minHeight: 540)
                .tint(store.accentTheme.color)
                .environment(\.font, .googleSans(size: 13))
                .environment(\.liquidGlassEnabled, liquidGlassEnabled)
                .preferredColorScheme(preferredColorScheme)
                .task {
                    do {
                        try await backendProcess.start()
                        if let socketPath = backendProcess.socketPath {
                            await store.restoreNativeSession(socketPath: socketPath)
                        }
                    } catch {
                        store.authState = .needsAuth(AuthPromptInfo(
                            stage: "error",
                            title: "Messenger backend unavailable",
                            message: "Unlock your macOS login keychain, then try signing in again.",
                            errorMessage: error.localizedDescription
                        ))
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                    backendProcess.stop()
                }
                .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)) { _ in
                    // Resume the Messenger connection promptly after macOS wakes.
                    if store.authState == .ready {
                        store.forceSync()
                    }
                }
        }
        .windowStyle(.hiddenTitleBar)
        .windowToolbarStyle(.unifiedCompact)
        .defaultSize(width: 1100, height: 720)
        .commands {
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
                    store.forceSync()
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
                SolarIcon(name: store.unreadTotalCount > 0 ? .chatRoundUnread : .chatRound, size: 16)
                if store.unreadTotalCount > 0 {
                    Text("\(store.unreadTotalCount)")
                        .font(.googleSans(size: 11).monospacedDigit())
                }
            }
        }
        .menuBarExtraStyle(.window)
    }
}
