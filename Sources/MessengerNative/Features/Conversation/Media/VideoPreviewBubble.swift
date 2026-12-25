import AppKit
import SwiftUI

struct VideoPreviewBubble: View {
    let attachment: MessageAttachment
    let maxWidth: CGFloat
    var cornerRadius: CGFloat = 14
    let onTap: () -> Void

    @State private var localThumbnail: NSImage?

    static func size(for attachment: MessageAttachment, maxWidth: CGFloat) -> CGSize {
        let ratio = min(4, max(0.25, CGFloat(attachment.aspectRatio ?? 16.0 / 9.0)))
        let width = min(maxWidth, 320 * ratio)
        return CGSize(width: width, height: width / ratio)
    }

    static func formattedDuration(ms: Int?) -> String? {
        guard let ms, ms > 0 else { return nil }
        let totalSeconds = max(1, (ms + 500) / 1000)
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let seconds = totalSeconds % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%d:%02d", minutes, seconds)
    }

    var body: some View {
        let size = Self.size(for: attachment, maxWidth: maxWidth)
        let hasPreviewURL = !(attachment.previewURL ?? "").isEmpty

        Button(action: onTap) {
            ZStack {
                Color.black.opacity(0.84)

                if hasPreviewURL, let preview = attachment.previewURL {
                    CachedPhotoView(
                        urlString: preview,
                        maxWidth: size.width,
                        ratio: size.width / max(1, size.height),
                        cornerRadius: 0
                    ) {}
                    .allowsHitTesting(false)
                } else if let localThumbnail {
                    Image(nsImage: localThumbnail)
                        .resizable()
                        .scaledToFill()
                        .frame(width: size.width, height: size.height)
                        .clipped()
                } else {
                    VStack(spacing: 6) {
                        Image(systemName: "video.fill")
                            .font(.system(size: 20, weight: .medium))
                            .foregroundStyle(.white.opacity(0.45))
                        if let title = attachment.title, !title.isEmpty {
                            Text(title)
                                .font(.googleSans(size: 11, weight: .medium))
                                .foregroundStyle(.white.opacity(0.6))
                                .lineLimit(1)
                                .padding(.horizontal, 12)
                        }
                    }
                    .padding(.top, 26)
                }

                // Subtle vignette so the play button always reads clearly
                LinearGradient(
                    colors: [.black.opacity(0.08), .black.opacity(0.28)],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .allowsHitTesting(false)

                Image(systemName: "play.circle.fill")
                    .font(.system(size: 40))
                    .foregroundStyle(.white.opacity(0.95))
                    .shadow(color: .black.opacity(0.45), radius: 6, y: 2)

                if let duration = Self.formattedDuration(ms: attachment.durationMs) {
                    VStack {
                        Spacer()
                        HStack {
                            Spacer()
                            Text(duration)
                                .font(.googleSans(size: 11, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(.black.opacity(0.62), in: Capsule())
                        }
                    }
                    .padding(8)
                }
            }
            .frame(width: size.width, height: size.height)
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(attachment.title ?? "Video")
        .task(id: attachment.id) {
            guard !hasPreviewURL else {
                localThumbnail = nil
                return
            }
            if let cached = NativeMediaCache.shared.cachedVideoThumbnail(for: attachment.url, maxPixelSize: max(size.width, size.height) * 2) {
                localThumbnail = cached
                return
            }
            if let url = URL(string: attachment.url), ZaloMediaLoader.shared.isImportedFile(url) {
                let thumb = await NativeMediaCache.shared.loadVideoThumbnail(
                    from: url,
                    cacheKey: attachment.url,
                    maxPixelSize: max(size.width, size.height) * 2
                )
                guard !Task.isCancelled else { return }
                localThumbnail = thumb
            }
        }
    }
}
