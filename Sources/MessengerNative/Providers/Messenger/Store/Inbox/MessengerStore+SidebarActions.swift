import AppKit
import Foundation
import SwiftUI

extension MessengerStore {
    func sidebarPreferenceKey(_ kind: String) -> String? { inboxService.sidebarPreferenceKey(kind) }
    public var pinnedThreadIDs: [String] { inboxService.pinnedThreadIDs }
    public func setThreadsPinned(_ ids: [String], pinned: Bool) { inboxService.setThreadsPinned(ids, pinned: pinned) }
    public func isKnownDirectThread(_ id: String) -> Bool { inboxService.isKnownDirectThread(id) }
    public func isThreadBlockedLocally(_ id: String) -> Bool { inboxService.isThreadBlockedLocally(id) }
    public var filteredThreads: [Conversation] { inboxService.filteredThreads }

    func performSidebarAction(_ action: SidebarAction, threadID: String) {
        guard let path = nativeBackendSocketPath, let account = BackendProcess.shared.activeAccountID else { return }
        let folder = selectedFolder
        let api = BackendAPIClient(socketPath: path).scoped(to: account)
        Task { [weak self] in
            guard let self else { return }
            do {
                switch action {
                case .read:
                    if try await !api.markThreadRead(threadID: threadID) {
                        _ = try await api.loadOlderMessages(threadID: threadID, beforeMessageID: nil)
                        guard try await api.markThreadRead(threadID: threadID) else {
                            throw NSError(domain: "Messenger", code: 1, userInfo: [
                                NSLocalizedDescriptionKey: self.l10n.text("Chưa có tin nhắn để đánh dấu đã đọc.", "No messages are available to mark as read.")
                            ])
                        }
                    }
                case .mute(let muted):
                    try await api.setMuted(threadID: threadID, muted: muted)
                case .archive:
                    try await api.archiveThread(threadID: threadID, removeType: 1)
                case .delete:
                    try await api.archiveThread(threadID: threadID, removeType: 2)
                case .block(let blocked):
                    try await api.setBlocked(threadID: threadID, blocked: blocked)
                    guard BackendProcess.shared.activeAccountID == account else { return }
                    if let key = self.sidebarPreferenceKey("blocked") {
                        var ids = Set(UserDefaults.standard.stringArray(forKey: key) ?? [])
                        if blocked { ids.insert(threadID) } else { ids.remove(threadID) }
                        UserDefaults.standard.set(Array(ids), forKey: key)
                        self.sidebarPreferenceRevision += 1
                    }
                case .profile:
                    let peer = try await api.directPeer(threadID: threadID)
                    guard BackendProcess.shared.activeAccountID == account,
                          let url = URL(string: "https://www.facebook.com/profile.php?id=\(peer)") else { return }
                    NSWorkspace.shared.open(url)
                    return
                }
                guard BackendProcess.shared.activeAccountID == account, self.nativeBackendSocketPath == path else { return }
                switch action {
                case .delete, .archive:
                    let key = "sidebar.pins.\(account).\(folder.rawValue)"
                    let order = (UserDefaults.standard.stringArray(forKey: key) ?? []).filter { $0 != threadID }
                    UserDefaults.standard.set(order, forKey: key)
                    self.sidebarPreferenceRevision += 1
                    if self.selectedFolder == folder {
                        self.threads.removeAll { $0.id == threadID }
                        self.threadGeneration &+= 1
                    }
                    if case .delete = action, self.selectedThreadID == threadID {
                        self.activeThreadLoadTask?.cancel()
                        self.activeThreadSelectionGeneration &+= 1
                        self.selectedThreadID = nil
                        self.activeHeader = nil
                    }
                case .read, .mute:
                    if self.selectedFolder == folder,
                       let updated = try? await api.threads(folder: folder, ids: [threadID]).first,
                       self.selectedFolder == folder {
                        if let index = self.threads.firstIndex(where: { $0.id == threadID }) {
                            self.threads[index] = ThreadPageMerger.mapThread(updated)
                            self.threadGeneration &+= 1
                        }
                    }
                default: break
                }
                try await self.loadNativeThreads(socketPath: path)
            } catch {
                guard BackendProcess.shared.activeAccountID == account else { return }
                self.threadActionErrorMessage = error.localizedDescription
            }
        }
    }
}
