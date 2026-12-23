import AppKit
import Foundation
import Observation
import OSLog
import SwiftUI

@MainActor
@Observable
public final class MessengerStore {
    let settingsService: SettingsService
    let authService = AuthService()
    let sessionService = SessionService()
    let inboxService = InboxService()
    let conversationService = ConversationService()
    let composerService = ComposerService()
    let mediaService = MediaService()

    static let logger = Logger(subsystem: "com.local.messengernative", category: "SecureHistory")

    // E2EE Restore
    public var isE2EEPinChallengeActive: Bool {
        !isE2EEPinChallengeDismissed && encryptedHistoryStatus?.state == "pin_required"
    }

    public var selectedThreadID: String? {
        didSet {
            if oldValue != selectedThreadID {
                typingPollTask?.cancel()
                typingPollTask = nil
                isOtherTyping = false
                if let previousThreadID = oldValue,
                   let action = outgoingTyping.forcedStop() {
                    dispatchOutgoingTypingAction(action, threadID: previousThreadID)
                }
                // Editing context belongs to the previous thread: drop it and
                // restore the draft that was there before the edit prefill.
                if editingMessageID != nil {
                    editingMessageID = nil
                }
                restoreDraftBeforeEditing()
                historyRequest = nil
                isLoadingOlderMessages = false
                isJumpingToMessage = false
                historyLoadNeedsRetry = false
                hasMoreCachedHistory = false
                historyHasMoreBefore = nil
                historyAvailability = "unknown"
                historyConnectionStatus = "disconnected"
                // Member list belongs to the previous thread.
                threadParticipants = []
                participantSearchResults = []
                participantSearchQuery = ""
            }
        }
    }
    // UI state
    public var showQuickSwitcher: Bool = false
    public var showThreadInfo: Bool = false
    public var showNewChatSheet: Bool = false
    public var isJumpingToMessage: Bool = false
    var isViewingSearchSliceByThread: [String: Bool] = [:]
    var lastAutoReadMessageIDByThread: [String: String] = [:]
    var isViewingSearchSlice: Bool {
        guard let tid = selectedThreadID else { return false }
        return isViewingSearchSliceByThread[tid] == true
    }
    var forwardingMessage: Message?
    var pendingUnsendMessage: Message?

    public var previewImageURL: String?
    public var unreadTotalCount: Int = 0
    var unreadMessageCount: Int?
    public var composerFocusTrigger: Int = 0
    public var searchFocusTrigger: Int = 0

    public var l10n: L10n {
        L10n(language: appLanguage)
    }

    public convenience init() { self.init(settingsService: SettingsService()) }

    init(settingsService: SettingsService) {
        self.settingsService = settingsService
        NotificationManager.shared.isEnabled = notificationsEnabled
        NotificationManager.shared.onOpenThread = { [weak self] threadId, accountID in
            guard let self, accountID == nil || accountID == BackendProcess.shared.activeAccountID else { return }
            if let thread = self.threads.first(where: { $0.id == threadId }) {
                self.selectThread(thread)
            } else {
                self.selectThreadByID(threadId)
            }
        }

        NotificationManager.shared.requestAuthorizationIfNeeded()
    }

    public static func reconcileMessages(existing: [Message], incoming: [Message]) -> [Message] {
        MessageReconciler.reconcileMessages(existing: existing, incoming: incoming)
    }

    static func mergeMessageWindow(existing: [Message], incoming: [Message]) -> [Message] {
        MessageReconciler.mergeMessageWindow(existing: existing, incoming: incoming)
    }

}
