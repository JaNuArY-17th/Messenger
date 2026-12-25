import Foundation

extension ZaloStore {
    func sharedPage(thread: String, before: SharedCursor) async throws -> SharedPage {
        guard let api else { throw URLError(.notConnectedToInternet) }
        let page = try await api.messages(
            thread, before: before.timestamp, beforeID: before.id, fetchRemote: true)
        if page.messages.isEmpty && page.historyState == "unavailable" {
            throw URLError(.cannotLoadFromNetwork)
        }
        return SharedPage(
            ZaloMessage.ordered(page.messages),
            more: page.hasMore || (page.hasMoreRemote ?? (page.historyState != "exhausted")))
    }
}
