import Foundation
import SwiftUI

/// A Zalo-local interpretation of Zalolite's dark/light theme.json palettes.
struct ZaloThemePalette: Codable, Equatable, Sendable {
    var dark: [String: String]?
    var light: [String: String]?

    private static let tokens: Set<String> = [
        "bg_app", "bg_sidebar", "bg_chat_canvas", "bg_elevated", "bg_hover",
        "bg_selected", "bg_input", "border", "text_primary", "text_secondary",
        "text_muted", "primary", "primary_hover", "accent_online", "danger",
        "warning", "bubble_out_bg", "bubble_out_text", "bubble_out_meta",
        "bubble_in_bg", "bubble_in_border", "bubble_in_text", "bubble_in_meta"
    ]

    static func read(_ data: Data) throws -> Self {
        guard data.count <= 64 * 1024,
              let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { throw PaletteError.invalid }
        func clean(_ values: [String: Any]) -> [String: String] {
            var result: [String: String] = [:]
            for (key, value) in values where tokens.contains(key) {
                guard let hex = value as? String, hex.count == 7, hex.first == "#",
                      hex.dropFirst().allSatisfy({ $0.isASCII && $0.isHexDigit }) else { continue }
                result[key] = hex.uppercased()
            }
            return result
        }
        let flat = clean(object)
        let dark = object["dark"] as? [String: Any]
        let light = object["light"] as? [String: Any]
        let d = dark.map(clean) ?? flat
        let l = light.map(clean) ?? flat
        guard !d.isEmpty || !l.isEmpty else { throw PaletteError.invalid }
        return Self(dark: d, light: l)
    }

    func conversationTheme(darkMode: Bool) -> ConversationTheme? {
        let colors = (darkMode ? dark : light) ?? [:]
        guard !colors.isEmpty else { return nil }
        return ConversationTheme(
            name: "Zalo custom",
            outgoing: colors["bubble_out_bg"] ?? colors["primary"],
            incoming: colors["bubble_in_bg"],
            outgoingText: colors["bubble_out_text"],
            incomingText: colors["bubble_in_text"],
            composer: colors["bg_elevated"],
            input: colors["bg_input"],
            controls: colors["primary"],
            placeholder: colors["text_muted"],
            header: colors["bg_elevated"],
            title: colors["text_primary"],
            subtitle: colors["text_secondary"],
            background: colors["bg_chat_canvas"],
            primaryButton: colors["primary"],
            hotLike: colors["accent_online"]
        )
    }

    static let template = Self(
        dark: ["bg_chat_canvas": "#1F342F", "bg_elevated": "#2B3C3F", "bg_input": "#2C3B40",
               "text_primary": "#F0F5F4", "text_secondary": "#B5C7C6", "primary": "#2E9EDD",
               "bubble_out_bg": "#2878A8", "bubble_out_text": "#FFFFFF",
               "bubble_in_bg": "#2B3C3F", "bubble_in_text": "#F0F5F4"],
        light: ["bg_chat_canvas": "#E8F0EB", "bg_elevated": "#FFFFFF", "bg_input": "#F1F3F5",
                "text_primary": "#17242A", "text_secondary": "#52626A", "primary": "#1677BB",
                "bubble_out_bg": "#1677BB", "bubble_out_text": "#FFFFFF",
                "bubble_in_bg": "#FFFFFF", "bubble_in_text": "#17242A"]
    )

    enum PaletteError: LocalizedError {
        case invalid
        var errorDescription: String? { "Tệp bảng màu không hợp lệ. Dùng màu dạng #RRGGBB." }
    }
}
