import Foundation

extension InstagramStore {
    func forwardTargets(for messageID: String, query: String) async throws -> [ForwardTarget] {
        guard let api, let source = selectedThreadID, messageCache[source]?.contains(where: { $0.id == messageID && $0.canForward }) == true else {
            throw InstagramError.unsupported
        }
        let current = generation
        var cursor: String?
        var seenCursors = Set<String>()
        var seenThreads = Set<String>()
        var targets: [ForwardTarget] = []
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        repeat {
            let page = try await api.inbox(cursor: cursor)
            guard generation == current, !Task.isCancelled else { throw CancellationError() }
            for thread in page.threads where thread.id != source && thread.folder != "pending" {
                guard seenThreads.insert(thread.id).inserted,
                      search.isEmpty || thread.title.localizedCaseInsensitiveContains(search) else { continue }
                targets.append(ForwardTarget(threadID: thread.id, title: thread.title, snippet: thread.snippet,
                                             avatarURL: thread.avatarURL.isEmpty ? nil : thread.avatarURL))
            }
            if page.hasMore, !page.nextCursor.isEmpty, seenCursors.insert(page.nextCursor).inserted {
                cursor = page.nextCursor
            } else {
                cursor = nil
            }
        } while cursor != nil && (search.isEmpty ? targets.count < 50 : true)
        return targets
    }

    func forwardMessage(_ messageID: String, to threadID: String, requestID: String) async -> String {
        guard let api, let source = selectedThreadID,
              let message = messageCache[source]?.first(where: { $0.id == messageID && $0.canForward }),
              source != threadID, !threadID.hasPrefix("new-") else { return "failed" }
        do {
            let state: String
            if let attachment = message.attachments.first {
                state = try await api.forwardMedia(source: source, target: threadID, attachment: attachment.id,
                                                   own: message.isOutgoing, requestID: requestID)
            } else {
                state = try await api.send(message.text, thread: threadID, requestID: requestID,
                                           forwardFrom: source, forwardOwn: message.isOutgoing).state
            }
            if state == "sent" {
                await refreshInbox()
                if selectedThreadID == threadID { await loadMessages(threadID, refresh: true) }
                return "sent"
            }
            await refreshOutbox()
            return "uncertain"
        } catch {
            await refreshOutbox()
            return "uncertain"
        }
    }
}
