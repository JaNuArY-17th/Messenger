import SwiftUI

public struct AccentColorValue: Equatable, Hashable, Sendable {
    public let red: Double   // 0...1 (sRGB)
    public let green: Double // 0...1 (sRGB)
    public let blue: Double  // 0...1 (sRGB)

    public init(red: Double, green: Double, blue: Double) {
        self.red = min(max(red, 0), 1)
        self.green = min(max(green, 0), 1)
        self.blue = min(max(blue, 0), 1)
    }

    public init(redInt: Int, greenInt: Int, blueInt: Int) {
        self.init(
            red: Double(min(max(redInt, 0), 255)) / 255.0,
            green: Double(min(max(greenInt, 0), 255)) / 255.0,
            blue: Double(min(max(blueInt, 0), 255)) / 255.0
        )
    }

    public init?(hex: String) {
        let cleaned = hex
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "#", with: "")
            .uppercased()

        let normalized: String
        switch cleaned.count {
        case 3:
            normalized = cleaned.map { "\($0)\($0)" }.joined()
        case 6:
            normalized = cleaned
        default:
            return nil
        }

        guard let value = UInt64(normalized, radix: 16) else { return nil }
        let r = Double((value & 0xFF0000) >> 16) / 255.0
        let g = Double((value & 0x00FF00) >> 8) / 255.0
        let b = Double(value & 0x0000FF) / 255.0
        self.init(red: r, green: g, blue: b)
    }

    public init(hue: Double, saturation: Double, brightness: Double) {
        let h = ((hue.truncatingRemainder(dividingBy: 1)) + 1).truncatingRemainder(dividingBy: 1)
        let s = min(max(saturation, 0), 1)
        let v = min(max(brightness, 0), 1)

        if s == 0 {
            self.init(red: v, green: v, blue: v)
            return
        }

        let sector = h * 6.0
        let index = Int(floor(sector)) % 6
        let f = sector - floor(sector)
        let p = v * (1 - s)
        let q = v * (1 - s * f)
        let t = v * (1 - s * (1 - f))

        switch index {
        case 0: self.init(red: v, green: t, blue: p)
        case 1: self.init(red: q, green: v, blue: p)
        case 2: self.init(red: p, green: v, blue: t)
        case 3: self.init(red: p, green: q, blue: v)
        case 4: self.init(red: t, green: p, blue: v)
        default: self.init(red: v, green: p, blue: q)
        }
    }

    public init(hslHue: Int, saturation: Int, lightness: Int) {
        let h = (Double(((hslHue % 360) + 360) % 360)) / 360.0
        let s = min(max(Double(saturation) / 100.0, 0), 1)
        let l = min(max(Double(lightness) / 100.0, 0), 1)

        if s == 0 {
            self.init(red: l, green: l, blue: l)
            return
        }

        let q = l < 0.5 ? l * (1 + s) : l + s - l * s
        let p = 2 * l - q

        func channel(_ tRaw: Double) -> Double {
            var t = tRaw
            if t < 0 { t += 1 }
            if t > 1 { t -= 1 }
            if t < 1.0 / 6.0 { return p + (q - p) * 6.0 * t }
            if t < 1.0 / 2.0 { return q }
            if t < 2.0 / 3.0 { return p + (q - p) * (2.0 / 3.0 - t) * 6.0 }
            return p
        }

        self.init(red: channel(h + 1.0 / 3.0), green: channel(h), blue: channel(h - 1.0 / 3.0))
    }

    public var rgb: (r: Int, g: Int, b: Int) {
        (
            r: Int((red * 255.0).rounded()),
            g: Int((green * 255.0).rounded()),
            b: Int((blue * 255.0).rounded())
        )
    }

    public var hexString: String {
        let c = rgb
        return String(format: "#%02X%02X%02X", c.r, c.g, c.b)
    }

    public var hsv: (h: Double, s: Double, v: Double) {
        let maxC = max(red, green, blue)
        let minC = min(red, green, blue)
        let delta = maxC - minC

        let v = maxC
        let s = maxC == 0 ? 0 : delta / maxC
        let h: Double

        if delta == 0 {
            h = 0
        } else if maxC == red {
            h = ((green - blue) / delta).truncatingRemainder(dividingBy: 6) / 6.0
        } else if maxC == green {
            h = (((blue - red) / delta) + 2.0) / 6.0
        } else {
            h = (((red - green) / delta) + 4.0) / 6.0
        }

        return (h: h < 0 ? h + 1 : h, s: s, v: v)
    }

    public var hsl: (h: Int, s: Int, l: Int) {
        let maxC = max(red, green, blue)
        let minC = min(red, green, blue)
        let delta = maxC - minC
        let l = (maxC + minC) / 2.0

        if delta == 0 {
            return (h: 0, s: 0, l: Int((l * 100.0).rounded()))
        }

        let s = l > 0.5 ? delta / (2.0 - maxC - minC) : delta / (maxC + minC)
        var h: Double
        if maxC == red {
            h = ((green - blue) / delta).truncatingRemainder(dividingBy: 6)
        } else if maxC == green {
            h = ((blue - red) / delta) + 2.0
        } else {
            h = ((red - green) / delta) + 4.0
        }
        h *= 60.0
        if h < 0 { h += 360.0 }

        return (
            h: Int(h.rounded()) % 360,
            s: Int((s * 100.0).rounded()),
            l: Int((l * 100.0).rounded())
        )
    }

    public var swiftUIColor: Color {
        Color(.sRGB, red: red, green: green, blue: blue, opacity: 1.0)
    }
}

public enum AccentTheme: Equatable, Hashable, Identifiable, Sendable {
    case messengerBlue
    case system
    case indigo
    case emerald
    case rose
    case graphite
    case custom(hex: String)

    public static let defaultCustomHex = "#FF5E5B"
    private static let customPrefix = "Custom:"

    public static let presets: [AccentTheme] = [
        .messengerBlue, .system, .indigo, .emerald, .rose, .graphite
    ]

    public var rawValue: String {
        switch self {
        case .messengerBlue: return "Messenger Blue"
        case .system: return "macOS Accent"
        case .indigo: return "Indigo"
        case .emerald: return "Emerald"
        case .rose: return "Rose"
        case .graphite: return "Graphite"
        case .custom(let hex):
            let normalized = AccentColorValue(hex: hex)?.hexString ?? Self.defaultCustomHex
            return "\(Self.customPrefix)\(normalized)"
        }
    }

    public init?(rawValue: String) {
        switch rawValue {
        case "Messenger Blue": self = .messengerBlue
        case "macOS Accent": self = .system
        case "Indigo": self = .indigo
        case "Emerald": self = .emerald
        case "Rose": self = .rose
        case "Graphite": self = .graphite
        case "Custom":
            self = .custom(hex: Self.defaultCustomHex)
        default:
            if rawValue.hasPrefix(Self.customPrefix) {
                let hexPart = String(rawValue.dropFirst(Self.customPrefix.count))
                let normalized = AccentColorValue(hex: hexPart)?.hexString ?? Self.defaultCustomHex
                self = .custom(hex: normalized)
            } else {
                return nil
            }
        }
    }

    public var id: String { rawValue }

    public var isCustom: Bool {
        if case .custom = self { return true }
        return false
    }

    public var customHex: String? {
        if case .custom(let hex) = self {
            return AccentColorValue(hex: hex)?.hexString ?? Self.defaultCustomHex
        }
        return nil
    }

    public var displayName: String {
        if let hex = customHex {
            return "Custom (\(hex))"
        }
        return rawValue
    }

    public func localizedName(_ l10n: L10n) -> String {
        switch self {
        case .messengerBlue: return l10n.settings.accentMessengerBlue
        case .system: return l10n.settings.accentSystem
        case .indigo: return l10n.settings.accentIndigo
        case .emerald: return l10n.settings.accentEmerald
        case .rose: return l10n.settings.accentRose
        case .graphite: return l10n.settings.accentGraphite
        case .custom(let hex):
            let normalized = AccentColorValue(hex: hex)?.hexString ?? Self.defaultCustomHex
            return l10n.settings.accentCustom(normalized)
        }
    }

    public var color: Color {
        switch self {
        case .messengerBlue: return Color(red: 0.00, green: 0.52, blue: 1.00)
        case .system: return .accentColor
        case .indigo: return .indigo
        case .emerald: return Color(red: 0.08, green: 0.68, blue: 0.45)
        case .rose: return Color(red: 0.92, green: 0.28, blue: 0.48)
        case .graphite: return Color(white: 0.42)
        case .custom(let hex):
            return AccentColorValue(hex: hex)?.swiftUIColor ?? .accentColor
        }
    }
}

public enum BubbleDensity: String, CaseIterable, Identifiable, Sendable {
    case comfortable = "Comfortable"
    case compact = "Compact"

    public var id: String { rawValue }
}

public enum NavigationPosition: String, CaseIterable, Identifiable, Sendable {
    case left, header
    public var id: String { rawValue }
}

public enum NavigationTabStyle: String, CaseIterable, Identifiable, Sendable {
    case iconAndName, iconOnly
    public var id: String { rawValue }
}

public enum HeaderTabAlignment: String, CaseIterable, Identifiable, Sendable {
    case left, center
    public var id: String { rawValue }
}
