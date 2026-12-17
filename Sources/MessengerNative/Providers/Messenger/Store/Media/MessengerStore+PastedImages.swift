import AppKit
import Foundation
import SwiftUI

extension MessengerStore {
    var pastedImages: [PastedChatImage] {
        guard let tid = selectedThreadID ?? activeHeader?.threadId else { return [] }
        return pastedImagesByDraft[draftKey(accountID: BackendProcess.shared.activeAccountID, threadID: tid)] ?? []
    }

    var isSendingPastedImages: Bool {
        guard let tid = selectedThreadID ?? activeHeader?.threadId else { return false }
        return pastedBatchTasks[draftKey(accountID: BackendProcess.shared.activeAccountID, threadID: tid)] != nil
    }

    var hasSendablePastedImages: Bool { pastedImages.contains { $0.state == .ready } }

    func addPastedImages(_ images: [PastedChatImage]) {
        guard !images.isEmpty, !isSendingPastedImages, editingMessageID == nil,
              let tid = selectedThreadID ?? activeHeader?.threadId else { return }
        let key = draftKey(accountID: BackendProcess.shared.activeAccountID, threadID: tid)
        if !mediaService.appendPastedImages(images, key: key) {
            fileSendErrorMessage = l10n.text("Ảnh vượt quá giới hạn 50 MB.", "An image exceeds the 50 MB limit.")
        }
    }

    func removePastedImage(_ id: UUID) {
        guard !isSendingPastedImages, let tid = selectedThreadID ?? activeHeader?.threadId else { return }
        let key = draftKey(accountID: BackendProcess.shared.activeAccountID, threadID: tid)
        mediaService.removePastedImage(id, key: key)
    }
}
