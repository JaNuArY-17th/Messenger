import AppKit
import SwiftUI

struct CachedAvatarView: View {
    let urlString: String?
    let title: String
    let size: CGFloat

    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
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
                        .font(.system(size: size * 0.38, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .task(id: urlString) {
            guard let urlString, !urlString.isEmpty else {
                image = nil
                return
            }
            if let cached = NativeMediaCache.shared.cachedImage(for: urlString) {
                image = cached
                return
            }
            image = await NativeMediaCache.shared.loadImage(from: urlString)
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
    let onTap: () -> Void

    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: maxWidth, maxHeight: 280)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .onTapGesture(perform: onTap)
            } else {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(.quaternary)
                    .frame(width: 180, height: 120)
                    .overlay {
                        ProgressView().controlSize(.small)
                    }
            }
        }
        .task(id: urlString) {
            if let cached = NativeMediaCache.shared.cachedImage(for: urlString) {
                image = cached
                return
            }
            image = await NativeMediaCache.shared.loadImage(from: urlString)
        }
    }
}
