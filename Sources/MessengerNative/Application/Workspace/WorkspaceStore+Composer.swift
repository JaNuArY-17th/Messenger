import Foundation

extension WorkspaceStore {
    func resolveUncertainSendAsNotSent(_ item: UncertainSend) {
        session.resolveUncertainSendAsNotSent(item)
    }
    var canCreatePollInActiveThread: Bool {
        get { session.canCreatePollInActiveThread }
    }
    var composerFocusTrigger: Int {
        get { session.composerFocusTrigger }
        set { session.composerFocusTrigger = newValue }
    }
    var currentDraft: String {
        get { session.currentDraft }
        set { session.currentDraft = newValue }
    }
    var editingMessageID: String? {
        get { session.editingMessageID }
        set { session.editingMessageID = newValue }
    }
    var fileSendErrorMessage: String? {
        get { session.fileSendErrorMessage }
        set { session.fileSendErrorMessage = newValue }
    }
    var forwardingMessage: Message? {
        get { session.forwardingMessage }
        set { session.forwardingMessage = newValue }
    }
    var hasSendablePastedImages: Bool {
        get { session.hasSendablePastedImages }
    }
    var isPollSending: Bool {
        get { session.isPollSending }
        set { session.isPollSending = newValue }
    }
    var isSendingFile: Bool {
        get { session.isSendingFile }
        set { session.isSendingFile = newValue }
    }
    var isSendingPastedImages: Bool {
        get { session.isSendingPastedImages }
    }
    var isSendingPickerMedia: Bool {
        get { session.isSendingPickerMedia }
        set { session.isSendingPickerMedia = newValue }
    }
    var outgoingSendRevision: Int {
        get { session.outgoingSendRevision }
        set { session.outgoingSendRevision = newValue }
    }
    var outgoingSendThreadID: String? {
        get { session.outgoingSendThreadID }
        set { session.outgoingSendThreadID = newValue }
    }
    var pastedImages: [PastedChatImage] {
        get { session.pastedImages }
    }
    var pendingUnsendMessage: Message? {
        get { session.pendingUnsendMessage }
        set { session.pendingUnsendMessage = newValue }
    }
    var pollSendErrorMessage: String? {
        get { session.pollSendErrorMessage }
        set { session.pollSendErrorMessage = newValue }
    }
    var preparingReply: Bool {
        get { session.preparingReply }
        set { session.preparingReply = newValue }
    }
    var replyFailed: Bool {
        get { session.replyFailed }
        set { session.replyFailed = newValue }
    }
    var replyFailureMessage: String? {
        get { session.replyFailureMessage }
        set { session.replyFailureMessage = newValue }
    }
    var replyingToMessage: Message? {
        get { session.replyingToMessage }
        set { session.replyingToMessage = newValue }
    }
    var uncertainSends: [UncertainSend] {
        get { session.uncertainSends }
        set { session.uncertainSends = newValue }
    }
    var pendingDraftMentions: [MessageMention] {
        get { session.pendingDraftMentions }
        set { session.pendingDraftMentions = newValue }
    }

    func addPastedImages(_ images: [PastedChatImage]) {
        session.addPastedImages(images)
    }
    func cancelEditing() {
        session.cancelEditing()
    }
    func cancelReply() {
        session.cancelReply()
    }
    func confirmUncertainSendWasDelivered(_ item: UncertainSend) {
        session.confirmUncertainSendWasDelivered(item)
    }
    func deleteFailedMessage(_ message: Message) {
        session.deleteFailedMessage(message)
    }
    func forwardMessage(_ messageID: String, to threadID: String, requestID: String) async -> String {
        await session.forwardMessage(messageID, to: threadID, requestID: requestID)
    }
    func forwardTargets(for messageID: String, query: String) async throws -> [ForwardTarget] {
        try await session.forwardTargets(for: messageID, query: query)
    }
    func jumpToLatest() {
        session.jumpToLatest()
    }
    func openAttachment(_ attachment: MessageAttachment) {
        session.openAttachment(attachment)
    }
    func removePastedImage(_ id: UUID) {
        session.removePastedImage(id)
    }
    func retryFailedMessage(_ message: Message) {
        session.retryFailedMessage(message)
    }
    func sendCurrentDraft() {
        session.sendCurrentDraft()
    }
    func sendFile(at url: URL) {
        session.sendFile(at: url)
    }
    func sendFile(data: Data, filename: String, mimeType: String) {
        session.sendFile(data: data, filename: filename, mimeType: mimeType)
    }
    func sendQuickReaction() {
        session.sendQuickReaction()
    }
    func startEditingMessage(_ message: Message) {
        session.startEditingMessage(message)
    }
    func startReply(to message: Message) {
        session.startReply(to: message)
    }
    func submitPoll(question: String, options: [String]) {
        session.submitPoll(question: question, options: options)
    }
    func unsendMessage(_ message: Message) {
        session.unsendMessage(message)
    }
}
