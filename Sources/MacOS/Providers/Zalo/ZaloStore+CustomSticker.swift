import Foundation

extension ZaloStore {
    func sendCustomSticker(fileURL: URL, width: Int, height: Int, sticker: CustomSticker) {
        guard let api, let threadID = selectedThreadID, !isSendingFile else { return }
        isSendingFile = true
        fileSendErrorMessage = nil
        let current = generation
        Task {
            defer { if generation == current { isSendingFile = false } }
            do {
                _ = try await api.sendCustomSticker(
                    thread: threadID,
                    filePath: fileURL.path,
                    width: width,
                    height: height
                )
                guard generation == current else { return }
                await loadMessages(threadID, refresh: true)
                await refreshInbox()
                outgoingSendThreadID = threadID
                outgoingSendRevision += 1
            } catch {
                guard generation == current else { return }
                fileSendErrorMessage = error.localizedDescription
            }
        }
    }
}
