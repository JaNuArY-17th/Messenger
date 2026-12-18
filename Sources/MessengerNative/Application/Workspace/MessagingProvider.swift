import SwiftUI

/// A single signed-in account per provider is supported by the workspace.
@MainActor
protocol MessagingProvider: AnyObject {
    var id: MessagingProviderID { get }
    var accountID: MessagingAccountID? { get }
    var session: any MessagingSession { get }
    var inboxConversations: [Conversation] { get }
    var capabilities: MessagingCapabilities { get }
    func conversationURL(for href: String) -> URL?
    func profileURL(for href: String) -> URL?
    func gifPreviewURL(_ item: RemoteGIF) -> String?
    func mediaURL(attachmentID: String) -> String?
    func setOpenConversationHandler(_ handler: @escaping @MainActor (String, String?) -> Void)
    func openConversation(id: String)
    func stop()
    func start() async
    func settingsView(onRestore: @escaping @MainActor () -> Void) -> AnyView?
    func authenticationView() -> AnyView
    func restoreView() -> AnyView
}


extension MessagingProvider {
    func stop() {}
    func setOpenConversationHandler(_ handler: @escaping @MainActor (String, String?) -> Void) {}
    func openConversation(id: String) {
        if let conversation = inboxConversations.first(where: { $0.id == id }) {
            session.selectThread(conversation)
        }
    }
    var inboxConversations: [Conversation] { session.threads }
    var capabilities: MessagingCapabilities { [] }
    func settingsView(onRestore: @escaping @MainActor () -> Void) -> AnyView? { nil }
    func conversationURL(for href: String) -> URL? { nil }
    func profileURL(for href: String) -> URL? { nil }
    func gifPreviewURL(_ item: RemoteGIF) -> String? { nil }
    func mediaURL(attachmentID: String) -> String? { nil }
}
