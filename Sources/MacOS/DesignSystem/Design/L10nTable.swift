import Foundation

/// Centralized string keys for the entire application.
///
/// Naming convention: `<namespace><Name>` with raw value `"<namespace>.<name>"`.
/// In `#if DEBUG` builds, set UserDefaults key `"messenger.debug.showL10nKeys"` to `true`
/// to display `[namespace.name]` on screen and identify any string immediately.
public enum L10nKey: String, CaseIterable, Sendable {
    // MARK: - Language Picker
    case languageSystem = "language.system"
    case languageVietnamese = "language.vietnamese"
    case languageEnglish = "language.english"

    // MARK: - Navigation & Folders
    case folderChats = "folder.chats"
    case folderContacts = "folder.contacts"
    case folderHidden = "folder.hidden"
    case folderMarketplace = "folder.marketplace"
    case folderRequests = "folder.requests"
    case folderArchive = "folder.archive"

    // MARK: - Common
    case commonClose = "common.close"
    case commonCancel = "common.cancel"
    case commonRetry = "common.retry"
    case commonDelete = "common.delete"
    case commonSearch = "common.search"
    case commonSettings = "common.settings"
    case commonSignOut = "common.signOut"
    case commonAccount = "common.account"
    case commonMessengerAccount = "common.messengerAccount"
    case commonSave = "common.save"
    case commonMore = "common.more"
    case commonDismiss = "common.dismiss"
    case commonSync = "common.sync"
    case commonQuit = "common.quit"
    case commonRetryLoadingImage = "common.retryLoadingImage"
    case commonAllInbox = "common.allInbox"
    case commonConfirm = "common.confirm"
    case commonRemove = "common.remove"
    case commonActionFailed = "common.actionFailed"
    case commonConfirmContinue = "common.confirmContinue"
    case commonYou = "common.you"
    case commonOk = "common.ok"
    case commonCopy = "common.copy"
    case commonBack = "common.back"

    // MARK: - App Menu & Menu Bar
    case menuAboutMessenger = "menu.aboutMessenger"
    case menuCheckForUpdates = "menu.checkForUpdates"
    case menuCalls = "menu.calls"
    case menuCallSession = "menu.callSession" // "%@"
    case menuNoConnectedCallAccounts = "menu.noConnectedCallAccounts"
    case menuQuickSwitcher = "menu.quickSwitcher"
    case menuSearchConversations = "menu.searchConversations"
    case menuSyncMessages = "menu.syncMessages"
    case menuConversationIndex = "menu.conversationIndex" // "%d"
    case menuBarUnreadCount = "menuBar.unreadCount" // "%d"
    case menuBarNoRecentConversations = "menuBar.noRecentConversations"
    case menuBarSignInToView = "menuBar.signInToView"
    case menuBarOpenMessenger = "menuBar.openMessenger"

    // MARK: - Auth & Login Approval
    case authLoginApprovalTitle = "auth.loginApprovalTitle"
    case authLoginApprovalContinue = "auth.loginApprovalContinue"
    case authLoginApprovalWaiting = "auth.loginApprovalWaiting"
    case authLoginTryAnotherWay = "auth.loginTryAnotherWay"
    case authLoginStepUnsupported = "auth.loginStepUnsupported"
    case authRetryConnection = "auth.retryConnection"
    case authZaloReloginToOpen = "auth.zaloReloginToOpen"
    case authWelcomeTitle = "auth.welcomeTitle" // "%@"
    case authCookieStepOpen = "auth.cookieStepOpen" // "%@"
    case authCookieStepDevTools = "auth.cookieStepDevTools"
    case authCookieImportButton = "auth.cookieImportButton"
    case authCookieImportReading = "auth.cookieImportReading"
    case authCookieImportWaiting = "auth.cookieImportWaiting"
    case authCookieImportFailed = "auth.cookieImportFailed"
    case authCookieImportPermissionDenied = "auth.cookieImportPermissionDenied"
    case authCookieImportKeychainDenied = "auth.cookieImportKeychainDenied"
    case authCookieImportOpenSettings = "auth.cookieImportOpenSettings"
    case authFdaPromptTitle = "auth.fdaPromptTitle"
    case authFdaPromptMessage = "auth.fdaPromptMessage"
    case authFdaPromptLater = "auth.fdaPromptLater"
    case authFdaPromptOpenSettings = "auth.fdaPromptOpenSettings"
    case authRequired = "auth.required"
    case authOptional = "auth.optional"
    case authSigningIn = "auth.signingIn"
    case authSignIn = "auth.signIn"
    case authCookieEmpty = "auth.cookieEmpty" // "%@"
    case authCookieNoClipboard = "auth.cookieNoClipboard"
    case authCookieIncomplete = "auth.cookieIncomplete"
    case authCookieWrongPlatform = "auth.cookieWrongPlatform" // "%@"
    case authCookieReady = "auth.cookieReady"
    case authCookieSubmitting = "auth.cookieSubmitting" // "%@"
    case authCookieRejected = "auth.cookieRejected"
    case authCookieRetry = "auth.cookieRetry"
    case authCookieBackendUnavailable = "auth.cookieBackendUnavailable"
    case authConnectingToMessenger = "auth.connectingToMessenger"
    case authPreparingEncryptedChats = "auth.preparingEncryptedChats"
    case authConnectingToInstagram = "auth.connectingToInstagram"
    case authSignInInstagram = "auth.signInInstagram"
    case authConnectSession = "auth.connectSession"
    case authFinishInstagramSignIn = "auth.finishInstagramSignIn"
    case authUnlockChatsTitle = "auth.unlockChatsTitle"
    case authUnlockChatsBody = "auth.unlockChatsBody"
    case authVerifyingPin = "auth.verifyingPin"
    case authPinAutoVerifyHint = "auth.pinAutoVerifyHint"
    case authUseRecoveryCode = "auth.useRecoveryCode"
    case authSkipForNow = "auth.skipForNow"
    case authRestoreMethodPin = "auth.restoreMethodPin"
    case authRestoreMethodRecovery = "auth.restoreMethodRecovery"
    case authNoSecureHistoryBackup = "auth.noSecureHistoryBackup"

    // MARK: - Composer & Media Errors
    case errorsCannotSendImagesNow = "errors.cannotSendImagesNow"
    case errorsCheckUnconfirmedImage = "errors.checkUnconfirmedImage"
    case errorsImageSendFailed = "errors.imageSendFailed"
    case errorsImageSendFailedRetry = "errors.imageSendFailedRetry"
    case errorsNoMessagesToMarkRead = "errors.noMessagesToMarkRead"
    case errorsImageExceedsLimit = "errors.imageExceedsLimit"

    // MARK: - Sidebar & Search
    case inboxNewChat = "inbox.newChat"
    case inboxSearchMessenger = "inbox.searchMessenger"
    case inboxFilterAll = "inbox.filterAll"
    case inboxFilterUnread = "inbox.filterUnread"
    case inboxFilterUnreadCount = "inbox.filterUnreadCount" // "%d"
    case inboxNoConversations = "inbox.noConversations"
    case inboxConnecting = "inbox.connecting"
    case inboxTryAnotherFilter = "inbox.tryAnotherFilter"
    case inboxWaitingSession = "inbox.waitingSession"
    case inboxRemoteResultsHeader = "inbox.remoteResultsHeader"
    case inboxTapToOpen = "inbox.tapToOpen"
    case inboxE2eeBadge = "inbox.e2eeBadge"
    case inboxMutedBadge = "inbox.mutedBadge"
    case inboxLoadMoreConversations = "inbox.loadMoreConversations"
    case inboxLoadMore = "inbox.loadMore"
    case inboxHideChatList = "inbox.hideChatList"
    case inboxDragResizeSidebar = "inbox.dragResizeSidebar"
    case inboxResizeSidebar = "inbox.resizeSidebar"
    case inboxSelectedCount = "inbox.selectedCount" // "%d"
    case inboxPin = "inbox.pin"
    case inboxUnpin = "inbox.unpin"
    case inboxPinChat = "inbox.pinChat"
    case inboxUnpinChat = "inbox.unpinChat"
    case inboxPinned = "inbox.pinned"
    case inboxQuickSwitcherHelp = "inbox.quickSwitcherHelp"
    case inboxDeleteConversationTitle = "inbox.deleteConversationTitle"
    case inboxDeleteInstagramGroupNote = "inbox.deleteInstagramGroupNote"
    case inboxBlockConversationTitle = "inbox.blockConversationTitle"
    case inboxMarkAsRead = "inbox.markAsRead"
    case inboxViewProfile = "inbox.viewProfile"
    case inboxSelectChats = "inbox.selectChats"
    case inboxCopyLink = "inbox.copyLink"
    case inboxBlock = "inbox.block"
    case inboxUnblock = "inbox.unblock"
    case inboxDeleteChat = "inbox.deleteChat"
    case inboxChatActions = "inbox.chatActions"
    case inboxChooseFolder = "inbox.chooseFolder"
    case inboxSyncOnline = "inbox.syncOnline"
    case inboxSyncSyncing = "inbox.syncSyncing"
    case inboxSyncReconnecting = "inbox.syncReconnecting"
    case inboxSyncFailed = "inbox.syncFailed"
    case inboxSyncOffline = "inbox.syncOffline"
    case inboxSyncExpired = "inbox.syncExpired"
    case inboxAddPlatform = "inbox.addPlatform"
    case inboxUnableToSignOut = "inbox.unableToSignOut"
    case inboxSignOutZaloTitle = "inbox.signOutZaloTitle"
    case inboxSignOutZaloMessage = "inbox.signOutZaloMessage" // "%@"
    case inboxUpdateAvailable = "inbox.updateAvailable" // "%@"
    case inboxAccountMenu = "inbox.accountMenu"
    case inboxAddAccount = "inbox.addAccount"
    case inboxManageCategories = "inbox.manageCategories"
    case inboxCategory = "inbox.category"

    // MARK: - Chat & Composer
    case chatNoThreadSelected = "chat.noThreadSelected"
    case chatTypingIndicator = "chat.typingIndicator"
    case chatThreadInfoHelp = "chat.threadInfoHelp"
    case chatDropFileToSend = "chat.dropFileToSend"
    case chatRetryLoadOlder = "chat.retryLoadOlder"
    case chatNoOlderMessages = "chat.noOlderMessages"
    case chatCachedHistoryOffline = "chat.cachedHistoryOffline"
    case chatBeginningOfHistory = "chat.beginningOfHistory"
    case chatMessagePlaceholder = "chat.messagePlaceholder"
    case chatAttachFile = "chat.attachFile"
    case chatSendPhoto = "chat.sendPhoto"
    case chatSendSticker = "chat.sendSticker"
    case chatSendGif = "chat.sendGif"
    case chatStickersPickerTitle = "chat.stickersPickerTitle"
    case chatGifsPickerTitle = "chat.gifsPickerTitle"
    case chatNoStickersYet = "chat.noStickersYet"
    case chatNoGifsYet = "chat.noGifsYet"
    case chatInsertEmoji = "chat.insertEmoji"
    case chatSendQuickReaction = "chat.sendQuickReaction"
    case chatSendShortcut = "chat.sendShortcut"
    case chatAttachmentLabel = "chat.attachmentLabel"
    case chatUncertainSendWarning = "chat.uncertainSendWarning"
    case chatConfirmSendDelivered = "chat.confirmSendDelivered"
    case chatUncertainSendBadge = "chat.uncertainSendBadge"
    case chatReplyingTo = "chat.replyingTo" // "%@"
    case chatYourself = "chat.yourself"
    case chatMessageWord = "chat.messageWord"
    case chatCopyText = "chat.copyText"
    case chatReply = "chat.reply"
    case chatReact = "chat.react"
    case chatEditMessage = "chat.editMessage"
    case chatForwardMessage = "chat.forwardMessage"
    case chatPinnedMessage = "chat.pinnedMessage"
    case chatForwardTo = "chat.forwardTo"
    case chatSearchConversations = "chat.searchConversations"
    case chatUnsendConfirmTitle = "chat.unsendConfirmTitle"
    case chatUnsendConfirmBody = "chat.unsendConfirmBody"
    case chatForwardUncertain = "chat.forwardUncertain"
    case chatForwardSent = "chat.forwardSent"
    case chatForwardFailed = "chat.forwardFailed"
    case chatForwardUnknown = "chat.forwardUnknown"
    case chatNoMatchingConversations = "chat.noMatchingConversations"
    case chatForwardSearchFailed = "chat.forwardSearchFailed"
    case chatCreatePoll = "chat.createPoll"
    case chatPollQuestionPlaceholder = "chat.pollQuestionPlaceholder"
    case chatPollOptionPlaceholder = "chat.pollOptionPlaceholder"
    case chatAddPollOption = "chat.addPollOption"
    case chatSendPoll = "chat.sendPoll"
    case chatPollOptionCountHint = "chat.pollOptionCountHint"
    case chatStickerPacksTitle = "chat.stickerPacksTitle"
    case chatRecentStickersTitle = "chat.recentStickersTitle"
    case chatStickerSearchPlaceholder = "chat.stickerSearchPlaceholder"
    case chatStickerSearchHint = "chat.stickerSearchHint"
    case chatStickerSearchPartial = "chat.stickerSearchPartial"
    case chatGifSearchPlaceholder = "chat.gifSearchPlaceholder"
    case chatGifSearchTitle = "chat.gifSearchTitle"
    case chatRecentGifsTitle = "chat.recentGifsTitle"
    case chatEditingBanner = "chat.editingBanner"
    case chatUnsentDraftLabel = "chat.unsentDraftLabel"
    case chatUnsend = "chat.unsend"
    case chatEditedLabel = "chat.editedLabel"
    case chatSendingStatus = "chat.sendingStatus"
    case chatSentStatus = "chat.sentStatus"
    case chatDeliveredStatus = "chat.deliveredStatus"
    case chatSeenBy = "chat.seenBy" // "%@"
    case chatFailedStatus = "chat.failedStatus"
    case chatScrollToLatest = "chat.scrollToLatest"
    case chatLoadingMessages = "chat.loadingMessages"
    case chatSyncingEncryptedMessages = "chat.syncingEncryptedMessages"
    case chatReloadingConversation = "chat.reloadingConversation"
    case chatMessagesNotLoadedYet = "chat.messagesNotLoadedYet"
    case chatReloadChat = "chat.reloadChat"
    case chatRestoreEncryptedMessages = "chat.restoreEncryptedMessages"
    case chatEncryptedRestorePromptTitle = "chat.encryptedRestorePromptTitle"
    case chatEncryptedRestorePromptBody = "chat.encryptedRestorePromptBody"
    case chatEmojiTitle = "chat.emojiTitle"
    case chatContactAlias = "chat.contactAlias"
    case chatNicknames = "chat.nicknames"
    case chatZaloAliasScope = "chat.zaloAliasScope"
    case chatEnterNickname = "chat.enterNickname"
    case chatNicknamesUnsupported = "chat.nicknamesUnsupported"
    case chatNicknameMaxLength = "chat.nicknameMaxLength"
    case chatSearchInConversation = "chat.searchInConversation"
    case chatSearchResultsCount = "chat.searchResultsCount" // "%d"
    case chatNoMessagesFound = "chat.noMessagesFound"
    case chatSearchedSyncedMessages = "chat.searchedSyncedMessages"
    case chatSendingAccount = "chat.sendingAccount"
    case chatMentionEveryoneTitle = "chat.mentionEveryoneTitle"
    case chatMentionEveryoneSubtitle = "chat.mentionEveryoneSubtitle"
    case chatCheckedNotSent = "chat.checkedNotSent"
    case chatCancelReplyHelp = "chat.cancelReplyHelp"
    case chatCancelEditHelp = "chat.cancelEditHelp"
    case chatQuickMessages = "chat.quickMessages"
    case chatSendZaloCard = "chat.sendZaloCard"
    case chatStatusDeliveredShort = "chat.statusDeliveredShort"
    case chatStatusNotSentShort = "chat.statusNotSentShort"
    case chatRemoveImage = "chat.removeImage"
    case chatSendUnconfirmed = "chat.sendUnconfirmed"
    case chatGoToOriginalMessage = "chat.goToOriginalMessage"
    case chatMediaPhoto = "chat.mediaPhoto"
    case inboxMediaPhoto = "inbox.mediaPhoto"
    case chatMediaSticker = "chat.mediaSticker"
    case chatMediaVideo = "chat.mediaVideo"
    case chatMediaAudio = "chat.mediaAudio"
    case chatMediaFile = "chat.mediaFile"
    case chatMediaUnsent = "chat.mediaUnsent"
    case chatMessageUnsentByYou = "chat.messageUnsentByYou"
    case chatMessageUnsentBySender = "chat.messageUnsentBySender"
    case chatQuoteUnavailable = "chat.quoteUnavailable"
    case chatOriginalMessageUnavailable = "chat.originalMessageUnavailable"
    case chatMessageUnavailable = "chat.messageUnavailable"
    case chatPhotoUnavailable = "chat.photoUnavailable"
    case chatPhotoIndexOf = "chat.photoIndexOf" // "%d" "%d"

    // MARK: - Calls
    case callsHideWindow = "calls.hideWindow"
    case callsDecline = "calls.decline"
    case callsAnswer = "calls.answer"
    case callsCallAgain = "calls.callAgain"
    case callsShowPage = "calls.showPage"
    case callsReconnect = "calls.reconnect"

    // MARK: - Search & Quick Switcher
    case searchPeople = "search.people"
    case searchClear = "search.clear"
    case searchCreateGroup = "search.createGroup"
    case searchForPerson = "search.forPerson"
    case searchMinTwoChars = "search.minTwoChars"
    case searchNoPeopleFound = "search.noPeopleFound"
    case searchJumpToConversation = "search.jumpToConversation"

    // MARK: - Thread Info & Members
    case threadInfoProfileButton = "threadInfo.profileButton"
    case threadInfoCopyMessengerLink = "threadInfo.copyMessengerLink"
    case threadInfoMuteButton = "threadInfo.muteButton"
    case threadInfoUnmuteButton = "threadInfo.unmuteButton"
    case threadInfoChatSection = "threadInfo.chatSection"
    case threadInfoCustomizeSection = "threadInfo.customizeSection"
    case threadInfoMediaSection = "threadInfo.mediaSection"
    case threadInfoPrivacySection = "threadInfo.privacySection"
    case threadInfoThemeApplied = "threadInfo.themeApplied"
    case threadInfoQuickEmojiLabel = "threadInfo.quickEmojiLabel"
    case threadInfoDefaultThemeLabel = "threadInfo.defaultThemeLabel"
    case threadInfoNoSharedMedia = "threadInfo.noSharedMedia"
    case threadInfoRestoreEncrypted = "threadInfo.restoreEncrypted"
    case threadInfoResyncChat = "threadInfo.resyncChat"
    case threadInfoMembersSection = "threadInfo.membersSection"
    case threadInfoAddMemberPlaceholder = "threadInfo.addMemberPlaceholder"
    case threadInfoRemoveMemberLabel = "threadInfo.removeMemberLabel"
    case threadInfoRemoveMemberConfirmTitle = "threadInfo.removeMemberConfirmTitle"
    case threadInfoRemoveMemberConfirmMessage = "threadInfo.removeMemberConfirmMessage" // "%1$@"
    case threadInfoAdminBadgeLabel = "threadInfo.adminBadgeLabel"
    case threadInfoSelfBadgeLabel = "threadInfo.selfBadgeLabel"
    case threadInfoPromoteAdminLabel = "threadInfo.promoteAdminLabel"
    case threadInfoDemoteAdminLabel = "threadInfo.demoteAdminLabel"
    case threadInfoNoMembersLabel = "threadInfo.noMembersLabel"
    case threadInfoManageSection = "threadInfo.manageSection"
    case threadInfoRenameThreadLabel = "threadInfo.renameThreadLabel"
    case threadInfoArchiveThreadLabel = "threadInfo.archiveThreadLabel"
    case threadInfoAcceptRequestLabel = "threadInfo.acceptRequestLabel"
    case threadInfoZaloProfile = "threadInfo.zaloProfile"
    case threadInfoSavedMessages = "threadInfo.savedMessages"
    case threadInfoConversationCategory = "threadInfo.conversationCategory"
    case threadInfoChatWallpaper = "threadInfo.chatWallpaper"
    case threadInfoBatchForward = "threadInfo.batchForward"
    case threadInfoScheduledMessages = "threadInfo.scheduledMessages"
    case threadInfoReminders = "threadInfo.reminders"
    case threadInfoLocalReminders = "threadInfo.localReminders"
    case threadInfoChangeEmoji = "threadInfo.changeEmoji"
    case threadInfoEditNicknames = "threadInfo.editNicknames"
    case threadInfoUnhideChat = "threadInfo.unhideChat"
    case threadInfoHideChatLocally = "threadInfo.hideChatLocally"
    case threadInfoEditContactAlias = "threadInfo.editContactAlias"
    case threadInfoEditNickname = "threadInfo.editNickname"
    case threadInfoPartialMembers = "threadInfo.partialMembers"
    case threadInfoZaloGroupTools = "threadInfo.zaloGroupTools"

    // MARK: - Settings & Appearance
    case settingsGeneralTitle = "settings.generalTitle"
    case settingsGeneralSubtitle = "settings.generalSubtitle"
    case settingsStartAtLoginLabel = "settings.startAtLoginLabel"
    case settingsStartAtLoginHint = "settings.startAtLoginHint"
    case settingsStartAtLoginRequiresApproval = "settings.startAtLoginRequiresApproval"
    case settingsStartAtLoginUnavailable = "settings.startAtLoginUnavailable"
    case settingsPlatformLabel = "settings.platformLabel"
    case settingsPlatformSubtitle = "settings.platformSubtitle"
    case settingsAppearanceTitle = "settings.appearanceTitle"
    case settingsAppearanceSubtitle = "settings.appearanceSubtitle"
    case settingsNotificationsTitle = "settings.notificationsTitle"
    case settingsNotificationsSubtitle = "settings.notificationsSubtitle"
    case settingsPerPlatformNotificationsSection = "settings.perPlatformNotificationsSection"
    case settingsPerPlatformNotificationsHint = "settings.perPlatformNotificationsHint"
    case settingsEngineTitle = "settings.engineTitle"
    case settingsEngineSubtitle = "settings.engineSubtitle"
    case settingsLanguageLabel = "settings.languageLabel"
    case settingsColorSchemeLabel = "settings.colorSchemeLabel"
    case settingsLiquidGlassLabel = "settings.liquidGlassLabel"
    case settingsAccentMessengerBlue = "settings.accent.messengerBlue"
    case settingsAccentSystem = "settings.accent.system"
    case settingsAccentIndigo = "settings.accent.indigo"
    case settingsAccentEmerald = "settings.accent.emerald"
    case settingsAccentRose = "settings.accent.rose"
    case settingsAccentGraphite = "settings.accent.graphite"
    case settingsAccentCustom = "settings.accent.custom" // "%@"

    // MARK: - Notifications
    case notificationsSection = "notifications.section"
    case notificationsEnableLabel = "notifications.enableLabel"
    case notificationsHint = "notifications.hint"
    case notificationsPermissionStatusLabel = "notifications.permissionStatusLabel"
    case notificationsPermissionGranted = "notifications.permissionGranted"
    case notificationsPermissionNotDetermined = "notifications.permissionNotDetermined"
    case notificationsPermissionDenied = "notifications.permissionDenied"
    case notificationsRequestPermissionButton = "notifications.requestPermissionButton"
    case notificationsOpenSystemSettingsButton = "notifications.openSystemSettingsButton"
    case notificationsSendTestButton = "notifications.sendTestButton"
    case notificationsTestSent = "notifications.testSent"
    case notificationsPromptTitle = "notifications.promptTitle"
    case notificationsPromptMessage = "notifications.promptMessage"
    case notificationsPromptLaterButton = "notifications.promptLaterButton"
    case notificationsErrorRequiresBundle = "notifications.errorRequiresBundle"
    case notificationsErrorPermissionDenied = "notifications.errorPermissionDenied"
    case notificationsTestBody = "notifications.testBody"
    case notificationsIncomingCallTitle = "notifications.incomingCallTitle" // "%@"
    case notificationsIncomingCallBody = "notifications.incomingCallBody"
    case notificationsSentAttachment = "notifications.sentAttachment"
    case notificationsToGroup = "notifications.toGroup" // "%@"
    case notificationsNewZaloMessage = "notifications.newZaloMessage"
    case notificationsNewInstagramMessage = "notifications.newInstagramMessage"
    case notificationsZaloReminderTitle = "notifications.zaloReminderTitle"

    // MARK: - Custom Fonts
    case fontsSectionTitle = "fonts.sectionTitle"
    case fontsDefaultName = "fonts.defaultName"
    case fontsImportButton = "fonts.importButton"
    case fontsImportSubtitle = "fonts.importSubtitle"
    case fontsVietnameseSupportedBadge = "fonts.vietnameseSupportedBadge"
    case fontsVietnameseFallbackBadge = "fonts.vietnameseFallbackBadge"
    case fontsPreviewLabel = "fonts.previewLabel"
    case fontsPreviewSample = "fonts.previewSample"
    case fontsRemoveHelp = "fonts.removeHelp"

    // MARK: - Reactions Modal
    case reactionsTitle = "reactions.title"
    case reactionsAllTab = "reactions.allTab"
    case reactionsClickToRemove = "reactions.clickToRemove"

    // MARK: - WhatsApp
    case waLinkTitle = "whatsapp.linkTitle"
    case waLinkSubtitle = "whatsapp.linkSubtitle"
    case waModeQR = "whatsapp.modeQR"
    case waModePhone = "whatsapp.modePhone"
    case waQRLoadFailed = "whatsapp.qrLoadFailed"
    case waGeneratingQR = "whatsapp.generatingQR"
    case waQRExpiresPrefix = "whatsapp.qrExpiresPrefix"
    case waQRInstructions = "whatsapp.qrInstructions"
    case waRefreshQR = "whatsapp.refreshQR"
    case waPhoneLabel = "whatsapp.phoneLabel"
    case waPushNotificationToggle = "whatsapp.pushNotificationToggle"
    case waPairCodeInstructions = "whatsapp.pairCodeInstructions"
    case waCopied = "whatsapp.copied"
    case waCopyCode = "whatsapp.copyCode"
    case waPairPhoneHelp = "whatsapp.pairPhoneHelp"
    case waRequestingCode = "whatsapp.requestingCode"
    case waGetPairingCode = "whatsapp.getPairingCode"
    case waRequestNewCode = "whatsapp.requestNewCode"
    case waSyncConnecting = "whatsapp.syncConnecting"
    case waSyncBootstrap = "whatsapp.syncBootstrap"
    case waSyncRecent = "whatsapp.syncRecent"
    case waSyncFull = "whatsapp.syncFull"
    case waSyncComplete = "whatsapp.syncComplete"
    case waSyncing = "whatsapp.syncing"
    case waSyncChatsCount = "whatsapp.syncChatsCount"
    case waSyncMessagesCount = "whatsapp.syncMessagesCount"
    case waLoadOlder = "whatsapp.loadOlder"
    case waFilterAll = "whatsapp.filterAll"
    case waFilterUnread = "whatsapp.filterUnread"
    case waFilterCommunities = "whatsapp.filterCommunities"
    case waFilterNewsletters = "whatsapp.filterNewsletters"
    case waFilterBroadcasts = "whatsapp.filterBroadcasts"
    case waFilterStatus = "whatsapp.filterStatus"
    case waFilterStarred = "whatsapp.filterStarred"
    case waNoCommunities = "whatsapp.noCommunities"
    case waNoCommunitiesDesc = "whatsapp.noCommunitiesDesc"
    case waCommunityMeta = "whatsapp.communityMeta"
    case waAnnouncements = "whatsapp.announcements"
    case waNoNewsletters = "whatsapp.noNewsletters"
    case waNoNewslettersDesc = "whatsapp.noNewslettersDesc"
    case waFollowersCount = "whatsapp.followersCount"
    case waFollowing = "whatsapp.following"
    case waFollow = "whatsapp.follow"
    case waNoRecentUpdates = "whatsapp.noRecentUpdates"
    case waViewsCount = "whatsapp.viewsCount"
    case waPostStatusTitle = "whatsapp.postStatusTitle"
    case waStatusPlaceholder = "whatsapp.statusPlaceholder"
    case waPost = "whatsapp.post"
    case waMediaStatus = "whatsapp.mediaStatus"
    case waMediaStatusUpdate = "whatsapp.mediaStatusUpdate"
    case waBroadcastNotice = "whatsapp.broadcastNotice"
    case waNoBroadcasts = "whatsapp.noBroadcasts"
    case waNoBroadcastsDesc = "whatsapp.noBroadcastsDesc"
    case waRecipientsCount = "whatsapp.recipientsCount"
    case waSearchStarredPlaceholder = "whatsapp.searchStarredPlaceholder"
    case waNoStarred = "whatsapp.noStarred"
    case waNoStarredDesc = "whatsapp.noStarredDesc"
    case waJump = "whatsapp.jump"
    case waUnstar = "whatsapp.unstar"
    case waViewOnceVideo = "whatsapp.viewOnceVideo"
    case waViewOnceVoice = "whatsapp.viewOnceVoice"
    case waViewOncePhoto = "whatsapp.viewOncePhoto"
    case waViewOnceUnavailable = "whatsapp.viewOnceUnavailable"
    case waOpened = "whatsapp.opened"
    case waReveal = "whatsapp.reveal"
    case waKeptBadge = "whatsapp.keptBadge"
    case waCopyPhone = "whatsapp.copyPhone"
    case waChat = "whatsapp.chat"
    case waLiveLocation = "whatsapp.liveLocation"
    case waLocation = "whatsapp.location"
    case waOpenInMaps = "whatsapp.openInMaps"
    case waCreatePoll = "whatsapp.createPoll"
    case waPollQuestion = "whatsapp.pollQuestion"
    case waPollOption = "whatsapp.pollOption"
    case waAddOption = "whatsapp.addOption"
    case waAllowMultiple = "whatsapp.allowMultiple"
    case waSendPoll = "whatsapp.sendPoll"
    case waDisappearingMessages = "whatsapp.disappearingMessages"
    case waTimerOff = "whatsapp.timerOff"
    case waTimer24h = "whatsapp.timer24h"
    case waTimer7d = "whatsapp.timer7d"
    case waTimer90d = "whatsapp.timer90d"
    case waGroupSafetyTitle = "whatsapp.groupSafetyTitle"
    case waGroupTopic = "whatsapp.groupTopic"
    case waUpdateTopicPlaceholder = "whatsapp.updateTopicPlaceholder"
    case waAnnounceOnly = "whatsapp.announceOnly"
    case waLockedInfo = "whatsapp.lockedInfo"
    case waJoinApproval = "whatsapp.joinApproval"
    case waWhoCanAddMembers = "whatsapp.whoCanAddMembers"
    case waAllMembers = "whatsapp.allMembers"
    case waAdminsOnly = "whatsapp.adminsOnly"
    case waApplySafety = "whatsapp.applySafety"
    case waInviteLink = "whatsapp.inviteLink"
    case waLoadLink = "whatsapp.loadLink"
    case waRevokeReset = "whatsapp.revokeReset"
    case waJoinViaCodePlaceholder = "whatsapp.joinViaCodePlaceholder"
    case waJoin = "whatsapp.join"
    case waPendingJoinRequests = "whatsapp.pendingJoinRequests"
    case waApprove = "whatsapp.approve"
    case waReject = "whatsapp.reject"
    case waSettingsAccountSubtitleDefault = "whatsapp.settingsAccountSubtitleDefault"
    case waSettingsActive = "whatsapp.settingsActive"
    case waSettingsChatsCount = "whatsapp.settingsChatsCount"
    case waSettingsHistorySync = "whatsapp.settingsHistorySync"
    case waSettingsRefresh = "whatsapp.settingsRefresh"
    case waSettingsDefaultTimer = "whatsapp.settingsDefaultTimer"
    case waSettingsDefaultTimerSubtitle = "whatsapp.settingsDefaultTimerSubtitle"
    case waSettingsLabels = "whatsapp.settingsLabels"
    case waSettingsLabelsCount = "whatsapp.settingsLabelsCount"
    case waSettingsLinkedSession = "whatsapp.settingsLinkedSession"
    case waSettingsUnlink = "whatsapp.settingsUnlink"
    case waSettingsUnlinkTitle = "whatsapp.settingsUnlinkTitle"
    case waSettingsUnlinkMessage = "whatsapp.settingsUnlinkMessage"
    case waSettingsLinkedDevices = "whatsapp.settingsLinkedDevices"
    case waSettingsNoDevices = "whatsapp.settingsNoDevices"
    case waSettingsNoDevicesSubtitle = "whatsapp.settingsNoDevicesSubtitle"
    case waSettingsDeviceTitle = "whatsapp.settingsDeviceTitle"
    case waCheckNumberTitle = "whatsapp.checkNumberTitle"
    case waCheck = "whatsapp.check"
    case waNotOnWhatsApp = "whatsapp.notOnWhatsApp"
    case waPrivacyTitle = "whatsapp.privacyTitle"
    case waPrivacyLastSeen = "whatsapp.privacyLastSeen"
    case waPrivacyOnline = "whatsapp.privacyOnline"
    case waPrivacyProfile = "whatsapp.privacyProfile"
    case waPrivacyStatus = "whatsapp.privacyStatus"
    case waPrivacyReadReceipts = "whatsapp.privacyReadReceipts"
    case waPrivacyGroupAdd = "whatsapp.privacyGroupAdd"
    case waPrivacyCallAdd = "whatsapp.privacyCallAdd"
    case waPrivacyMessages = "whatsapp.privacyMessages"
    case waPrivacyDefense = "whatsapp.privacyDefense"
    case waPrivacyStickers = "whatsapp.privacyStickers"
    case waPrivacyEveryone = "whatsapp.privacyEveryone"
    case waPrivacyContacts = "whatsapp.privacyContacts"
    case waPrivacyContactsExcept = "whatsapp.privacyContactsExcept"
    case waPrivacyNobody = "whatsapp.privacyNobody"
    case waPrivacyMatchLastSeen = "whatsapp.privacyMatchLastSeen"
    case waPrivacyOn = "whatsapp.privacyOn"
    case waPrivacyOff = "whatsapp.privacyOff"
    case waPrivacyKnownContacts = "whatsapp.privacyKnownContacts"
    case waPrivacyStandard = "whatsapp.privacyStandard"
    case waBlocklistTitle = "whatsapp.blocklistTitle"
    case waBlocklistPlaceholder = "whatsapp.blocklistPlaceholder"
    case waBlock = "whatsapp.block"
    case waUnblock = "whatsapp.unblock"
}

/// Single source of truth for all localized strings in the app.
/// To translate or edit any text, modify the dictionaries below.
public enum L10nTable {
    public static let debugShowKeysDefaultsKey = "messenger.debug.showL10nKeys"

    public static func string(_ key: L10nKey, language: AppLanguage) -> String {
        #if DEBUG
        if UserDefaults.standard.bool(forKey: debugShowKeysDefaultsKey) {
            return "[\(key.rawValue)]"
        }
        #endif
        let table = language.resolved == .vietnamese ? vi : en
        return table[key] ?? en[key] ?? "[\(key.rawValue)]"
    }

    public static func format(_ key: L10nKey, language: AppLanguage, _ args: CVarArg...) -> String {
        #if DEBUG
        if UserDefaults.standard.bool(forKey: debugShowKeysDefaultsKey) {
            return "[\(key.rawValue)]"
        }
        #endif
        let template = string(key, language: language)
        guard !args.isEmpty else { return template }
        return String(format: template, locale: language.locale, arguments: args)
    }

    // MARK: - Vietnamese (vi)
    public static let vi: [L10nKey: String] = [
        // Language Picker
        .languageSystem: "Hệ thống",
        .languageVietnamese: "Tiếng Việt",
        .languageEnglish: "English",

        // Navigation & Folders
        .folderChats: "Đoạn chat",
        .folderContacts: "Danh bạ",
        .folderHidden: "Hidden",
        .folderMarketplace: "Marketplace",
        .folderRequests: "Tin nhắn chờ",
        .folderArchive: "Kho lưu trữ",

        // Common
        .commonClose: "Đóng",
        .commonCancel: "Hủy",
        .commonRetry: "Thử lại",
        .commonDelete: "Xóa",
        .commonSearch: "Tìm kiếm",
        .commonSettings: "Cài đặt",
        .commonSignOut: "Đăng xuất",
        .commonAccount: "Tài khoản",
        .commonMessengerAccount: "Tài khoản Messenger",
        .commonSave: "Lưu",
        .commonMore: "Thêm",
        .commonDismiss: "Đóng",
        .commonSync: "Đồng bộ",
        .commonQuit: "Thoát",
        .commonRetryLoadingImage: "Thử tải lại ảnh",
        .commonAllInbox: "Tất cả hộp thư",
        .commonConfirm: "Xác nhận",
        .commonRemove: "Xóa",
        .commonActionFailed: "Không thể thực hiện",
        .commonConfirmContinue: "Bạn có chắc muốn thực hiện thao tác này?",
        .commonYou: "Bạn",
        .commonOk: "OK",
        .commonCopy: "Sao chép",
        .commonBack: "Quay lại",

        // App Menu & Menu Bar
        .menuAboutMessenger: "Giới thiệu Messenger",
        .menuCheckForUpdates: "Kiểm tra cập nhật…",
        .menuCalls: "Cuộc gọi",
        .menuCallSession: "Phiên gọi %@…",
        .menuNoConnectedCallAccounts: "Chưa kết nối tài khoản gọi nào",
        .menuQuickSwitcher: "Chuyển nhanh…",
        .menuSearchConversations: "Tìm đoạn chat",
        .menuSyncMessages: "Đồng bộ tin nhắn",
        .menuConversationIndex: "Đoạn chat %d",
        .menuBarUnreadCount: "%d chưa đọc",
        .menuBarNoRecentConversations: "Chưa có đoạn chat gần đây",
        .menuBarSignInToView: "Đăng nhập để xem tin nhắn",
        .menuBarOpenMessenger: "Mở Messenger",

        // Auth & Login Approval
        .authLoginApprovalTitle: "Chờ xác nhận đăng nhập",
        .authLoginApprovalContinue: "Tôi đã xác nhận, tiếp tục",
        .authLoginApprovalWaiting: "Đang tự động kiểm tra xác nhận từ thiết bị khác…",
        .authLoginTryAnotherWay: "Thử cách khác",
        .authLoginStepUnsupported: "Bước xác minh này cần một phiên đăng nhập web mà ứng dụng native hiện chưa hỗ trợ. Hãy hủy bước này và thử lại sau khi xử lý yêu cầu xác minh trong ứng dụng Messenger chính thức.",
        .authRetryConnection: "Thử kết nối lại",
        .authZaloReloginToOpen: "Tài khoản Zalo này cần đăng nhập lại để mở hội thoại.",
        .authWelcomeTitle: "Chào mừng đến %@",
        .authCookieStepOpen: "Mở %@ trong trình duyệt và đăng nhập.",
        .authCookieStepDevTools: "Trong công cụ nhà phát triển, mở Application → Cookies. Sao chép giá trị từng cookie vào các ô bên dưới.",
        .authCookieImportButton: "Import cookies từ trình duyệt",
        .authCookieImportReading: "Đang đọc cookie trình duyệt…",
        .authCookieImportWaiting: "Đang chờ đăng nhập trên trình duyệt…",
        .authCookieImportFailed: "Không thể import cookie từ trình duyệt.",
        .authCookieImportPermissionDenied: "macOS đang chặn quyền đọc cookie trình duyệt. Hãy cấp Full Disk Access cho Messenger trong Cài đặt hệ thống rồi thử lại.",
        .authCookieImportKeychainDenied: "Quyền truy cập Keychain (Safe Storage) bị từ chối hoặc quá thời gian chờ. Hãy bấm Cho phép trên hộp thoại macOS rồi thử lại.",
        .authCookieImportOpenSettings: "Mở Cài đặt hệ thống",
        .authFdaPromptTitle: "Cấp quyền Full Disk Access",
        .authFdaPromptMessage: "Messenger cần quyền Full Disk Access để tự động đọc cookie đăng nhập từ trình duyệt mặc định (Edge, Chrome, Brave, Safari) cho Messenger và Instagram.",
        .authFdaPromptLater: "Để sau",
        .authFdaPromptOpenSettings: "Mở Cài đặt hệ thống",
        .authRequired: "Bắt buộc",
        .authOptional: "Tùy chọn",
        .authSigningIn: "Đang đăng nhập…",
        .authSignIn: "Đăng nhập",
        .authCookieEmpty: "Nhập cookie của %@ để tiếp tục.",
        .authCookieNoClipboard: "Bộ nhớ tạm không có văn bản.",
        .authCookieIncomplete: "Cookie chưa đủ hoặc sai định dạng. Hãy kiểm tra lại.",
        .authCookieWrongPlatform: "Chỉ dán cookie của %@.",
        .authCookieReady: "Đã nhận đủ cookie. Bạn có thể đăng nhập.",
        .authCookieSubmitting: "Đang xác thực phiên %@…",
        .authCookieRejected: "Không thể xác thực phiên. Hãy nhập cookie mới.",
        .authCookieRetry: "Chưa thể đăng nhập. Kiểm tra kết nối và thử lại.",
        .authCookieBackendUnavailable: "Không thể khởi động dịch vụ Messenger nội bộ. Hãy mở lại ứng dụng và thử lại.",
        .authConnectingToMessenger: "Đang kết nối Messenger",
        .authPreparingEncryptedChats: "Đang chuẩn bị các đoạn chat mã hóa…",
        .authConnectingToInstagram: "Đang kết nối Instagram…",
        .authSignInInstagram: "Đăng nhập Instagram",
        .authConnectSession: "Kết nối phiên",
        .authFinishInstagramSignIn: "Hãy hoàn tất đăng nhập Instagram rồi nhấn kết nối phiên.",
        .authUnlockChatsTitle: "Mở khóa đoạn chat",
        .authUnlockChatsBody: "Nhập mã PIN 6 chữ số để đồng bộ và mở khóa lịch sử chat được mã hóa đầu cuối.",
        .authVerifyingPin: "Đang xác minh mã PIN…",
        .authPinAutoVerifyHint: "Mã PIN sẽ được xác minh khi nhập đủ 6 số",
        .authUseRecoveryCode: "Dùng mã khôi phục",
        .authSkipForNow: "Bỏ qua tạm thời",
        .authRestoreMethodPin: "Mã PIN 6 số",
        .authRestoreMethodRecovery: "Mã 40 ký tự",
        .authNoSecureHistoryBackup: "Tài khoản Messenger này chưa có bản sao lưu lịch sử bảo mật.",

        // Composer & Media Errors
        .errorsCannotSendImagesNow: "Không thể gửi ảnh lúc này.",
        .errorsCheckUnconfirmedImage: "Kiểm tra tin nhắn trước khi gửi lại ảnh chưa xác nhận.",
        .errorsImageSendFailed: "Gửi ảnh thất bại.",
        .errorsImageSendFailedRetry: "Gửi ảnh thất bại. Bạn có thể thử lại.",
        .errorsNoMessagesToMarkRead: "Chưa có tin nhắn để đánh dấu đã đọc.",
        .errorsImageExceedsLimit: "Ảnh vượt quá giới hạn 50 MB.",

        // Sidebar & Search
        .inboxNewChat: "Đoạn chat mới",
        .inboxSearchMessenger: "Tìm kiếm trên Messenger",
        .inboxFilterAll: "Tất cả",
        .inboxFilterUnread: "Chưa đọc",
        .inboxFilterUnreadCount: "Chưa đọc (%d)",
        .inboxNoConversations: "Không có đoạn chat nào",
        .inboxConnecting: "Đang kết nối…",
        .inboxTryAnotherFilter: "Thử từ khóa hoặc bộ lọc khác.",
        .inboxWaitingSession: "Đang chờ phiên Messenger.",
        .inboxRemoteResultsHeader: "KẾT QUẢ MESSENGER",
        .inboxTapToOpen: "Nhấn để mở",
        .inboxE2eeBadge: "Được mã hóa đầu cuối",
        .inboxMutedBadge: "Đã tắt thông báo",
        .inboxLoadMoreConversations: "Tải thêm đoạn chat",
        .inboxLoadMore: "Tải thêm",
        .inboxHideChatList: "Ẩn danh sách đoạn chat",
        .inboxDragResizeSidebar: "Kéo để đổi kích thước danh sách đoạn chat",
        .inboxResizeSidebar: "Đổi kích thước danh sách đoạn chat",
        .inboxSelectedCount: "Đã chọn %d",
        .inboxPin: "Ghim",
        .inboxUnpin: "Bỏ ghim",
        .inboxPinChat: "Ghim chat",
        .inboxUnpinChat: "Bỏ ghim chat",
        .inboxPinned: "Đã ghim",
        .inboxQuickSwitcherHelp: "Chuyển nhanh (⌘K)",
        .inboxDeleteConversationTitle: "Xóa hội thoại?",
        .inboxDeleteInstagramGroupNote: "Xóa nhóm Instagram đồng thời sẽ rời khỏi nhóm.",
        .inboxBlockConversationTitle: "Chặn hội thoại?",
        .inboxMarkAsRead: "Đánh dấu đã đọc",
        .inboxViewProfile: "Xem trang cá nhân",
        .inboxSelectChats: "Chọn đoạn chat",
        .inboxCopyLink: "Sao chép liên kết",
        .inboxBlock: "Chặn",
        .inboxUnblock: "Bỏ chặn",
        .inboxDeleteChat: "Xóa đoạn chat",
        .inboxChatActions: "Tác vụ đoạn chat",
        .inboxChooseFolder: "Chọn thư mục",
        .inboxSyncOnline: "Đồng bộ tin nhắn",
        .inboxSyncSyncing: "Đang đồng bộ",
        .inboxSyncReconnecting: "Đang kết nối lại",
        .inboxSyncFailed: "Không thể đồng bộ — Nhấn để thử lại",
        .inboxSyncOffline: "Mất kết nối mạng — Nhấn để thử lại",
        .inboxSyncExpired: "Phiên đăng nhập đã hết hạn — Nhấn để đăng nhập lại",
        .inboxAddPlatform: "Thêm nền tảng",
        .inboxUnableToSignOut: "Không thể đăng xuất",
        .inboxSignOutZaloTitle: "Đăng xuất tài khoản Zalo?",
        .inboxSignOutZaloMessage: "Đăng xuất %@ sẽ xóa toàn bộ tin nhắn, media và dữ liệu đã lưu cục bộ của tài khoản này. Khi đăng nhập lại, bạn sẽ cần import lại dữ liệu.",
        .inboxUpdateAvailable: "Cập nhật Messenger %@",
        .inboxAccountMenu: "Menu tài khoản",
        .inboxAddAccount: "Thêm tài khoản…",
        .inboxManageCategories: "Quản lý thẻ phân loại",
        .inboxCategory: "Phân loại",

        // Chat & Composer
        .chatNoThreadSelected: "Chưa chọn đoạn chat nào",
        .chatTypingIndicator: "Đang nhập…",
        .chatThreadInfoHelp: "Thông tin về cuộc trò chuyện",
        .chatDropFileToSend: "Thả tệp để gửi",
        .chatRetryLoadOlder: "Thử tải tin nhắn cũ",
        .chatNoOlderMessages: "Đã đến tin nhắn cũ nhất",
        .chatCachedHistoryOffline: "Chưa kết nối · chỉ hiển thị tin đã lưu",
        .chatBeginningOfHistory: "Đã đến đầu lịch sử trò chuyện",
        .chatMessagePlaceholder: "Tin nhắn",
        .chatAttachFile: "Đính kèm tệp",
        .chatSendPhoto: "Gửi ảnh",
        .chatSendSticker: "Gửi sticker",
        .chatSendGif: "Gửi GIF",
        .chatStickersPickerTitle: "Sticker",
        .chatGifsPickerTitle: "GIF",
        .chatNoStickersYet: "Sticker bạn nhận hoặc gửi trong các đoạn chat sẽ xuất hiện tại đây.",
        .chatNoGifsYet: "GIF động từ các đoạn chat của bạn sẽ xuất hiện tại đây.",
        .chatInsertEmoji: "Chèn biểu tượng cảm xúc",
        .chatSendQuickReaction: "Gửi cảm xúc nhanh",
        .chatSendShortcut: "Gửi (Return)",
        .chatAttachmentLabel: "Tệp đính kèm",
        .chatUncertainSendWarning: "Chưa xác định được tin trước đã gửi hay chưa. Hãy kiểm tra đoạn chat trước khi gửi lại.",
        .chatConfirmSendDelivered: "Đã xác nhận tin đã gửi",
        .chatUncertainSendBadge: "Cần kiểm tra trạng thái gửi",
        .chatReplyingTo: "Đang trả lời %@",
        .chatYourself: "chính bạn",
        .chatMessageWord: "tin nhắn",
        .chatCopyText: "Sao chép văn bản",
        .chatReply: "Trả lời",
        .chatReact: "Bày tỏ cảm xúc",
        .chatEditMessage: "Chỉnh sửa",
        .chatForwardMessage: "Chuyển tiếp",
        .chatPinnedMessage: "Tin nhắn đã ghim",
        .chatForwardTo: "Chuyển tiếp đến",
        .chatSearchConversations: "Tìm đoạn chat",
        .chatUnsendConfirmTitle: "Thu hồi tin nhắn?",
        .chatUnsendConfirmBody: "Tin nhắn sẽ bị thu hồi với mọi người trong đoạn chat.",
        .chatForwardUncertain: "Chưa rõ kết quả. Hãy kiểm tra đoạn chat trước khi gửi lại.",
        .chatForwardSent: "Đã gửi",
        .chatForwardFailed: "Gửi thất bại",
        .chatForwardUnknown: "Chưa rõ",
        .chatNoMatchingConversations: "Không có đoạn chat phù hợp",
        .chatForwardSearchFailed: "Không tải được đoạn chat. Hãy thử lại.",
        .chatCreatePoll: "Tạo bình chọn",
        .chatPollQuestionPlaceholder: "Câu hỏi bình chọn",
        .chatPollOptionPlaceholder: "Lựa chọn",
        .chatAddPollOption: "Thêm lựa chọn",
        .chatSendPoll: "Gửi bình chọn",
        .chatPollOptionCountHint: "Cần ít nhất 2 lựa chọn",
        .chatStickerPacksTitle: "Gói sticker",
        .chatRecentStickersTitle: "Sticker gần đây",
        .chatStickerSearchPlaceholder: "Tìm sticker",
        .chatStickerSearchHint: "Nhập ít nhất 2 ký tự",
        .chatStickerSearchPartial: "Một số gói chưa tải được",
        .chatGifSearchPlaceholder: "Tìm GIF gần đây",
        .chatGifSearchTitle: "Tìm GIF",
        .chatRecentGifsTitle: "Gần đây",
        .chatEditingBanner: "Đang chỉnh sửa tin nhắn",
        .chatUnsentDraftLabel: "Chưa gửi",
        .chatUnsend: "Thu hồi",
        .chatEditedLabel: "Đã chỉnh sửa",
        .chatSendingStatus: "Đang gửi",
        .chatSentStatus: "Đã gửi",
        .chatDeliveredStatus: "Đã nhận",
        .chatSeenBy: "Đã xem bởi %@",
        .chatFailedStatus: "Gửi thất bại",
        .chatScrollToLatest: "Tin nhắn mới nhất",
        .chatLoadingMessages: "Đang tải tin nhắn...",
        .chatSyncingEncryptedMessages: "Đang đồng bộ tin nhắn mã hóa...",
        .chatReloadingConversation: "Đang tải lại đoạn chat...",
        .chatMessagesNotLoadedYet: "Chưa tải được tin nhắn",
        .chatReloadChat: "Tải lại đoạn chat",
        .chatRestoreEncryptedMessages: "Khôi phục tin nhắn mã hóa",
        .chatEncryptedRestorePromptTitle: "Cần khôi phục lịch sử mã hóa đầu cuối",
        .chatEncryptedRestorePromptBody: "Nhập mã PIN hoặc mã khôi phục 40 ký tự để giải mã tin nhắn trong cuộc trò chuyện này.",
        .chatEmojiTitle: "Biểu tượng cảm xúc",
        .chatContactAlias: "Tên gợi nhớ",
        .chatNicknames: "Biệt danh",
        .chatZaloAliasScope: "Áp dụng cho liên hệ này trên toàn tài khoản Zalo.",
        .chatEnterNickname: "Nhập biệt danh",
        .chatNicknamesUnsupported: "Đoạn chat này chưa hỗ trợ đặt biệt danh qua Messenger.",
        .chatNicknameMaxLength: "Biệt danh tối đa 100 ký tự.",
        .chatSearchInConversation: "Tìm kiếm trong cuộc trò chuyện",
        .chatSearchResultsCount: "%d kết quả",
        .chatNoMessagesFound: "Không tìm thấy tin nhắn nào",
        .chatSearchedSyncedMessages: "Tìm trong tin nhắn đã đồng bộ",
        .chatSendingAccount: "Tài khoản gửi",
        .chatMentionEveryoneTitle: "mọi người",
        .chatMentionEveryoneSubtitle: "Nhắc đến mọi người trong cuộc trò chuyện này",
        .chatCheckedNotSent: "Đã kiểm tra, chưa gửi",
        .chatCancelReplyHelp: "Hủy trả lời (Esc)",
        .chatCancelEditHelp: "Hủy chỉnh sửa (Esc)",
        .chatQuickMessages: "Tin nhắn nhanh",
        .chatSendZaloCard: "Gửi danh thiếp Zalo",
        .chatStatusDeliveredShort: "Đã gửi",
        .chatStatusNotSentShort: "Chưa gửi",
        .chatRemoveImage: "Xóa ảnh",
        .chatSendUnconfirmed: "Chưa xác nhận gửi",
        .chatGoToOriginalMessage: "Đi đến tin nhắn gốc",
        .chatMediaPhoto: "Ảnh",
        .inboxMediaPhoto: "Hình ảnh",
        .chatMediaSticker: "Nhãn dán",
        .chatMediaVideo: "Video",
        .chatMediaAudio: "Âm thanh",
        .chatMediaFile: "Tệp",
        .chatMediaUnsent: "Tin nhắn đã thu hồi",
        .chatMessageUnsentByYou: "Bạn đã xóa một tin nhắn",
        .chatMessageUnsentBySender: "%@ đã xóa một tin nhắn",
        .chatQuoteUnavailable: "Không có nội dung trích dẫn",
        .chatOriginalMessageUnavailable: "Không thể tìm thấy tin nhắn gốc",
        .chatMessageUnavailable: "Không thể tìm thấy tin nhắn",
        .chatPhotoUnavailable: "Không thể hiển thị ảnh",
        .chatPhotoIndexOf: "Ảnh %d / %d",

        // Calls
        .callsHideWindow: "Ẩn cửa sổ cuộc gọi",
        .callsDecline: "Từ chối",
        .callsAnswer: "Trả lời",
        .callsCallAgain: "Gọi lại",
        .callsShowPage: "Hiện trang",
        .callsReconnect: "Kết nối lại",

        // Search & Quick Switcher
        .searchPeople: "Tìm người",
        .searchClear: "Xóa tìm kiếm",
        .searchCreateGroup: "Tạo nhóm",
        .searchForPerson: "Tìm kiếm người dùng",
        .searchMinTwoChars: "Nhập ít nhất 2 ký tự.",
        .searchNoPeopleFound: "Không tìm thấy người nào",
        .searchJumpToConversation: "Chuyển đến đoạn chat…",

        // Thread Info & Members
        .threadInfoProfileButton: "Sao chép liên kết",
        .threadInfoCopyMessengerLink: "Sao chép liên kết Messenger",
        .threadInfoMuteButton: "Tắt thông báo",
        .threadInfoUnmuteButton: "Bật thông báo",
        .threadInfoChatSection: "Thông tin về đoạn chat",
        .threadInfoCustomizeSection: "Tùy chỉnh đoạn chat",
        .threadInfoMediaSection: "File phương tiện và file",
        .threadInfoPrivacySection: "Quyền riêng tư và hỗ trợ",
        .threadInfoThemeApplied: "Chủ đề đoạn chat đang áp dụng",
        .threadInfoQuickEmojiLabel: "Biểu tượng cảm xúc nhanh",
        .threadInfoDefaultThemeLabel: "Sử dụng giao diện mặc định",
        .threadInfoNoSharedMedia: "Chưa có file phương tiện nào trong đoạn chat này.",
        .threadInfoRestoreEncrypted: "Khôi phục tin nhắn đã mã hóa",
        .threadInfoResyncChat: "Đồng bộ lại đoạn chat",
        .threadInfoMembersSection: "Thành viên",
        .threadInfoAddMemberPlaceholder: "Thêm thành viên…",
        .threadInfoRemoveMemberLabel: "Xóa khỏi nhóm",
        .threadInfoRemoveMemberConfirmTitle: "Xóa thành viên?",
        .threadInfoRemoveMemberConfirmMessage: "%1$@ sẽ bị xóa khỏi nhóm này.",
        .threadInfoAdminBadgeLabel: "Quản trị viên",
        .threadInfoSelfBadgeLabel: "Bạn",
        .threadInfoPromoteAdminLabel: "Đặt làm quản trị",
        .threadInfoDemoteAdminLabel: "Bỏ quản trị",
        .threadInfoNoMembersLabel: "Chưa có thành viên nào được đồng bộ.",
        .threadInfoManageSection: "Quản lý",
        .threadInfoRenameThreadLabel: "Đổi tên cuộc trò chuyện",
        .threadInfoArchiveThreadLabel: "Lưu trữ cuộc trò chuyện",
        .threadInfoAcceptRequestLabel: "Chấp nhận lời mời",
        .threadInfoZaloProfile: "Hồ sơ Zalo",
        .threadInfoSavedMessages: "Tin đã lưu trên máy",
        .threadInfoConversationCategory: "Phân loại hội thoại",
        .threadInfoChatWallpaper: "Hình nền hội thoại",
        .threadInfoBatchForward: "Chuyển tiếp nhiều tin",
        .threadInfoScheduledMessages: "Tin nhắn hẹn giờ",
        .threadInfoReminders: "Nhắc hẹn",
        .threadInfoLocalReminders: "Nhắc hẹn trên máy",
        .threadInfoChangeEmoji: "Thay đổi biểu tượng cảm xúc",
        .threadInfoEditNicknames: "Chỉnh sửa biệt danh",
        .threadInfoUnhideChat: "Hiện hội thoại",
        .threadInfoHideChatLocally: "Ẩn hội thoại trên máy",
        .threadInfoEditContactAlias: "Sửa tên gợi nhớ",
        .threadInfoEditNickname: "Sửa biệt danh",
        .threadInfoPartialMembers: "Chỉ hiển thị một phần danh sách.",
        .threadInfoZaloGroupTools: "Công cụ nhóm Zalo",

        // Settings & Appearance
        .settingsGeneralTitle: "Cài đặt chung",
        .settingsGeneralSubtitle: "Khởi động và hành vi ứng dụng",
        .settingsStartAtLoginLabel: "Khởi động cùng macOS",
        .settingsStartAtLoginHint: "Tự động mở ứng dụng khi bạn đăng nhập vào máy.",
        .settingsStartAtLoginRequiresApproval: "Cần cho phép trong Cài đặt hệ thống → Mục đăng nhập.",
        .settingsStartAtLoginUnavailable: "Chỉ khả dụng khi chạy từ gói ứng dụng (.app).",
        .settingsPlatformLabel: "Nền tảng",
        .settingsPlatformSubtitle: "Cài đặt kết nối và đồng bộ cho từng nền tảng",
        .settingsAppearanceTitle: "Giao diện",
        .settingsAppearanceSubtitle: "Chế độ màu, hiệu ứng kính và kiểu chữ",
        .settingsNotificationsTitle: "Thông báo",
        .settingsNotificationsSubtitle: "Bật tắt thông báo toàn ứng dụng và từng nền tảng",
        .settingsPerPlatformNotificationsSection: "Thông báo theo nền tảng",
        .settingsPerPlatformNotificationsHint: "Bật hoặc tắt thông báo macOS cho từng nền tảng riêng lẻ.",
        .settingsEngineTitle: "Hệ thống & Thông báo",
        .settingsEngineSubtitle: "Kết nối, đồng bộ và thông báo macOS",
        .settingsLanguageLabel: "Ngôn ngữ",
        .settingsColorSchemeLabel: "Chế độ màu",
        .settingsLiquidGlassLabel: "Hiệu ứng Liquid Glass",
        .settingsAccentMessengerBlue: "Xanh Messenger",
        .settingsAccentSystem: "Màu nhấn macOS",
        .settingsAccentIndigo: "Chàm",
        .settingsAccentEmerald: "Ngọc lục bảo",
        .settingsAccentRose: "Hồng",
        .settingsAccentGraphite: "Xám than",
        .settingsAccentCustom: "Tùy chỉnh (%@)",

        // Notifications
        .notificationsSection: "Thông báo hệ thống",
        .notificationsEnableLabel: "Bật thông báo macOS khi có tin nhắn mới",
        .notificationsHint: "Các đoạn chat đã tắt thông báo sẽ không hiện thông báo hệ thống.",
        .notificationsPermissionStatusLabel: "Quyền thông báo macOS",
        .notificationsPermissionGranted: "Đã được phép hiển thị banner và âm thanh.",
        .notificationsPermissionNotDetermined: "Chưa xin quyền thông báo trên máy này.",
        .notificationsPermissionDenied: "Đang bị tắt trong Cài đặt hệ thống macOS.",
        .notificationsRequestPermissionButton: "Cấp quyền",
        .notificationsOpenSystemSettingsButton: "Mở Cài đặt hệ thống",
        .notificationsSendTestButton: "Gửi thử",
        .notificationsTestSent: "Đã gửi thông báo thử.",
        .notificationsPromptTitle: "Bật thông báo hệ thống?",
        .notificationsPromptMessage: "Cho phép Messenger hiển thị thông báo trên macOS để bạn không bỏ lỡ tin nhắn và cuộc gọi mới từ Messenger, Zalo và Instagram.",
        .notificationsPromptLaterButton: "Để sau",
        .notificationsErrorRequiresBundle: "Chỉ hỗ trợ thông báo khi chạy từ gói .app.",
        .notificationsErrorPermissionDenied: "Chưa được cấp quyền thông báo trong Cài đặt hệ thống.",
        .notificationsTestBody: "Thông báo hệ thống đang hoạt động bình thường.",
        .notificationsIncomingCallTitle: "Cuộc gọi %@ đến",
        .notificationsIncomingCallBody: "Mở cửa sổ cuộc gọi để trả lời.",
        .notificationsSentAttachment: "Đã gửi một tệp đính kèm",
        .notificationsToGroup: "Đến %@",
        .notificationsNewZaloMessage: "Tin nhắn Zalo mới",
        .notificationsNewInstagramMessage: "Tin nhắn Instagram mới",
        .notificationsZaloReminderTitle: "Nhắc hẹn Zalo",

        // Custom Fonts
        .fontsSectionTitle: "Font chữ",
        .fontsDefaultName: "Google Sans (Mặc định)",
        .fontsImportButton: "Tải font lên…",
        .fontsImportSubtitle: "Hỗ trợ .ttf, .otf, .ttc. Ký tự tiếng Việt bị thiếu sẽ tự động fallback về Google Sans.",
        .fontsVietnameseSupportedBadge: "Việt hóa đầy đủ",
        .fontsVietnameseFallbackBadge: "Fallback Google Sans",
        .fontsPreviewLabel: "Xem trước",
        .fontsPreviewSample: "Tiếng Việt có dấu: Ăn cơm chưa bạn ơi? Đẹp quá!",
        .fontsRemoveHelp: "Xóa font này",

        // Reactions Modal
        .reactionsTitle: "Cảm xúc về tin nhắn",
        .reactionsAllTab: "Tất cả",
        .reactionsClickToRemove: "Nhấn để gỡ",

        // WhatsApp
        .waLinkTitle: "Liên kết WhatsApp",
        .waLinkSubtitle: "Kết nối thiết bị phụ bằng mã QR hoặc mã 8 ký tự qua số điện thoại",
        .waModeQR: "Mã QR",
        .waModePhone: "Số điện thoại",
        .waQRLoadFailed: "Không thể tải mã QR",
        .waGeneratingQR: "Đang tạo mã QR…",
        .waQRExpiresPrefix: "Tự động làm mới • hết hạn",
        .waQRInstructions: "Mở WhatsApp trên điện thoại → Cài đặt → Thiết bị đã liên kết → Liên kết thiết bị",
        .waRefreshQR: "Làm mới QR",
        .waPhoneLabel: "Số điện thoại (định dạng quốc tế)",
        .waPushNotificationToggle: "Hiển thị thông báo đẩy trên điện thoại",
        .waPairCodeInstructions: "Nhập mã 8 ký tự này trên điện thoại của bạn",
        .waCopied: "Đã sao chép",
        .waCopyCode: "Sao chép mã",
        .waPairPhoneHelp: "WhatsApp → Thiết bị đã liên kết → Liên kết thiết bị → Liên kết bằng số điện thoại",
        .waRequestingCode: "Đang lấy mã…",
        .waGetPairingCode: "Lấy mã liên kết",
        .waRequestNewCode: "Lấy mã mới",
        .waSyncConnecting: "Đang kết nối điện thoại…",
        .waSyncBootstrap: "Đang đồng bộ đoạn chat & danh bạ…",
        .waSyncRecent: "Đang đồng bộ tin nhắn gần đây…",
        .waSyncFull: "Đang đồng bộ toàn bộ lịch sử…",
        .waSyncComplete: "Đồng bộ hoàn tất",
        .waSyncing: "Đang đồng bộ…",
        .waSyncChatsCount: "%d đoạn chat",
        .waSyncMessagesCount: "%d tin nhắn",
        .waLoadOlder: "Tải cũ hơn",
        .waFilterAll: "Tất cả",
        .waFilterUnread: "Chưa đọc",
        .waFilterCommunities: "Cộng đồng",
        .waFilterNewsletters: "Kênh",
        .waFilterBroadcasts: "Phát sóng",
        .waFilterStatus: "Trạng thái",
        .waFilterStarred: "Gắn sao",
        .waNoCommunities: "Chưa có cộng đồng",
        .waNoCommunitiesDesc: "Các cộng đồng bạn tham gia sẽ hiện ở đây kèm nhóm thông báo và nhóm con.",
        .waCommunityMeta: "%d thành viên • %d nhóm",
        .waAnnouncements: "Thông báo",
        .waNoNewsletters: "Chưa có kênh",
        .waNoNewslettersDesc: "Các kênh WhatsApp bạn theo dõi sẽ hiển thị tại đây.",
        .waFollowersCount: "%d người theo dõi",
        .waFollowing: "Đang theo dõi",
        .waFollow: "Theo dõi",
        .waNoRecentUpdates: "Chưa có cập nhật gần đây.",
        .waViewsCount: "%d lượt xem",
        .waPostStatusTitle: "Đăng cập nhật trạng thái",
        .waStatusPlaceholder: "Chia sẻ trạng thái văn bản…",
        .waPost: "Đăng",
        .waMediaStatus: "Trạng thái đa phương tiện",
        .waMediaStatusUpdate: "Cập nhật trạng thái đa phương tiện",
        .waBroadcastNotice: "Danh sách phát sóng chỉ hỗ trợ nhận ở chế độ thiết bị phụ.",
        .waNoBroadcasts: "Chưa có danh sách phát sóng",
        .waNoBroadcastsDesc: "Tin nhắn phát sóng gửi đến sẽ hiện tại đây.",
        .waRecipientsCount: "%d người nhận",
        .waSearchStarredPlaceholder: "Tìm tin nhắn gắn sao…",
        .waNoStarred: "Chưa có tin nhắn gắn sao",
        .waNoStarredDesc: "Gắn sao tin nhắn quan trọng để tìm lại nhanh hơn.",
        .waJump: "Đi tới",
        .waUnstar: "Bỏ sao",
        .waViewOnceVideo: "Video xem một lần",
        .waViewOnceVoice: "Tin thoại xem một lần",
        .waViewOncePhoto: "Ảnh xem một lần",
        .waViewOnceUnavailable: "Không khả dụng trên thiết bị phụ — hãy mở trên điện thoại chính.",
        .waOpened: "Đã mở",
        .waReveal: "Xem",
        .waKeptBadge: "Đã giữ",
        .waCopyPhone: "Sao chép số điện thoại",
        .waChat: "Nhắn tin",
        .waLiveLocation: "Vị trí trực tiếp",
        .waLocation: "Vị trí",
        .waOpenInMaps: "Mở trong Bản đồ",
        .waCreatePoll: "Tạo bình chọn",
        .waPollQuestion: "Câu hỏi",
        .waPollOption: "Lựa chọn %d",
        .waAddOption: "Thêm lựa chọn",
        .waAllowMultiple: "Cho phép chọn nhiều đáp án",
        .waSendPoll: "Gửi bình chọn",
        .waDisappearingMessages: "Tin nhắn tự hủy",
        .waTimerOff: "Tắt",
        .waTimer24h: "24 giờ",
        .waTimer7d: "7 ngày",
        .waTimer90d: "90 ngày",
        .waGroupSafetyTitle: "An toàn & quản trị nhóm",
        .waGroupTopic: "Chủ đề nhóm",
        .waUpdateTopicPlaceholder: "Cập nhật chủ đề…",
        .waAnnounceOnly: "Chỉ quản trị viên được gửi tin",
        .waLockedInfo: "Chỉ quản trị viên được sửa thông tin",
        .waJoinApproval: "Cần quản trị viên duyệt tham gia",
        .waWhoCanAddMembers: "Ai được thêm thành viên",
        .waAllMembers: "Tất cả thành viên",
        .waAdminsOnly: "Chỉ quản trị viên",
        .waApplySafety: "Áp dụng cài đặt an toàn",
        .waInviteLink: "Liên kết mời",
        .waLoadLink: "Tải liên kết",
        .waRevokeReset: "Thu hồi & đặt lại",
        .waJoinViaCodePlaceholder: "Tham gia bằng liên kết hoặc mã mời…",
        .waJoin: "Tham gia",
        .waPendingJoinRequests: "Yêu cầu tham gia chờ duyệt (%d)",
        .waApprove: "Duyệt",
        .waReject: "Từ chối",
        .waSettingsAccountSubtitleDefault: "Đã liên kết",
        .waSettingsActive: "Đang hoạt động",
        .waSettingsChatsCount: "%d đoạn chat",
        .waSettingsHistorySync: "Đồng bộ lịch sử đa thiết bị",
        .waSettingsRefresh: "Làm mới",
        .waSettingsDefaultTimer: "Thời gian tự hủy mặc định",
        .waSettingsDefaultTimerSubtitle: "Tự động áp dụng cho cuộc trò chuyện mới",
        .waSettingsLabels: "Nhãn",
        .waSettingsLabelsCount: "%d nhãn đã đồng bộ",
        .waSettingsLinkedSession: "Phiên liên kết",
        .waSettingsUnlink: "Hủy liên kết WhatsApp",
        .waSettingsUnlinkTitle: "Hủy liên kết WhatsApp?",
        .waSettingsUnlinkMessage: "Bạn sẽ cần quét mã QR hoặc nhập mã liên kết lại để xem tin nhắn WhatsApp.",
        .waSettingsLinkedDevices: "Thiết bị đã liên kết (%d)",
        .waSettingsNoDevices: "Chưa tải danh sách thiết bị",
        .waSettingsNoDevicesSubtitle: "Các thiết bị phụ liên kết với tài khoản này",
        .waSettingsDeviceTitle: "Thiết bị #%d",
        .waCheckNumberTitle: "Kiểm tra số điện thoại",
        .waCheck: "Kiểm tra",
        .waNotOnWhatsApp: "Chưa dùng WhatsApp",
        .waPrivacyTitle: "Quyền riêng tư",
        .waPrivacyLastSeen: "Lần truy cập cuối",
        .waPrivacyOnline: "Trạng thái trực tuyến",
        .waPrivacyProfile: "Ảnh đại diện",
        .waPrivacyStatus: "Cập nhật trạng thái",
        .waPrivacyReadReceipts: "Xác nhận đã đọc",
        .waPrivacyGroupAdd: "Ai có thể thêm vào nhóm",
        .waPrivacyCallAdd: "Ai có thể gọi cho tôi",
        .waPrivacyMessages: "Tin nhắn",
        .waPrivacyDefense: "Chống spam",
        .waPrivacyStickers: "Gợi ý nhãn dán",
        .waPrivacyEveryone: "Mọi người",
        .waPrivacyContacts: "Danh bạ",
        .waPrivacyContactsExcept: "Danh bạ trừ…",
        .waPrivacyNobody: "Không ai",
        .waPrivacyMatchLastSeen: "Giống lần truy cập cuối",
        .waPrivacyOn: "Bật",
        .waPrivacyOff: "Tắt",
        .waPrivacyKnownContacts: "Liên hệ quen biết",
        .waPrivacyStandard: "Tiêu chuẩn",
        .waBlocklistTitle: "Danh sách chặn (%d)",
        .waBlocklistPlaceholder: "JID hoặc số điện thoại cần chặn…",
        .waBlock: "Chặn",
        .waUnblock: "Bỏ chặn",
    ]

    // MARK: - English (en)
    public static let en: [L10nKey: String] = [
        // Language Picker
        .languageSystem: "System",
        .languageVietnamese: "Tiếng Việt",
        .languageEnglish: "English",

        // Navigation & Folders
        .folderChats: "Chats",
        .folderContacts: "Contacts",
        .folderHidden: "Hidden",
        .folderMarketplace: "Marketplace",
        .folderRequests: "Requests",
        .folderArchive: "Archive",

        // Common
        .commonClose: "Close",
        .commonCancel: "Cancel",
        .commonRetry: "Retry",
        .commonDelete: "Delete",
        .commonSearch: "Search",
        .commonSettings: "Settings",
        .commonSignOut: "Sign out",
        .commonAccount: "Account",
        .commonMessengerAccount: "Messenger account",
        .commonSave: "Save",
        .commonMore: "More",
        .commonDismiss: "Dismiss",
        .commonSync: "Sync",
        .commonQuit: "Quit",
        .commonRetryLoadingImage: "Retry loading image",
        .commonAllInbox: "All inbox",
        .commonConfirm: "Confirm",
        .commonRemove: "Remove",
        .commonActionFailed: "Action failed",
        .commonConfirmContinue: "Are you sure you want to continue?",
        .commonYou: "You",
        .commonOk: "OK",
        .commonCopy: "Copy",
        .commonBack: "Back",

        // App Menu & Menu Bar
        .menuAboutMessenger: "About Messenger",
        .menuCheckForUpdates: "Check for Updates…",
        .menuCalls: "Calls",
        .menuCallSession: "%@ call session…",
        .menuNoConnectedCallAccounts: "No connected call accounts",
        .menuQuickSwitcher: "Quick Switcher…",
        .menuSearchConversations: "Search Conversations",
        .menuSyncMessages: "Sync Messages",
        .menuConversationIndex: "Conversation %d",
        .menuBarUnreadCount: "%d unread",
        .menuBarNoRecentConversations: "No recent conversations",
        .menuBarSignInToView: "Sign in to view messages",
        .menuBarOpenMessenger: "Open Messenger",

        // Auth & Login Approval
        .authLoginApprovalTitle: "Waiting for sign-in approval",
        .authLoginApprovalContinue: "I approved, continue",
        .authLoginApprovalWaiting: "Automatically checking for approval on your other device…",
        .authLoginTryAnotherWay: "Try another way",
        .authLoginStepUnsupported: "This verification step requires a web sign-in session that the native app does not support yet. Cancel this step and retry after completing the verification in the official Messenger app.",
        .authRetryConnection: "Retry connection",
        .authZaloReloginToOpen: "Sign in to this Zalo account again to open the conversation.",
        .authWelcomeTitle: "Welcome to %@",
        .authCookieStepOpen: "Open %@ in your browser and sign in.",
        .authCookieStepDevTools: "In developer tools, open Application → Cookies. Copy each cookie value into the fields below.",
        .authCookieImportButton: "Import cookies from browser",
        .authCookieImportReading: "Reading browser cookies…",
        .authCookieImportWaiting: "Waiting for browser login…",
        .authCookieImportFailed: "Could not import cookies from browser.",
        .authCookieImportPermissionDenied: "macOS blocked access to browser cookies. Grant Full Disk Access to Messenger in System Settings, then try again.",
        .authCookieImportKeychainDenied: "Keychain Safe Storage access was denied or timed out. Click Allow on the macOS prompt and try again.",
        .authCookieImportOpenSettings: "Open System Settings",
        .authFdaPromptTitle: "Grant Full Disk Access",
        .authFdaPromptMessage: "Messenger needs Full Disk Access to import signed-in session cookies from your default browser (Edge, Chrome, Brave, or Safari) for Messenger and Instagram.",
        .authFdaPromptLater: "Later",
        .authFdaPromptOpenSettings: "Open System Settings",
        .authRequired: "Required",
        .authOptional: "Optional",
        .authSigningIn: "Signing in…",
        .authSignIn: "Sign in",
        .authCookieEmpty: "Enter your %@ cookies to continue.",
        .authCookieNoClipboard: "There’s no text on the clipboard.",
        .authCookieIncomplete: "Missing or invalid cookies. Please check the fields.",
        .authCookieWrongPlatform: "Paste cookies for %@ only.",
        .authCookieReady: "Cookies received. Ready to sign in.",
        .authCookieSubmitting: "Verifying your %@ session…",
        .authCookieRejected: "Couldn’t verify this session. Enter fresh cookies.",
        .authCookieRetry: "Couldn’t sign in. Check your connection and try again.",
        .authCookieBackendUnavailable: "Couldn’t start the local Messenger service. Restart the app and try again.",
        .authConnectingToMessenger: "Connecting to Messenger",
        .authPreparingEncryptedChats: "Preparing your encrypted conversations…",
        .authConnectingToInstagram: "Connecting to Instagram…",
        .authSignInInstagram: "Sign in to Instagram",
        .authConnectSession: "Connect session",
        .authFinishInstagramSignIn: "Finish signing in on Instagram, then connect the session.",
        .authUnlockChatsTitle: "Unlock chats",
        .authUnlockChatsBody: "Enter your 6-digit PIN to sync and unlock your end-to-end encrypted chat history.",
        .authVerifyingPin: "Verifying PIN…",
        .authPinAutoVerifyHint: "PIN will be verified once all 6 digits are entered",
        .authUseRecoveryCode: "Use recovery code",
        .authSkipForNow: "Skip for now",
        .authRestoreMethodPin: "6-Digit PIN",
        .authRestoreMethodRecovery: "40-Char Code",
        .authNoSecureHistoryBackup: "This Messenger account has no secure history backup.",

        // Composer & Media Errors
        .errorsCannotSendImagesNow: "Cannot send images right now.",
        .errorsCheckUnconfirmedImage: "Check the conversation before retrying an unconfirmed image.",
        .errorsImageSendFailed: "Image send failed.",
        .errorsImageSendFailedRetry: "Image send failed. You can retry.",
        .errorsNoMessagesToMarkRead: "No messages are available to mark as read.",
        .errorsImageExceedsLimit: "An image exceeds the 50 MB limit.",

        // Sidebar & Search
        .inboxNewChat: "New chat",
        .inboxSearchMessenger: "Search Messenger",
        .inboxFilterAll: "All",
        .inboxFilterUnread: "Unread",
        .inboxFilterUnreadCount: "Unread (%d)",
        .inboxNoConversations: "No Conversations",
        .inboxConnecting: "Connecting…",
        .inboxTryAnotherFilter: "Try another search or filter.",
        .inboxWaitingSession: "Waiting for Messenger session.",
        .inboxRemoteResultsHeader: "MESSENGER RESULTS",
        .inboxTapToOpen: "Tap to open",
        .inboxE2eeBadge: "End-to-end encrypted",
        .inboxMutedBadge: "Muted",
        .inboxLoadMoreConversations: "Load more conversations",
        .inboxLoadMore: "Load more",
        .inboxHideChatList: "Hide chat list",
        .inboxDragResizeSidebar: "Drag to resize chat list",
        .inboxResizeSidebar: "Resize chat list",
        .inboxSelectedCount: "Selected %d",
        .inboxPin: "Pin",
        .inboxUnpin: "Unpin",
        .inboxPinChat: "Pin chat",
        .inboxUnpinChat: "Unpin chat",
        .inboxPinned: "Pinned",
        .inboxQuickSwitcherHelp: "Quick Switcher (⌘K)",
        .inboxDeleteConversationTitle: "Delete conversation?",
        .inboxDeleteInstagramGroupNote: "Deleting an Instagram group also leaves the group.",
        .inboxBlockConversationTitle: "Block conversation?",
        .inboxMarkAsRead: "Mark as read",
        .inboxViewProfile: "View profile",
        .inboxSelectChats: "Select chats",
        .inboxCopyLink: "Copy link",
        .inboxBlock: "Block",
        .inboxUnblock: "Unblock",
        .inboxDeleteChat: "Delete chat",
        .inboxChatActions: "Chat actions",
        .inboxChooseFolder: "Choose folder",
        .inboxSyncOnline: "Synchronize messages",
        .inboxSyncSyncing: "Synchronizing",
        .inboxSyncReconnecting: "Reconnecting",
        .inboxSyncFailed: "Unable to synchronize — Click to retry",
        .inboxSyncOffline: "Network offline — Click to retry",
        .inboxSyncExpired: "Session expired — Click to sign in again",
        .inboxAddPlatform: "Add platform",
        .inboxUnableToSignOut: "Unable to sign out",
        .inboxSignOutZaloTitle: "Sign out of Zalo account?",
        .inboxSignOutZaloMessage: "Signing out of %@ will permanently delete all locally stored messages, media, and data for this account. You will need to re-import data when signing back in.",
        .inboxUpdateAvailable: "Update Messenger %@",
        .inboxAccountMenu: "Account menu",
        .inboxAddAccount: "Add account…",
        .inboxManageCategories: "Manage categories",
        .inboxCategory: "Category",

        // Chat & Composer
        .chatNoThreadSelected: "No conversation selected",
        .chatTypingIndicator: "Typing…",
        .chatThreadInfoHelp: "Conversation information",
        .chatDropFileToSend: "Drop file to send",
        .chatRetryLoadOlder: "Retry loading older messages",
        .chatNoOlderMessages: "No older messages",
        .chatCachedHistoryOffline: "Not connected · showing cached messages",
        .chatBeginningOfHistory: "Beginning of conversation history",
        .chatMessagePlaceholder: "Message",
        .chatAttachFile: "Attach file",
        .chatSendPhoto: "Send photo",
        .chatSendSticker: "Send sticker",
        .chatSendGif: "Send GIF",
        .chatStickersPickerTitle: "Stickers",
        .chatGifsPickerTitle: "GIFs",
        .chatNoStickersYet: "Stickers you receive or send in your conversations will appear here.",
        .chatNoGifsYet: "Animated GIFs from your conversations will appear here.",
        .chatInsertEmoji: "Insert emoji",
        .chatSendQuickReaction: "Send quick reaction",
        .chatSendShortcut: "Send (Return)",
        .chatAttachmentLabel: "Attachment",
        .chatUncertainSendWarning: "A previous send has an unknown result. Check this conversation before sending again.",
        .chatConfirmSendDelivered: "Confirm it was delivered",
        .chatUncertainSendBadge: "Send status needs checking",
        .chatReplyingTo: "Replying to %@",
        .chatYourself: "yourself",
        .chatMessageWord: "message",
        .chatCopyText: "Copy Text",
        .chatReply: "Reply",
        .chatReact: "React",
        .chatEditMessage: "Edit",
        .chatForwardMessage: "Forward",
        .chatPinnedMessage: "Pinned message",
        .chatForwardTo: "Forward to",
        .chatSearchConversations: "Search conversations",
        .chatUnsendConfirmTitle: "Unsend message?",
        .chatUnsendConfirmBody: "This removes the message for everyone in the conversation.",
        .chatForwardUncertain: "Delivery is uncertain. Check the conversation before sending again.",
        .chatForwardSent: "Sent",
        .chatForwardFailed: "Failed",
        .chatForwardUnknown: "Uncertain",
        .chatNoMatchingConversations: "No matching conversations",
        .chatForwardSearchFailed: "Could not load conversations. Try again.",
        .chatCreatePoll: "Create poll",
        .chatPollQuestionPlaceholder: "Poll question",
        .chatPollOptionPlaceholder: "Option",
        .chatAddPollOption: "Add option",
        .chatSendPoll: "Send poll",
        .chatPollOptionCountHint: "At least 2 options required",
        .chatStickerPacksTitle: "Sticker packs",
        .chatRecentStickersTitle: "Recent stickers",
        .chatStickerSearchPlaceholder: "Search stickers",
        .chatStickerSearchHint: "Enter at least 2 characters",
        .chatStickerSearchPartial: "Some packs could not be loaded",
        .chatGifSearchPlaceholder: "Search recent GIFs",
        .chatGifSearchTitle: "Search GIFs",
        .chatRecentGifsTitle: "Recent",
        .chatEditingBanner: "Editing message",
        .chatUnsentDraftLabel: "Draft",
        .chatUnsend: "Unsend",
        .chatEditedLabel: "Edited",
        .chatSendingStatus: "Sending",
        .chatSentStatus: "Sent",
        .chatDeliveredStatus: "Delivered",
        .chatSeenBy: "Seen by %@",
        .chatFailedStatus: "Failed to send",
        .chatScrollToLatest: "Latest messages",
        .chatLoadingMessages: "Loading messages...",
        .chatSyncingEncryptedMessages: "Syncing encrypted messages...",
        .chatReloadingConversation: "Reloading conversation...",
        .chatMessagesNotLoadedYet: "Messages haven't loaded yet",
        .chatReloadChat: "Reload Chat",
        .chatRestoreEncryptedMessages: "Restore Encrypted Messages",
        .chatEncryptedRestorePromptTitle: "Encrypted history restore required",
        .chatEncryptedRestorePromptBody: "Enter your PIN or 40-character recovery code to decrypt messages in this conversation.",
        .chatEmojiTitle: "Emoji",
        .chatContactAlias: "Contact alias",
        .chatNicknames: "Nicknames",
        .chatZaloAliasScope: "Applies to this contact across your Zalo account.",
        .chatEnterNickname: "Enter nickname",
        .chatNicknamesUnsupported: "Messenger does not support nicknames for this conversation.",
        .chatNicknameMaxLength: "Nickname must be at most 100 characters.",
        .chatSearchInConversation: "Search in conversation",
        .chatSearchResultsCount: "%d results",
        .chatNoMessagesFound: "No messages found",
        .chatSearchedSyncedMessages: "Searched synced messages",
        .chatSendingAccount: "Sending account",
        .chatMentionEveryoneTitle: "everyone",
        .chatMentionEveryoneSubtitle: "Mention everyone in this chat",
        .chatCheckedNotSent: "Checked, not sent",
        .chatCancelReplyHelp: "Cancel Reply (Esc)",
        .chatCancelEditHelp: "Cancel Edit (Esc)",
        .chatQuickMessages: "Quick messages",
        .chatSendZaloCard: "Send Zalo contact card",
        .chatStatusDeliveredShort: "Sent",
        .chatStatusNotSentShort: "Not sent",
        .chatRemoveImage: "Remove image",
        .chatSendUnconfirmed: "Send unconfirmed",
        .chatGoToOriginalMessage: "Go to original message",
        .chatMediaPhoto: "Photo",
        .inboxMediaPhoto: "Photo",
        .chatMediaSticker: "Sticker",
        .chatMediaVideo: "Video",
        .chatMediaAudio: "Audio",
        .chatMediaFile: "File",
        .chatMediaUnsent: "Message unsent",
        .chatMessageUnsentByYou: "You unsent a message",
        .chatMessageUnsentBySender: "%@ unsent a message",
        .chatQuoteUnavailable: "Quote unavailable",
        .chatOriginalMessageUnavailable: "Original message unavailable",
        .chatMessageUnavailable: "Message unavailable",
        .chatPhotoUnavailable: "Photo unavailable",
        .chatPhotoIndexOf: "Photo %d of %d",

        // Calls
        .callsHideWindow: "Hide call window",
        .callsDecline: "Decline",
        .callsAnswer: "Answer",
        .callsCallAgain: "Call again",
        .callsShowPage: "Show page",
        .callsReconnect: "Reconnect",

        // Search & Quick Switcher
        .searchPeople: "Search people",
        .searchClear: "Clear search",
        .searchCreateGroup: "Create group",
        .searchForPerson: "Search for a person",
        .searchMinTwoChars: "Enter at least two characters.",
        .searchNoPeopleFound: "No people found",
        .searchJumpToConversation: "Jump to conversation…",

        // Thread Info & Members
        .threadInfoProfileButton: "Copy profile link",
        .threadInfoCopyMessengerLink: "Copy Messenger link",
        .threadInfoMuteButton: "Mute",
        .threadInfoUnmuteButton: "Unmute",
        .threadInfoChatSection: "Chat info",
        .threadInfoCustomizeSection: "Customize chat",
        .threadInfoMediaSection: "Media & files",
        .threadInfoPrivacySection: "Privacy & support",
        .threadInfoThemeApplied: "Chat theme applied",
        .threadInfoQuickEmojiLabel: "Quick reaction emoji",
        .threadInfoDefaultThemeLabel: "Using default appearance",
        .threadInfoNoSharedMedia: "No shared media in this conversation yet.",
        .threadInfoRestoreEncrypted: "Restore encrypted messages",
        .threadInfoResyncChat: "Resync conversation",
        .threadInfoMembersSection: "Members",
        .threadInfoAddMemberPlaceholder: "Add member…",
        .threadInfoRemoveMemberLabel: "Remove from group",
        .threadInfoRemoveMemberConfirmTitle: "Remove member?",
        .threadInfoRemoveMemberConfirmMessage: "%1$@ will be removed from this group.",
        .threadInfoAdminBadgeLabel: "Admin",
        .threadInfoSelfBadgeLabel: "You",
        .threadInfoPromoteAdminLabel: "Make admin",
        .threadInfoDemoteAdminLabel: "Remove admin",
        .threadInfoNoMembersLabel: "No members synced yet.",
        .threadInfoManageSection: "Manage",
        .threadInfoRenameThreadLabel: "Rename conversation",
        .threadInfoArchiveThreadLabel: "Archive conversation",
        .threadInfoAcceptRequestLabel: "Accept request",
        .threadInfoZaloProfile: "Zalo Profile",
        .threadInfoSavedMessages: "Saved messages",
        .threadInfoConversationCategory: "Conversation category",
        .threadInfoChatWallpaper: "Chat wallpaper",
        .threadInfoBatchForward: "Batch forward",
        .threadInfoScheduledMessages: "Scheduled messages",
        .threadInfoReminders: "Reminders",
        .threadInfoLocalReminders: "Local reminders",
        .threadInfoChangeEmoji: "Change emoji",
        .threadInfoEditNicknames: "Edit nicknames",
        .threadInfoUnhideChat: "Unhide chat",
        .threadInfoHideChatLocally: "Hide chat locally",
        .threadInfoEditContactAlias: "Edit contact alias",
        .threadInfoEditNickname: "Edit nickname",
        .threadInfoPartialMembers: "Only some members are available.",
        .threadInfoZaloGroupTools: "Zalo group tools",

        // Settings & Appearance
        .settingsGeneralTitle: "General",
        .settingsGeneralSubtitle: "Startup and app behavior",
        .settingsStartAtLoginLabel: "Start at login",
        .settingsStartAtLoginHint: "Automatically launch this app when you log in.",
        .settingsStartAtLoginRequiresApproval: "Allow in System Settings → Login Items.",
        .settingsStartAtLoginUnavailable: "Available when running from the packaged app (.app).",
        .settingsPlatformLabel: "Platform",
        .settingsPlatformSubtitle: "Connection and sync settings for each platform",
        .settingsAppearanceTitle: "Appearance",
        .settingsAppearanceSubtitle: "Color scheme, glass and chat styling",
        .settingsNotificationsTitle: "Notification",
        .settingsNotificationsSubtitle: "Manage app-wide and per-platform notifications",
        .settingsPerPlatformNotificationsSection: "Per-Platform Notifications",
        .settingsPerPlatformNotificationsHint: "Enable or disable macOS notifications for each platform.",
        .settingsEngineTitle: "Engine & Notifications",
        .settingsEngineSubtitle: "Connection, sync and macOS notifications",
        .settingsLanguageLabel: "Language",
        .settingsColorSchemeLabel: "Color Scheme",
        .settingsLiquidGlassLabel: "Liquid Glass",
        .settingsAccentMessengerBlue: "Messenger Blue",
        .settingsAccentSystem: "macOS Accent",
        .settingsAccentIndigo: "Indigo",
        .settingsAccentEmerald: "Emerald",
        .settingsAccentRose: "Rose",
        .settingsAccentGraphite: "Graphite",
        .settingsAccentCustom: "Custom (%@)",

        // Notifications
        .notificationsSection: "System Notifications",
        .notificationsEnableLabel: "Show macOS notifications for new messages",
        .notificationsHint: "Muted conversations will not trigger system notifications.",
        .notificationsPermissionStatusLabel: "macOS Notification Permission",
        .notificationsPermissionGranted: "Authorized to show banners and play sounds.",
        .notificationsPermissionNotDetermined: "Notification permission has not been requested yet.",
        .notificationsPermissionDenied: "Notifications are turned off in macOS System Settings.",
        .notificationsRequestPermissionButton: "Allow",
        .notificationsOpenSystemSettingsButton: "Open System Settings",
        .notificationsSendTestButton: "Send Test",
        .notificationsTestSent: "Test notification sent.",
        .notificationsPromptTitle: "Enable System Notifications?",
        .notificationsPromptMessage: "Allow Messenger to send macOS notifications so you never miss new messages and calls from Messenger, Zalo, and Instagram.",
        .notificationsPromptLaterButton: "Not Now",
        .notificationsErrorRequiresBundle: "Notifications are only supported when running from the .app bundle.",
        .notificationsErrorPermissionDenied: "Notification permission has not been granted in System Settings.",
        .notificationsTestBody: "System notifications are working normally.",
        .notificationsIncomingCallTitle: "Incoming %@ call",
        .notificationsIncomingCallBody: "Open the call window to answer.",
        .notificationsSentAttachment: "Sent an attachment",
        .notificationsToGroup: "To %@",
        .notificationsNewZaloMessage: "New Zalo message",
        .notificationsNewInstagramMessage: "New Instagram message",
        .notificationsZaloReminderTitle: "Zalo Reminder",

        // Custom Fonts
        .fontsSectionTitle: "Font",
        .fontsDefaultName: "Google Sans (Default)",
        .fontsImportButton: "Import Font…",
        .fontsImportSubtitle: "Supports .ttf, .otf, .ttc. Missing Vietnamese glyphs automatically fall back to Google Sans.",
        .fontsVietnameseSupportedBadge: "Vietnamese ready",
        .fontsVietnameseFallbackBadge: "Fallback: Google Sans",
        .fontsPreviewLabel: "Preview",
        .fontsPreviewSample: "Vietnamese fallback: Tiếng Việt có dấu đầy đủ — Ăn cơm chưa?",
        .fontsRemoveHelp: "Remove font",

        // Reactions Modal
        .reactionsTitle: "Message reactions",
        .reactionsAllTab: "All",
        .reactionsClickToRemove: "Click to remove",

        // WhatsApp
        .waLinkTitle: "Link WhatsApp",
        .waLinkSubtitle: "Connect as a companion device with QR code or an 8-digit phone number code",
        .waModeQR: "QR Code",
        .waModePhone: "Phone number",
        .waQRLoadFailed: "Unable to load QR code",
        .waGeneratingQR: "Generating QR code…",
        .waQRExpiresPrefix: "Code refreshes automatically • expires",
        .waQRInstructions: "Open WhatsApp on your phone → Settings → Linked Devices → Link a Device",
        .waRefreshQR: "Refresh QR",
        .waPhoneLabel: "Phone number (international format)",
        .waPushNotificationToggle: "Show push notification on phone",
        .waPairCodeInstructions: "Enter this 8-digit code on your phone",
        .waCopied: "Copied",
        .waCopyCode: "Copy Code",
        .waPairPhoneHelp: "WhatsApp → Linked Devices → Link a Device → Link with phone number instead",
        .waRequestingCode: "Requesting Code…",
        .waGetPairingCode: "Get Pairing Code",
        .waRequestNewCode: "Request New Code",
        .waSyncConnecting: "Connecting to phone…",
        .waSyncBootstrap: "Syncing chats & contacts…",
        .waSyncRecent: "Syncing recent messages…",
        .waSyncFull: "Syncing full history…",
        .waSyncComplete: "Sync complete",
        .waSyncing: "Syncing…",
        .waSyncChatsCount: "%d chats",
        .waSyncMessagesCount: "%d messages",
        .waLoadOlder: "Load Older",
        .waFilterAll: "All",
        .waFilterUnread: "Unread",
        .waFilterCommunities: "Communities",
        .waFilterNewsletters: "Channels",
        .waFilterBroadcasts: "Broadcasts",
        .waFilterStatus: "Status",
        .waFilterStarred: "Starred",
        .waNoCommunities: "No Communities",
        .waNoCommunitiesDesc: "Communities you join appear here with announcement and linked subgroups.",
        .waCommunityMeta: "%d members • %d groups",
        .waAnnouncements: "Announcements",
        .waNoNewsletters: "No Channels",
        .waNoNewslettersDesc: "Followed WhatsApp channels and updates appear here.",
        .waFollowersCount: "%d followers",
        .waFollowing: "Following",
        .waFollow: "Follow",
        .waNoRecentUpdates: "No recent updates.",
        .waViewsCount: "%d views",
        .waPostStatusTitle: "Post Status Update",
        .waStatusPlaceholder: "Share a text status…",
        .waPost: "Post",
        .waMediaStatus: "Media status",
        .waMediaStatusUpdate: "Media status update",
        .waBroadcastNotice: "Broadcast lists are receive-only in companion mode.",
        .waNoBroadcasts: "No Broadcast Lists",
        .waNoBroadcastsDesc: "Incoming broadcast messages appear here.",
        .waRecipientsCount: "%d recipients",
        .waSearchStarredPlaceholder: "Search starred messages…",
        .waNoStarred: "No Starred Messages",
        .waNoStarredDesc: "Star important messages to quickly find them later.",
        .waJump: "Jump",
        .waUnstar: "Unstar",
        .waViewOnceVideo: "View once video",
        .waViewOnceVoice: "View once voice",
        .waViewOncePhoto: "View once photo",
        .waViewOnceUnavailable: "Unavailable on linked companion devices — open on your primary phone.",
        .waOpened: "Opened",
        .waReveal: "Reveal",
        .waKeptBadge: "Kept",
        .waCopyPhone: "Copy phone number",
        .waChat: "Chat",
        .waLiveLocation: "Live Location",
        .waLocation: "Location",
        .waOpenInMaps: "Open in Maps",
        .waCreatePoll: "Create Poll",
        .waPollQuestion: "Question",
        .waPollOption: "Option %d",
        .waAddOption: "Add Option",
        .waAllowMultiple: "Allow multiple answers",
        .waSendPoll: "Send Poll",
        .waDisappearingMessages: "Disappearing messages",
        .waTimerOff: "Off",
        .waTimer24h: "24 hours",
        .waTimer7d: "7 days",
        .waTimer90d: "90 days",
        .waGroupSafetyTitle: "Group Safety & Admin",
        .waGroupTopic: "Group Topic",
        .waUpdateTopicPlaceholder: "Update topic…",
        .waAnnounceOnly: "Only admins can send (announce-only)",
        .waLockedInfo: "Only admins can edit info (locked)",
        .waJoinApproval: "Require admin approval to join",
        .waWhoCanAddMembers: "Who can add members",
        .waAllMembers: "All members",
        .waAdminsOnly: "Admins only",
        .waApplySafety: "Apply Safety Controls",
        .waInviteLink: "Invite Link",
        .waLoadLink: "Load Link",
        .waRevokeReset: "Revoke & Reset",
        .waJoinViaCodePlaceholder: "Join via invite link or code…",
        .waJoin: "Join",
        .waPendingJoinRequests: "Pending Join Requests (%d)",
        .waApprove: "Approve",
        .waReject: "Reject",
        .waSettingsAccountSubtitleDefault: "Linked",
        .waSettingsActive: "Active",
        .waSettingsChatsCount: "%d chats",
        .waSettingsHistorySync: "Multi-Device History Sync",
        .waSettingsRefresh: "Refresh",
        .waSettingsDefaultTimer: "Default Disappearing Timer",
        .waSettingsDefaultTimerSubtitle: "Applied automatically to new chats",
        .waSettingsLabels: "Labels",
        .waSettingsLabelsCount: "%d synced labels",
        .waSettingsLinkedSession: "Linked Session",
        .waSettingsUnlink: "Unlink WhatsApp",
        .waSettingsUnlinkTitle: "Unlink WhatsApp?",
        .waSettingsUnlinkMessage: "You will need to scan a QR code or enter a pairing code again to view WhatsApp messages.",
        .waSettingsLinkedDevices: "Linked Devices (%d)",
        .waSettingsNoDevices: "No linked devices loaded",
        .waSettingsNoDevicesSubtitle: "Companion devices associated with this account",
        .waSettingsDeviceTitle: "Device #%d",
        .waCheckNumberTitle: "Check Number",
        .waCheck: "Check",
        .waNotOnWhatsApp: "Not on WhatsApp",
        .waPrivacyTitle: "Privacy",
        .waPrivacyLastSeen: "Last Seen",
        .waPrivacyOnline: "Online Status",
        .waPrivacyProfile: "Profile Photo",
        .waPrivacyStatus: "Status Updates",
        .waPrivacyReadReceipts: "Read Receipts",
        .waPrivacyGroupAdd: "Who Can Add to Groups",
        .waPrivacyCallAdd: "Who Can Call Me",
        .waPrivacyMessages: "Messages",
        .waPrivacyDefense: "Spam Defense",
        .waPrivacyStickers: "Sticker Suggestions",
        .waPrivacyEveryone: "Everyone",
        .waPrivacyContacts: "Contacts",
        .waPrivacyContactsExcept: "Contacts Except…",
        .waPrivacyNobody: "Nobody",
        .waPrivacyMatchLastSeen: "Same as Last Seen",
        .waPrivacyOn: "On",
        .waPrivacyOff: "Off",
        .waPrivacyKnownContacts: "Known Contacts",
        .waPrivacyStandard: "Standard",
        .waBlocklistTitle: "Blocklist (%d)",
        .waBlocklistPlaceholder: "JID or phone number to block…",
        .waBlock: "Block",
        .waUnblock: "Unblock",
    ]
}
