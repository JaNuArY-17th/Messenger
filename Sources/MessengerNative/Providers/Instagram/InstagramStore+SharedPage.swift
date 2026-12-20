import Foundation

extension InstagramStore {
    func sharedPage(thread: String, before: SharedCursor) async throws -> SharedPage {
        guard let api else { throw URLError(.notConnectedToInternet) }
        let page = try await api.messages(thread, cursor: before.token)
        return SharedPage(
            InstagramMessage.orderedMessages(page.messages),
            more: page.hasMore && !page.nextCursor.isEmpty, token: page.nextCursor)
    }
}
