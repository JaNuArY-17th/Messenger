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
        AnyView(VStack(alignment: .leading, spacing: 12) {
            Text("Instagram").font(.headline)
            if let profile = store.profile { Text(profile.name) }
            Button("Sign out of Instagram", role: .destructive) { self.store.signOut() }
        })
    }
    func restoreView() -> AnyView { AnyView(EmptyView()) }
}
