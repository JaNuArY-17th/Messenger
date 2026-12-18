import SwiftUI

struct ZaloPhoneSyncControls: View {
    @Bindable var store: ZaloStore
    @State private var confirm = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if store.phoneSyncStatus?.active == true {
                Text(store.phoneSyncStatus?.state == "transferring"
                     ? "Syncing messages from your phone…" : "Confirm sync in the Zalo app on your phone.")
                    .font(.caption)
                Button("Cancel sync") { Task { await store.cancelPhoneSync() } }
                    .disabled(store.phoneSyncBusy)
            } else {
                Button("Sync messages from phone…") { confirm = true }
                    .disabled(store.historyConnectionStatus != "connected" || store.phoneSyncBusy)
                if let status = store.phoneSyncStatus, !["", "idle"].contains(status.state) {
                    Text(summary(status)).font(.caption).foregroundStyle(.secondary)
                }
            }
            if let error = store.phoneSyncError {
                Text(error).font(.caption).foregroundStyle(.red)
            }
        }
        .alert("Request sync from phone?", isPresented: $confirm) {
            Button("Cancel", role: .cancel) {}
            Button("Request sync") { Task { await store.startPhoneSync() } }
        } message: {
            Text("Zalo will ask you to confirm on your phone. Keep this app open during the transfer.")
        }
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
