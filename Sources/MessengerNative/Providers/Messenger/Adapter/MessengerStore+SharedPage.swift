import Foundation

extension MessengerStore {
    func sharedPage(thread: String, before: SharedCursor) async throws -> SharedPage {
        guard let path = nativeBackendSocketPath else { throw URLError(.notConnectedToInternet) }
        let page = try await BackendAPIClient(socketPath: path).messages(
            threadID: thread, before: before.timestamp, beforeMessageID: before.id, fetchRemote: true)
        let rows = page.messages.reversed().map {
            Message(
                id: $0.id, senderName: $0.senderName ?? "", senderID: $0.senderID, isOutgoing: $0.outgoing,
                text: $0.body, timestampText: "", timestampMs: $0.timestamp, attachments: $0.attachments)
        }
        let restore = !page.hasMoreCached && page.historyState == "restore_required"
        return SharedPage(
            rows, more: !restore && (page.hasMoreCached || page.hasMoreBefore != false), restore: restore)
    }
}
