import AppKit
import Foundation
import OSLog
import SwiftUI

extension MessengerStore {
    public func sendCurrentDraft() {
        if editingMessageID == nil && !pastedImages.isEmpty {
            sendPastedDraft()
            return
        }
        let (text, trimmedMentions) = MentionMatcher.trimmedDraft(currentDraft, mentions: pendingDraftMentions)
        guard !text.isEmpty else { return }
        if let editingID = editingMessageID,
           let tid = selectedThreadID ?? activeHeader?.threadId,
           let socketPath = nativeBackendSocketPath {
            editingMessageID = nil
            currentDraft = ""
            Task { [weak self] in
                do {
                    let api = BackendAPIClient(socketPath: socketPath)
                    try await api.editMessage(threadID: tid, messageID: editingID, text: text)
                    await MainActor.run {
                        // The edit was applied: bring back whatever draft the
                        // user had before entering edit mode (instead of blank).
                        if let self, (self.selectedThreadID ?? self.activeHeader?.threadId) == tid,
                           self.currentDraft.isEmpty, self.editingMessageID == nil {
                            self.restoreDraftBeforeEditing()
                        }
                        guard var list = self?.messagesByThread[tid] else { return }
                        if let idx = list.firstIndex(where: { $0.id == editingID }) {
                            list[idx] = Message(
                                id: list[idx].id, senderName: list[idx].senderName,
                                senderID: list[idx].senderID, senderAvatarURL: list[idx].senderAvatarURL,
                                isOutgoing: list[idx].isOutgoing, text: text,
                                timestampText: list[idx].timestampText, timestampMs: list[idx].timestampMs,
                                offlineThreadingID: list[idx].offlineThreadingID, sectionTimestamp: list[idx].sectionTimestamp,
                                attachments: list[idx].attachments, reactions: list[idx].reactions,
                                replyTo: list[idx].replyTo, deliveryStatus: list[idx].deliveryStatus,
                                seenByAvatars: list[idx].seenByAvatars, readReceipts: list[idx].readReceipts,
                                dataSource: list[idx].dataSource, isOptimistic: false, isEdited: true,
                                isPinned: list[idx].isPinned, canForward: list[idx].canForward,
                            poll: list[idx].poll)
                            self?.setMessages(list, for: tid)
                        }
                    }
                } catch {
                    await MainActor.run {
                        guard let self else { return }
                        self.fileSendErrorMessage = error.localizedDescription
                        // Keep the user's text on transient failure (backend
                        // may report failed or uncertain): re-enter edit mode
                        // only if we are still on the same thread and the
                        // composer draft is still empty.
                        if self.editingMessageID == nil,
                           (self.selectedThreadID ?? self.activeHeader?.threadId) == tid,
                           (self.draftsByThread[self.draftKey(accountID: BackendProcess.shared.activeAccountID, threadID: tid)] ?? "").isEmpty {
                            self.editingMessageID = editingID
                            self.suppressDraftTypingDispatch = true
                            self.currentDraft = text
                            self.suppressDraftTypingDispatch = false
                        }
                    }
                }
            }
            return
        }
        editingMessageID = nil
        sendTextMessage(text, clearDraft: true, retryMentions: trimmedMentions)
    }

    func sendPastedDraft() {
        guard !isSendingPastedImages, !isSendingFile, !isSendingPickerMedia, editingMessageID == nil,
              let tid = selectedThreadID ?? activeHeader?.threadId,
              let socketPath = nativeBackendSocketPath,
              let staging = BackendProcess.shared.stagingDirectory else {
            fileSendErrorMessage = l10n.errors.cannotSendImagesNow
            return
        }
        let account = BackendProcess.shared.activeAccountID
        let key = draftKey(accountID: account, threadID: tid)
        let images = pastedImages.filter { $0.state == .ready }
        // An uncertain image must be resolved or removed before sending the draft.
        guard !pastedImages.contains(where: { $0.state == .uncertain }), !images.isEmpty else {
            fileSendErrorMessage = l10n.errors.checkUnconfirmedImage
            return
        }
        let text = currentDraft
        let (trimmedText, trimmedMentions) = MentionMatcher.trimmedDraft(text, mentions: pendingDraftMentions)
        let reply = replyingToMessage.map {
            ReplyPreview(message: $0)
        }
        fileSendErrorMessage = nil

        // Clear the composer preview/draft immediately and show optimistic image bubbles with loading state.
        let sentIDs = Set(images.map(\.id))
        pastedImagesByDraft[key]?.removeAll { sentIDs.contains($0.id) }
        if !trimmedText.isEmpty {
            draftsByThread[key] = ""
            scheduleDraftSave(accountID: account, threadID: tid, key: key, body: "")
            if selectedThreadID == tid {
                replyingToMessage = nil
                pendingDraftMentions = []
            }
        }
        var currentMessages = messagesByThread[tid] ?? []
        let baselineCount = currentMessages.suffix(10).filter {
            $0.isOutgoing && MessageReconciler.normalizeMessageText($0.text) == ""
        }.count
        let baseTimestamp = Int64(Date().timeIntervalSince1970 * 1000)
        for (offset, image) in images.enumerated() {
            let optimisticID = "opt_paste_" + image.id.uuidString
            let mediaURL = "messengernative-media://media/" + image.id.uuidString
            NativeMediaCache.shared.seedImage(data: image.data, for: mediaURL)
            let attachment = MessageAttachment(id: image.id.uuidString, kind: "image", url: mediaURL,
                                               title: image.filename, mimeType: image.mimeType)
            currentMessages.append(Message(id: optimisticID, senderName: "You", isOutgoing: true, text: "",
                timestampMs: baseTimestamp + Int64(offset), attachments: [attachment],
                deliveryStatus: "sending", isOptimistic: true,
                optimisticCreatedAt: Date(), optimisticBaselineCount: baselineCount + offset))
        }
        setMessages(currentMessages, for: tid)
        recordOutgoingSend(in: tid)

        pastedBatchTasks[key] = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.pastedBatchTasks[key] = nil }
            for image in images {
                let optimisticID = "opt_paste_" + image.id.uuidString
                guard !Task.isCancelled, BackendProcess.shared.activeAccountID == account else { return }
                let path = staging.appendingPathComponent(UUID().uuidString + "-" + image.filename)
                do {
                    try await Task.detached { try image.data.write(to: path, options: .atomic) }.value
                } catch {
                    self.markMessageAsFailed(id: optimisticID, in: tid)
                    self.failedMediaPayloadsByMessageID["failed_\(optimisticID)"] = .data(
                        data: image.data,
                        filename: image.filename,
                        mimeType: image.mimeType,
                        threadID: tid
                    )
                    self.fileSendErrorMessage = error.localizedDescription
                    continue
                }
                defer { try? FileManager.default.removeItem(at: path) }
                guard !Task.isCancelled, BackendProcess.shared.activeAccountID == account else { return }
                do {
                    let result = try await BackendAPIClient(socketPath: socketPath, accountID: account).sendFile(
                        threadID: tid, clientRequestID: image.requestID.uuidString, fileURL: path,
                        filename: image.filename, mimeType: image.mimeType, stagingDirectory: staging)
                    guard !Task.isCancelled, BackendProcess.shared.activeAccountID == account else { return }
                    guard result.clientRequestID == image.requestID.uuidString else {
                        throw BackendAPIError.fileSendUncertain
                    }
                    if result.state == "failed" {
                        self.markMessageAsFailed(id: optimisticID, in: tid)
                        self.failedMediaPayloadsByMessageID["failed_\(optimisticID)"] = .data(
                            data: image.data,
                            filename: image.filename,
                            mimeType: image.mimeType,
                            threadID: tid
                        )
                        self.fileSendErrorMessage = self.l10n.errors.imageSendFailed
                        continue
                    }
                    guard result.state == "sent" else {
                        throw BackendAPIError.fileSendUncertain
                    }
                    self.markOptimisticAsSent(id: optimisticID, in: tid)
                    if self.selectedThreadID == tid {
                        try? await self.loadNativeMessages(threadID: tid, socketPath: socketPath)
                    }
                    if let serverID = result.messageID, !serverID.isEmpty,
                       self.messagesByThread[tid]?.contains(where: { $0.id == serverID }) == true {
                        self.removeOptimisticPaste(optimisticID, threadID: tid)
                    }
                } catch {
                    guard !Task.isCancelled, BackendProcess.shared.activeAccountID == account else { return }
                    let api = BackendAPIClient(socketPath: socketPath, accountID: account)
                    let state = try? await api.outboxState(requestID: image.requestID.uuidString)
                    guard !Task.isCancelled, BackendProcess.shared.activeAccountID == account else { return }
                    if state == "sent" {
                        if self.selectedThreadID == tid {
                            try? await self.loadNativeMessages(threadID: tid, socketPath: socketPath)
                        }
                        self.removeOptimisticPaste(optimisticID, threadID: tid)
                        continue
                    }
                    if state == "failed" || (error as? BackendTransportError).map({ error in
                        if case .connectionFailed = error { return true }
                        return false
                    }) == true {
                        self.markMessageAsFailed(id: optimisticID, in: tid)
                        self.failedMediaPayloadsByMessageID["failed_\(optimisticID)"] = .data(
                            data: image.data, filename: image.filename, mimeType: image.mimeType, threadID: tid
                        )
                        self.fileSendErrorMessage = self.l10n.errors.imageSendFailedRetry
                    } else {
                        self.markMessageAsUncertain(id: optimisticID, in: tid)
                        self.fileSendErrorMessage = self.l10n.errors.checkUnconfirmedImage
                        await self.reloadUncertainSends(socketPath: socketPath)
                    }
                }
            }
            guard !Task.isCancelled, BackendProcess.shared.activeAccountID == account else { return }
            if !trimmedText.isEmpty {
                self.sendTextMessage(trimmedText, clearDraft: false, retryReply: reply, retryMentions: trimmedMentions, threadID: tid)
            }
        }
    }

    func restorePastedImages(_ remaining: [PastedChatImage], key: String, firstState: PastedChatImage.State) {
        for (offset, item) in remaining.enumerated() {
            var restored = item
            if offset == 0 {
                restored.state = firstState
                if firstState == .ready { restored.requestID = UUID() }
            } else {
                restored.state = .ready
            }
            pastedImagesByDraft[key, default: []].append(restored)
        }
    }

    func updatePastedImage(_ id: UUID, key: String, state: PastedChatImage.State) {
        guard let index = pastedImagesByDraft[key]?.firstIndex(where: { $0.id == id }) else { return }
        pastedImagesByDraft[key]?[index].state = state
    }

    func resetFailedPastedImage(_ id: UUID, key: String) {
        guard let index = pastedImagesByDraft[key]?.firstIndex(where: { $0.id == id }) else { return }
        pastedImagesByDraft[key]?[index].state = .ready
        pastedImagesByDraft[key]?[index].requestID = UUID()
    }

    func removeOptimisticPaste(_ id: String, threadID: String) {
        guard var messages = messagesByThread[threadID] else { return }
        messages.removeAll { $0.id == id }
        setMessages(messages, for: threadID)
    }

    func sendTextMessage(_ text: String, clearDraft: Bool, retryReply: ReplyPreview? = nil, retryMentions: [MessageMention]? = nil, threadID: String? = nil) {
        let tid = threadID ?? selectedThreadID ?? activeHeader?.threadId ?? "active"
        let existingMessages = messagesByThread[tid] ?? []
        let mentionsToSend = retryMentions ?? (clearDraft ? pendingDraftMentions : [])
        let replyPreview: ReplyPreview? = clearDraft ? replyingToMessage.map {
            ReplyPreview(message: $0)
        } : retryReply
        let replyToMessageID = replyPreview?.targetID
        let requestID = UUID().uuidString
        let optID = "opt_text_" + requestID
        let optimistic = Message(
            id: optID,
            senderName: "You",
            isOutgoing: true,
            text: text,
            timestampText: "Now",
            replyTo: replyPreview,
            deliveryStatus: "Sending",
            isOptimistic: true,
            mentions: mentionsToSend.isEmpty ? nil : mentionsToSend,
            optimisticCreatedAt: Date()
        )
        NativeResponsivenessMetrics.shared.beginOptimisticSend(messageID: optID)
        setMessages(existingMessages + [optimistic], for: tid)
        recordOutgoingSend(in: tid)
        if clearDraft {
            currentDraft = ""
            pendingDraftMentions = []
            replyingToMessage = nil
        }

        if let socketPath = nativeBackendSocketPath {
            let accountID = BackendProcess.shared.activeAccountID
            Task { [weak self] in
                guard let self, BackendProcess.shared.activeAccountID == accountID else { return }
                let deadline = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(35)) } catch { return }
                    self?.markMessageAsUncertain(id: optID, in: tid)
                }
                defer { deadline.cancel() }
                do {
                    let result = try await BackendAPIClient(socketPath: socketPath).sendText(
                        threadID: tid,
                        clientRequestID: requestID,
                        body: text,
                        replyToMessageID: replyToMessageID,
                        mentions: mentionsToSend
                    )
                    guard BackendProcess.shared.activeAccountID == accountID else { return }
                    guard result.clientRequestID == requestID else {
                        self.markMessageAsUncertain(id: optID, in: tid)
                        return
                    }
                    if result.state == "failed" {
                        self.markMessageAsFailed(id: optID, in: tid)
                        return
                    }
                    guard result.state == "sent", let id = result.messageID, !id.isEmpty else {
                        self.markMessageAsUncertain(id: optID, in: tid)
                        await self.reloadUncertainSends(socketPath: socketPath)
                        return
                    }
                    if let current = self.messagesByThread[tid] {
                        self.setMessages(Self.confirmText(current, optimisticID: optID, serverID: id), for: tid)
                    }
                    if self.selectedThreadID == tid {
                        try? await self.loadNativeMessages(threadID: tid, socketPath: socketPath)
                    }
                } catch {
                    self.markMessageAsUncertain(id: optID, in: tid)
                    await self.reloadUncertainSends(socketPath: socketPath)
                }
            }
            return
        }

        markMessageAsFailed(id: optID, in: tid)
        fileSendErrorMessage = "The local Messenger backend is not connected."
    }

    public func retryFailedMessage(_ message: Message) {
        if let payload = failedMediaPayloadsByMessageID.removeValue(forKey: message.id) {
            deleteFailedMessage(message)
            switch payload {
            case .file(let url, _):
                sendFile(at: url)
            case .data(let data, let filename, let mimeType, _):
                sendFile(data: data, filename: filename, mimeType: mimeType)
            case .sticker(let item, let thread, let reply):
                sendSticker(item, retryReply: reply, retryThreadID: thread)
            case .packSticker(let item, let thread, let reply):
                sendPackSticker(item, retryReply: reply, retryThreadID: thread)
            case .gif(let item, _):
                sendGif(item)
            case .giphy(let item, _):
                sendGiphy(item)
            }
            return
        }
        deleteFailedMessage(message)
        sendTextMessage(message.text, clearDraft: false, retryReply: message.replyTo, retryMentions: message.mentions)
    }

    public func deleteFailedMessage(_ message: Message) {
        failedMediaPayloadsByMessageID.removeValue(forKey: message.id)
        let tid = selectedThreadID ?? activeHeader?.threadId ?? "active"
        guard var list = messagesByThread[tid] else { return }
        list.removeAll { $0.id == message.id }
        setMessages(list, for: tid)
    }

    public func startEditingMessage(_ message: Message) {
        // Pre-fill the composer with the message text for editing.
        guard let tid = selectedThreadID ?? activeHeader?.threadId else { return }
        draftBeforeEditing = (threadID: tid, text: currentDraft)
        editingMessageID = message.id
        suppressDraftTypingDispatch = true
        currentDraft = message.text
        suppressDraftTypingDispatch = false
    }

    public func cancelEditing() {
        editingMessageID = nil
        restoreDraftBeforeEditing()
    }

    /// Writes the pre-edit draft back into its thread's store (directly, since
    /// the composer may already be showing another thread) and persists it.
    func restoreDraftBeforeEditing() {
        guard let saved = draftBeforeEditing else { return }
        draftBeforeEditing = nil
        let accountID = BackendProcess.shared.activeAccountID
        let key = draftKey(accountID: accountID, threadID: saved.threadID)
        guard draftsByThread[key] != saved.text else { return }
        draftsByThread[key] = saved.text
        scheduleDraftSave(accountID: accountID, threadID: saved.threadID, key: key, body: saved.text)
    }

    public func startReply(to message: Message) {
        guard !message.isOptimistic,
              let threadID = selectedThreadID ?? activeHeader?.threadId else { return }
        guard nativeBackendSocketPath != nil,
              (selectedThreadID ?? activeHeader?.threadId) == threadID else { return }
        replyingToMessage = message
        composerFocusTrigger += 1
    }

    public func cancelReply() {
        replyingToMessage = nil
    }

    public func react(to message: Message, emoji: String) {
        guard !message.isOptimistic,
              let threadID = selectedThreadID ?? activeHeader?.threadId else { return }
        if let socketPath = nativeBackendSocketPath {
            // Tapping the reaction you already placed removes it (empty emoji
            // payload, supported by the backend on both Lightspeed and E2EE
            // threads); any other tap (re)sends the emoji. See ReactionToggle.
            let payloadEmoji = ReactionToggle.sendEmoji(
                tapped: emoji,
                on: message,
                selfID: BackendProcess.shared.activeAccountID
            )
            Task {
                do {
                    try await BackendAPIClient(socketPath: socketPath).react(
                        threadID: threadID,
                        messageID: message.id,
                        emoji: payloadEmoji
                    )
                    try await loadNativeMessages(threadID: threadID, socketPath: socketPath)
                } catch {
                    fileSendErrorMessage = error.localizedDescription
                }
            }
            return
        }
        fileSendErrorMessage = "The local Messenger backend is not connected."
    }
}
