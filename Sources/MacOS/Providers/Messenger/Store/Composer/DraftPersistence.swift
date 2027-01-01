import Foundation

extension ComposerService {
    func scheduleDraftSave(accountID: String, socketPath: String, threadID: String, key: String, body: String) {
        let revision = draftRevisionByKey[key, default: 0] &+ 1
        draftRevisionByKey[key] = revision
        dirtyDraftKeys.insert(key)
        let previousSave = draftSaveTasks[key]
        draftSaveTasks[key]?.cancel()
        draftSaveTasks[key] = Task { [weak self] in
            defer {
                if let self, self.draftRevisionByKey[key] == revision {
                    self.draftSaveTasks[key] = nil
                }
            }
            do {
                try await Task.sleep(for: .milliseconds(350))
                try Task.checkCancellation()
                await previousSave?.value
                try Task.checkCancellation()
                try await BackendAPIClient(socketPath: socketPath, accountID: accountID).saveDraft(threadID: threadID, body: body)
                if let self, self.draftRevisionByKey[key] == revision {
                    self.dirtyDraftKeys.remove(key)
                }
            } catch {
                return
            }
        }
    }

}
