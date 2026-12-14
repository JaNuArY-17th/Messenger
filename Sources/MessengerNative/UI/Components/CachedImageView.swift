import AppKit
import SwiftUI

struct CachedAvatarView: View {
    let urlString: String?
    let title: String
    let size: CGFloat

    @State private var image: NSImage?
    @State private var isLoading = false

    var body: some View {
        let pixelTarget = size * 2
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
            } else if isLoading {
                SkeletonCircle(size: size)
            } else {
                ZStack {
                    Circle()
                        .fill(
                            LinearGradient(
                                colors: [Color.accentColor.opacity(0.75), Color.purple.opacity(0.65)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                    Text(initials)
                        .font(.googleSans(size: size * 0.38, weight: .semibold))
                        .foregroundStyle(.white)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .task(id: urlString) {
            guard let urlString, !urlString.isEmpty else {
                isLoading = false
                image = nil
                return
            }
            if let cached = NativeMediaCache.shared.cachedImage(for: urlString, maxPixelSize: pixelTarget) {
                isLoading = false
                image = cached
                return
            }
            isLoading = true
            let loaded = await NativeMediaCache.shared.loadImage(from: urlString, maxPixelSize: pixelTarget)
            guard !Task.isCancelled else { return }
            isLoading = false
            image = loaded
        }
    }

    private var initials: String {
        let parts = title.split(separator: " ").prefix(2)
        let chars = parts.compactMap { $0.first }.map(String.init).joined()
        return chars.isEmpty ? "M" : chars.uppercased()
    }
}

struct CachedPhotoView: View {
    let urlString: String
    let maxWidth: CGFloat
    var ratio: CGFloat? = nil
    var cornerRadius: CGFloat = 16
    let onTap: () -> Void

    @State private var image: NSImage?

    var body: some View {
        let pixelTarget: CGFloat? = maxWidth < 800 ? maxWidth * 2 : nil
        let maxHeight: CGFloat = maxWidth >= 800 ? 640 : 280
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        Group {
            if let image {
                let size = Self.displaySize(for: image.size, maxWidth: maxWidth, maxHeight: maxHeight)
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size.width, height: size.height)
                    .clipShape(shape)
                    .contentShape(shape)
                    .onTapGesture(perform: onTap)
            } else {
                let placeholderWidth = min(maxWidth, (ratio ?? 1.5) * 280, ratio == nil ? 180 : maxWidth)
                let placeholderHeight = min(280, (ratio == nil ? min(180, maxWidth) : maxWidth) / max(0.01, ratio ?? 1.5))
                SkeletonBone(
                    width: placeholderWidth,
                    height: placeholderHeight,
                    cornerRadius: cornerRadius
                )
            }
        }
        .task(id: urlString) {
            if let cached = NativeMediaCache.shared.cachedImage(for: urlString, maxPixelSize: pixelTarget) {
                image = cached
                return
            }
            let loaded = await NativeMediaCache.shared.loadImage(from: urlString, maxPixelSize: pixelTarget)
            guard !Task.isCancelled else { return }
            image = loaded
        }
    }

    private static func displaySize(for imageSize: CGSize, maxWidth: CGFloat, maxHeight: CGFloat) -> CGSize {
        guard imageSize.width > 0, imageSize.height > 0 else {
            return CGSize(width: min(maxWidth, 180), height: min(maxHeight, 180))
        }
        let scale = min(maxWidth / imageSize.width, maxHeight / imageSize.height)
        return CGSize(
            width: max(1, (imageSize.width * scale).rounded()),
            height: max(1, (imageSize.height * scale).rounded())
        )
    }
}
