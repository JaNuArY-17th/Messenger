import AppKit
import SwiftUI

struct CachedAvatarView: View {
    let urlString: String?
    let title: String
    let size: CGFloat

    @State private var image: NSImage?
    @Environment(\.colorScheme) private var scheme
    @State private var isLoading = false

    #if DEBUG && INJECTION
    @ObservedObject var injection = InjectionObserver.shared
    #endif

    var body: some View {
        let pixelTarget = size * 2
        let cachedImmediate = urlString.flatMap {
            $0.isEmpty ? nil : NativeMediaCache.shared.cachedImage(for: $0, maxPixelSize: pixelTarget)
        }
        let resolvedImage = image ?? cachedImmediate
        Group {
            if let resolvedImage {
                Image(nsImage: resolvedImage)
                    .resizable()
                    .scaledToFill()
            } else if isLoading {
                SkeletonCircle(size: size)
            } else {
                ZStack(alignment: .bottom) {
                    Circle().fill(scheme == .dark ? Color(white: 0.28) : Color(white: 0.86))
                    Image(systemName: "person.fill")
                        .resizable().scaledToFit()
                        .frame(width: size * 0.74, height: size * 0.77)
                        .foregroundStyle(MessengerDesktop(scheme: scheme).secondary)
                        .offset(y: size * 0.04)
                }
            }
        }
        .accessibilityLabel(title)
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
}

struct CachedPhotoView: View {
    let urlString: String
    let maxWidth: CGFloat
    var ratio: CGFloat? = nil
    var cornerRadius: CGFloat = 16
    let onTap: () -> Void

    @State private var image: NSImage?
    @State private var loadFailed = false
    @State private var retryNonce = 0

    #if DEBUG && INJECTION
    @ObservedObject var injection = InjectionObserver.shared
    #endif

    var body: some View {
        let pixelTarget: CGFloat? = maxWidth < 800 ? maxWidth * 2 : nil
        let maxHeight: CGFloat = maxWidth >= 800 ? 640 : 280
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let resolvedImage = image ?? NativeMediaCache.shared.cachedImage(for: urlString, maxPixelSize: pixelTarget)
        let placeholderWidth = min(maxWidth, (ratio ?? 1.5) * 280, ratio == nil ? 180 : maxWidth)
        let placeholderHeight = min(280, (ratio == nil ? min(180, maxWidth) : maxWidth) / max(0.01, ratio ?? 1.5))

        Group {
            if let resolvedImage {
                let size = Self.displaySize(for: resolvedImage.size, maxWidth: maxWidth, maxHeight: maxHeight)
                Image(nsImage: resolvedImage)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size.width, height: size.height)
                    .clipShape(shape)
                    .contentShape(shape)
                    .onTapGesture(perform: onTap)
            } else if loadFailed {
                Button {
                    loadFailed = false
                    retryNonce &+= 1
                } label: {
                    VStack(spacing: 6) {
                        Image(systemName: "photo")
                            .font(.system(size: 18, weight: .medium))
                            .foregroundStyle(.secondary)
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .frame(width: placeholderWidth, height: placeholderHeight)
                    .background(Color.primary.opacity(0.06), in: shape)
                }
                .buttonStyle(.plain)
                .help("Retry loading image")
            } else {
                SkeletonBone(
                    width: placeholderWidth,
                    height: placeholderHeight,
                    cornerRadius: cornerRadius
                )
            }
        }
        .task(id: "\(urlString)#\(retryNonce)") {
            if let cached = NativeMediaCache.shared.cachedImage(for: urlString, maxPixelSize: pixelTarget) {
                loadFailed = false
                image = cached
                return
            }
            loadFailed = false
            let loaded = await NativeMediaCache.shared.loadImage(from: urlString, maxPixelSize: pixelTarget)
            guard !Task.isCancelled else { return }
            image = loaded
            loadFailed = (loaded == nil)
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
