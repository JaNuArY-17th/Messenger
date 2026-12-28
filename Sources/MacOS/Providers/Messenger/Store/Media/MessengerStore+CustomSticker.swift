import Foundation

extension MessengerStore {
    func sendCustomSticker(fileURL: URL, width: Int, height: Int, sticker: CustomSticker) {
        guard let threadID = selectedThreadID ?? activeHeader?.threadId else {
            fileSendErrorMessage = "Open a conversation before sending a sticker."
            return
        }
        guard let socketPath = nativeBackendSocketPath,
              let stagingDir = BackendProcess.shared.stagingDirectory else {
            fileSendErrorMessage = "The local Messenger backend is not connected."
            return
        }
        let reply = replyingToMessage
        let requestID = UUID().uuidString
        Task { [weak self] in
            do {
                try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)
                let api = BackendAPIClient(socketPath: socketPath)
                let result = try await api.sendCustomSticker(
                    threadID: threadID,
                    clientRequestID: requestID,
                    fileURL: fileURL,
                    width: width,
                    height: height,
                    stagingDirectory: stagingDir,
                    replyTo: reply?.id
                )
                guard let self, self.nativeBackendSocketPath == socketPath else { return }
                if result.state == "sent", self.selectedThreadID == threadID, self.replyingToMessage?.id == reply?.id {
                    self.replyingToMessage = nil
                }
                if result.state != "sent" {
                    self.fileSendErrorMessage = "Custom sticker could not be confirmed (\(result.state))."
                }
            } catch {
                guard let self else { return }
                self.fileSendErrorMessage = error.localizedDescription
            }
        }
    }
}
