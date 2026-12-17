import Foundation

extension ComposerService {
    func scheduleDraftSave(accountID: String, socketPath: String, threadID: String, key: String, body: String) {
        let revision = draftRevisionByKey[key, default: 0] &+ 1
        draftRevisionByKey[key] = revision
        let previousSave = draftSaveTasks[key]
        draftSaveTasks[key]?.cancel()
        draftSaveTasks[key] = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(350))
                try Task.checkCancellation()
                await previousSave?.value
                try Task.checkCancellation()
                try await BackendAPIClient(socketPath: socketPath, accountID: accountID).saveDraft(threadID: threadID, body: body)
            } catch {
                return
            }
            guard let self, self.draftRevisionByKey[key] == revision else { return }
            self.draftSaveTasks[key] = nil
        }
    }

}
