import Foundation

public enum AppLanguage: String, CaseIterable, Identifiable, Sendable {
    case system
    case vietnamese
    case english

    public var id: String { rawValue }

    public var resolved: AppLanguage {
        switch self {
        case .system:
            let preferred = Locale.preferredLanguages.first?.lowercased() ?? "en"
            return preferred.hasPrefix("vi") ? .vietnamese : .english
        case .vietnamese, .english:
            return self
        }
    }

    public var locale: Locale {
        switch resolved {
        case .vietnamese: return Locale(identifier: "vi_VN")
        case .english, .system: return Locale(identifier: "en_US")
        }
    }

    public func title(for displayLanguage: AppLanguage) -> String {
        switch self {
        case .system: return L10nTable.string(.languageSystem, language: displayLanguage)
        case .vietnamese: return L10nTable.string(.languageVietnamese, language: displayLanguage)
        case .english: return L10nTable.string(.languageEnglish, language: displayLanguage)
        }
    }
}

/// Typed localization accessor backed by the centralized `L10nTable`.
///
/// Prefer namespaced accessors such as `l10n.common.close` or `l10n.chat.replyingTo(name)`.
/// Existing flat properties remain as forwarding aliases for backwards compatibility.
public struct L10n: Sendable {
    public let language: AppLanguage
    public let isVietnamese: Bool

    public init(language: AppLanguage) {
        self.language = language.resolved
        self.isVietnamese = self.language == .vietnamese
    }

    public func string(_ key: L10nKey) -> String {
        L10nTable.string(key, language: language)
    }

    public func format(_ key: L10nKey, _ args: CVarArg...) -> String {
        let template = L10nTable.string(key, language: language)
        #if DEBUG
        if UserDefaults.standard.bool(forKey: L10nTable.debugShowKeysDefaultsKey) {
            return template
        }
        #endif
        guard !args.isEmpty else { return template }
        return String(format: template, locale: language.locale, arguments: args)
    }

    /// Legacy inline helper kept during migration. Add new strings to `L10nTable` instead.
    public func text(_ vi: String, _ en: String) -> String {
        isVietnamese ? vi : en
    }

    // MARK: - Namespaces
    public var common: Common { Common(language: language) }
    public var menu: Menu { Menu(language: language) }
    public var auth: Auth { Auth(language: language) }
    public var inbox: Inbox { Inbox(language: language) }
    public var chat: Chat { Chat(language: language) }
    public var threadInfo: ThreadInfo { ThreadInfo(language: language) }
    public var settings: Settings { Settings(language: language) }
    public var notifications: Notifications { Notifications(language: language) }
    public var fonts: Fonts { Fonts(language: language) }
    public var reactions: Reactions { Reactions(language: language) }
    public var calls: Calls { Calls(language: language) }
    public var searchUI: SearchUI { SearchUI(language: language) }
    public var errors: Errors { Errors(language: language) }
    public var whatsapp: WhatsApp { WhatsApp(language: language) }

    public struct Common: Sendable {
        let language: AppLanguage
        private func s(_ key: L10nKey) -> String { L10nTable.string(key, language: language) }

        public var close: String { s(.commonClose) }
        public var cancel: String { s(.commonCancel) }
        public var retry: String { s(.commonRetry) }
        public var delete: String { s(.commonDelete) }
        public var search: String { s(.commonSearch) }
        public var settings: String { s(.commonSettings) }
        public var signOut: String { s(.commonSignOut) }
        public var account: String { s(.commonAccount) }
        public var messengerAccount: String { s(.commonMessengerAccount) }
        public var save: String { s(.commonSave) }
        public var more: String { s(.commonMore) }
        public var dismiss: String { s(.commonDismiss) }
        public var sync: String { s(.commonSync) }
        public var quit: String { s(.commonQuit) }
        public var retryLoadingImage: String { s(.commonRetryLoadingImage) }
        public var allInbox: String { s(.commonAllInbox) }
        public var confirm: String { s(.commonConfirm) }
        public var remove: String { s(.commonRemove) }
        public var actionFailed: String { s(.commonActionFailed) }
        public var confirmContinue: String { s(.commonConfirmContinue) }
        public var you: String { s(.commonYou) }
        public var ok: String { s(.commonOk) }
        public var copy: String { s(.commonCopy) }
        public var back: String { s(.commonBack) }
    }

    public struct Menu: Sendable {
        let language: AppLanguage
        private func s(_ key: L10nKey) -> String { L10nTable.string(key, language: language) }
        private func f(_ key: L10nKey, _ args: CVarArg...) -> String {
            let template = s(key)
            #if DEBUG
            if UserDefaults.standard.bool(forKey: L10nTable.debugShowKeysDefaultsKey) { return template }
            #endif
            return String(format: template, locale: language.locale, arguments: args)
        }

        public var aboutMessenger: String { s(.menuAboutMessenger) }
        public var checkForUpdates: String { s(.menuCheckForUpdates) }
        public var calls: String { s(.menuCalls) }
        public func callSession(_ provider: String) -> String { f(.menuCallSession, provider) }
        public var noConnectedCallAccounts: String { s(.menuNoConnectedCallAccounts) }
        public var quickSwitcher: String { s(.menuQuickSwitcher) }
        public var searchConversations: String { s(.menuSearchConversations) }
        public var syncMessages: String { s(.menuSyncMessages) }
        public func conversationIndex(_ index: Int) -> String { f(.menuConversationIndex, index) }
        public func unreadCount(_ count: Int) -> String { f(.menuBarUnreadCount, count) }
        public var noRecentConversations: String { s(.menuBarNoRecentConversations) }
        public var signInToView: String { s(.menuBarSignInToView) }
        public var openMessenger: String { s(.menuBarOpenMessenger) }
    }

    public struct Auth: Sendable {
        let language: AppLanguage
        private func s(_ key: L10nKey) -> String { L10nTable.string(key, language: language) }
        private func f(_ key: L10nKey, _ args: CVarArg...) -> String {
            let template = s(key)
            #if DEBUG
            if UserDefaults.standard.bool(forKey: L10nTable.debugShowKeysDefaultsKey) { return template }
            #endif
            return String(format: template, locale: language.locale, arguments: args)
        }

        public var loginApprovalTitle: String { s(.authLoginApprovalTitle) }
        public var loginApprovalContinue: String { s(.authLoginApprovalContinue) }
        public var loginApprovalWaiting: String { s(.authLoginApprovalWaiting) }
        public var loginTryAnotherWay: String { s(.authLoginTryAnotherWay) }
        public var loginStepUnsupported: String { s(.authLoginStepUnsupported) }
        public var retryConnection: String { s(.authRetryConnection) }
        public var zaloReloginToOpen: String { s(.authZaloReloginToOpen) }
        public func welcomeTitle(_ provider: String) -> String { f(.authWelcomeTitle, provider) }
        public func cookieStepOpen(_ site: String) -> String { f(.authCookieStepOpen, site) }
        public var cookieStepDevTools: String { s(.authCookieStepDevTools) }
        public var cookieImportButton: String { s(.authCookieImportButton) }
        public var cookieImportReading: String { s(.authCookieImportReading) }
        public var cookieImportWaiting: String { s(.authCookieImportWaiting) }
        public var cookieImportFailed: String { s(.authCookieImportFailed) }
        public var cookieImportPermissionDenied: String { s(.authCookieImportPermissionDenied) }
        public var cookieImportKeychainDenied: String { s(.authCookieImportKeychainDenied) }
        public var cookieImportOpenSettings: String { s(.authCookieImportOpenSettings) }
        public var fdaPromptTitle: String { s(.authFdaPromptTitle) }
        public var fdaPromptMessage: String { s(.authFdaPromptMessage) }
        public var fdaPromptLater: String { s(.authFdaPromptLater) }
        public var fdaPromptOpenSettings: String { s(.authFdaPromptOpenSettings) }
        public var required: String { s(.authRequired) }
        public var optional: String { s(.authOptional) }
        public var signingIn: String { s(.authSigningIn) }
        public var signIn: String { s(.authSignIn) }
        public func cookieEmpty(_ provider: String) -> String { f(.authCookieEmpty, provider) }
        public var cookieNoClipboard: String { s(.authCookieNoClipboard) }
        public var cookieIncomplete: String { s(.authCookieIncomplete) }
        public func cookieWrongPlatform(_ provider: String) -> String { f(.authCookieWrongPlatform, provider) }
        public var cookieReady: String { s(.authCookieReady) }
        public func cookieSubmitting(_ provider: String) -> String { f(.authCookieSubmitting, provider) }
        public var cookieRejected: String { s(.authCookieRejected) }
        public var cookieRetry: String { s(.authCookieRetry) }
        public var cookieBackendUnavailable: String { s(.authCookieBackendUnavailable) }
        public var connectingToMessenger: String { s(.authConnectingToMessenger) }
        public var preparingEncryptedChats: String { s(.authPreparingEncryptedChats) }
        public var connectingToInstagram: String { s(.authConnectingToInstagram) }
        public var signInInstagram: String { s(.authSignInInstagram) }
        public var connectSession: String { s(.authConnectSession) }
        public var finishInstagramSignIn: String { s(.authFinishInstagramSignIn) }
        public var unlockChatsTitle: String { s(.authUnlockChatsTitle) }
        public var unlockChatsBody: String { s(.authUnlockChatsBody) }
        public var verifyingPin: String { s(.authVerifyingPin) }
        public var pinAutoVerifyHint: String { s(.authPinAutoVerifyHint) }
        public var useRecoveryCode: String { s(.authUseRecoveryCode) }
        public var skipForNow: String { s(.authSkipForNow) }
        public var restoreMethodPin: String { s(.authRestoreMethodPin) }
        public var restoreMethodRecovery: String { s(.authRestoreMethodRecovery) }
        public var noSecureHistoryBackup: String { s(.authNoSecureHistoryBackup) }
    }

    public struct Errors: Sendable {
        let language: AppLanguage
        private func s(_ key: L10nKey) -> String { L10nTable.string(key, language: language) }

        public var cannotSendImagesNow: String { s(.errorsCannotSendImagesNow) }
        public var checkUnconfirmedImage: String { s(.errorsCheckUnconfirmedImage) }
        public var imageSendFailed: String { s(.errorsImageSendFailed) }
        public var imageSendFailedRetry: String { s(.errorsImageSendFailedRetry) }
        public var noMessagesToMarkRead: String { s(.errorsNoMessagesToMarkRead) }
        public var imageExceedsLimit: String { s(.errorsImageExceedsLimit) }
    }

    public struct WhatsApp: Sendable {
        let language: AppLanguage
        private func s(_ key: L10nKey) -> String { L10nTable.string(key, language: language) }
        private func f(_ key: L10nKey, _ args: CVarArg...) -> String {
            let template = s(key)
            #if DEBUG
            if UserDefaults.standard.bool(forKey: L10nTable.debugShowKeysDefaultsKey) { return template }
            #endif
            return String(format: template, locale: language.locale, arguments: args)
        }

        public var linkTitle: String { s(.waLinkTitle) }
        public var linkSubtitle: String { s(.waLinkSubtitle) }
        public var modeQR: String { s(.waModeQR) }
        public var modePhone: String { s(.waModePhone) }
        public var qrLoadFailed: String { s(.waQRLoadFailed) }
        public var generatingQR: String { s(.waGeneratingQR) }
        public var qrExpiresPrefix: String { s(.waQRExpiresPrefix) }
        public var qrInstructions: String { s(.waQRInstructions) }
        public var refreshQR: String { s(.waRefreshQR) }
        public var phoneLabel: String { s(.waPhoneLabel) }
        public var pushNotificationToggle: String { s(.waPushNotificationToggle) }
        public var pairCodeInstructions: String { s(.waPairCodeInstructions) }
        public var copied: String { s(.waCopied) }
        public var copyCode: String { s(.waCopyCode) }
        public var pairPhoneHelp: String { s(.waPairPhoneHelp) }
        public var requestingCode: String { s(.waRequestingCode) }
        public var getPairingCode: String { s(.waGetPairingCode) }
        public var requestNewCode: String { s(.waRequestNewCode) }
        public var syncComplete: String { s(.waSyncComplete) }
        public var syncing: String { s(.waSyncing) }
        public func syncStatus(_ phase: String) -> String {
            switch phase.lowercased() {
            case "connecting": s(.waSyncConnecting)
            case "bootstrap": s(.waSyncBootstrap)
            case "recent": s(.waSyncRecent)
            case "full": s(.waSyncFull)
            case "done", "complete", "completed", "idle": s(.waSyncComplete)
            default: s(.waSyncing)
            }
        }
        public func syncChatsCount(_ count: Int) -> String { f(.waSyncChatsCount, count) }
        public func syncMessagesCount(_ count: Int) -> String { f(.waSyncMessagesCount, count) }
        public var loadOlder: String { s(.waLoadOlder) }
        public var filterAll: String { s(.waFilterAll) }
        public var filterUnread: String { s(.waFilterUnread) }
        public var filterCommunities: String { s(.waFilterCommunities) }
        public var filterNewsletters: String { s(.waFilterNewsletters) }
        public var filterBroadcasts: String { s(.waFilterBroadcasts) }
        public var filterStatus: String { s(.waFilterStatus) }
        public var filterStarred: String { s(.waFilterStarred) }
        public var noCommunities: String { s(.waNoCommunities) }
        public var noCommunitiesDesc: String { s(.waNoCommunitiesDesc) }
        public func communityMeta(members: Int, groups: Int) -> String { f(.waCommunityMeta, members, groups) }
        public var announcements: String { s(.waAnnouncements) }
        public var noNewsletters: String { s(.waNoNewsletters) }
        public var noNewslettersDesc: String { s(.waNoNewslettersDesc) }
        public func followersCount(_ count: Int) -> String { f(.waFollowersCount, count) }
        public var following: String { s(.waFollowing) }
        public var follow: String { s(.waFollow) }
        public var noRecentUpdates: String { s(.waNoRecentUpdates) }
        public func viewsCount(_ count: Int) -> String { f(.waViewsCount, count) }
        public var postStatusTitle: String { s(.waPostStatusTitle) }
        public var statusPlaceholder: String { s(.waStatusPlaceholder) }
        public var post: String { s(.waPost) }
        public var mediaStatus: String { s(.waMediaStatus) }
        public var mediaStatusUpdate: String { s(.waMediaStatusUpdate) }
        public var broadcastNotice: String { s(.waBroadcastNotice) }
        public var noBroadcasts: String { s(.waNoBroadcasts) }
        public var noBroadcastsDesc: String { s(.waNoBroadcastsDesc) }
        public func recipientsCount(_ count: Int) -> String { f(.waRecipientsCount, count) }
        public var searchStarredPlaceholder: String { s(.waSearchStarredPlaceholder) }
        public var noStarred: String { s(.waNoStarred) }
        public var noStarredDesc: String { s(.waNoStarredDesc) }
        public var jump: String { s(.waJump) }
        public var unstar: String { s(.waUnstar) }
        public var viewOnceVideo: String { s(.waViewOnceVideo) }
        public var viewOnceVoice: String { s(.waViewOnceVoice) }
        public var viewOncePhoto: String { s(.waViewOncePhoto) }
        public var viewOnceUnavailable: String { s(.waViewOnceUnavailable) }
        public var opened: String { s(.waOpened) }
        public var reveal: String { s(.waReveal) }
        public var keptBadge: String { s(.waKeptBadge) }
        public var copyPhone: String { s(.waCopyPhone) }
        public var chat: String { s(.waChat) }
        public var liveLocation: String { s(.waLiveLocation) }
        public var location: String { s(.waLocation) }
        public var openInMaps: String { s(.waOpenInMaps) }
        public var createPoll: String { s(.waCreatePoll) }
        public var pollQuestion: String { s(.waPollQuestion) }
        public func pollOption(_ index: Int) -> String { f(.waPollOption, index) }
        public var addOption: String { s(.waAddOption) }
        public var allowMultiple: String { s(.waAllowMultiple) }
        public var sendPoll: String { s(.waSendPoll) }
        public var disappearingMessages: String { s(.waDisappearingMessages) }
        public var timerOff: String { s(.waTimerOff) }
        public var timer24h: String { s(.waTimer24h) }
        public var timer7d: String { s(.waTimer7d) }
        public var timer90d: String { s(.waTimer90d) }
        public var groupSafetyTitle: String { s(.waGroupSafetyTitle) }
        public var groupTopic: String { s(.waGroupTopic) }
        public var updateTopicPlaceholder: String { s(.waUpdateTopicPlaceholder) }
        public var announceOnly: String { s(.waAnnounceOnly) }
        public var lockedInfo: String { s(.waLockedInfo) }
        public var joinApproval: String { s(.waJoinApproval) }
        public var whoCanAddMembers: String { s(.waWhoCanAddMembers) }
        public var allMembers: String { s(.waAllMembers) }
        public var adminsOnly: String { s(.waAdminsOnly) }
        public var applySafety: String { s(.waApplySafety) }
        public var inviteLink: String { s(.waInviteLink) }
        public var loadLink: String { s(.waLoadLink) }
        public var revokeReset: String { s(.waRevokeReset) }
        public var joinViaCodePlaceholder: String { s(.waJoinViaCodePlaceholder) }
        public var join: String { s(.waJoin) }
        public func pendingJoinRequests(_ count: Int) -> String { f(.waPendingJoinRequests, count) }
        public var approve: String { s(.waApprove) }
        public var reject: String { s(.waReject) }
        public var settingsAccountSubtitleDefault: String { s(.waSettingsAccountSubtitleDefault) }
        public var settingsActive: String { s(.waSettingsActive) }
        public func settingsChatsCount(_ count: Int) -> String { f(.waSettingsChatsCount, count) }
        public var settingsHistorySync: String { s(.waSettingsHistorySync) }
        public var settingsRefresh: String { s(.waSettingsRefresh) }
        public var settingsDefaultTimer: String { s(.waSettingsDefaultTimer) }
        public var settingsDefaultTimerSubtitle: String { s(.waSettingsDefaultTimerSubtitle) }
        public var settingsLabels: String { s(.waSettingsLabels) }
        public func settingsLabelsCount(_ count: Int) -> String { f(.waSettingsLabelsCount, count) }
        public var settingsLinkedSession: String { s(.waSettingsLinkedSession) }
        public var settingsUnlink: String { s(.waSettingsUnlink) }
        public var settingsUnlinkTitle: String { s(.waSettingsUnlinkTitle) }
        public var settingsUnlinkMessage: String { s(.waSettingsUnlinkMessage) }
        public func settingsLinkedDevices(_ count: Int) -> String { f(.waSettingsLinkedDevices, count) }
        public var settingsNoDevices: String { s(.waSettingsNoDevices) }
        public var settingsNoDevicesSubtitle: String { s(.waSettingsNoDevicesSubtitle) }
        public func settingsDeviceTitle(_ id: Int) -> String { f(.waSettingsDeviceTitle, id) }
        public var checkNumberTitle: String { s(.waCheckNumberTitle) }
        public var check: String { s(.waCheck) }
        public var notOnWhatsApp: String { s(.waNotOnWhatsApp) }
        public var privacyTitle: String { s(.waPrivacyTitle) }
        public var privacyLastSeen: String { s(.waPrivacyLastSeen) }
        public var privacyOnline: String { s(.waPrivacyOnline) }
        public var privacyProfile: String { s(.waPrivacyProfile) }
        public var privacyStatus: String { s(.waPrivacyStatus) }
        public var privacyReadReceipts: String { s(.waPrivacyReadReceipts) }
        public var privacyGroupAdd: String { s(.waPrivacyGroupAdd) }
        public var privacyCallAdd: String { s(.waPrivacyCallAdd) }
        public var privacyMessages: String { s(.waPrivacyMessages) }
        public var privacyDefense: String { s(.waPrivacyDefense) }
        public var privacyStickers: String { s(.waPrivacyStickers) }
        public var privacyEveryone: String { s(.waPrivacyEveryone) }
        public var privacyContacts: String { s(.waPrivacyContacts) }
        public var privacyContactsExcept: String { s(.waPrivacyContactsExcept) }
        public var privacyNobody: String { s(.waPrivacyNobody) }
        public var privacyMatchLastSeen: String { s(.waPrivacyMatchLastSeen) }
        public var privacyOn: String { s(.waPrivacyOn) }
        public var privacyOff: String { s(.waPrivacyOff) }
        public var privacyKnownContacts: String { s(.waPrivacyKnownContacts) }
        public var privacyStandard: String { s(.waPrivacyStandard) }
        public func blocklistTitle(_ count: Int) -> String { f(.waBlocklistTitle, count) }
        public var blocklistPlaceholder: String { s(.waBlocklistPlaceholder) }
        public var block: String { s(.waBlock) }
        public var unblock: String { s(.waUnblock) }
    }

    public struct Inbox: Sendable {
        let language: AppLanguage
        private func s(_ key: L10nKey) -> String { L10nTable.string(key, language: language) }
        private func f(_ key: L10nKey, _ args: CVarArg...) -> String {
            let template = s(key)
            #if DEBUG
            if UserDefaults.standard.bool(forKey: L10nTable.debugShowKeysDefaultsKey) { return template }
            #endif
            return String(format: template, locale: language.locale, arguments: args)
        }

        public var newChat: String { s(.inboxNewChat) }
        public var searchMessenger: String { s(.inboxSearchMessenger) }
        public var filterAll: String { s(.inboxFilterAll) }
        public func filterUnread(_ count: Int) -> String {
            count > 0 ? f(.inboxFilterUnreadCount, count) : s(.inboxFilterUnread)
        }
        public var noConversations: String { s(.inboxNoConversations) }
        public var connecting: String { s(.inboxConnecting) }
        public var tryAnotherFilter: String { s(.inboxTryAnotherFilter) }
        public var waitingSession: String { s(.inboxWaitingSession) }
        public var remoteResultsHeader: String { s(.inboxRemoteResultsHeader) }
        public var tapToOpen: String { s(.inboxTapToOpen) }
        public var e2eeBadge: String { s(.inboxE2eeBadge) }
        public var mutedBadge: String { s(.inboxMutedBadge) }
        public var loadMoreConversations: String { s(.inboxLoadMoreConversations) }
        public var loadMore: String { s(.inboxLoadMore) }
        public var hideChatList: String { s(.inboxHideChatList) }
        public var dragResizeSidebar: String { s(.inboxDragResizeSidebar) }
        public var resizeSidebar: String { s(.inboxResizeSidebar) }
        public func selectedCount(_ count: Int) -> String { f(.inboxSelectedCount, count) }
        public var pin: String { s(.inboxPin) }
        public var unpin: String { s(.inboxUnpin) }
        public var pinChat: String { s(.inboxPinChat) }
        public var unpinChat: String { s(.inboxUnpinChat) }
        public var pinned: String { s(.inboxPinned) }
        public var quickSwitcherHelp: String { s(.inboxQuickSwitcherHelp) }
        public var deleteConversationTitle: String { s(.inboxDeleteConversationTitle) }
        public var deleteInstagramGroupNote: String { s(.inboxDeleteInstagramGroupNote) }
        public var blockConversationTitle: String { s(.inboxBlockConversationTitle) }
        public var markAsRead: String { s(.inboxMarkAsRead) }
        public var viewProfile: String { s(.inboxViewProfile) }
        public var selectChats: String { s(.inboxSelectChats) }
        public var copyLink: String { s(.inboxCopyLink) }
        public var block: String { s(.inboxBlock) }
        public var unblock: String { s(.inboxUnblock) }
        public var deleteChat: String { s(.inboxDeleteChat) }
        public var chatActions: String { s(.inboxChatActions) }
        public var chooseFolder: String { s(.inboxChooseFolder) }
        public var syncOnline: String { s(.inboxSyncOnline) }
        public var syncSyncing: String { s(.inboxSyncSyncing) }
        public var syncReconnecting: String { s(.inboxSyncReconnecting) }
        public var syncFailed: String { s(.inboxSyncFailed) }
        public var syncOffline: String { s(.inboxSyncOffline) }
        public var syncExpired: String { s(.inboxSyncExpired) }
        public var addPlatform: String { s(.inboxAddPlatform) }
        public var unableToSignOut: String { s(.inboxUnableToSignOut) }
        public var signOutZaloTitle: String { s(.inboxSignOutZaloTitle) }
        public func signOutZaloMessage(_ name: String) -> String { f(.inboxSignOutZaloMessage, name) }
        public func updateAvailable(_ version: String) -> String { f(.inboxUpdateAvailable, version) }
        public var accountMenu: String { s(.inboxAccountMenu) }
        public var addAccount: String { s(.inboxAddAccount) }
        public var manageCategories: String { s(.inboxManageCategories) }
        public var category: String { s(.inboxCategory) }
    }

    public struct Chat: Sendable {
        let language: AppLanguage
        private func s(_ key: L10nKey) -> String { L10nTable.string(key, language: language) }
        private func f(_ key: L10nKey, _ args: CVarArg...) -> String {
            let template = s(key)
            #if DEBUG
            if UserDefaults.standard.bool(forKey: L10nTable.debugShowKeysDefaultsKey) { return template }
            #endif
            return String(format: template, locale: language.locale, arguments: args)
        }

        public var noThreadSelected: String { s(.chatNoThreadSelected) }
        public var typingIndicator: String { s(.chatTypingIndicator) }
        public var threadInfoHelp: String { s(.chatThreadInfoHelp) }
        public var dropFileToSend: String { s(.chatDropFileToSend) }
        public var retryLoadOlder: String { s(.chatRetryLoadOlder) }
        public var noOlderMessages: String { s(.chatNoOlderMessages) }
        public var cachedHistoryOffline: String { s(.chatCachedHistoryOffline) }
        public var beginningOfHistory: String { s(.chatBeginningOfHistory) }
        public var messagePlaceholder: String { s(.chatMessagePlaceholder) }
        public var attachFile: String { s(.chatAttachFile) }
        public var sendPhoto: String { s(.chatSendPhoto) }
        public var sendSticker: String { s(.chatSendSticker) }
        public var sendGif: String { s(.chatSendGif) }
        public var stickersPickerTitle: String { s(.chatStickersPickerTitle) }
        public var gifsPickerTitle: String { s(.chatGifsPickerTitle) }
        public var noStickersYet: String { s(.chatNoStickersYet) }
        public var noGifsYet: String { s(.chatNoGifsYet) }
        public var insertEmoji: String { s(.chatInsertEmoji) }
        public var sendQuickReaction: String { s(.chatSendQuickReaction) }
        public var sendShortcut: String { s(.chatSendShortcut) }
        public var attachmentLabel: String { s(.chatAttachmentLabel) }
        public var uncertainSendWarning: String { s(.chatUncertainSendWarning) }
        public var confirmSendDelivered: String { s(.chatConfirmSendDelivered) }
        public var uncertainSendBadge: String { s(.chatUncertainSendBadge) }
        public func replyingTo(_ name: String) -> String { f(.chatReplyingTo, name) }
        public var yourself: String { s(.chatYourself) }
        public var messageWord: String { s(.chatMessageWord) }
        public var copyText: String { s(.chatCopyText) }
        public var reply: String { s(.chatReply) }
        public var react: String { s(.chatReact) }
        public var editMessage: String { s(.chatEditMessage) }
        public var forwardMessage: String { s(.chatForwardMessage) }
        public var pinnedMessage: String { s(.chatPinnedMessage) }
        public var forwardTo: String { s(.chatForwardTo) }
        public var searchConversations: String { s(.chatSearchConversations) }
        public var unsendConfirmTitle: String { s(.chatUnsendConfirmTitle) }
        public var unsendConfirmBody: String { s(.chatUnsendConfirmBody) }
        public var forwardUncertain: String { s(.chatForwardUncertain) }
        public var forwardSent: String { s(.chatForwardSent) }
        public var forwardFailed: String { s(.chatForwardFailed) }
        public var forwardUnknown: String { s(.chatForwardUnknown) }
        public var noMatchingConversations: String { s(.chatNoMatchingConversations) }
        public var forwardSearchFailed: String { s(.chatForwardSearchFailed) }
        public var createPoll: String { s(.chatCreatePoll) }
        public var pollQuestionPlaceholder: String { s(.chatPollQuestionPlaceholder) }
        public var pollOptionPlaceholder: String { s(.chatPollOptionPlaceholder) }
        public var addPollOption: String { s(.chatAddPollOption) }
        public var sendPoll: String { s(.chatSendPoll) }
        public var pollOptionCountHint: String { s(.chatPollOptionCountHint) }
        public var stickerPacksTitle: String { s(.chatStickerPacksTitle) }
        public var recentStickersTitle: String { s(.chatRecentStickersTitle) }
        public var stickerSearchPlaceholder: String { s(.chatStickerSearchPlaceholder) }
        public var stickerSearchHint: String { s(.chatStickerSearchHint) }
        public var stickerSearchPartial: String { s(.chatStickerSearchPartial) }
        public var gifSearchPlaceholder: String { s(.chatGifSearchPlaceholder) }
        public var gifSearchTitle: String { s(.chatGifSearchTitle) }
        public var recentGifsTitle: String { s(.chatRecentGifsTitle) }
        public var editingBanner: String { s(.chatEditingBanner) }
        public var unsentDraftLabel: String { s(.chatUnsentDraftLabel) }
        public var unsend: String { s(.chatUnsend) }
        public var editedLabel: String { s(.chatEditedLabel) }
        public var sendingStatus: String { s(.chatSendingStatus) }
        public var sentStatus: String { s(.chatSentStatus) }
        public var deliveredStatus: String { s(.chatDeliveredStatus) }
        public func seenBy(_ names: String) -> String { f(.chatSeenBy, names) }
        public var failedStatus: String { s(.chatFailedStatus) }
        public var scrollToLatest: String { s(.chatScrollToLatest) }
        public var loadingMessages: String { s(.chatLoadingMessages) }
        public var syncingEncryptedMessages: String { s(.chatSyncingEncryptedMessages) }
        public var reloadingConversation: String { s(.chatReloadingConversation) }
        public var messagesNotLoadedYet: String { s(.chatMessagesNotLoadedYet) }
        public var reloadChat: String { s(.chatReloadChat) }
        public var restoreEncryptedMessages: String { s(.chatRestoreEncryptedMessages) }
        public var encryptedRestorePromptTitle: String { s(.chatEncryptedRestorePromptTitle) }
        public var encryptedRestorePromptBody: String { s(.chatEncryptedRestorePromptBody) }
        public var emojiTitle: String { s(.chatEmojiTitle) }
        public var contactAlias: String { s(.chatContactAlias) }
        public var nicknames: String { s(.chatNicknames) }
        public var zaloAliasScope: String { s(.chatZaloAliasScope) }
        public var enterNickname: String { s(.chatEnterNickname) }
        public var nicknamesUnsupported: String { s(.chatNicknamesUnsupported) }
        public var nicknameMaxLength: String { s(.chatNicknameMaxLength) }
        public var searchInConversation: String { s(.chatSearchInConversation) }
        public func searchResultsCount(_ count: Int) -> String { f(.chatSearchResultsCount, count) }
        public var noMessagesFound: String { s(.chatNoMessagesFound) }
        public var searchedSyncedMessages: String { s(.chatSearchedSyncedMessages) }
        public var sendingAccount: String { s(.chatSendingAccount) }
        public var mentionEveryoneTitle: String { s(.chatMentionEveryoneTitle) }
        public var mentionEveryoneSubtitle: String { s(.chatMentionEveryoneSubtitle) }
        public var checkedNotSent: String { s(.chatCheckedNotSent) }
        public var cancelReplyHelp: String { s(.chatCancelReplyHelp) }
        public var cancelEditHelp: String { s(.chatCancelEditHelp) }
        public var quickMessages: String { s(.chatQuickMessages) }
        public var sendZaloCard: String { s(.chatSendZaloCard) }
        public var statusDeliveredShort: String { s(.chatStatusDeliveredShort) }
        public var statusNotSentShort: String { s(.chatStatusNotSentShort) }
        public var removeImage: String { s(.chatRemoveImage) }
        public var sendUnconfirmed: String { s(.chatSendUnconfirmed) }
        public var goToOriginalMessage: String { s(.chatGoToOriginalMessage) }
        public var mediaPhoto: String { s(.chatMediaPhoto) }
        public var inboxMediaPhoto: String { s(.inboxMediaPhoto) }
        public var mediaSticker: String { s(.chatMediaSticker) }
        public var mediaVideo: String { s(.chatMediaVideo) }
        public var mediaAudio: String { s(.chatMediaAudio) }
        public var mediaFile: String { s(.chatMediaFile) }
        public var mediaUnsent: String { s(.chatMediaUnsent) }
        public var messageUnsentByYou: String { s(.chatMessageUnsentByYou) }
        public func messageUnsentBySender(_ sender: String) -> String { f(.chatMessageUnsentBySender, sender) }
        public var quoteUnavailable: String { s(.chatQuoteUnavailable) }
        public var originalMessageUnavailable: String { s(.chatOriginalMessageUnavailable) }
        public var messageUnavailable: String { s(.chatMessageUnavailable) }
        public var photoUnavailable: String { s(.chatPhotoUnavailable) }
        public func photoIndexOf(_ index: Int, _ total: Int) -> String { f(.chatPhotoIndexOf, index, total) }
    }

    public struct Calls: Sendable {
        let language: AppLanguage
        private func s(_ key: L10nKey) -> String { L10nTable.string(key, language: language) }

        public var hideWindow: String { s(.callsHideWindow) }
        public var decline: String { s(.callsDecline) }
        public var answer: String { s(.callsAnswer) }
        public var callAgain: String { s(.callsCallAgain) }
        public var showPage: String { s(.callsShowPage) }
        public var reconnect: String { s(.callsReconnect) }
    }

    public struct SearchUI: Sendable {
        let language: AppLanguage
        private func s(_ key: L10nKey) -> String { L10nTable.string(key, language: language) }

        public var people: String { s(.searchPeople) }
        public var clear: String { s(.searchClear) }
        public var createGroup: String { s(.searchCreateGroup) }
        public var forPerson: String { s(.searchForPerson) }
        public var minTwoChars: String { s(.searchMinTwoChars) }
        public var noPeopleFound: String { s(.searchNoPeopleFound) }
        public var jumpToConversation: String { s(.searchJumpToConversation) }
    }

    public struct ThreadInfo: Sendable {
        let language: AppLanguage
        private func s(_ key: L10nKey) -> String { L10nTable.string(key, language: language) }

        public var profileButton: String { s(.threadInfoProfileButton) }
        public var copyMessengerLink: String { s(.threadInfoCopyMessengerLink) }
        public var muteButton: String { s(.threadInfoMuteButton) }
        public var unmuteButton: String { s(.threadInfoUnmuteButton) }
        public var infoChatSection: String { s(.threadInfoChatSection) }
        public var customizeSection: String { s(.threadInfoCustomizeSection) }
        public var mediaSection: String { s(.threadInfoMediaSection) }
        public var privacySection: String { s(.threadInfoPrivacySection) }
        public var themeApplied: String { s(.threadInfoThemeApplied) }
        public var quickEmojiLabel: String { s(.threadInfoQuickEmojiLabel) }
        public var defaultThemeLabel: String { s(.threadInfoDefaultThemeLabel) }
        public var noSharedMedia: String { s(.threadInfoNoSharedMedia) }
        public var restoreEncrypted: String { s(.threadInfoRestoreEncrypted) }
        public var resyncChat: String { s(.threadInfoResyncChat) }
        public var membersSection: String { s(.threadInfoMembersSection) }
        public var addMemberPlaceholder: String { s(.threadInfoAddMemberPlaceholder) }
        public var removeMemberLabel: String { s(.threadInfoRemoveMemberLabel) }
        public var removeMemberConfirmTitle: String { s(.threadInfoRemoveMemberConfirmTitle) }
        public var removeMemberConfirmMessage: String { s(.threadInfoRemoveMemberConfirmMessage) }
        public var adminBadgeLabel: String { s(.threadInfoAdminBadgeLabel) }
        public var selfBadgeLabel: String { s(.threadInfoSelfBadgeLabel) }
        public var promoteAdminLabel: String { s(.threadInfoPromoteAdminLabel) }
        public var demoteAdminLabel: String { s(.threadInfoDemoteAdminLabel) }
        public var noMembersLabel: String { s(.threadInfoNoMembersLabel) }
        public var manageSection: String { s(.threadInfoManageSection) }
        public var renameThreadLabel: String { s(.threadInfoRenameThreadLabel) }
        public var archiveThreadLabel: String { s(.threadInfoArchiveThreadLabel) }
        public var acceptRequestLabel: String { s(.threadInfoAcceptRequestLabel) }
        public var zaloProfile: String { s(.threadInfoZaloProfile) }
        public var savedMessages: String { s(.threadInfoSavedMessages) }
        public var conversationCategory: String { s(.threadInfoConversationCategory) }
        public var chatWallpaper: String { s(.threadInfoChatWallpaper) }
        public var batchForward: String { s(.threadInfoBatchForward) }
        public var scheduledMessages: String { s(.threadInfoScheduledMessages) }
        public var reminders: String { s(.threadInfoReminders) }
        public var localReminders: String { s(.threadInfoLocalReminders) }
        public var changeEmoji: String { s(.threadInfoChangeEmoji) }
        public var editNicknames: String { s(.threadInfoEditNicknames) }
        public var unhideChat: String { s(.threadInfoUnhideChat) }
        public var hideChatLocally: String { s(.threadInfoHideChatLocally) }
        public var editContactAlias: String { s(.threadInfoEditContactAlias) }
        public var editNickname: String { s(.threadInfoEditNickname) }
        public var partialMembers: String { s(.threadInfoPartialMembers) }
        public var zaloGroupTools: String { s(.threadInfoZaloGroupTools) }
    }

    public struct Settings: Sendable {
        let language: AppLanguage
        private func s(_ key: L10nKey) -> String { L10nTable.string(key, language: language) }
        private func f(_ key: L10nKey, _ args: CVarArg...) -> String {
            let template = s(key)
            #if DEBUG
            if UserDefaults.standard.bool(forKey: L10nTable.debugShowKeysDefaultsKey) { return template }
            #endif
            return String(format: template, locale: language.locale, arguments: args)
        }

        public var generalTitle: String { s(.settingsGeneralTitle) }
        public var generalSubtitle: String { s(.settingsGeneralSubtitle) }
        public var startAtLoginLabel: String { s(.settingsStartAtLoginLabel) }
        public var startAtLoginHint: String { s(.settingsStartAtLoginHint) }
        public var startAtLoginRequiresApproval: String { s(.settingsStartAtLoginRequiresApproval) }
        public var startAtLoginUnavailable: String { s(.settingsStartAtLoginUnavailable) }
        public var platformLabel: String { s(.settingsPlatformLabel) }
        public var platformSubtitle: String { s(.settingsPlatformSubtitle) }
        public var appearanceTitle: String { s(.settingsAppearanceTitle) }
        public var appearanceSubtitle: String { s(.settingsAppearanceSubtitle) }
        public var notificationsTitle: String { s(.settingsNotificationsTitle) }
        public var notificationsSubtitle: String { s(.settingsNotificationsSubtitle) }
        public var perPlatformNotificationsSection: String { s(.settingsPerPlatformNotificationsSection) }
        public var perPlatformNotificationsHint: String { s(.settingsPerPlatformNotificationsHint) }
        public var engineTitle: String { s(.settingsEngineTitle) }
        public var engineSubtitle: String { s(.settingsEngineSubtitle) }
        public var languageLabel: String { s(.settingsLanguageLabel) }
        public var colorSchemeLabel: String { s(.settingsColorSchemeLabel) }
        public var liquidGlassLabel: String { s(.settingsLiquidGlassLabel) }
        public var accentMessengerBlue: String { s(.settingsAccentMessengerBlue) }
        public var accentSystem: String { s(.settingsAccentSystem) }
        public var accentIndigo: String { s(.settingsAccentIndigo) }
        public var accentEmerald: String { s(.settingsAccentEmerald) }
        public var accentRose: String { s(.settingsAccentRose) }
        public var accentGraphite: String { s(.settingsAccentGraphite) }
        public func accentCustom(_ hex: String) -> String { f(.settingsAccentCustom, hex) }
    }

    public struct Notifications: Sendable {
        let language: AppLanguage
        private func s(_ key: L10nKey) -> String { L10nTable.string(key, language: language) }
        private func f(_ key: L10nKey, _ args: CVarArg...) -> String {
            let template = s(key)
            #if DEBUG
            if UserDefaults.standard.bool(forKey: L10nTable.debugShowKeysDefaultsKey) { return template }
            #endif
            return String(format: template, locale: language.locale, arguments: args)
        }

        public var section: String { s(.notificationsSection) }
        public var enableLabel: String { s(.notificationsEnableLabel) }
        public var hint: String { s(.notificationsHint) }
        public var permissionStatusLabel: String { s(.notificationsPermissionStatusLabel) }
        public var permissionGranted: String { s(.notificationsPermissionGranted) }
        public var permissionNotDetermined: String { s(.notificationsPermissionNotDetermined) }
        public var permissionDenied: String { s(.notificationsPermissionDenied) }
        public var requestPermissionButton: String { s(.notificationsRequestPermissionButton) }
        public var openSystemSettingsButton: String { s(.notificationsOpenSystemSettingsButton) }
        public var sendTestButton: String { s(.notificationsSendTestButton) }
        public var testSent: String { s(.notificationsTestSent) }
        public var promptTitle: String { s(.notificationsPromptTitle) }
        public var promptMessage: String { s(.notificationsPromptMessage) }
        public var promptLaterButton: String { s(.notificationsPromptLaterButton) }
        public var errorRequiresBundle: String { s(.notificationsErrorRequiresBundle) }
        public var errorPermissionDenied: String { s(.notificationsErrorPermissionDenied) }
        public var testBody: String { s(.notificationsTestBody) }
        public func incomingCallTitle(_ provider: String) -> String { f(.notificationsIncomingCallTitle, provider) }
        public var incomingCallBody: String { s(.notificationsIncomingCallBody) }
        public var sentAttachment: String { s(.notificationsSentAttachment) }
        public func toGroup(_ groupTitle: String) -> String { f(.notificationsToGroup, groupTitle) }
        public var newZaloMessage: String { s(.notificationsNewZaloMessage) }
        public var newInstagramMessage: String { s(.notificationsNewInstagramMessage) }
        public var zaloReminderTitle: String { s(.notificationsZaloReminderTitle) }
    }

    public struct Fonts: Sendable {
        let language: AppLanguage
        private func s(_ key: L10nKey) -> String { L10nTable.string(key, language: language) }

        public var sectionTitle: String { s(.fontsSectionTitle) }
        public var defaultName: String { s(.fontsDefaultName) }
        public var importButton: String { s(.fontsImportButton) }
        public var importSubtitle: String { s(.fontsImportSubtitle) }
        public var vietnameseSupportedBadge: String { s(.fontsVietnameseSupportedBadge) }
        public var vietnameseFallbackBadge: String { s(.fontsVietnameseFallbackBadge) }
        public var previewLabel: String { s(.fontsPreviewLabel) }
        public var previewSample: String { s(.fontsPreviewSample) }
        public var removeHelp: String { s(.fontsRemoveHelp) }
    }

    public struct Reactions: Sendable {
        let language: AppLanguage
        private func s(_ key: L10nKey) -> String { L10nTable.string(key, language: language) }

        public var title: String { s(.reactionsTitle) }
        public var allTab: String { s(.reactionsAllTab) }
        public var clickToRemove: String { s(.reactionsClickToRemove) }
    }

    // MARK: - Folders & Navigation
    public func folderTitle(_ folder: InboxFolder) -> String {
        switch folder {
        case .chats: string(.folderChats)
        case .contacts: string(.folderContacts)
        case .hidden: string(.folderHidden)
        case .marketplace: string(.folderMarketplace)
        case .requests: string(.folderRequests)
        case .archive: string(.folderArchive)
        }
    }

    // MARK: - Backwards-compatible Forwarding Aliases
    // Common
    public var close: String { common.close }
    public var cancel: String { common.cancel }
    public var retry: String { common.retry }
    public var delete: String { common.delete }
    public var search: String { common.search }
    public var settingsTitle: String { common.settings }
    public var signOut: String { common.signOut }
    public var account: String { common.account }
    public var messengerAccount: String { common.messengerAccount }
    public var saveLabel: String { common.save }
    public var more: String { common.more }

    // Auth
    public var loginApprovalTitle: String { auth.loginApprovalTitle }
    public var loginApprovalContinue: String { auth.loginApprovalContinue }
    public var loginApprovalWaiting: String { auth.loginApprovalWaiting }
    public var loginTryAnotherWay: String { auth.loginTryAnotherWay }
    public var loginStepUnsupported: String { auth.loginStepUnsupported }

    // Inbox
    public var newChat: String { inbox.newChat }
    public var searchMessenger: String { inbox.searchMessenger }
    public var filterAll: String { inbox.filterAll }
    public func filterUnread(_ count: Int) -> String { inbox.filterUnread(count) }
    public var noConversations: String { inbox.noConversations }
    public var connecting: String { inbox.connecting }
    public var tryAnotherFilter: String { inbox.tryAnotherFilter }
    public var waitingSession: String { inbox.waitingSession }
    public var remoteResultsHeader: String { inbox.remoteResultsHeader }
    public var tapToOpen: String { inbox.tapToOpen }
    public var e2eeBadge: String { inbox.e2eeBadge }
    public var mutedBadge: String { inbox.mutedBadge }
    public var loadMoreConversations: String { inbox.loadMoreConversations }

    // Chat & Composer
    public var noThreadSelected: String { chat.noThreadSelected }
    public var typingIndicator: String { chat.typingIndicator }
    public var threadInfoHelp: String { chat.threadInfoHelp }
    public var dropFileToSend: String { chat.dropFileToSend }
    public var retryLoadOlder: String { chat.retryLoadOlder }
    public var noOlderMessages: String { chat.noOlderMessages }
    public var cachedHistoryOffline: String { chat.cachedHistoryOffline }
    public var beginningOfHistory: String { chat.beginningOfHistory }
    public var messagePlaceholder: String { chat.messagePlaceholder }
    public var attachFile: String { chat.attachFile }
    public var sendPhoto: String { chat.sendPhoto }
    public var sendSticker: String { chat.sendSticker }
    public var sendGif: String { chat.sendGif }
    public var stickersPickerTitle: String { chat.stickersPickerTitle }
    public var gifsPickerTitle: String { chat.gifsPickerTitle }
    public var noStickersYet: String { chat.noStickersYet }
    public var noGifsYet: String { chat.noGifsYet }
    public var insertEmoji: String { chat.insertEmoji }
    public var sendQuickReaction: String { chat.sendQuickReaction }
    public var sendShortcut: String { chat.sendShortcut }
    public var attachmentLabel: String { chat.attachmentLabel }
    public var uncertainSendWarning: String { chat.uncertainSendWarning }
    public var confirmSendDelivered: String { chat.confirmSendDelivered }
    public var uncertainSendBadge: String { chat.uncertainSendBadge }
    public func replyingTo(_ name: String) -> String { chat.replyingTo(name) }
    public var yourself: String { chat.yourself }
    public var messageWord: String { chat.messageWord }
    public var copyText: String { chat.copyText }
    public var reply: String { chat.reply }
    public var react: String { chat.react }
    public var editMessage: String { chat.editMessage }
    public var forwardMessage: String { chat.forwardMessage }
    public var pinnedMessage: String { chat.pinnedMessage }
    public var forwardTo: String { chat.forwardTo }
    public var searchConversations: String { chat.searchConversations }
    public var unsendConfirmTitle: String { chat.unsendConfirmTitle }
    public var unsendConfirmBody: String { chat.unsendConfirmBody }
    public var forwardUncertain: String { chat.forwardUncertain }
    public var forwardSent: String { chat.forwardSent }
    public var forwardFailed: String { chat.forwardFailed }
    public var forwardUnknown: String { chat.forwardUnknown }
    public var noMatchingConversations: String { chat.noMatchingConversations }
    public var forwardSearchFailed: String { chat.forwardSearchFailed }
    public var createPoll: String { chat.createPoll }
    public var pollQuestionPlaceholder: String { chat.pollQuestionPlaceholder }
    public var pollOptionPlaceholder: String { chat.pollOptionPlaceholder }
    public var addPollOption: String { chat.addPollOption }
    public var sendPoll: String { chat.sendPoll }
    public var pollOptionCountHint: String { chat.pollOptionCountHint }
    public var stickerPacksTitle: String { chat.stickerPacksTitle }
    public var recentStickersTitle: String { chat.recentStickersTitle }
    public var stickerSearchPlaceholder: String { chat.stickerSearchPlaceholder }
    public var stickerSearchHint: String { chat.stickerSearchHint }
    public var stickerSearchPartial: String { chat.stickerSearchPartial }
    public var gifSearchPlaceholder: String { chat.gifSearchPlaceholder }
    public var gifSearchTitle: String { chat.gifSearchTitle }
    public var recentGifsTitle: String { chat.recentGifsTitle }
    public var editingBanner: String { chat.editingBanner }
    public var unsentDraftLabel: String { chat.unsentDraftLabel }
    public var unsend: String { chat.unsend }
    public var editedLabel: String { chat.editedLabel }
    public var sendingStatus: String { chat.sendingStatus }
    public var sentStatus: String { chat.sentStatus }
    public var deliveredStatus: String { chat.deliveredStatus }
    public func seenBy(_ names: String) -> String { chat.seenBy(names) }
    public var failedStatus: String { chat.failedStatus }
    public var scrollToLatest: String { chat.scrollToLatest }
    public var loadingMessages: String { chat.loadingMessages }
    public var syncingEncryptedMessages: String { chat.syncingEncryptedMessages }
    public var reloadingConversation: String { chat.reloadingConversation }
    public var messagesNotLoadedYet: String { chat.messagesNotLoadedYet }
    public var reloadChat: String { chat.reloadChat }
    public var restoreEncryptedMessages: String { chat.restoreEncryptedMessages }
    public var encryptedRestorePromptTitle: String { chat.encryptedRestorePromptTitle }
    public var encryptedRestorePromptBody: String { chat.encryptedRestorePromptBody }

    // Thread Info & Members
    public var profileButton: String { threadInfo.profileButton }
    public var copyMessengerLink: String { threadInfo.copyMessengerLink }
    public var muteButton: String { threadInfo.muteButton }
    public var unmuteButton: String { threadInfo.unmuteButton }
    public var infoChatSection: String { threadInfo.infoChatSection }
    public var customizeSection: String { threadInfo.customizeSection }
    public var mediaSection: String { threadInfo.mediaSection }
    public var privacySection: String { threadInfo.privacySection }
    public var themeApplied: String { threadInfo.themeApplied }
    public var quickEmojiLabel: String { threadInfo.quickEmojiLabel }
    public var defaultThemeLabel: String { threadInfo.defaultThemeLabel }
    public var noSharedMedia: String { threadInfo.noSharedMedia }
    public var restoreEncrypted: String { threadInfo.restoreEncrypted }
    public var resyncChat: String { threadInfo.resyncChat }
    public var membersSection: String { threadInfo.membersSection }
    public var addMemberPlaceholder: String { threadInfo.addMemberPlaceholder }
    public var removeMemberLabel: String { threadInfo.removeMemberLabel }
    public var removeMemberConfirmTitle: String { threadInfo.removeMemberConfirmTitle }
    public var removeMemberConfirmMessage: String { threadInfo.removeMemberConfirmMessage }
    public var adminBadgeLabel: String { threadInfo.adminBadgeLabel }
    public var selfBadgeLabel: String { threadInfo.selfBadgeLabel }
    public var promoteAdminLabel: String { threadInfo.promoteAdminLabel }
    public var demoteAdminLabel: String { threadInfo.demoteAdminLabel }
    public var noMembersLabel: String { threadInfo.noMembersLabel }
    public var manageSection: String { threadInfo.manageSection }
    public var renameThreadLabel: String { threadInfo.renameThreadLabel }
    public var archiveThreadLabel: String { threadInfo.archiveThreadLabel }
    public var acceptRequestLabel: String { threadInfo.acceptRequestLabel }

    // Settings
    public var generalTitle: String { settings.generalTitle }
    public var generalSubtitle: String { settings.generalSubtitle }
    public var startAtLoginLabel: String { settings.startAtLoginLabel }
    public var startAtLoginHint: String { settings.startAtLoginHint }
    public var startAtLoginRequiresApproval: String { settings.startAtLoginRequiresApproval }
    public var startAtLoginUnavailable: String { settings.startAtLoginUnavailable }
    public var platformLabel: String { settings.platformLabel }
    public var platformSubtitle: String { settings.platformSubtitle }
    public var appearanceTitle: String { settings.appearanceTitle }
    public var appearanceSubtitle: String { settings.appearanceSubtitle }
    public var notificationsTitle: String { settings.notificationsTitle }
    public var notificationsSubtitle: String { settings.notificationsSubtitle }
    public var perPlatformNotificationsSection: String { settings.perPlatformNotificationsSection }
    public var perPlatformNotificationsHint: String { settings.perPlatformNotificationsHint }
    public var engineTitle: String { settings.engineTitle }
    public var engineSubtitle: String { settings.engineSubtitle }
    public var languageLabel: String { settings.languageLabel }
    public var colorSchemeLabel: String { settings.colorSchemeLabel }
    public var liquidGlassLabel: String { settings.liquidGlassLabel }

    // Notifications
    public var notificationsSection: String { notifications.section }
    public var enableNotificationsLabel: String { notifications.enableLabel }
    public var notificationsHint: String { notifications.hint }
    public var notificationPermissionStatusLabel: String { notifications.permissionStatusLabel }
    public var notificationPermissionGranted: String { notifications.permissionGranted }
    public var notificationPermissionNotDetermined: String { notifications.permissionNotDetermined }
    public var notificationPermissionDenied: String { notifications.permissionDenied }
    public var requestNotificationPermissionButton: String { notifications.requestPermissionButton }
    public var openSystemNotificationSettingsButton: String { notifications.openSystemSettingsButton }
    public var sendTestNotificationButton: String { notifications.sendTestButton }
    public var testNotificationSent: String { notifications.testSent }
    public var notificationPromptTitle: String { notifications.promptTitle }
    public var notificationPromptMessage: String { notifications.promptMessage }
    public var notificationPromptLaterButton: String { notifications.promptLaterButton }

    // Custom Fonts
    public var fontSectionTitle: String { fonts.sectionTitle }
    public var defaultFontName: String { fonts.defaultName }
    public var importFontButton: String { fonts.importButton }
    public var fontImportSubtitle: String { fonts.importSubtitle }
    public var vietnameseSupportedBadge: String { fonts.vietnameseSupportedBadge }
    public var vietnameseFallbackBadge: String { fonts.vietnameseFallbackBadge }
    public var fontPreviewLabel: String { fonts.previewLabel }
    public var fontPreviewSample: String { fonts.previewSample }
    public var removeFontHelp: String { fonts.removeHelp }

    // Reactions Modal
    public var messageReactionsTitle: String { reactions.title }
    public var allReactionsTab: String { reactions.allTab }
    public var clickToRemoveReaction: String { reactions.clickToRemove }
}
