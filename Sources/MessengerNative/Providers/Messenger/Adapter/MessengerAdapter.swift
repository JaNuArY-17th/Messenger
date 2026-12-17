import SwiftUI

@MainActor
final class MessengerAdapter: MessagingProvider {
    let id = MessagingProviderID.messenger
    let store: MessengerStore

    init(store: MessengerStore = MessengerStore()) {
        self.store = store
    }

    var session: any MessagingSession { store }
    var inboxConversations: [Conversation] {
        guard let account = accountID?.value, store.inboxService.unifiedInboxAccountID == account else { return [] }
        return store.inboxService.unifiedInboxThreads
    }
    var capabilities: MessagingCapabilities { .messenger }

    func conversationURL(for href: String) -> URL? {
        guard href.hasPrefix("/"), !href.hasPrefix("//") else { return nil }
        return URL(string: "https://www.messenger.com" + href)
    }

    func profileURL(for href: String) -> URL? {
        if let url = URL(string: href), url.scheme == "https" { return url }
        return conversationURL(for: href)
    }

    func gifPreviewURL(_ item: RemoteGIF) -> String? { item.previewURL }

    func mediaURL(attachmentID: String) -> String? {
        "messengernative-media://media/\(attachmentID)"
    }
    var accountID: MessagingAccountID? {
        guard store.authState == .ready, let account = BackendProcess.shared.activeAccountID else { return nil }
        return MessagingAccountID(provider: id, value: account)
    }

    func setOpenConversationHandler(_ handler: @escaping @MainActor (String, String?) -> Void) {
        NotificationManager.shared.onOpenThread = handler
    }

    func openConversation(id: String) {
        if let conversation = store.threads.first(where: { $0.id == id }) {
            store.selectThread(conversation)
        } else {
            store.selectThreadByID(id)
        }
    }

    func settingsView(onRestore: @escaping @MainActor () -> Void) -> AnyView? {
        AnyView(MessengerEngineSettingsView(store: store, onRestore: onRestore))
    }

    func start() async { await store.startSession() }
    func authenticationView() -> AnyView { AnyView(NativeAuthView(store: store)) }
    func restoreView() -> AnyView { AnyView(RestoreMessagesSheet(store: store)) }
}
