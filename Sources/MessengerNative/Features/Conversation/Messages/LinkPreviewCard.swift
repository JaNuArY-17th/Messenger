import AppKit
import SwiftUI

/// The card and the table use the same dimensions, including while the image loads.
@MainActor
struct LinkPreviewLayout {
    static let padding: CGFloat = 10
    static let textSpacing: CGFloat = 4

    let destination: URL
    let width: CGFloat
    let imageSize: CGSize
    let hostHeight: CGFloat
    let titleHeight: CGFloat
    let descriptionHeight: CGFloat
    let title: String
    let description: String?

    init?(attachment: MessageAttachment, width: CGFloat) {
        guard let url = URL(string: attachment.url),
              ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
              url.host != nil else { return nil }
        destination = url
        self.width = width
        let hasImage = !(attachment.previewURL ?? "").isEmpty
        let rawRatio = attachment.aspectRatio.map { CGFloat($0) } ?? 1.7
        let ratio = rawRatio.isFinite && rawRatio > 0 ? rawRatio : 1.7
        let imageHeight = hasImage ? min(280, width / max(0.01, ratio)) : 0
        imageSize = CGSize(width: min(width, imageHeight * ratio), height: imageHeight)
        title = attachment.title.flatMap { $0.isEmpty ? nil : $0 } ?? url.absoluteString
        description = attachment.previewDescription.flatMap { $0.isEmpty ? nil : $0 }
        let textWidth = max(1, width - Self.padding * 2)
        hostHeight = Self.textHeight(url.host ?? url.absoluteString, width: textWidth, size: 11, weight: .medium, lines: 1)
        titleHeight = Self.textHeight(title, width: textWidth, size: 14, weight: .semibold, lines: 3)
        descriptionHeight = description.map {
            Self.textHeight($0, width: textWidth, size: 12, weight: .regular, lines: 3)
        } ?? 0
    }

    var height: CGFloat {
        imageSize.height + Self.padding * 2 + hostHeight + titleHeight + Self.textSpacing
            + (descriptionHeight > 0 ? Self.textSpacing + descriptionHeight : 0)
    }

    private static func textHeight(_ text: String, width: CGFloat, size: CGFloat, weight: Font.Weight, lines: Int) -> CGFloat {
        let font: NSFont
        if AppFontManager.shared.activeFontID == AppFontManager.defaultFontID {
            let nsWeight: NSFont.Weight = weight == .medium ? .medium : weight == .semibold ? .semibold : .regular
            font = .systemFont(ofSize: size, weight: nsWeight)
        } else {
            font = GoogleSansFont.nsFont(size: size, weight: weight)
        }
        let lineHeight = ceil(NSLayoutManager().defaultLineHeight(for: font))
        let bounds = (text as NSString).boundingRect(
            with: CGSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font]
        )
        return min(lineHeight * CGFloat(lines), max(lineHeight, ceil(bounds.height))) + 2
    }
}

/// Keep the bubble and row measurement in agreement about redundant link text.
@MainActor
enum LinkPreviewTextPresentation {
    static func visibleText(_ text: String, attachments: [MessageAttachment], hideMatchingURL: Bool) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let links = attachments.filter {
            $0.kind == "link" && urlKey($0.url) != nil
        }
        guard !links.isEmpty else { return text.isEmpty ? nil : text }
        if trimmed.isEmpty || trimmed == "..." || trimmed == "…" { return nil }
        if hideMatchingURL, let key = urlKey(trimmed),
           links.contains(where: { urlKey($0.url) == key }) {
            return nil
        }
        return text
    }

    private static func urlKey(_ value: String) -> String? {
        let raw = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.contains(where: { $0.isWhitespace }),
              var parts = URLComponents(string: raw),
              let scheme = parts.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = parts.host?.lowercased(), !host.isEmpty, parts.user == nil else { return nil }
        parts.scheme = scheme
        parts.host = host
        if (scheme == "https" && parts.port == 443) || (scheme == "http" && parts.port == 80) { parts.port = nil }
        if parts.percentEncodedPath == "/" { parts.percentEncodedPath = "" }
        return parts.string
    }
}

struct LinkPreviewCard: View {
    let attachment: MessageAttachment
    let maxWidth: CGFloat
    @Environment(\.colorScheme) private var colorScheme

    private var textBackground: Color {
        colorScheme == .dark
            ? Color(red: 0.25, green: 0.26, blue: 0.28)
            : Color(red: 0.89, green: 0.91, blue: 0.94)
    }

    private var mediaBackdropBackground: Color {
        colorScheme == .dark
            ? Color(red: 0.19, green: 0.20, blue: 0.22)
            : Color(red: 0.94, green: 0.95, blue: 0.97)
    }

    var body: some View {
        if let layout = LinkPreviewLayout(attachment: attachment, width: maxWidth) {
            Link(destination: layout.destination) {
                VStack(alignment: .leading, spacing: 0) {
                    if let preview = attachment.previewURL, layout.imageSize.height > 0 {
                        let isNarrowerThanCaption = layout.imageSize.width < layout.width - 0.5
                        ZStack {
                            if isNarrowerThanCaption {
                                mediaBackdropBackground
                            }
                            CachedPhotoView(urlString: preview, maxWidth: maxWidth,
                                            cornerRadius: 0,
                                            fixedFrame: layout.imageSize) {}
                                .allowsHitTesting(false)
                        }
                        .frame(width: layout.width, height: layout.imageSize.height, alignment: .center)
                        .clipShape(
                            UnevenRoundedRectangle(
                                topLeadingRadius: 14,
                                bottomLeadingRadius: 0,
                                bottomTrailingRadius: 0,
                                topTrailingRadius: 14,
                                style: .continuous
                            )
                        )
                    }
                    VStack(alignment: .leading, spacing: LinkPreviewLayout.textSpacing) {
                        Text(layout.destination.host ?? layout.destination.absoluteString)
                            .font(.googleSans(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .frame(height: layout.hostHeight, alignment: .topLeading)
                        Text(layout.title)
                            .font(.googleSans(size: 14, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(3)
                            .frame(height: layout.titleHeight, alignment: .topLeading)
                        if let description = layout.description {
                            Text(description)
                                .font(.googleSans(size: 12, weight: .regular))
                                .foregroundStyle(.secondary)
                                .lineLimit(3)
                                .frame(height: layout.descriptionHeight, alignment: .topLeading)
                        }
                    }
                    .padding(LinkPreviewLayout.padding)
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

struct ZaloCompactLinkCard: View {
    static let height: CGFloat = 68
    let attachment: MessageAttachment
    let width: CGFloat
    var body: some View {
        if let url = URL(string: attachment.url), ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host != nil {
            Link(destination: url) {
                HStack(spacing: 10) {
                    if let preview = attachment.previewURL, !preview.isEmpty {
                        CachedPhotoView(urlString: preview, maxWidth: 52, cornerRadius: 6,
                                        fixedFrame: CGSize(width: 52, height: 52)) {}
                            .allowsHitTesting(false)
                    }
                    Text(attachment.title ?? url.absoluteString)
                        .font(.googleSans(size: 13, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(3)
                    Spacer(minLength: 0)
                }
                .padding(8)
                .frame(width: width, height: Self.height, alignment: .leading)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
            }
            .buttonStyle(.plain)
        }
    }
}
