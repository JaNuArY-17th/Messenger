import Foundation

enum ThreadListReconciler {
    static func isNearEnd(offset: CGFloat, maxOffset: CGFloat, threshold: CGFloat = 120) -> Bool {
        maxOffset > 0 && offset >= maxOffset - threshold
    }

    /// Merges a newly rendered Messenger window into the existing inbox order.
    static func merge(existing: [Conversation], incoming: [Conversation], appendNewItems: Bool) -> [Conversation] {
        guard !incoming.isEmpty else { return existing }
        guard !existing.isEmpty else { return incoming }

        var refreshedByID = Dictionary(existing.map { ($0.id, $0) }, uniquingKeysWith: { _, newest in newest })
        for thread in incoming {
            refreshedByID[thread.id] = thread
        }

        var result = existing.map { refreshedByID[$0.id] ?? $0 }
        let knownIDs = Set(existing.map(\.id))
        let newItems = incoming.filter { !knownIDs.contains($0.id) }
        if appendNewItems {
            result.append(contentsOf: newItems)
        } else {
            result.insert(contentsOf: newItems, at: 0)
        }
        return result
    }
}
