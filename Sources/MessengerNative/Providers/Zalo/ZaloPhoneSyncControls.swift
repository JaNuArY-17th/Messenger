import SwiftUI

struct ZaloPhoneSyncControls: View {
    @Bindable var store: ZaloStore
    @State private var confirm = false
    @State private var syncV2Status: String?
    @State private var syncV2Busy = false

    var body: some View {
        SettingsRow(
            title: "Phone Message Sync",
            subtitle: syncV2Status ?? subtitleText
        ) {
            HStack(spacing: 8) {
                if store.phoneSyncStatus?.active == true {
                    SettingsActionPill(title: "Cancel sync", accent: .orange) {
                        Task { await store.cancelPhoneSync() }
                    }
                    .disabled(store.phoneSyncBusy)
                } else {
                    SettingsActionPill(title: syncV2Busy ? "Starting v2…" : "Sync v2 (cmd 590)") {
                        Task { await startSyncV2() }
                    }
                    .disabled(store.historyConnectionStatus != "connected" || syncV2Busy)
                    SettingsActionPill(
                        title: "Sync from phone…",
                        emphasized: store.historyConnectionStatus == "connected" && !store.phoneSyncBusy
                    ) {
                        confirm = true
                    }
                    .disabled(store.historyConnectionStatus != "connected" || store.phoneSyncBusy)
                }
            }
        }
        .alert("Request sync from phone?", isPresented: $confirm) {
            Button("Cancel", role: .cancel) {}
            Button("Request sync") { Task { await store.startPhoneSync() } }
        } message: {
            Text("Zalo will ask you to confirm on your phone. Keep this app open during the transfer.")
        }
    }

    private func startSyncV2() async {
        guard let api = store.api else { return }
        syncV2Busy = true
        syncV2Status = "Generating zproto keys and sending cmd 590…"
        defer { syncV2Busy = false }
        do {
            let res = try await api.startPhoneSyncV2()
            syncV2Status = "Sync v2 requested: \(res.partitions ?? 0) threads (\(res.requests) batches). Confirm on your phone."
        } catch {
            syncV2Status = "Sync v2 failed: \(error.localizedDescription)"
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
        let matchedInfo: String
        if let total = status.entriesTotal, total > 0 {
            matchedInfo = " (\(status.entriesMatched ?? 0)/\(total) threads)"
        } else {
            matchedInfo = ""
        }
        let detailInfo = status.detail.map { $0.isEmpty ? "" : " [\($0)]" } ?? ""
        switch status.state {
        case "completed": return "Sync finished. Imported \(status.imported ?? 0) messages\(matchedInfo)."
        case "partial": return "Partial sync. Imported \(status.imported ?? 0) messages\(matchedInfo).\(detailInfo)"
        case "declined": return "Sync declined on phone."
        case "expired": return "Sync request expired."
        case "canceled": return "Sync canceled."
        case "interrupted": return "Connection interrupted the sync."
        default: return "Sync failed\(detailInfo). Please try again."
        }
    }
}
