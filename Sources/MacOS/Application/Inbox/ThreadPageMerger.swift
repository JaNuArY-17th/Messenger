import Foundation

struct ThreadPageMergeResult: Sendable {
    let threads: [Conversation]
    let unreadNotificationCandidates: [Conversation]
}

enum ThreadPageMerger {
    static func sidebarOrder(_ threads: [Conversation], pinnedIDs: [String]) -> [Conversation] {
        let rank = Dictionary(pinnedIDs.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: min)
        let pinned = threads.filter { rank[$0.id] != nil }.sorted {
            rank[$0.id, default: 0] < rank[$1.id, default: 0]
        }
        let unpinned = threads.filter { rank[$0.id] == nil }.enumerated().sorted {
            let left = $0.element.lastActivityTimestampMs ?? 0
            let right = $1.element.lastActivityTimestampMs ?? 0
            return left == right ? $0.offset < $1.offset : left > right
        }.map(\.element)
        return pinned + unpinned
    }

    static func mapThread(_ row: BackendThread, now: Date = Date(), calendar: Calendar = .current) -> Conversation {
        Conversation(
            id: row.id,
            href: "/t/\(row.id)/",
            title: row.title,
            snippet: row.snippet,
            timestampText: formatThreadTimestamp(row.updatedAt, now: now, calendar: calendar),
            avatarURL: row.avatarURL?.isEmpty == false ? row.avatarURL : nil,
            avatarMembers: row.isGroup == true ? row.avatarMembers : nil,
            isUnread: row.unread,
            isE2EE: row.isE2EE ?? false,
            customEmoji: row.customEmoji,
            customEmojiImageURL: row.customEmojiImageURL,
            isMuted: row.muted,
            lastActivityTimestampMs: row.updatedAt > 0 ? row.updatedAt : nil,
            lastMessageOutgoing: row.lastMessageOutgoing ?? false,
            lastSenderName: row.lastSenderName,
            lastMessageKind: row.lastMessageKind,
            lastAttachmentName: row.lastAttachmentName
        )
    }

    static func formatThreadTimestamp(_ timestampMs: Int64, now: Date = Date(), calendar: Calendar = .current) -> String {
        guard timestampMs > 0 else { return "" }
        let date = Date(timeIntervalSince1970: TimeInterval(timestampMs) / 1000.0)
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        if calendar.isDate(date, inSameDayAs: now) {
            formatter.dateFormat = "HH:mm"
            return formatter.string(from: date)
        }
        if let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day,
           days >= 1 && days < 7 {
            formatter.dateFormat = "EEE"
            return formatter.string(from: date)
        }
        if calendar.component(.year, from: date) == calendar.component(.year, from: now) {
            formatter.dateFormat = "dd/MM"
            return formatter.string(from: date)
        }
        formatter.dateFormat = "dd/MM/yy"
        return formatter.string(from: date)
    }

    static func replacingFirstPage(
        _ page: [BackendThread],
        in existing: [Conversation],
        retainExistingPages: Bool
    ) -> ThreadPageMergeResult {
        let now = Date()
        let updated = page.map { mapThread($0, now: now) }
        let updatedIDs = Set(updated.map(\.id))
        let retained = retainExistingPages
            ? existing.filter { !updatedIDs.contains($0.id) }
            : []
        let oldByID = Dictionary(existing.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let unreadNotificationCandidates = updated.filter { thread in
            guard thread.isUnread, !thread.isMuted, !thread.lastMessageOutgoing else { return false }
            guard let old = oldByID[thread.id] else { return true }
            return !old.isUnread || old.snippet != thread.snippet
        }
        return ThreadPageMergeResult(
            threads: updated + retained,
            unreadNotificationCandidates: unreadNotificationCandidates
        )
    }

    static func appending(_ page: [BackendThread], to existing: [Conversation]) -> [Conversation] {
        let now = Date()
        var knownIDs = Set(existing.map(\.id))
        var appended: [Conversation] = []
        appended.reserveCapacity(page.count)
        for row in page where knownIDs.insert(row.id).inserted {
            appended.append(mapThread(row, now: now))
        }
        return appended
    }
}
