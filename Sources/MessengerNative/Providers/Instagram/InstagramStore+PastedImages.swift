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
        let trimmedDraft = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let replyID = replyingToMessage?.id
        let current = generation
        sendingPastedThreadID = id

        let sentIDs = Set(images.map(\.id))
        pastedImagesByThread[id]?.removeAll { sentIDs.contains($0.id) }
        if !trimmedDraft.isEmpty {
            currentDraft = ""
            replyingToMessage = nil
        }

        var currentMessages = messageCache[id] ?? []
        let baseTimestamp = Int64(Date().timeIntervalSince1970 * 1000)
        for (offset, image) in images.enumerated() {
            let optimisticID = "opt_paste_" + image.id.uuidString
            let mediaURL = "messengernative-media://media/" + image.id.uuidString
            NativeMediaCache.shared.seedImage(data: image.data, for: mediaURL)
            let attachment = MessageAttachment(id: image.id.uuidString, kind: "image", url: mediaURL,
                                               title: image.filename, mimeType: image.mimeType)
            currentMessages.append(Message(id: optimisticID, senderName: "You", isOutgoing: true, text: "",
                timestampMs: baseTimestamp + Int64(offset), attachments: [attachment],
                deliveryStatus: "sending", isOptimistic: true))
        }
        setInstagramMessages(currentMessages, for: id)

        Task {
            defer { if generation == current { sendingPastedThreadID = nil } }
            for (index, image) in images.enumerated() {
                let optimisticID = "opt_paste_" + image.id.uuidString
                guard generation == current else { return }
                do {
                    let state = try await api.sendMedia(image.data, filename: image.filename,
                        mime: image.mimeType, thread: id, requestID: image.requestID.uuidString, replyTo: index == 0 ? replyID : nil)
                    guard generation == current else { return }
                    if state == "sent" {
                        if index == 0, selectedThreadID == id, replyingToMessage?.id == replyID { replyingToMessage = nil }
                        removeOptimisticInstagramPaste(optimisticID, threadID: id)
                        continue
                    }
                    if state == "upload_failed" {
                        removeOptimisticInstagramPaste(optimisticID, threadID: id)
                        restoreInstagramPastedImages(Array(images[index...]), threadID: id, firstState: .ready)
                        fileSendErrorMessage = "Image upload failed. You can retry."
                        return
                    }
                } catch {
                    guard generation == current else { return }
                }
                removeOptimisticInstagramPaste(optimisticID, threadID: id)
                restoreInstagramPastedImages(Array(images[index...]), threadID: id, firstState: .uncertain)
                fileSendErrorMessage = "Check the conversation before retrying this image."
                await refreshOutbox()
                return
            }
            guard generation == current else { return }
            await loadMessages(id, refresh: true)
            await refreshInbox()
            if selectedThreadID == id, !trimmedDraft.isEmpty {
                sendingPastedThreadID = nil
                let previousDraft = currentDraft
                currentDraft = trimmedDraft
                sendCurrentDraft()
                currentDraft = previousDraft
            }
        }
    }

    private func removeOptimisticInstagramPaste(_ id: String, threadID: String) {
        guard var messages = messageCache[threadID] else { return }
        messages.removeAll { $0.id == id }
        setInstagramMessages(messages, for: threadID)
    }

    private func restoreInstagramPastedImages(_ remaining: [PastedChatImage], threadID: String, firstState: PastedChatImage.State) {
        for (offset, item) in remaining.enumerated() {
            var restored = item
            if offset == 0 {
                restored.state = firstState
                if firstState == .ready { restored.requestID = UUID() }
            } else {
                restored.state = .ready
            }
            pastedImagesByThread[threadID, default: []].append(restored)
        }
    }

    private func updatePastedImage(_ imageID: UUID, thread: String, state: PastedChatImage.State) {
        guard let index = pastedImagesByThread[thread]?.firstIndex(where: { $0.id == imageID }) else { return }
        pastedImagesByThread[thread]?[index].state = state
    }
}
