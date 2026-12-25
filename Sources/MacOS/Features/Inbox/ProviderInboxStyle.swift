import SwiftUI

extension MessagingProviderID {
    @MainActor var inboxThemeColor: Color {
        switch self {
        case .messenger: AccentTheme.messengerBlue.color
        case .instagram: InstagramConnectView.tint
        case .zalo: ZaloConnectView.tint
        }
    }
}
