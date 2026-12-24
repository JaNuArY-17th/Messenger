import Foundation

struct ZaloPendingFile: Identifiable {
    let id: UUID
    let url: URL
    var uncertain = false

    var name: String { url.lastPathComponent }

    static func stage(_ source: URL) throws -> Self {
        let access = source.startAccessingSecurityScopedResource()
        defer { if access { source.stopAccessingSecurityScopedResource() } }
        let resolved = source.resolvingSymlinksInPath()
        let values = try resolved.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard source.isFileURL, values.isRegularFile == true,
              let size = values.fileSize, size > 0, size <= 50 * 1024 * 1024 else {
            throw ZaloFileError.invalidSize
        }
        let id = UUID()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("zalo-pending-" + id.uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let destination = directory.appendingPathComponent(source.lastPathComponent)
        do { try FileManager.default.copyItem(at: resolved, to: destination) }
        catch { try? FileManager.default.removeItem(at: directory); throw error }
        return Self(id: id, url: destination)
    }

    func remove() {
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }
}

enum ZaloFileError: LocalizedError {
    case invalidSize
    var errorDescription: String? { "Tệp phải có dung lượng từ 1 byte đến 50 MB." }
}

extension ZaloStore {
    func stageFiles(_ urls: [URL]) {
        guard editingMessageID == nil, let thread = selectedThreadID, !isSendingPastedImages else { return }
        var images: [PastedChatImage] = []
        for url in urls {
            if let image = ComposerImageClipboard.image(from: url) {
                images.append(image)
                continue
            }
            do {
                let item = try ZaloPendingFile.stage(url)
                pendingFilesByThread[thread, default: []].append(item)
            } catch { fileSendErrorMessage = error.localizedDescription }
        }
        if !images.isEmpty {
            addPastedImages(images)
        }
    }

    func removePendingFile(_ id: UUID, delivered: Bool = false) {
        guard let thread = selectedThreadID, !isSendingPastedImages,
              let index = pendingFilesByThread[thread]?.firstIndex(where: { $0.id == id }) else { return }
        let item = pendingFilesByThread[thread]![index]
        if item.uncertain && !delivered { return }
        item.remove()
        pendingFilesByThread[thread]?.remove(at: index)
    }

    func confirmPendingFileNotSent(_ id: UUID) {
        guard let thread = selectedThreadID,
              let index = pendingFilesByThread[thread]?.firstIndex(where: { $0.id == id }) else { return }
        pendingFilesByThread[thread]?[index].uncertain = false
    }

    func confirmPastedImageNotSent(_ id: UUID) {
        guard let thread = selectedThreadID,
              let index = pastedImagesByThread[thread]?.firstIndex(where: { $0.id == id }) else { return }
        pastedImagesByThread[thread]?[index].state = .ready
    }

    func clearPendingFiles() {
        for items in pendingFilesByThread.values { for item in items { item.remove() } }
        pendingFilesByThread = [:]
    }
}

extension ZaloStore {
    func sendQueuedFilesDraft() {
        guard let thread = selectedThreadID, let api, sendingPastedThreadID == nil, !isSendingFile,
              let files = pendingFilesByThread[thread], !files.isEmpty,
              !files.contains(where: { $0.uncertain }), !hasUncertainSend(threadID: thread),
              (pastedImagesByThread[thread] ?? []).allSatisfy({ $0.state == .ready }) else { return }
        let body = currentDraft
        let reply = replyingToMessage
        let mentions = pendingDraftMentions
        let images = pastedImagesByThread[thread] ?? []
        let current = generation
        currentDraft = ""; replyingToMessage = nil; pendingDraftMentions = []; drafts[thread] = nil
        pastedImagesByThread.removeValue(forKey: thread)
        sendingPastedThreadID = thread
        fileSendErrorMessage = nil
        Task {
            defer { if generation == current && sendingPastedThreadID == thread { sendingPastedThreadID = nil } }
            var sentImages = 0
            var uncertainImage: UUID?
            var textSent = body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            do {
                if !textSent {
                    let result = try await api.send(body, thread: thread, requestID: UUID().uuidString,
                                                    replyTo: reply?.id, mentions: mentions)
                    guard result.state == "sent" else { throw ZaloError.uncertain }
                    textSent = true
                }
                if textSent { draftThreads.remove(thread) }
                for image in images {
                    guard generation == current else { return }
                    let ext = (image.filename as NSString).pathExtension
                    let path = FileManager.default.temporaryDirectory.appendingPathComponent("zalo-paste-" + UUID().uuidString + "." + (ext.isEmpty ? "png" : ext))
                    try image.data.write(to: path)
                    defer { try? FileManager.default.removeItem(at: path) }
                    do { _ = try await api.sendPhoto(thread: thread, filePath: path.path, caption: "") }
                    catch {
                        if !Self.isDefiniteFileFailure(error) { uncertainImage = image.id }
                        throw error
                    }
                    sentImages += 1
                }
                for file in files {
                    guard generation == current else { return }
                    do {
                        try await sendStagedAttachment(file.url, thread: thread, api: api)
                    } catch {
                        if generation == current, !Self.isDefiniteFileFailure(error),
                           let index = pendingFilesByThread[thread]?.firstIndex(where: { $0.id == file.id }) {
                            pendingFilesByThread[thread]?[index].uncertain = true
                        }
                        throw error
                    }
                    guard generation == current else { return }
                    file.remove()
                    pendingFilesByThread[thread]?.removeAll { $0.id == file.id }
                }
                guard generation == current else { return }
                pendingFilesByThread.removeValue(forKey: thread)
                draftThreads.remove(thread)
                await loadMessages(thread, refresh: true)
                await refreshInbox()
                outgoingSendThreadID = thread; outgoingSendRevision += 1
            } catch {
                guard generation == current else { return }
                var remaining = Array(images.dropFirst(sentImages))
                if let uncertainImage, let index = remaining.firstIndex(where: { $0.id == uncertainImage }) {
                    remaining[index].state = .uncertain
                }
                if !remaining.isEmpty { pastedImagesByThread[thread] = remaining + (pastedImagesByThread[thread] ?? []) }
                if !textSent {
                    if Self.isDefiniteFileFailure(error) {
                        if selectedThreadID == thread && currentDraft.isEmpty {
                            currentDraft = body; replyingToMessage = reply; pendingDraftMentions = mentions
                        } else { drafts[thread] = body }
                    } else { await refreshOutbox() }
                }
                fileSendErrorMessage = error.localizedDescription
                await loadMessages(thread, refresh: true)
                await refreshInbox()
            }
        }
    }

    static func isDefiniteFileFailure(_ error: Error) -> Bool {
        if case BackendTransportError.httpFailure(let code, _) = error { return (400..<500).contains(code) }
        return false
    }
}
