import Foundation

struct ThreadPageMergeResult: Sendable {
    let threads: [ThreadItem]
    let unreadNotificationCandidates: [ThreadItem]
}

enum ThreadPageMerger {
    static func replacingFirstPage(
        _ page: [BackendThread],
        in existing: [ThreadItem],
        retainExistingPages: Bool
    ) -> ThreadPageMergeResult {
        let updated = page.map { row in
            ThreadItem(
                id: row.id,
                href: "/t/\(row.id)/",
                title: row.title,
                snippet: row.snippet,
                timestampText: "",
                isUnread: row.unread,
                isMuted: row.muted
            )
        }
        let updatedIDs = Set(updated.map(\.id))
        let retained = retainExistingPages
            ? existing.filter { !updatedIDs.contains($0.id) }
            : []
        let oldByID = Dictionary(existing.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let unreadNotificationCandidates = updated.filter { thread in
            guard thread.isUnread, !thread.isMuted else { return false }
            guard let old = oldByID[thread.id] else { return true }
            return !old.isUnread || old.snippet != thread.snippet
        }
        return ThreadPageMergeResult(
            threads: updated + retained,
            unreadNotificationCandidates: unreadNotificationCandidates
        )
    }

    static func appending(_ page: [BackendThread], to existing: [ThreadItem]) -> [ThreadItem] {
        var knownIDs = Set(existing.map(\.id))
        var appended: [ThreadItem] = []
        appended.reserveCapacity(page.count)
        for row in page where knownIDs.insert(row.id).inserted {
            appended.append(ThreadItem(
                id: row.id,
                href: "/t/\(row.id)/",
                title: row.title,
                snippet: row.snippet,
                timestampText: "",
                isUnread: row.unread,
                isMuted: row.muted
            ))
        }
        return appended
    }
}
