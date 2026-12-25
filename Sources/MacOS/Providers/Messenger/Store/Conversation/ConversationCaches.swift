import Foundation

public enum ThreadLoadState: Equatable, Sendable {
    case idle
    case loading(threadID: String)
    case recovering(threadID: String)
    case emptyTimeout(threadID: String)
}

final class MessageTimestampIndex {
    var values: [String: Int64] = [:]
}

@MainActor
final class MessageGroupingCache {
    var values: [String: MessageGroupInfo] = [:]

    func info(for messageID: String) -> MessageGroupInfo? {
        values[messageID]
    }

    func replace(with newValues: [String: MessageGroupInfo]) {
        values = newValues
    }

    func merge(_ updates: [String: MessageGroupInfo]) {
        for (messageID, info) in updates {
            values[messageID] = info
        }
    }
}
