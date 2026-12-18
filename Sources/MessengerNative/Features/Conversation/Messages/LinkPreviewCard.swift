import SwiftUI

struct LinkPreviewCard: View {
    let attachment: MessageAttachment
    let maxWidth: CGFloat
    @Environment(\.colorScheme) private var colorScheme

    private var textBackground: Color {
        colorScheme == .dark
            ? Color(red: 0.25, green: 0.26, blue: 0.28)
            : Color(red: 0.89, green: 0.91, blue: 0.94)
    }

    private var destination: URL? {
        guard let url = URL(string: attachment.url),
              ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
              url.host != nil else { return nil }
        return url
    }

    var body: some View {
        if let destination {
            Link(destination: destination) {
                VStack(alignment: .leading, spacing: 0) {
                    if let preview = attachment.previewURL, !preview.isEmpty {
                        CachedPhotoView(urlString: preview, maxWidth: maxWidth,
                                        ratio: attachment.aspectRatio.map { CGFloat($0) } ?? 1.7,
                                        cornerRadius: 0) {}
                            .allowsHitTesting(false)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text(destination.host ?? destination.absoluteString)
                            .font(.googleSans(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                        Text(attachment.title.flatMap { $0.isEmpty ? nil : $0 } ?? destination.absoluteString)
                            .font(.googleSans(size: 14, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(3)
                        if let description = attachment.previewDescription, !description.isEmpty {
                            Text(description)
                                .font(.googleSans(size: 12, weight: .regular))
                                .foregroundStyle(.secondary)
                                .lineLimit(3)
                        }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(textBackground)
                }
                .frame(width: maxWidth, alignment: .leading)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }
}
