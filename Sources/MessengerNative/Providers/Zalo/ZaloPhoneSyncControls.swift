import SwiftUI

struct ZaloPhoneSyncControls: View {
    @Bindable var store: ZaloStore
    @State private var confirm = false

    var body: some View {
        SettingsRow(
            title: "Phone Message Sync",
            subtitle: subtitleText
        ) {
            if store.phoneSyncStatus?.active == true {
                SettingsActionPill(title: "Cancel sync", accent: .orange) {
                    Task { await store.cancelPhoneSync() }
                }
                .disabled(store.phoneSyncBusy)
            } else {
                SettingsActionPill(
                    title: "Sync from phone…",
                    emphasized: store.historyConnectionStatus == "connected" && !store.phoneSyncBusy
                ) {
                    confirm = true
                }
                .disabled(store.historyConnectionStatus != "connected" || store.phoneSyncBusy)
            }
        }
        .alert("Request sync from phone?", isPresented: $confirm) {
            Button("Cancel", role: .cancel) {}
            Button("Request sync") { Task { await store.startPhoneSync() } }
        } message: {
            Text("Zalo will ask you to confirm on your phone. Keep this app open during the transfer.")
        }
    }

    private var subtitleText: String? {
        if let error = store.phoneSyncError {
            return error
        }
        if store.phoneSyncStatus?.active == true {
            return store.phoneSyncStatus?.state == "transferring"
                ? "Syncing messages from your phone…"
                : "Confirm sync in the Zalo app on your phone."
        }
        if let status = store.phoneSyncStatus, !["", "idle"].contains(status.state) {
            return summary(status)
        }
        return "Import older message history directly from your phone."
    }

    private func summary(_ status: ZaloPhoneSyncStatus) -> String {
        switch status.state {
        case "completed": return "Sync finished. Imported \(status.imported ?? 0) messages."
        case "partial": return "Partial sync. Imported \(status.imported ?? 0) messages. Some data could not be read."
        case "declined": return "Sync declined on phone."
        case "expired": return "Sync request expired."
        case "canceled": return "Sync canceled."
        case "interrupted": return "Connection interrupted the sync."
        default: return "Sync failed. Please try again."
        }
    }
}
