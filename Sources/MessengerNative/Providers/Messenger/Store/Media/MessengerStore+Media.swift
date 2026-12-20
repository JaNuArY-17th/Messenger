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
        if isSendingFile {
            pendingFileQueue.append(PendingFileSend(source: .file(url), threadID: threadID))
        } else {
            sendNativeFile(from: url, threadID: threadID)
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
        guard let threadID = selectedThreadID ?? activeHeader?.threadId else {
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
        sendPickerMedia(threadID: threadID, optimisticAttachment: attachment, reloadCatalogAfterSend: true) { api, requestID in
            try await api.sendSticker(threadID: threadID, clientRequestID: requestID, stickerID: item.stickerID)
        }
    }

    func sendPackSticker(_ item: PackSticker) {
        guard let threadID = selectedThreadID ?? activeHeader?.threadId else {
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
        sendPickerMedia(threadID: threadID, optimisticAttachment: attachment, reloadCatalogAfterSend: true) { api, requestID in
            try await api.sendSticker(threadID: threadID, clientRequestID: requestID, stickerID: item.stickerID, packID: item.packID)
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
        sendPickerMedia(threadID: threadID, optimisticAttachment: attachment, reloadCatalogAfterSend: false) { api, requestID in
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
        sendPickerMedia(threadID: threadID, optimisticAttachment: attachment, reloadCatalogAfterSend: false) { api, requestID in
            try await api.sendGif(threadID: threadID, clientRequestID: requestID, attachmentID: "giphy:\(item.id)")
        }
    }

    func sendPickerMedia(
        threadID: String,
        optimisticAttachment: MessageAttachment,
        reloadCatalogAfterSend: Bool,
        perform: @escaping (BackendAPIClient, String) async throws -> BackendSendResult
    ) {
        guard nativeBackendSocketPath != nil else {
            fileSendErrorMessage = "The local Messenger backend is not connected."
            return
        }
        guard let threadIDForTask = selectedThreadID ?? activeHeader?.threadId, threadIDForTask == threadID else {
            fileSendErrorMessage = "Open a conversation before sending."
            return
        }
        guard !isSendingFile, !isSendingPickerMedia else { return }
        let socketPath = nativeBackendSocketPath!
        isSendingPickerMedia = true
        fileSendErrorMessage = nil
        let requestID = UUID().uuidString
        let optimisticID = "opt_picker_\(requestID)"
        var current = messagesByThread[threadID] ?? []
        current.append(Message(
            id: optimisticID,
            senderName: "You",
            isOutgoing: true,
            text: "",
            timestampMs: Int64(Date().timeIntervalSince1970 * 1000),
            attachments: [optimisticAttachment],
            deliveryStatus: "sending",
            isOptimistic: true
        ))
        setMessages(current, for: threadID)
        recordOutgoingSend(in: threadID)
        latestRevision &+= 1
        Task { [weak self] in
            do {
                let result = try await perform(BackendAPIClient(socketPath: socketPath), requestID)
                guard result.state == "sent" else { throw BackendAPIError.fileSendUncertain }
                guard let self else { return }
                if var messages = self.messagesByThread[threadID] {
                    let beforeCount = messages.count
                    messages.removeAll { $0.id == optimisticID }
                    if messages.count != beforeCount {
                        self.setMessages(messages, for: threadID)
                    }
                }
                try await self.loadNativeMessages(threadID: threadID, socketPath: socketPath)
                if reloadCatalogAfterSend {
                    self.loadStickerCatalog(force: true)
                }
                self.fileSendErrorMessage = nil
            } catch {
                guard let self else { return }
                if var messages = self.messagesByThread[threadID] {
                    let beforeCount = messages.count
                    messages.removeAll { $0.id == optimisticID }
                    if messages.count != beforeCount {
                        self.setMessages(messages, for: threadID)
                    }
                }
                self.fileSendErrorMessage = error.localizedDescription
                await self.reloadUncertainSends(socketPath: socketPath)
            }
            self?.isSendingPickerMedia = false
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
        if isSendingFile {
            pendingFileQueue.append(PendingFileSend(
                source: .data(data, filename: filename, mimeType: mimeType),
                threadID: threadID
            ))
            return
        }
        sendNativeFile(data: data, filename: filename, mimeType: mimeType, threadID: threadID)
    }

    func sendNativeFile(data: Data, filename: String, mimeType: String, threadID: String) {
        isSendingFile = true
        fileSendErrorMessage = nil
        if let socketPath = nativeBackendSocketPath,
           let stagingDirectory = BackendProcess.shared.stagingDirectory {
            let stagedURL = stagingDirectory.appendingPathComponent("\(UUID().uuidString).\(URL(fileURLWithPath: filename).pathExtension)")
            Task { [weak self] in
                do {
                    try await Task.detached(priority: .userInitiated) { try data.write(to: stagedURL, options: .atomic) }.value
                    await self?.sendStagedNativeFile(stagedURL, originalFilename: filename, mimeType: mimeType, threadID: threadID, socketPath: socketPath)
                } catch {
                    try? FileManager.default.removeItem(at: stagedURL)
                    guard let self else { return }
                    self.isSendingFile = false
                    self.fileSendErrorMessage = error.localizedDescription
                    self.drainNextQueuedFile()
                }
            }
            return
        }
        isSendingFile = false
        fileSendErrorMessage = "The local Messenger backend is not connected."
        drainNextQueuedFile()
    }

    func sendNativeFile(from url: URL, threadID: String) {
        guard let socketPath = nativeBackendSocketPath,
              let stagingDirectory = BackendProcess.shared.stagingDirectory else { return }
        let filename = url.lastPathComponent
        let fileMimeType = mimeType(for: url)
        isSendingFile = true
        fileSendErrorMessage = nil
        Task { [weak self] in
            await self?.sendNativeFileRequest(
                sourceURL: url,
                originalFilename: filename,
                mimeType: fileMimeType,
                threadID: threadID,
                socketPath: socketPath,
                stagingDirectory: stagingDirectory
            )
        }
    }

    func sendStagedNativeFile(_ url: URL, originalFilename: String, mimeType: String, threadID: String, socketPath: String) async {
        guard let stagingDirectory = BackendProcess.shared.stagingDirectory else {
            try? FileManager.default.removeItem(at: url)
            isSendingFile = false
            drainNextQueuedFile()
            return
        }
        await sendNativeFileRequest(
            sourceURL: url,
            originalFilename: originalFilename,
            mimeType: mimeType,
            threadID: threadID,
            socketPath: socketPath,
            stagingDirectory: stagingDirectory
        )
        try? FileManager.default.removeItem(at: url)
    }

    func sendNativeFileRequest(sourceURL: URL, originalFilename: String, mimeType: String, threadID: String, socketPath: String, stagingDirectory: URL) async {
        defer {
            isSendingFile = false
            drainNextQueuedFile()
        }
        let requestID = UUID().uuidString
        let optimisticID = "opt_media_\(requestID)"
        var previewImageData: Data?
        if mimeType.lowercased().hasPrefix("image/") {
            previewImageData = await Task.detached(priority: .userInitiated) {
                try? Data(contentsOf: sourceURL)
            }.value
        }
        if (selectedThreadID ?? activeHeader?.threadId) == threadID {
            let isImage = mimeType.lowercased().hasPrefix("image/")
            let optimisticURL = isImage ? "messengernative-media://media/\(requestID)" : sourceURL.absoluteString
            if let previewImageData {
                NativeMediaCache.shared.seedImage(data: previewImageData, for: optimisticURL)
            }
            let attachment = MessageAttachment(
                id: requestID, kind: isImage ? "image" : "file", url: optimisticURL,
                title: originalFilename, mimeType: mimeType)
            let optimisticMsg = Message(
                id: optimisticID, senderName: "You", isOutgoing: true, text: "",
                timestampMs: Int64(Date().timeIntervalSince1970 * 1000),
                attachments: [attachment], deliveryStatus: "sending", isOptimistic: true)
            var current = messagesByThread[threadID] ?? []
            current.append(optimisticMsg)
            setMessages(current, for: threadID)
            recordOutgoingSend(in: threadID)
            latestRevision &+= 1
        }
        do {
            let result = try await BackendAPIClient(socketPath: socketPath).sendFile(
                threadID: threadID,
                clientRequestID: requestID,
                fileURL: sourceURL,
                filename: originalFilename,
                mimeType: mimeType,
                stagingDirectory: stagingDirectory
            )
            guard result.state == "sent" else { throw BackendAPIError.fileSendUncertain }
            if let previewImageData, let attID = result.attachmentID, !attID.isEmpty {
                let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
                let encoded = attID.addingPercentEncoding(withAllowedCharacters: allowed) ?? attID
                NativeMediaCache.shared.seedImage(data: previewImageData, for: "messengernative-media://media/\(encoded)")
            }
            if var current = messagesByThread[threadID] {
                let beforeCount = current.count
                current.removeAll { $0.id == optimisticID }
                if current.count != beforeCount {
                    setMessages(current, for: threadID)
                }
            }
            try await loadNativeMessages(threadID: threadID, socketPath: socketPath)
            fileSendErrorMessage = nil
        } catch {
            if var current = messagesByThread[threadID] {
                let beforeCount = current.count
                current.removeAll { $0.id == optimisticID }
                if current.count != beforeCount {
                    setMessages(current, for: threadID)
                }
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
            sendNativeFile(from: url, threadID: next.threadID)
        case .data(let data, let filename, let mimeType):
            sendNativeFile(data: data, filename: filename, mimeType: mimeType, threadID: next.threadID)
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
