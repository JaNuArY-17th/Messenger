import SwiftUI

@MainActor
final class TelegramAdapter: MessagingProvider {
    let id = MessagingProviderID.telegram
    let store = TelegramStore()
    var session: any MessagingSession { store }
    var capabilities: MessagingCapabilities { .telegram }
    var inboxConversations: [Conversation] { store.threads }
    var accountID: MessagingAccountID? {
        store.account.map { MessagingAccountID(provider: id, value: $0) }
    }

    func conversationURL(for href: String) -> URL? {
        guard let url = URL(string: href), url.scheme == "https", url.host == "t.me" else { return nil }
        return url
    }

    func profileURL(for href: String) -> URL? { conversationURL(for: href) }

    func stop() { store.stop() }
    func start() async { await store.start() }

    func authenticationView() -> AnyView {
        AnyView(TelegramConnectView(store: store))
    }

    func settingsView(onRestore: @escaping @MainActor () -> Void) -> AnyView? {
        AnyView(TelegramEngineSettingsView(store: store))
    }

    func restoreView() -> AnyView { AnyView(EmptyView()) }

    @ViewBuilder
    func folderStripView() -> some View {
        if capabilities.contains(.chatFolders) {
            TelegramFolderStrip(store: store)
        }
    }

    @ViewBuilder
    func topicBarView() -> some View {
        if capabilities.contains(.forumTopics), store.activeTelegramThread?.isForum == true {
            TelegramForumTopicBar(store: store)
        }
    }

    @ViewBuilder
    func composerOptionsView() -> some View {
        if capabilities.contains(.silentMessages) || capabilities.contains(.spoilers) || capabilities.contains(.scheduledMessages) || capabilities.contains(.autoDeleteTimer) || capabilities.contains(.botCommands) {
            TelegramComposerOptionsBar(store: store)
        }
    }

    @ViewBuilder
    func channelBadgeView(viewCount: Int?) -> some View {
        if capabilities.contains(.channels) {
            TelegramChannelBadge(viewCount: viewCount)
        }
    }

    @ViewBuilder
    func pollBadgeView(isQuiz: Bool, isAnonymous: Bool) -> some View {
        if capabilities.contains(.quizPolls) {
            TelegramPollBadge(isQuiz: isQuiz, isAnonymous: isAnonymous)
        }
    }

    @ViewBuilder
    func spoilerTextView(_ text: String, messageID: String) -> some View {
        if capabilities.contains(.spoilers) {
            TelegramSpoilerText(
                text: text,
                isRevealed: store.revealedSpoilerMessageIDs.contains(messageID),
                onReveal: { [weak store] in store?.revealSpoiler(messageID: messageID) }
            )
        } else {
            Text(text)
        }
    }
}

private struct TelegramEngineSettingsView: View {
    @Bindable var store: TelegramStore

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            SettingsCard(title: "Telegram") {
                SettingsRow(
                    title: "Account",
                    subtitle: store.profile?.name ?? store.account ?? "Connected"
                ) {
                    SettingsMetricBadge(value: store.threads.isEmpty ? "Active" : "\(store.threads.count) chats")
                }

                if store.isPremium {
                    SettingsRowDivider()
                    SettingsRow(title: "Telegram Premium", subtitle: "Custom emoji & extended limits enabled") {
                        SettingsMetricBadge(value: "Premium")
                    }
                }

                SettingsRowDivider()

                SettingsRow(title: "Chat Folders", subtitle: "\(store.folders.count) synced folders") {
                    SettingsActionPill(title: "Refresh") {
                        Task { await store.refreshFolders() }
                    }
                }

                if !store.folders.isEmpty {
                    SettingsRowDivider()
                    TelegramFolderStrip(store: store)
                }

                SettingsRowDivider()

                SettingsRow(title: "Account Session") {
                    SettingsDestructivePill(title: "Sign out of Telegram") {
                        store.signOut()
                    }
                }
            }
        }
    }
}
