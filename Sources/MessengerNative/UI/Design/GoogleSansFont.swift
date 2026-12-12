import CoreText
import SwiftUI

enum GoogleSansFont {
    private static let faces = [
        "GoogleSansText-Regular",
        "GoogleSansText-Medium",
        "GoogleSansText-Bold"
    ]

    @MainActor
    static func registerBundledFaces() {
        for face in faces {
            guard let url = Bundle.module.url(forResource: face, withExtension: "ttf", subdirectory: "Fonts") else {
                continue
            }
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
    }

    static func font(size: CGFloat, weight: Font.Weight = .regular) -> Font {
        let face: String
        switch weight {
        case .medium, .semibold:
            face = "GoogleSansText-Medium"
        case .bold, .heavy, .black:
            face = "GoogleSansText-Bold"
        default:
            face = "GoogleSansText-Regular"
        }
        return .custom(face, fixedSize: size)
    }
}

extension Font {
    static func googleSans(size: CGFloat, weight: Font.Weight = .regular) -> Font {
        GoogleSansFont.font(size: size, weight: weight)
    }
}
