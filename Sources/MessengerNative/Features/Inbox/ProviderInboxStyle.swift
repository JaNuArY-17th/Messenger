import SwiftUI

extension MessagingProviderID {
    @MainActor var inboxThemeColor: Color {
        switch self {
        case .messenger: AccentTheme.messengerBlue.color
        case .instagram: InstagramConnectView.tint
        case .zalo: Color(red: 0, green: 0.38, blue: 1)
        }
    }
}
