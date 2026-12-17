import AppKit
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

    @MainActor
    static func font(size: CGFloat, weight: Font.Weight = .regular) -> Font {
        if AppFontManager.shared.activeFontID == AppFontManager.defaultFontID {
            return .system(size: size, weight: weight)
        }
        let ctFont = AppFontManager.shared.resolveCTFont(size: size, weight: weight)
        return Font(ctFont)
    }

    @MainActor
    static func nsFont(size: CGFloat, weight: Font.Weight = .regular) -> NSFont {
        AppFontManager.shared.resolveCTFont(size: size, weight: weight) as NSFont
    }
}

extension Font {
    @MainActor
    static func googleSans(size: CGFloat, weight: Font.Weight = .regular) -> Font {
        GoogleSansFont.font(size: size, weight: weight)
    }
}
