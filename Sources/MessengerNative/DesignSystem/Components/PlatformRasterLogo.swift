import AppKit
import ImageIO
import SwiftUI

/// Uses images prefiltered for small displays to keep logo edges smooth at the current scale.
struct PlatformRasterLogo: View {
    let name: String
    let size: CGFloat
    @Environment(\.displayScale) private var displayScale

    private var pixelSize: Int {
        let needed = Int(ceil(size * max(displayScale, 2.0) * 1.5))
        return [32, 64, 128, 256, 512].first { $0 >= needed } ?? 512
    }

    var body: some View {
        if let image = PlatformLogoImages.image(named: "\(name)-\(pixelSize)") {
            Image(decorative: image, scale: 1)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: name == "zalo-logo" ? size * 0.22 : 0, style: .continuous))
                .accessibilityHidden(true)
        }
    }
}

@MainActor
private enum PlatformLogoImages {
    private static var cache: [String: CGImage] = [:]

    static func image(named name: String) -> CGImage? {
        if let image = cache[name] { return image }
        let url = Bundle.main.url(forResource: name, withExtension: "png", subdirectory: "Icons")
            ?? Bundle.module.url(forResource: name, withExtension: "png", subdirectory: "Icons")
        guard let url,
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        cache[name] = image
        return image
    }
}
