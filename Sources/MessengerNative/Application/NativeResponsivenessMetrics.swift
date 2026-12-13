import Foundation
import OSLog

/// Signposts native interaction paths so Instruments can measure UI responsiveness
/// without logging conversation identifiers, message contents, or account data.
@MainActor
final class NativeResponsivenessMetrics {
    static let shared = NativeResponsivenessMetrics()

    private let signposter = OSSignposter(
        subsystem: "com.local.messengernative",
        category: "Native Responsiveness"
    )
    private var activeConversation: (threadID: String, state: OSSignpostIntervalState)?
    private var optimisticSends: [String: OSSignpostIntervalState] = [:]

    private init() {}

    func beginConversationSelection(threadID: String) {
        if let activeConversation {
            signposter.endInterval("Conversation to view update", activeConversation.state)
        }
        activeConversation = (
            threadID,
            signposter.beginInterval("Conversation to view update")
        )
    }

    func finishConversationViewUpdate(threadID: String) {
        guard let activeConversation, activeConversation.threadID == threadID else { return }
        signposter.endInterval("Conversation to view update", activeConversation.state)
        self.activeConversation = nil
    }

    func beginOptimisticSend(messageID: String) {
        optimisticSends[messageID] = signposter.beginInterval("Send to optimistic view update")
    }

    func finishOptimisticSendViewUpdate(messageID: String) {
        guard let state = optimisticSends.removeValue(forKey: messageID) else { return }
        signposter.endInterval("Send to optimistic view update", state)
    }
}
