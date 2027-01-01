import AppKit
import Foundation
import SwiftUI

extension MessengerStore {
    public var currentDraft: String {
        get {
            guard let tid = selectedThreadID ?? activeHeader?.threadId else { return "" }
            return draftsByThread[draftKey(accountID: BackendProcess.shared.activeAccountID, threadID: tid)] ?? ""
        }
        set {
            guard let tid = selectedThreadID ?? activeHeader?.threadId else { return }
            let accountID = BackendProcess.shared.activeAccountID
            let key = draftKey(accountID: accountID, threadID: tid)
            guard draftsByThread[key] != newValue else { return }
            draftsByThread[key] = newValue
            scheduleDraftSave(accountID: accountID, threadID: tid, key: key, body: newValue)
            let isComposing = !newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            if !suppressDraftTypingDispatch,
               let action = outgoingTyping.draftChanged(isTyping: isComposing) {
                dispatchOutgoingTypingAction(action, threadID: tid)
            }
        }
    }

    func draftKey(accountID: String?, threadID: String) -> String {
        "\(accountID ?? "unscoped"):\(threadID)"
    }

    public func savedDraftText(for threadID: String) -> String? {
        let key = draftKey(accountID: BackendProcess.shared.activeAccountID, threadID: threadID)
        return DraftPreviewFormatter.normalize(draftsByThread[key])
    }

    func loadDraft(accountID: String, threadID: String, socketPath: String) {
        let key = draftKey(accountID: accountID, threadID: threadID)
        guard !composerService.dirtyDraftKeys.contains(key) else { return }
        let revision = draftRevisionByKey[key, default: 0]
        Task { [weak self] in
            do {
                let draft = try await BackendAPIClient(socketPath: socketPath, accountID: accountID).draft(threadID: threadID)
                guard let self,
                      self.nativeBackendSocketPath == socketPath,
                      BackendProcess.shared.activeAccountID == accountID,
                      self.selectedThreadID == threadID,
                      !self.composerService.dirtyDraftKeys.contains(key),
                      self.draftRevisionByKey[key, default: 0] == revision else { return }
                self.draftsByThread[key] = draft.body
            } catch {
                // Draft restoration is opportunistic; typing and sending should stay responsive.
            }
        }
    }

    func scheduleDraftSave(accountID: String?, threadID: String, key: String, body: String) {
        guard let accountID, let socketPath = nativeBackendSocketPath,
              BackendProcess.shared.activeAccountID == accountID else { return }
        composerService.scheduleDraftSave(accountID: accountID, socketPath: socketPath, threadID: threadID, key: key, body: body)
    }

    // Outgoing typing indicators are best-effort: failures are swallowed and
    // never surface as composer errors. Requests are serialized per store so a
    // rapid stop/start sequence cannot be reordered by the transport.
    func dispatchOutgoingTypingAction(_ action: OutgoingTypingAction, threadID: String) {
        guard let socketPath = nativeBackendSocketPath,
              let accountID = BackendProcess.shared.activeAccountID else { return }
        let previous = typingSendChain
        typingSendChain = Task { [weak self] in
            _ = await previous?.value
            guard let self,
                  self.nativeBackendSocketPath == socketPath,
                  BackendProcess.shared.activeAccountID == accountID else { return }
            _ = try? await BackendAPIClient(socketPath: socketPath, accountID: accountID)
                .sendTyping(threadID: threadID, typing: action == .start)
        }
    }
}
