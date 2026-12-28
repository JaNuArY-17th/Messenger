import SwiftUI

extension MessagingProviderID {
    @MainActor var inboxThemeColor: Color {
        switch self {
        case .messenger: AccentTheme.messengerBlue.color
        case .instagram: InstagramConnectView.tint
        case .zalo: ZaloConnectView.tint
        case .telegram: TelegramConnectView.tint
        case .whatsapp: WhatsAppConnectView.tint
        }
    }

    @MainActor func inboxThemeColor(for colorScheme: ColorScheme) -> Color {
        switch self {
        case .whatsapp: WhatsAppConnectView.accentText(for: colorScheme)
        default: inboxThemeColor
        }
    }
}
