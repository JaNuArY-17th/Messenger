import Foundation

extension InstagramStore {
    func addPastedImages(_ images: [PastedChatImage]) {
        guard let id = selectedThreadID, !id.hasPrefix("new-"),
              activeThread?.folder != "pending", editingMessageID == nil,
              sendingPastedThreadID != id else {
            fileSendErrorMessage = "Choose an existing chat before attaching images."
            return
        }
        let accepted = images.filter { !$0.data.isEmpty && $0.data.count <= 20 * 1024 * 1024 && $0.mimeType.hasPrefix("image/") }
        pastedImagesByThread[id, default: []].append(contentsOf: accepted)
        if accepted.count != images.count { fileSendErrorMessage = "Images must be at most 20 MB." }
    }

    func removePastedImage(_ id: UUID) {
        guard let thread = selectedThreadID, sendingPastedThreadID != thread else { return }
        pastedImagesByThread[thread]?.removeAll { $0.id == id }
    }

    func sendPastedImages() {
        guard sendingPastedThreadID == nil, let id = selectedThreadID, let api,
              !id.hasPrefix("new-"), activeThread?.folder != "pending",
              !hasUncertainSend(threadID: id), hasSendablePastedImages else { return }
        let images = pastedImages
        let draft = currentDraft
        let replyID = replyingToMessage?.id
        let current = generation
        sendingPastedThreadID = id
        Task {
            defer { if generation == current { sendingPastedThreadID = nil } }
            for (index, image) in images.enumerated() {
                guard generation == current else { return }
                updatePastedImage(image.id, thread: id, state: .sending)
                do {
                    let state = try await api.sendMedia(image.data, filename: image.filename,
                        mime: image.mimeType, thread: id, requestID: image.requestID.uuidString, replyTo: index == 0 ? replyID : nil)
                    guard generation == current else { return }
                    if state == "sent" {
                        if index == 0, selectedThreadID == id, replyingToMessage?.id == replyID { replyingToMessage = nil }
                        pastedImagesByThread[id]?.removeAll { $0.id == image.id }
                        continue
                    }
                    if state == "upload_failed" {
                        if let index = pastedImagesByThread[id]?.firstIndex(where: { $0.id == image.id }) {
                            pastedImagesByThread[id]?[index].requestID = UUID()
                        }
                        updatePastedImage(image.id, thread: id, state: .ready)
                        fileSendErrorMessage = "Image upload failed. You can retry."
                        return
                    }
                } catch {
                    guard generation == current else { return }
                }
                updatePastedImage(image.id, thread: id, state: .uncertain)
                fileSendErrorMessage = "Check the conversation before retrying this image."
                await refreshOutbox()
                return
            }
            guard generation == current else { return }
            await loadMessages(id, refresh: true)
            await refreshInbox()
            if selectedThreadID == id, currentDraft == draft,
               !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                sendingPastedThreadID = nil
                sendCurrentDraft()
            }
        }
    }

    private func updatePastedImage(_ imageID: UUID, thread: String, state: PastedChatImage.State) {
        guard let index = pastedImagesByThread[thread]?.firstIndex(where: { $0.id == imageID }) else { return }
        pastedImagesByThread[thread]?[index].state = state
    }
}
