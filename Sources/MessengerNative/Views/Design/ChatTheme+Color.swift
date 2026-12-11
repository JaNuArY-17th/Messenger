import SwiftUI

extension Color {
    /// Parses `#RRGGBB` or `#RRGGBBAA` hex strings into a SwiftUI `Color`.
    init?(hexString: String?) {
        guard let raw = hexString?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else { return nil }
        let hex = raw.hasPrefix("#") ? String(raw.dropFirst()) : raw
        guard hex.count == 6 || hex.count == 8,
              let value = UInt64(hex, radix: 16) else { return nil }

        let r, g, b, a: Double
        if hex.count == 6 {
            r = Double((value & 0xFF0000) >> 16) / 255.0
            g = Double((value & 0x00FF00) >> 8) / 255.0
            b = Double(value & 0x0000FF) / 255.0
            a = 1.0
        } else {
            r = Double((value & 0xFF000000) >> 24) / 255.0
            g = Double((value & 0x00FF0000) >> 16) / 255.0
            b = Double((value & 0x0000FF00) >> 8) / 255.0
            a = Double(value & 0x000000FF) / 255.0
        }
        self.init(.sRGB, red: r, green: g, blue: b, opacity: a)
    }

    /// Relative luminance (0 = dark, 1 = light) for a `#RRGGBB` / `#RRGGBBAA` hex string.
    static func relativeLuminance(hexString: String?) -> Double? {
        guard let raw = hexString?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        let hex = raw.hasPrefix("#") ? String(raw.dropFirst()) : raw
        guard hex.count == 6 || hex.count == 8,
              let value = UInt64(hex, radix: 16) else { return nil }

        let shift = hex.count == 8 ? 8 : 0
        let r = Double((value >> (16 + shift)) & 0xFF) / 255.0
        let g = Double((value >> (8 + shift)) & 0xFF) / 255.0
        let b = Double((value >> shift) & 0xFF) / 255.0
        return 0.2126 * r + 0.7152 * g + 0.0722 * b
    }
}

extension ChatTheme {
    var resolvedAccentColor: Color? {
        Color(hexString: accentHex)
    }

    var resolvedBackgroundColor: Color? {
        Color(hexString: backgroundColorHex)
    }

    var resolvedBackgroundGradientColors: [Color] {
        backgroundGradientHexes.compactMap { Color(hexString: $0) }
    }

    var resolvedOutgoingBubbleColors: [Color] {
        outgoingBubbleHexes.compactMap { Color(hexString: $0) }
    }

    var resolvedOutgoingTextColor: Color? {
        if let c = Color(hexString: outgoingTextHex) {
            return c
        }
        if let lum = Color.relativeLuminance(hexString: outgoingBubbleHexes.first) {
            return lum > 0.62 ? Color.black.opacity(0.88) : Color.white
        }
        return nil
    }

    var resolvedIncomingBubbleColor: Color? {
        Color(hexString: incomingBubbleHex)
    }

    var resolvedIncomingTextColor: Color? {
        if let c = Color(hexString: incomingTextHex) {
            return c
        }
        if let lum = Color.relativeLuminance(hexString: incomingBubbleHex) {
            return lum > 0.62 ? Color.black.opacity(0.88) : Color.white
        }
        return nil
    }
}
