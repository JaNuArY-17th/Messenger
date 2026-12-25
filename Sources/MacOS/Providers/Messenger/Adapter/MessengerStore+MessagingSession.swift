import Foundation

extension MessengerStore: MessagingSession {
    var profile: MessagingProfile? {
        get { messengerProfile }
        set { messengerProfile = newValue }
    }
}
