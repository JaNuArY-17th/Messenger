import SwiftUI

extension ConversationTheme {
    func color(_ value: String?) -> Color? {
        guard let value, value.count == 7, value.first == "#",
              let rgb = UInt32(value.dropFirst(), radix: 16) else { return nil }
        return Color(red: Double((rgb >> 16) & 255) / 255,
                     green: Double((rgb >> 8) & 255) / 255, blue: Double(rgb & 255) / 255)
    }

    var gradientColors: [Color] { (gradient ?? []).compactMap { color($0) } }

    func contrastingText(on values: [String]) -> Color? {
        let luminances = values.compactMap { value -> Double? in
            guard value.count == 7, value.first == "#", let rgb = UInt32(value.dropFirst(), radix: 16) else { return nil }
            func linear(_ channel: UInt32) -> Double {
                let s = Double(channel) / 255
                return s <= 0.04045 ? s / 12.92 : pow((s + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear((rgb >> 16) & 255) + 0.7152 * linear((rgb >> 8) & 255) + 0.0722 * linear(rgb & 255)
        }
        guard !luminances.isEmpty else { return nil }
        return luminances.reduce(0, +) / Double(luminances.count) > 0.179 ? .black : .white
    }

}
