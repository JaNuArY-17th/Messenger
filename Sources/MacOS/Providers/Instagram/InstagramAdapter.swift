import SwiftUI

@MainActor
final class InstagramAdapter: MessagingProvider {
    let id = MessagingProviderID.instagram
    let store = InstagramStore()
    var session: any MessagingSession { store }
    var capabilities: MessagingCapabilities { .instagram }
    var inboxConversations: [Conversation] { store.selectedFolder == .chats ? store.threads : store.chatThreads }
    var accountID: MessagingAccountID? {
        store.account.map { MessagingAccountID(provider: id, value: $0) }
    }
    func conversationURL(for href: String) -> URL? {
        guard let url = URL(string: href), url.scheme == "https", url.host == "www.instagram.com" else { return nil }
        return url
    }
    func profileURL(for href: String) -> URL? { conversationURL(for: href) }
    func mediaURL(attachmentID: String) -> String? {
        guard let url = URL(string: attachmentID), InstagramCDNLoader.accepts(url) else { return nil }
        return url.absoluteString
    }
    func stop() { store.stop() }
    func start() async { await store.start() }
    func authenticationView() -> AnyView { AnyView(InstagramConnectView(store: store)) }
    func settingsView(onRestore: @escaping @MainActor () -> Void) -> AnyView? {
        AnyView(InstagramEngineSettingsView(store: store))
    }
    func restoreView() -> AnyView { AnyView(EmptyView()) }
}

private struct InstagramEngineSettingsView: View {
    @Bindable var store: InstagramStore

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            SettingsCard(title: "Instagram") {
                SettingsRow(
                    title: "Account",
                    subtitle: store.profile?.name ?? store.account ?? "Connected"
                ) {
                    SettingsMetricBadge(value: store.threads.count > 0 ? "\(store.threads.count) chats" : "Active")
                }

                SettingsRowDivider()

                SettingsRow(title: "Account Session") {
                    SettingsDestructivePill(title: "Sign out of Instagram") {
                        store.signOut()
                    }
                }
            }
        }
    }
}
