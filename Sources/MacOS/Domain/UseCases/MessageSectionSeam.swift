import Foundation

/// Normalizes timestamp section headers at page boundaries when older pages
/// are prepended so adjacent messages within 20 minutes on the same day do not
/// render duplicate section dividers.
enum MessageSectionSeam {
    static let sectionGapMs: Int64 = 20 * 60 * 1000

    static func prepend(_ older: [Message], to existing: [Message]) -> [Message] {
        guard !existing.isEmpty else { return older }
        guard !older.isEmpty else { return existing }
        let olderIDs = Set(older.map(\.id))
        var tail = existing.filter { !olderIDs.contains($0.id) }
        guard !tail.isEmpty else { return older }
        if let olderLastTs = older.last?.timestampMs,
           let tailFirstTs = tail[0].timestampMs,
           olderLastTs > 0, tailFirstTs > 0,
           tail[0].sectionTimestamp != nil {
            let gap = tailFirstTs - olderLastTs
            let calendar = Calendar.current
            let olderDate = Date(timeIntervalSince1970: Double(olderLastTs) / 1000.0)
            let tailDate = Date(timeIntervalSince1970: Double(tailFirstTs) / 1000.0)
            if gap >= 0 && gap < sectionGapMs && calendar.isDate(olderDate, inSameDayAs: tailDate) {
                tail[0] = clearingSectionTimestamp(tail[0])
            }
        }
        return older + tail
    }

    private static func clearingSectionTimestamp(_ message: Message) -> Message {
        Message(
            id: message.id,
            senderName: message.senderName,
            senderID: message.senderID,
            senderAvatarURL: message.senderAvatarURL,
            isOutgoing: message.isOutgoing,
            text: message.text,
            timestampText: message.timestampText,
            timestampMs: message.timestampMs,
            offlineThreadingID: message.offlineThreadingID,
            sectionTimestamp: nil,
            attachments: message.attachments,
            reactions: message.reactions,
            replyTo: message.replyTo,
            deliveryStatus: message.deliveryStatus,
            seenByAvatars: message.seenByAvatars,
            readReceipts: message.readReceipts,
            dataSource: message.dataSource,
            isOptimistic: message.isOptimistic,
            isEdited: message.isEdited,
            isPinned: message.isPinned,
            canForward: message.canForward,
            isAdmin: message.isAdmin,
            poll: message.poll,
            mentions: message.mentions,
            optimisticCreatedAt: message.optimisticCreatedAt,
            optimisticBaselineCount: message.optimisticBaselineCount
        )
    }
}
