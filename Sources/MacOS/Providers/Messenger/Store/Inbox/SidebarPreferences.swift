import Foundation

extension InboxService {
    func sidebarPreferenceKey(_ kind: String) -> String? {
        guard let account = BackendProcess.shared.activeAccountID else { return nil }
        return kind == "blocked" ? "sidebar.blocked.\(account)" : "sidebar.\(kind).\(account).\(selectedFolder.rawValue)"
    }

    var pinnedThreadIDs: [String] {
        _ = sidebarPreferenceRevision
        guard let key = sidebarPreferenceKey("pins") else { return [] }
        return UserDefaults.standard.stringArray(forKey: key) ?? []
    }

    func setThreadsPinned(_ ids: [String], pinned: Bool) {
        guard let key = sidebarPreferenceKey("pins") else { return }
        var order = pinnedThreadIDs
        if pinned {
            for id in ids where !order.contains(id) { order.append(id) }
        } else {
            let removed = Set(ids)
            order.removeAll { removed.contains($0) }
        }
        UserDefaults.standard.set(order, forKey: key)
        sidebarPreferenceRevision += 1
    }

    func isKnownDirectThread(_ id: String) -> Bool {
        threadIsGroupByID[id] == false
    }

    func isThreadBlockedLocally(_ id: String) -> Bool {
        _ = sidebarPreferenceRevision
        guard let key = sidebarPreferenceKey("blocked") else { return false }
        return (UserDefaults.standard.stringArray(forKey: key) ?? []).contains(id)
    }

    var filteredThreads: [Conversation] {
        var base = threads
        if showUnreadOnly {
            base = base.filter(\.isUnread)
        }
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !q.isEmpty {
            base = base.filter {
                $0.title.lowercased().contains(q) || $0.snippet.lowercased().contains(q)
            }
        }
        return ThreadPageMerger.sidebarOrder(base, pinnedIDs: pinnedThreadIDs)
    }

}
