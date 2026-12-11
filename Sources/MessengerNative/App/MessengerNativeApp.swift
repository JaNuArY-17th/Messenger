import AppKit
import SwiftUI

@main
struct MessengerNativeApp: App {
    @State private var store = MessengerStore()

    var body: some Scene {
        WindowGroup("MessengerNative", id: "main") {
            MainSplitView(store: store)
                .frame(minWidth: 1060, minHeight: 580)
                .tint(store.accentTheme.color)
                .onOpenURL { url in
                    _ = store.handleIncomingURL(url)
                }
        }
        .handlesExternalEvents(matching: ["import"])
        .windowStyle(.hiddenTitleBar)
        .windowToolbarStyle(.unifiedCompact)
        .defaultSize(width: 1260, height: 760)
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
                    store.engine.forceSync()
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
            SettingsView(store: store)
        }

        MenuBarExtra {
            MenuBarContentView(store: store)
        } label: {
            HStack(spacing: 3) {
                SolarIcon(name: store.unreadTotalCount > 0 ? .chatRoundUnread : .chatRound, size: 16)
                if store.unreadTotalCount > 0 {
                    Text("\(store.unreadTotalCount)")
                        .font(.caption2.monospacedDigit())
                }
            }
        }
        .menuBarExtraStyle(.window)
    }
}
