import Foundation

/// Pure reconciliation of backend messages with the native message window and local sends.
enum MessageReconciler {
    static func normalizeMessageText(_ text: String) -> String {
        text.components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    /// Prepends an older cursor page without re-sorting the already ordered window.
    static func prependOlderPage(_ older: [Message], to existing: [Message]) -> [Message] {
        guard !existing.isEmpty else { return older }
        guard !older.isEmpty else { return existing }
        let olderIDs = Set(older.map(\.id))
        return older + existing.filter { !olderIDs.contains($0.id) }
    }

    private static func replacingLocalSendProvenance(
        of message: Message,
        createdAt: Date?,
        baselineCount: Int?
    ) -> Message {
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
            sectionTimestamp: message.sectionTimestamp,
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
            poll: message.poll,
            optimisticCreatedAt: createdAt,
            optimisticBaselineCount: baselineCount
        )
    }

    /// Reconciles optimistic local sends with messages confirmed by the backend.
    static func reconcileMessages(existing: [Message], incoming: [Message]) -> [Message] {
        // Native text sends are settled by request ID, never by matching body text.
        let tracked = existing.filter {
            $0.id.hasPrefix("opt_text_") || $0.id.hasPrefix("failed_opt_text_") || $0.id.hasPrefix("uncertain_opt_text_")
        }
        let now = Date()
        let recentOptimistic = existing.filter { message in
            guard message.isOptimistic, !message.id.hasPrefix("opt_text_") else { return false }
            guard let createdAt = message.optimisticCreatedAt else { return true }
            return now.timeIntervalSince(createdAt) <= 12
        }
        let recentConfirmedEchoes = existing.filter { message in
            guard !message.isOptimistic,
                  message.optimisticBaselineCount != nil,
                  let createdAt = message.optimisticCreatedAt else { return false }
            return now.timeIntervalSince(createdAt) <= 12
        }
        let pendingByText = Dictionary(grouping: recentOptimistic, by: { normalizeMessageText($0.text) })
        let confirmedByText = Dictionary(grouping: recentConfirmedEchoes, by: { normalizeMessageText($0.text) })
        let localSendsByText = Dictionary(grouping: recentOptimistic + recentConfirmedEchoes, by: { normalizeMessageText($0.text) })
        var expectedOutgoingCounts = confirmedByText.mapValues { echoes in
            echoes.compactMap(\.optimisticBaselineCount).map { $0 + 1 }.max() ?? 0
        }
        for (key, pending) in pendingByText {
            let baseline = pending.compactMap(\.optimisticBaselineCount).min() ?? 0
            expectedOutgoingCounts[key] = max(expectedOutgoingCounts[key, default: 0], baseline + pending.count)
        }

        // A just-sent message may appear more than once while sync sources converge.
        // Keep that count bounded for a short window after optimistic confirmation as well.
        // Historical identical messages remain untouched once the local-send marker expires.
        let recentStartIndex = max(0, incoming.count - 10)
        var acceptedOutgoingCounts: [String: Int] = [:]
        let reconciledIncoming = incoming.enumerated().compactMap { index, message -> Message? in
            guard index >= recentStartIndex, message.isOutgoing else { return message }
            let key = normalizeMessageText(message.text)
            guard let expectedCount = expectedOutgoingCounts[key] else { return message }
            let acceptedCount = acceptedOutgoingCounts[key, default: 0]
            guard acceptedCount < expectedCount else { return nil }
            acceptedOutgoingCounts[key] = acceptedCount + 1
            return message
        }

        var lastLocalEchoIndex: [String: Int] = [:]
        for (index, message) in reconciledIncoming.enumerated() where index >= recentStartIndex && message.isOutgoing {
            let key = normalizeMessageText(message.text)
            if localSendsByText[key] != nil {
                lastLocalEchoIndex[key] = index
            }
        }
        let annotatedIncoming = reconciledIncoming.enumerated().map { index, message in
            let key = normalizeMessageText(message.text)
            guard message.isOutgoing, let localSends = localSendsByText[key],
                  let expectedCount = expectedOutgoingCounts[key] else { return message }
            guard lastLocalEchoIndex[key] == index else {
                return replacingLocalSendProvenance(of: message, createdAt: nil, baselineCount: nil)
            }
            let latestSendAt = localSends.compactMap(\.optimisticCreatedAt).max() ?? now
            return replacingLocalSendProvenance(
                of: message,
                createdAt: latestSendAt,
                baselineCount: max(0, expectedCount - 1)
            )
        }

        let recentIncoming = reconciledIncoming.suffix(10)
        var incomingCounts: [String: Int] = [:]
        for msg in recentIncoming where msg.isOutgoing {
            incomingCounts[normalizeMessageText(msg.text), default: 0] += 1
        }

        var consumedCounts: [String: Int] = [:]
        let pendingOptimistic = existing.filter { opt in
            guard opt.isOptimistic, !opt.id.hasPrefix("opt_text_") else { return false }
            if let createdAt = opt.optimisticCreatedAt, now.timeIntervalSince(createdAt) > 12 {
                return false
            }
            let optNormalized = normalizeMessageText(opt.text)
            let incomingCount = incomingCounts[optNormalized, default: 0]
            let baseline = opt.optimisticBaselineCount ?? 0
            let consumed = consumedCounts[optNormalized, default: 0]
            let requiredCount = max(baseline, consumed) + 1
            if incomingCount >= requiredCount {
                consumedCounts[optNormalized] = requiredCount
                return false
            }
            return true
        }
        return annotatedIncoming + pendingOptimistic + tracked
    }

    /// Merge a DOM snapshot returned for an older-history request. The requested
    /// boundary must still be present in both windows and the snapshot must contain
    /// rows before it, otherwise its temporal relationship cannot be proven.
    static func mergeOlderMessageWindow(
        existing: [Message],
        incoming: [Message],
        oldestID: String
    ) -> [Message]? {
        guard existing.contains(where: { $0.id == oldestID }),
              let boundaryIndex = incoming.firstIndex(where: { $0.id == oldestID }),
              boundaryIndex > 0 else { return nil }
        return mergeMessageWindow(existing: existing, incoming: incoming)
    }

    /// Insert each new run next to a shared message and refresh rows already in the cache.
    static func mergeMessageWindow(existing: [Message], incoming: [Message]) -> [Message] {
        let confirmed = existing.filter { !$0.isOptimistic }
        let updates = Dictionary(incoming.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
        let existingIDs = Set(confirmed.map(\.id))
        guard !confirmed.isEmpty else {
            var seen = Set<String>()
            return incoming.filter { seen.insert($0.id).inserted }
        }
        guard incoming.contains(where: { existingIDs.contains($0.id) }) else { return confirmed }

        var insertBefore: [String: [Message]] = [:]
        var insertAfter: [String: [Message]] = [:]
        var pending: [Message] = []
        var seen = Set<String>()
        var lastShared: String?
        for message in incoming where seen.insert(message.id).inserted {
            if existingIDs.contains(message.id) {
                if !pending.isEmpty { insertBefore[message.id] = pending }
                pending.removeAll(keepingCapacity: true)
                lastShared = message.id
            } else {
                pending.append(message)
            }
        }
        if let lastShared, !pending.isEmpty { insertAfter[lastShared] = pending }
        return confirmed.flatMap { message in
            (insertBefore[message.id] ?? []) + [updates[message.id] ?? message] + (insertAfter[message.id] ?? [])
        }
    }

}
