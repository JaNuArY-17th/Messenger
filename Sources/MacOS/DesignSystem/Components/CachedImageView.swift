import AppKit
import SwiftUI

private struct AvatarFallbackColorKey: EnvironmentKey {
    static let defaultValue: Color? = nil
}

extension EnvironmentValues {
    var avatarFallbackColor: Color? {
        get { self[AvatarFallbackColorKey.self] }
        set { self[AvatarFallbackColorKey.self] = newValue }
    }
}

struct CachedAvatarView: View {
    let urlString: String?
    let title: String
    let size: CGFloat
    var fallbackColor: Color? = nil
    var onLoadFailure: (() -> Void)? = nil

    @Environment(\.avatarFallbackColor) private var environmentFallbackColor
    @State private var image: NSImage?
    @State private var loadedTitle: String?
    @State private var isLoading = false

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
                ZStack {
                    Circle()
                        .fill(fallbackColor ?? environmentFallbackColor ?? Color.accentColor)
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
                loadedTitle = nil
                return
            }
            if let cached = NativeMediaCache.shared.cachedImage(for: urlString, maxPixelSize: pixelTarget) {
                isLoading = false
                image = cached
                loadedTitle = title
                return
            }
            if loadedTitle != title {
                image = nil
            }
            isLoading = (image == nil)
            let loaded = await NativeMediaCache.shared.loadImage(from: urlString, maxPixelSize: pixelTarget)
            guard !Task.isCancelled else { return }
            isLoading = false
            if let loaded {
                image = loaded
                loadedTitle = title
            } else {
                image = nil
                loadedTitle = nil
                onLoadFailure?()
            }
        }
    }

    private var initials: String {
        let parts = title.split(separator: " ").prefix(2)
        let chars = parts.compactMap { $0.first }.map(String.init).joined()
        return chars.isEmpty ? "M" : chars.uppercased()
    }
}

struct CachedPhotoView: View {
    @AppStorage(SettingsService.PrefKey.appLanguage) private var appLanguageRaw = AppLanguage.system.rawValue
    private var l10n: L10n { L10n(language: AppLanguage(rawValue: appLanguageRaw) ?? .system) }
    let urlString: String
    let maxWidth: CGFloat
    var maxHeight: CGFloat? = nil
    var ratio: CGFloat? = nil
    var cornerRadius: CGFloat = 16
    var fixedFrame: CGSize? = nil
    var cropToFill = false
    let onTap: () -> Void

    @State private var image: NSImage?
    @State private var loadFailed = false
    @State private var retryNonce = 0

    var body: some View {
        let pixelTarget: CGFloat? = maxWidth < 800 ? maxWidth * 2 : nil
        let resolvedMaxHeight: CGFloat = maxHeight ?? (maxWidth >= 800 ? 640 : 280)
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let resolvedImage = image ?? NativeMediaCache.shared.cachedImage(for: urlString, maxPixelSize: pixelTarget)
        let placeholderWidth = fixedFrame?.width ?? min(maxWidth, (ratio ?? 1.5) * resolvedMaxHeight, ratio == nil ? 180 : maxWidth)
        let placeholderHeight = fixedFrame?.height ?? min(resolvedMaxHeight, (ratio == nil ? min(180, maxWidth) : maxWidth) / max(0.01, ratio ?? 1.5))

        Group {
            if let resolvedImage {
                let size = fixedFrame ?? Self.displaySize(for: resolvedImage.size, maxWidth: maxWidth, maxHeight: resolvedMaxHeight)
                Image(nsImage: resolvedImage)
                    .resizable()
                    .aspectRatio(contentMode: fixedFrame == nil || cropToFill ? .fill : .fit)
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
                .help(l10n.common.retryLoadingImage)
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
