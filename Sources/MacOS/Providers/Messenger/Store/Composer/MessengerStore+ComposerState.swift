import Foundation

extension MessengerStore {
    var outgoingTyping: OutgoingTypingCoordinator {
        get { composerService.outgoingTyping }
        set { composerService.outgoingTyping = newValue }
        _modify { yield &composerService.outgoingTyping }
    }
    var typingSendChain: Task<Void, Never>? {
        get { composerService.typingSendChain }
        set { composerService.typingSendChain = newValue }
        _modify { yield &composerService.typingSendChain }
    }
    var draftSaveTasks: [String: Task<Void, Never>] {
        get { composerService.draftSaveTasks }
        set { composerService.draftSaveTasks = newValue }
        _modify { yield &composerService.draftSaveTasks }
    }
    var draftRevisionByKey: [String: UInt64] {
        get { composerService.draftRevisionByKey }
        set { composerService.draftRevisionByKey = newValue }
        _modify { yield &composerService.draftRevisionByKey }
    }
    public var draftsByThread: [String: String] {
        get { composerService.draftsByThread }
        set { composerService.draftsByThread = newValue }
        _modify { yield &composerService.draftsByThread }
    }
    public var replyingToMessage: Message? {
        get { composerService.replyingToMessage }
        set { composerService.replyingToMessage = newValue }
        _modify { yield &composerService.replyingToMessage }
    }
    public var pendingDraftMentions: [MessageMention] {
        get { composerService.pendingDraftMentions }
        set { composerService.pendingDraftMentions = newValue }
        _modify { yield &composerService.pendingDraftMentions }
    }
    public var editingMessageID: String? {
        get { composerService.editingMessageID }
        set { composerService.editingMessageID = newValue }
        _modify { yield &composerService.editingMessageID }
    }
    var draftBeforeEditing: (threadID: String, text: String)? {
        get { composerService.draftBeforeEditing }
        set { composerService.draftBeforeEditing = newValue }
        _modify { yield &composerService.draftBeforeEditing }
    }
    var suppressDraftTypingDispatch: Bool {
        get { composerService.suppressDraftTypingDispatch }
        set { composerService.suppressDraftTypingDispatch = newValue }
        _modify { yield &composerService.suppressDraftTypingDispatch }
    }
    public var preparingReply: Bool {
        get { composerService.preparingReply }
        set { composerService.preparingReply = newValue }
        _modify { yield &composerService.preparingReply }
    }
    public var replyFailed: Bool {
        get { composerService.replyFailed }
        set { composerService.replyFailed = newValue }
        _modify { yield &composerService.replyFailed }
    }
    public var replyFailureMessage: String? {
        get { composerService.replyFailureMessage }
        set { composerService.replyFailureMessage = newValue }
        _modify { yield &composerService.replyFailureMessage }
    }
}
