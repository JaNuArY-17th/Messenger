import AppKit
import Foundation
import OSLog
import SwiftUI

extension MessengerStore {
    public func sendFile(at url: URL) {
        guard nativeBackendSocketPath != nil else {
            fileSendErrorMessage = "The local Messenger backend is not connected."
            return
        }
        guard let threadID = selectedThreadID ?? activeHeader?.threadId else {
            fileSendErrorMessage = "Open a conversation before sending a file."
            return
        }
        let requestID = UUID().uuidString
        let optimisticID = "opt_media_\(requestID)"
        insertOptimisticFileBubble(
            requestID: requestID,
            optimisticID: optimisticID,
            filename: url.lastPathComponent,
            mimeType: mimeType(for: url),
            previewData: nil,
            sourceURL: url,
            threadID: threadID
        )
        if isSendingFile {
            pendingFileQueue.append(PendingFileSend(
                source: .file(url),
                threadID: threadID,
                requestID: requestID,
                optimisticID: optimisticID
            ))
        } else {
            sendNativeFile(from: url, threadID: threadID, requestID: requestID, optimisticID: optimisticID)
        }
    }

    // MARK: - Sticker and GIF picker catalogs
    //
    func fetchStickerPacks() async throws -> [StickerPack] {
        guard let path = nativeBackendSocketPath else { throw CancellationError() }
        let result = try await BackendAPIClient(socketPath: path).stickerPacks()
        guard nativeBackendSocketPath == path else { throw CancellationError() }
        return result
    }

    func fetchStickerPack(_ id: String) async throws -> [PackSticker] {
        guard let path = nativeBackendSocketPath else { throw CancellationError() }
        let result = try await BackendAPIClient(socketPath: path).stickerPack(id)
        guard nativeBackendSocketPath == path else { throw CancellationError() }
        return result
    }

    func searchPackStickers(_ query: String) async throws -> StickerSearchResult {
        guard let path = nativeBackendSocketPath else { throw CancellationError() }
        let result = try await BackendAPIClient(socketPath: path).searchStickers(query)
        guard nativeBackendSocketPath == path else { throw CancellationError() }
        return result
    }

    func isGiphyEnabled() async -> Bool {
        guard let path = nativeBackendSocketPath else { return false }
        let enabled = (try? await BackendAPIClient(socketPath: path).giphyEnabled()) ?? false
        return nativeBackendSocketPath == path && enabled
    }

    func searchGiphy(_ query: String) async throws -> [RemoteGIF] {
        guard let path = nativeBackendSocketPath else { throw CancellationError() }
        let result = try await BackendAPIClient(socketPath: path).searchGiphy(query)
        guard nativeBackendSocketPath == path else { throw CancellationError() }
        return result
    }

    public func loadStickerCatalog(force: Bool = false) {
        guard let socketPath = nativeBackendSocketPath else { return }
        if !force, !stickerCatalog.isEmpty || isLoadingStickers { return }
        let request = UUID()
        stickerCatalogRequest = request
        isLoadingStickers = true
        stickerCatalogErrorMessage = nil
        Task { [weak self] in
            do {
                let items = try await BackendAPIClient(socketPath: socketPath).stickers()
                guard let self, self.stickerCatalogRequest == request, self.nativeBackendSocketPath == socketPath else { return }
                self.stickerCatalog = items
                self.isLoadingStickers = false
            } catch {
                guard let self, self.stickerCatalogRequest == request, self.nativeBackendSocketPath == socketPath else { return }
                self.isLoadingStickers = false
                self.stickerCatalogErrorMessage = error.localizedDescription
            }
        }
    }

    public func loadGifCatalog(force: Bool = false) {
        guard let socketPath = nativeBackendSocketPath else { return }
        if !force, !gifCatalog.isEmpty || isLoadingGifs { return }
        let request = UUID()
        gifCatalogRequest = request
        isLoadingGifs = true
        gifCatalogErrorMessage = nil
        Task { [weak self] in
            do {
                let items = try await BackendAPIClient(socketPath: socketPath).gifs()
                guard let self, self.gifCatalogRequest == request, self.nativeBackendSocketPath == socketPath else { return }
                self.gifCatalog = items
                self.isLoadingGifs = false
            } catch {
                guard let self, self.gifCatalogRequest == request, self.nativeBackendSocketPath == socketPath else { return }
                self.isLoadingGifs = false
                self.gifCatalogErrorMessage = error.localizedDescription
            }
        }
    }

    public func sendSticker(_ item: StickerItem) {
        sendSticker(item, retryReply: nil, retryThreadID: nil)
    }

    func sendSticker(_ item: StickerItem, retryReply: Message?, retryThreadID: String?) {
        guard let threadID = retryThreadID ?? selectedThreadID ?? activeHeader?.threadId else {
            fileSendErrorMessage = "Open a conversation before sending a sticker."
            return
        }
        let attachment = MessageAttachment(
            id: item.attachmentID,
            kind: "sticker",
            url: "messengernative-media://media/\(item.attachmentID)",
            aspectRatio: item.aspectRatio,
            title: "Sticker",
            mimeType: item.mimeType ?? "image/webp"
        )
        let reply = retryThreadID != nil ? retryReply : replyingToMessage
        sendPickerMedia(
            threadID: threadID,
            optimisticAttachment: attachment,
            reply: reply,
            reloadCatalogAfterSend: true,
            failedPayload: .sticker(item: item, threadID: threadID, reply: reply)
        ) { api, requestID in
            try await api.sendSticker(threadID: threadID, clientRequestID: requestID, stickerID: item.stickerID, replyTo: reply?.id)
        }
    }

    func sendPackSticker(_ item: PackSticker) {
        sendPackSticker(item, retryReply: nil, retryThreadID: nil)
    }

    func sendPackSticker(_ item: PackSticker, retryReply: Message?, retryThreadID: String?) {
        guard let threadID = retryThreadID ?? selectedThreadID ?? activeHeader?.threadId else {
            fileSendErrorMessage = "Open a conversation before sending a sticker."
            return
        }
        let attachment = MessageAttachment(
            id: item.stickerID,
            kind: "sticker",
            url: item.url,
            aspectRatio: item.aspectRatio,
            title: item.label,
            mimeType: "image/webp"
        )
        let reply = retryThreadID != nil ? retryReply : replyingToMessage
        sendPickerMedia(
            threadID: threadID,
            optimisticAttachment: attachment,
            reply: reply,
            reloadCatalogAfterSend: true,
            failedPayload: .packSticker(item: item, threadID: threadID, reply: reply)
        ) { api, requestID in
            try await api.sendSticker(threadID: threadID, clientRequestID: requestID, stickerID: item.stickerID, packID: item.packID, replyTo: reply?.id)
        }
    }

    public func sendGif(_ item: RecentGIF) {
        guard let threadID = selectedThreadID ?? activeHeader?.threadId else {
            fileSendErrorMessage = "Open a conversation before sending a GIF."
            return
        }
        let attachment = MessageAttachment(
            id: item.attachmentID,
            kind: "image",
            url: "messengernative-media://media/\(item.attachmentID)",
            aspectRatio: item.aspectRatio,
            title: item.filename ?? "GIF",
            mimeType: "image/gif"
        )
        sendPickerMedia(
            threadID: threadID,
            optimisticAttachment: attachment,
            reloadCatalogAfterSend: false,
            failedPayload: .gif(item: item, threadID: threadID)
        ) { api, requestID in
            try await api.sendGif(threadID: threadID, clientRequestID: requestID, attachmentID: item.attachmentID)
        }
    }

    func sendGiphy(_ item: RemoteGIF) {
        guard let threadID = selectedThreadID ?? activeHeader?.threadId else {
            fileSendErrorMessage = "Open a conversation before sending a GIF."
            return
        }
        let attachment = MessageAttachment(
            id: "giphy:\(item.id)",
            kind: "image",
            url: item.previewURL,
            aspectRatio: item.aspectRatio,
            title: item.title,
            mimeType: "image/gif"
        )
        sendPickerMedia(
            threadID: threadID,
            optimisticAttachment: attachment,
            reloadCatalogAfterSend: false,
            failedPayload: .giphy(item: item, threadID: threadID)
        ) { api, requestID in
            try await api.sendGif(threadID: threadID, clientRequestID: requestID, attachmentID: "giphy:\(item.id)")
        }
    }

    func sendPickerMedia(
        threadID: String,
        optimisticAttachment: MessageAttachment,
        reply: Message? = nil,
        reloadCatalogAfterSend: Bool,
        failedPayload: FailedMediaSendPayload,
        perform: @escaping (BackendAPIClient, String) async throws -> BackendSendResult
    ) {
        guard let socketPath = nativeBackendSocketPath else {
            fileSendErrorMessage = "The local Messenger backend is not connected."
            return
        }
        guard let threadIDForTask = selectedThreadID ?? activeHeader?.threadId, threadIDForTask == threadID else {
            fileSendErrorMessage = "Open a conversation before sending."
            return
        }
        activePickerSendCount += 1
        isSendingPickerMedia = true
        fileSendErrorMessage = nil
        let requestID = UUID().uuidString
        let optimisticID = "opt_picker_\(requestID)"
        var current = messagesByThread[threadID] ?? []
        let baselineCount = current.suffix(10).filter {
            $0.isOutgoing && MessageReconciler.normalizeMessageText($0.text) == ""
        }.count
        current.append(Message(
            id: optimisticID,
            senderName: "You",
            isOutgoing: true,
            text: "",
            timestampMs: Int64(Date().timeIntervalSince1970 * 1000),
            attachments: [optimisticAttachment],
            replyTo: reply.map { ReplyPreview(message: $0) },
            deliveryStatus: "sending",
            isOptimistic: true,
            optimisticCreatedAt: Date(),
            optimisticBaselineCount: baselineCount
        ))
        setMessages(current, for: threadID)
        if let reply, selectedThreadID == threadID, replyingToMessage?.id == reply.id { replyingToMessage = nil }
        recordOutgoingSend(in: threadID)
        latestRevision &+= 1
        Task { [weak self] in
            defer {
                if let self {
                    self.activePickerSendCount = max(0, self.activePickerSendCount - 1)
                    self.isSendingPickerMedia = self.activePickerSendCount > 0
                }
            }
            do {
                let result = try await perform(BackendAPIClient(socketPath: socketPath), requestID)
                guard let self else { return }
                if reply != nil, result.state != "sent" {
                    if result.state == "failed" {
                        self.markMessageAsFailed(id: optimisticID, in: threadID)
                        self.failedMediaPayloadsByMessageID["failed_\(optimisticID)"] = failedPayload
                        if self.selectedThreadID == threadID, self.replyingToMessage == nil { self.replyingToMessage = reply }
                    } else {
                        self.markMessageAsUncertain(id: optimisticID, in: threadID)
                        await self.reloadUncertainSends(socketPath: socketPath)
                    }
                    return
                }
                guard result.state == "sent" else { throw BackendAPIError.fileSendUncertain }
                self.markOptimisticAsSent(id: optimisticID, in: threadID)
                try? await self.loadNativeMessages(threadID: threadID, socketPath: socketPath)
                if let serverID = result.messageID, !serverID.isEmpty,
                   var messages = self.messagesByThread[threadID],
                   messages.contains(where: { $0.id == serverID }) {
                    messages.removeAll { $0.id == optimisticID }
                    self.setMessages(messages, for: threadID)
                }
                if reloadCatalogAfterSend {
                    self.loadStickerCatalog(force: true)
                }
                self.fileSendErrorMessage = nil
            } catch {
                guard let self else { return }
                if reply != nil {
                    if case BackendTransportError.httpFailure(let status, _) = error, (400..<500).contains(status) {
                        if self.selectedThreadID == threadID, self.replyingToMessage == nil { self.replyingToMessage = reply }
                    } else {
                        self.markMessageAsUncertain(id: optimisticID, in: threadID)
                        self.fileSendErrorMessage = error.localizedDescription
                        await self.reloadUncertainSends(socketPath: socketPath)
                        return
                    }
                }
                self.markMessageAsFailed(id: optimisticID, in: threadID)
                self.failedMediaPayloadsByMessageID["failed_\(optimisticID)"] = failedPayload
                self.fileSendErrorMessage = error.localizedDescription
                await self.reloadUncertainSends(socketPath: socketPath)
            }
        }
    }

    public func openAttachment(_ attachment: MessageAttachment) {
        guard attachment.url.hasPrefix("messengernative-media://"),
              let socketPath = nativeBackendSocketPath,
              let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first else {
            if let url = URL(string: attachment.url) { NSWorkspace.shared.open(url) }
            return
        }
        Task { [weak self] in
            do {
                let data = try await BackendAPIClient(socketPath: socketPath).media(attachmentID: attachment.id)
                let directory = downloads.appendingPathComponent("MessengerNative", isDirectory: true)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let fileName = AttachmentFileName.make(mimeType: attachment.mimeType, originalName: attachment.title, data: data)
                let fileURL = directory.appendingPathComponent(fileName)
                try await Task.detached(priority: .userInitiated) { try data.write(to: fileURL, options: .atomic) }.value
                NSWorkspace.shared.open(fileURL)
            } catch {
                self?.fileSendErrorMessage = error.localizedDescription
            }
        }
    }

    public func sendFile(data: Data, filename: String, mimeType: String) {
        guard let threadID = selectedThreadID ?? activeHeader?.threadId else {
            fileSendErrorMessage = "Open a conversation before sending a file."
            return
        }
        let requestID = UUID().uuidString
        let optimisticID = "opt_media_\(requestID)"
        insertOptimisticFileBubble(
            requestID: requestID,
            optimisticID: optimisticID,
            filename: filename,
            mimeType: mimeType,
            previewData: mimeType.lowercased().hasPrefix("image/") ? data : nil,
            sourceURL: nil,
            threadID: threadID
        )
        if isSendingFile {
            pendingFileQueue.append(PendingFileSend(
                source: .data(data, filename: filename, mimeType: mimeType),
                threadID: threadID,
                requestID: requestID,
                optimisticID: optimisticID
            ))
            return
        }
        sendNativeFile(data: data, filename: filename, mimeType: mimeType, threadID: threadID, requestID: requestID, optimisticID: optimisticID)
    }

    func insertOptimisticFileBubble(
        requestID: String,
        optimisticID: String,
        filename: String,
        mimeType: String,
        previewData: Data?,
        sourceURL: URL?,
        threadID: String
    ) {
        guard (selectedThreadID ?? activeHeader?.threadId) == threadID else { return }
        if (messagesByThread[threadID] ?? []).contains(where: { $0.id == optimisticID }) { return }
        let isImage = mimeType.lowercased().hasPrefix("image/")
        let optimisticURL = isImage ? "messengernative-media://media/\(requestID)" : (sourceURL?.absoluteString ?? "messengernative-media://media/\(requestID)")
        if let previewData, isImage {
            NativeMediaCache.shared.seedImage(data: previewData, for: optimisticURL)
        }
        let attachment = MessageAttachment(
            id: requestID,
            kind: isImage ? "image" : "file",
            url: optimisticURL,
            title: filename,
            mimeType: mimeType
        )
        var current = messagesByThread[threadID] ?? []
        let baselineCount = current.suffix(10).filter {
            $0.isOutgoing && MessageReconciler.normalizeMessageText($0.text) == ""
        }.count
        let optimisticMsg = Message(
            id: optimisticID,
            senderName: "You",
            isOutgoing: true,
            text: "",
            timestampMs: Int64(Date().timeIntervalSince1970 * 1000),
            attachments: [attachment],
            deliveryStatus: "sending",
            isOptimistic: true,
            optimisticCreatedAt: Date(),
            optimisticBaselineCount: baselineCount
        )
        current.append(optimisticMsg)
        setMessages(current, for: threadID)
        recordOutgoingSend(in: threadID)
        latestRevision &+= 1
    }

    func markOptimisticAsSent(id optimisticID: String, in threadID: String) {
        guard var list = messagesByThread[threadID],
              let idx = list.firstIndex(where: { $0.id == optimisticID }) else { return }
        let old = list[idx]
        list[idx] = Message(
            id: old.id,
            senderName: old.senderName,
            senderID: old.senderID,
            senderAvatarURL: old.senderAvatarURL,
            isOutgoing: old.isOutgoing,
            text: old.text,
            timestampText: old.timestampText,
            timestampMs: old.timestampMs,
            offlineThreadingID: old.offlineThreadingID,
            sectionTimestamp: old.sectionTimestamp,
            attachments: old.attachments,
            reactions: old.reactions,
            replyTo: old.replyTo,
            deliveryStatus: "sent",
            seenByAvatars: old.seenByAvatars,
            readReceipts: old.readReceipts,
            dataSource: old.dataSource,
            isOptimistic: true,
            isEdited: old.isEdited,
            isPinned: old.isPinned,
            canForward: old.canForward,
            poll: old.poll,
            mentions: old.mentions,
            optimisticCreatedAt: old.optimisticCreatedAt,
            optimisticBaselineCount: old.optimisticBaselineCount
        )
        setMessages(list, for: threadID)
    }

    func sendNativeFile(data: Data, filename: String, mimeType: String, threadID: String, requestID: String = UUID().uuidString, optimisticID: String? = nil) {
        let resolvedOptID = optimisticID ?? "opt_media_\(requestID)"
        insertOptimisticFileBubble(
            requestID: requestID,
            optimisticID: resolvedOptID,
            filename: filename,
            mimeType: mimeType,
            previewData: mimeType.lowercased().hasPrefix("image/") ? data : nil,
            sourceURL: nil,
            threadID: threadID
        )
        isSendingFile = true
        fileSendErrorMessage = nil
        if let socketPath = nativeBackendSocketPath,
           let stagingDirectory = BackendProcess.shared.stagingDirectory {
            let stagedURL = stagingDirectory.appendingPathComponent("\(UUID().uuidString).\(URL(fileURLWithPath: filename).pathExtension)")
            Task { [weak self] in
                do {
                    try await Task.detached(priority: .userInitiated) { try data.write(to: stagedURL, options: .atomic) }.value
                    await self?.sendStagedNativeFile(
                        stagedURL,
                        originalFilename: filename,
                        mimeType: mimeType,
                        threadID: threadID,
                        socketPath: socketPath,
                        requestID: requestID,
                        optimisticID: resolvedOptID,
                        failedPayload: .data(data: data, filename: filename, mimeType: mimeType, threadID: threadID)
                    )
                } catch {
                    try? FileManager.default.removeItem(at: stagedURL)
                    guard let self else { return }
                    self.isSendingFile = false
                    self.markMessageAsFailed(id: resolvedOptID, in: threadID)
                    self.failedMediaPayloadsByMessageID["failed_\(resolvedOptID)"] = .data(data: data, filename: filename, mimeType: mimeType, threadID: threadID)
                    self.fileSendErrorMessage = error.localizedDescription
                    self.drainNextQueuedFile()
                }
            }
            return
        }
        isSendingFile = false
        markMessageAsFailed(id: resolvedOptID, in: threadID)
        failedMediaPayloadsByMessageID["failed_\(resolvedOptID)"] = .data(data: data, filename: filename, mimeType: mimeType, threadID: threadID)
        fileSendErrorMessage = "The local Messenger backend is not connected."
        drainNextQueuedFile()
    }

    func sendNativeFile(from url: URL, threadID: String, requestID: String = UUID().uuidString, optimisticID: String? = nil) {
        let resolvedOptID = optimisticID ?? "opt_media_\(requestID)"
        let filename = url.lastPathComponent
        let fileMimeType = mimeType(for: url)
        insertOptimisticFileBubble(
            requestID: requestID,
            optimisticID: resolvedOptID,
            filename: filename,
            mimeType: fileMimeType,
            previewData: nil,
            sourceURL: url,
            threadID: threadID
        )
        guard let socketPath = nativeBackendSocketPath,
              let stagingDirectory = BackendProcess.shared.stagingDirectory else {
            markMessageAsFailed(id: resolvedOptID, in: threadID)
            failedMediaPayloadsByMessageID["failed_\(resolvedOptID)"] = .file(url: url, threadID: threadID)
            return
        }
        isSendingFile = true
        fileSendErrorMessage = nil
        Task { [weak self] in
            await self?.sendNativeFileRequest(
                sourceURL: url,
                originalFilename: filename,
                mimeType: fileMimeType,
                threadID: threadID,
                socketPath: socketPath,
                stagingDirectory: stagingDirectory,
                requestID: requestID,
                optimisticID: resolvedOptID,
                failedPayload: .file(url: url, threadID: threadID)
            )
        }
    }

    func sendStagedNativeFile(_ url: URL, originalFilename: String, mimeType: String, threadID: String, socketPath: String, requestID: String, optimisticID: String, failedPayload: FailedMediaSendPayload) async {
        guard let stagingDirectory = BackendProcess.shared.stagingDirectory else {
            try? FileManager.default.removeItem(at: url)
            isSendingFile = false
            markMessageAsFailed(id: optimisticID, in: threadID)
            failedMediaPayloadsByMessageID["failed_\(optimisticID)"] = failedPayload
            drainNextQueuedFile()
            return
        }
        await sendNativeFileRequest(
            sourceURL: url,
            originalFilename: originalFilename,
            mimeType: mimeType,
            threadID: threadID,
            socketPath: socketPath,
            stagingDirectory: stagingDirectory,
            requestID: requestID,
            optimisticID: optimisticID,
            failedPayload: failedPayload
        )
        try? FileManager.default.removeItem(at: url)
    }

    func sendNativeFileRequest(sourceURL: URL, originalFilename: String, mimeType: String, threadID: String, socketPath: String, stagingDirectory: URL, requestID: String, optimisticID: String, failedPayload: FailedMediaSendPayload) async {
        let account = BackendProcess.shared.activeAccountID
        defer {
            if BackendProcess.shared.activeAccountID == account {
                isSendingFile = false
                drainNextQueuedFile()
            }
        }
        var previewImageData: Data?
        if mimeType.lowercased().hasPrefix("image/") {
            previewImageData = await Task.detached(priority: .userInitiated) {
                try? Data(contentsOf: sourceURL)
            }.value
            guard !Task.isCancelled, BackendProcess.shared.activeAccountID == account else { return }
            if let previewImageData {
                NativeMediaCache.shared.seedImage(data: previewImageData, for: "messengernative-media://media/\(requestID)")
            }
        }
        insertOptimisticFileBubble(
            requestID: requestID,
            optimisticID: optimisticID,
            filename: originalFilename,
            mimeType: mimeType,
            previewData: previewImageData,
            sourceURL: sourceURL,
            threadID: threadID
        )
        do {
            let result = try await BackendAPIClient(socketPath: socketPath, accountID: account).sendFile(
                threadID: threadID,
                clientRequestID: requestID,
                fileURL: sourceURL,
                filename: originalFilename,
                mimeType: mimeType,
                stagingDirectory: stagingDirectory
            )
            guard !Task.isCancelled, BackendProcess.shared.activeAccountID == account else { return }
            guard result.state == "sent" else { throw BackendAPIError.fileSendUncertain }
            if let previewImageData, let attID = result.attachmentID, !attID.isEmpty {
                let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
                let encoded = attID.addingPercentEncoding(withAllowedCharacters: allowed) ?? attID
                NativeMediaCache.shared.seedImage(data: previewImageData, for: "messengernative-media://media/\(encoded)")
            }
            markOptimisticAsSent(id: optimisticID, in: threadID)
            try? await loadNativeMessages(threadID: threadID, socketPath: socketPath)
            if let serverID = result.messageID, !serverID.isEmpty,
               var current = messagesByThread[threadID],
               current.contains(where: { $0.id == serverID }) {
                current.removeAll { $0.id == optimisticID }
                setMessages(current, for: threadID)
            }
            fileSendErrorMessage = nil
        } catch {
            guard !Task.isCancelled, BackendProcess.shared.activeAccountID == account else { return }
            let api = BackendAPIClient(socketPath: socketPath, accountID: account)
            let status = try? await api.outboxState(requestID: requestID)
            guard !Task.isCancelled, BackendProcess.shared.activeAccountID == account else { return }
            if status == "sent" {
                markOptimisticAsSent(id: optimisticID, in: threadID)
                try? await loadNativeMessages(threadID: threadID, socketPath: socketPath)
                return
            }
            if status == "failed" {
                markMessageAsFailed(id: optimisticID, in: threadID)
                failedMediaPayloadsByMessageID["failed_\(optimisticID)"] = failedPayload
            } else {
                markMessageAsUncertain(id: optimisticID, in: threadID)
            }
            fileSendErrorMessage = error.localizedDescription
            await reloadUncertainSends(socketPath: socketPath)
        }
    }

    func drainNextQueuedFile() {
        guard !isSendingFile, !pendingFileQueue.isEmpty else { return }
        let next = pendingFileQueue.removeFirst()
        switch next.source {
        case .file(let url):
            sendNativeFile(from: url, threadID: next.threadID, requestID: next.requestID, optimisticID: next.optimisticID)
        case .data(let data, let filename, let mimeType):
            sendNativeFile(data: data, filename: filename, mimeType: mimeType, threadID: next.threadID, requestID: next.requestID, optimisticID: next.optimisticID)
        }
    }

    func mimeType(for url: URL) -> String {
        let ext = url.pathExtension.lowercased()
        switch ext {
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        case "pdf": return "application/pdf"
        default: return "application/octet-stream"
        }
    }
}
