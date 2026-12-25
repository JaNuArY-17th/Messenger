import Foundation

@MainActor
protocol ComposerSession: AnyObject {
    var canCreatePollInActiveThread: Bool { get }
    var composerFocusTrigger: Int { get set }
    var currentDraft: String { get set }
    var pendingDraftMentions: [MessageMention] { get set }
    var editingMessageID: String? { get set }
    var fileSendErrorMessage: String? { get set }
    var forwardingMessage: Message? { get set }
    var hasSendablePastedImages: Bool { get }
    var isPollSending: Bool { get set }
    var isSendingFile: Bool { get set }
    var isSendingPastedImages: Bool { get }
    var isSendingPickerMedia: Bool { get set }
    var outgoingSendRevision: Int { get set }
    var outgoingSendThreadID: String? { get set }
    var pastedImages: [PastedChatImage] { get }
    var pendingUnsendMessage: Message? { get set }
    var pollSendErrorMessage: String? { get set }
    var preparingReply: Bool { get set }
    var replyFailed: Bool { get set }
    var replyFailureMessage: String? { get set }
    var replyingToMessage: Message? { get set }
    var uncertainSends: [UncertainSend] { get set }
    func addPastedImages(_ images: [PastedChatImage])
    func cancelEditing()
    func cancelReply()
    func confirmUncertainSendWasDelivered(_ item: UncertainSend)
    func resolveUncertainSendAsNotSent(_ item: UncertainSend)
    func deleteFailedMessage(_ message: Message)
    func forwardMessage(_ messageID: String, to threadID: String, requestID: String) async -> String
    func forwardTargets(for messageID: String, query: String) async throws -> [ForwardTarget]
    func jumpToLatest()
    func openAttachment(_ attachment: MessageAttachment)
    func removePastedImage(_ id: UUID)
    func retryFailedMessage(_ message: Message)
    func sendCurrentDraft()
    func sendFile(at url: URL)
    func sendFile(data: Data, filename: String, mimeType: String)
    func sendQuickReaction()
    func startEditingMessage(_ message: Message)
    func startReply(to message: Message)
    func submitPoll(question: String, options: [String])
    func unsendMessage(_ message: Message)
    func savedDraftText(for threadID: String) -> String?
}

enum DraftPreviewFormatter {
    static func normalize(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let singleLine = raw
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return singleLine.isEmpty ? nil : singleLine
    }
}

extension ComposerSession {
    var pendingDraftMentions: [MessageMention] {
        get { [] }
        set {}
    }
    func resolveUncertainSendAsNotSent(_ item: UncertainSend) {}
    func savedDraftText(for threadID: String) -> String? { nil }
}
