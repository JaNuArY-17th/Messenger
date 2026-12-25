import AppKit
import Foundation
import SwiftUI

extension MessengerStore {
    public var activeMessages: [Message] {
        guard let tid = selectedThreadID ?? activeHeader?.threadId else { return [] }
        return messagesByThread[tid] ?? []
    }

    public var renderedMessages: [Message] {
        activeMessages
    }

    public var renderedMessageGrouping: [MessageGroupInfo] {
        renderedMessages.map { messageGroupingInfo(for: $0.id) }
    }

    public var historyReachedBeginning: Bool {
        !hasMoreCachedHistory && historyHasMoreBefore == false
    }

    public var hasHiddenCachedOlderMessages: Bool {
        hasMoreCachedHistory
    }

    func indexForVisibleMessage(_ id: String) -> Int? {
        activeMessages.firstIndex(where: { $0.id == id })
    }

    public func messageGroupingInfo(for messageID: String) -> MessageGroupInfo {
        conversationService.messageGroupingInfo(for: messageID, threadID: selectedThreadID ?? activeHeader?.threadId)
    }

    var activeThreadIsEncrypted: Bool {
        let id = selectedThreadID ?? activeHeader?.threadId
        let header = activeHeader?.threadId == id ? activeHeader : nil
        let thread = activeThread
        return header?.isE2EE == true || header?.href.contains("/e2ee/") == true
            || thread?.isE2EE == true || thread?.href.contains("/e2ee/") == true
    }

    var e2eeRestoreAvailable: Bool {
        historyAvailability == "restore_required" || encryptedHistoryStatus?.state == "pin_required"
    }

    public var activeThread: Conversation? {
        guard let tid = selectedThreadID ?? activeHeader?.threadId else { return nil }
        return threads.first(where: { $0.id == tid })
    }
}
