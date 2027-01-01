import Foundation
import Observation

@MainActor
@Observable
final class ComposerService {
    var outgoingTyping = OutgoingTypingCoordinator()
    var typingSendChain: Task<Void, Never>?
    var dirtyDraftKeys: Set<String> = []
    var draftSaveTasks: [String: Task<Void, Never>] = [:]
    var draftRevisionByKey: [String: UInt64] = [:]
    var draftsByThread: [String: String] = [:]
    var replyingToMessage: Message?
    var pendingDraftMentions: [MessageMention] = []
    var editingMessageID: String? = nil
    var draftBeforeEditing: (threadID: String, text: String)?
    var suppressDraftTypingDispatch = false
    var preparingReply: Bool = false
    var replyFailed: Bool = false
    var replyFailureMessage: String?
}
