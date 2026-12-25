import Foundation

@MainActor
protocol MessagingSession: AccountSession, InboxSession, ConversationSession, ComposerSession, MediaSession, SearchSession {}
