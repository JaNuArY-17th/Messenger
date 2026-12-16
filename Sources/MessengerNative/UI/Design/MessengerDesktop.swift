import SwiftUI

/// Shared surfaces and metrics for the desktop inbox and conversation.
struct MessengerDesktop {
    let scheme: ColorScheme

    var canvas: Color { scheme == .dark ? Color(white: 31/255) : .white }
    var field: Color {
        scheme == .dark ? Color(white: 0.22) : Color(red: 0.941, green: 0.949, blue: 0.961)
    }
    var selection: Color {
        Color(red: 45/255, green: 136/255, blue: 1).opacity(0.10)
    }
    var secondary: Color {
        scheme == .dark ? Color(red: 176/255, green: 179/255, blue: 184/255) : Color(red: 0.39, green: 0.40, blue: 0.42)
    }
    var brand: Color {
        scheme == .dark ? Color(red: 0.28, green: 0.57, blue: 1) : AccentTheme.messengerBlue.color
    }
    var backdrop: Color { scheme == .dark ? Color(white: 26/255) : Color(white: 0.97) }
    static func bubbleWidth(in width: CGFloat) -> CGFloat {
        let preferred = min(width * 0.70, width - 196)
        return min(560, max(190, (preferred / 4).rounded() * 4))
    }

    static let railWidth: CGFloat = 44
    static let gap: CGFloat = 16
    static let headerHeight: CGFloat = 64
    static let avatarSize: CGFloat = 56
    static let rowHeight: CGFloat = 72
}

extension View {
    func messengerPanel(_ scheme: ColorScheme) -> some View {
        background(MessengerDesktop(scheme: scheme).canvas)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .shadow(color: .black.opacity(0.08), radius: 6, y: 2)
    }
}

extension EnvironmentValues {
    @Entry var conversationTheme: ConversationTheme?
}

extension Color {
    static func chatColor(_ hex: String?) -> Color? {
        guard let hex, hex.count == 7, hex.first == "#",
              let value = UInt32(hex.dropFirst(), radix: 16) else { return nil }
        return Color(.sRGB, red: Double(value >> 16) / 255,
                     green: Double((value >> 8) & 255) / 255, blue: Double(value & 255) / 255)
    }
}
