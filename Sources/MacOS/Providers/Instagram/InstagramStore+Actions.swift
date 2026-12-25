import AppKit
import Foundation
import UniformTypeIdentifiers

extension InstagramStore {
    func react(to message: Message, emoji: String) {
        guard let id = selectedThreadID, let api, !message.isOptimistic else { return }
        let existing = message.reactions.first { $0.emoji == emoji && $0.actorIDs.contains(account ?? "") }
        Task {
            do {
                try await api.action(existing == nil ? "react" : "unreact", thread: id, message: message.id, text: emoji)
                await loadMessages(id, refresh: true)
            } catch { fileSendErrorMessage = error.localizedDescription }
        }
    }
    func startEditingMessage(_ message: Message) {
        guard message.isOutgoing, !message.text.isEmpty else { return }
        replyingToMessage = nil
        editingMessageID = message.id
        currentDraft = message.text
        composerFocusTrigger += 1
    }
    func startReply(to message: Message) {
        editingMessageID = nil
        replyingToMessage = message
        composerFocusTrigger += 1
    }
    func unsendMessage(_ message: Message) {
        guard let id = selectedThreadID, let api, message.isOutgoing else { return }
        pendingUnsendMessage = nil
        Task {
            do {
                try await api.action("unsend", thread: id, message: message.id)
                await loadMessages(id, refresh: true)
                await refreshInbox()
            } catch { fileSendErrorMessage = error.localizedDescription }
        }
    }
    func sendQuickReaction() {
        guard let id = selectedThreadID, let api else { return }
        let replyID = replyingToMessage?.id
        let current = generation
        if replyID != nil {
            replyingToMessage = nil
        }
        Task {
            do {
                let result = try await api.send("❤️", thread: id, requestID: UUID().uuidString, replyTo: replyID)
                if result.state != "sent" { throw InstagramError.uncertainSend }
                guard generation == current else { return }
                await loadMessages(id, refresh: true)
            } catch { fileSendErrorMessage = error.localizedDescription }
        }
    }
    func sendFile(at url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size > 0, size <= 20 * 1024 * 1024 else { throw InstagramError.unsupported }
            let data = try Data(contentsOf: url)
            let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? ""
            sendFile(data: data, filename: url.lastPathComponent, mimeType: mime)
        } catch { fileSendErrorMessage = error.localizedDescription }
    }
    func sendFile(data: Data, filename: String, mimeType: String) {
        guard let id = selectedThreadID, let api, !id.hasPrefix("new-"),
              !data.isEmpty, data.count <= 20 * 1024 * 1024,
              ["image/", "video/", "audio/"].contains(where: { mimeType.hasPrefix($0) }) else {
            fileSendErrorMessage = "Choose an image, video or audio file up to 20 MB in an existing chat."
            return
        }
        let replyID = replyingToMessage?.id
        let current = generation
        isSendingFile = true
        Task {
            defer { isSendingFile = false }
            do {
                let state = try await api.sendMedia(data, filename: filename, mime: mimeType, thread: id, requestID: UUID().uuidString, replyTo: replyID)
                guard generation == current else { return }
                if state == "upload_failed" {
                    fileSendErrorMessage = "Media upload failed. You can retry."
                    return
                }
                guard state == "sent" else { throw InstagramError.uncertainSend }
                if selectedThreadID == id, replyingToMessage?.id == replyID { replyingToMessage = nil }
                await loadMessages(id, refresh: true)
                await refreshInbox()
            } catch {
                guard generation == current else { return }
                fileSendErrorMessage = error.localizedDescription
                await refreshOutbox()
            }
        }
    }
}
