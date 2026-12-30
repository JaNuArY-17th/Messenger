import AppKit
import SwiftUI

struct AnimatedStickerView: View {
    let urlString: String
    let maxWidth: CGFloat
    var maxHeight: CGFloat? = nil
    var ratio: CGFloat? = nil
    var cornerRadius: CGFloat = 0
    var playOnlyOnHover: Bool = false
    var pauseDuration: TimeInterval = 2.0
    var isPaused: Bool = false
    var spriteURL: String? = nil
    var totalFrames: Int? = nil
    var frameDurationMs: Int? = nil
    let onTap: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovering = false
    @State private var animatedImage: DecodedAnimatedImage?
    @State private var currentFrameIndex = 0
    @State private var hasCheckedAnimation = false

    private var pixelTarget: CGFloat? {
        maxWidth < 800 ? maxWidth * 2 : nil
    }

    private var resolvedMaxHeight: CGFloat {
        maxHeight ?? (maxWidth >= 800 ? 640 : 280)
    }

    private var shouldAnimate: Bool {
        guard !reduceMotion, !isPaused, !urlString.isEmpty else { return false }
        return !playOnlyOnHover || isHovering
    }

    private var animationTaskKey: String {
        "\(urlString)#\(spriteURL ?? "")#\(totalFrames ?? 0)#\(shouldAnimate)#\(Int(pixelTarget ?? 0))"
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let sourceKey = "\(urlString)#\(spriteURL ?? "")#\(totalFrames ?? 0)"
        Group {
            if shouldAnimate,
               let animated = animatedImage,
               animated.frameCount > 1,
               currentFrameIndex < animated.frameCount {
                let frame = animated.frames[currentFrameIndex]
                let size = Self.displaySize(for: animated.size, maxWidth: maxWidth, maxHeight: resolvedMaxHeight)
                Image(decorative: frame, scale: 1.0)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: size.width, height: size.height)
                    .clipShape(shape)
                    .contentShape(shape)
                    .onTapGesture(perform: onTap)
            } else {
                CachedPhotoView(
                    urlString: urlString,
                    maxWidth: maxWidth,
                    maxHeight: resolvedMaxHeight,
                    ratio: ratio,
                    cornerRadius: cornerRadius,
                    onTap: onTap
                )
            }
        }
        .frame(maxWidth: maxWidth, maxHeight: resolvedMaxHeight)
        .onHover { hovering in
            if playOnlyOnHover {
                isHovering = hovering
                if !hovering {
                    currentFrameIndex = 0
                }
            }
        }
        .onChange(of: sourceKey) { _, _ in
            animatedImage = nil
            hasCheckedAnimation = false
            currentFrameIndex = 0
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(animatedImage?.frameCount ?? 0 > 1 ? "Nhãn dán động" : "Nhãn dán")
        .accessibilityAddTraits(.isButton)
        .task(id: animationTaskKey) {
            guard shouldAnimate else {
                currentFrameIndex = 0
                return
            }

            if !hasCheckedAnimation {
                let loaded: DecodedAnimatedImage?
                if let spriteURL, !spriteURL.isEmpty, let totalFrames, totalFrames > 1 {
                    loaded = await NativeMediaCache.shared.loadSpriteSheet(
                        from: spriteURL,
                        totalFrames: totalFrames,
                        frameDurationMs: frameDurationMs ?? 250
                    )
                } else {
                    loaded = await NativeMediaCache.shared.loadAnimatedImage(
                        from: urlString,
                        maxPixelSize: pixelTarget
                    )
                }
                guard !Task.isCancelled else { return }
                animatedImage = loaded
                hasCheckedAnimation = true
            }

            guard let animated = animatedImage, animated.frameCount > 1 else {
                return
            }

            currentFrameIndex = 0
            while !Task.isCancelled {
                for index in 0..<animated.frameCount {
                    guard !Task.isCancelled else { return }
                    currentFrameIndex = index
                    let delay = index < animated.delays.count ? animated.delays[index] : AnimatedImageDecoder.defaultFrameDelay
                    do {
                        try await Task.sleep(for: .seconds(delay))
                    } catch {
                        return
                    }
                }
                guard !Task.isCancelled else { return }
                currentFrameIndex = 0
                do {
                    try await Task.sleep(for: .seconds(max(0, pauseDuration)))
                } catch {
                    return
                }
            }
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
