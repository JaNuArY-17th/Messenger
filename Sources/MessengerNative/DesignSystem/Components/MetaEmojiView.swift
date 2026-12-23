import SwiftUI

/// Renders a single Unicode emoji using the bundled Meta/Facebook sprite sheet,
/// automatically falling back to the system `Apple Color Emoji` font when unavailable.
struct MetaEmojiView: View {
    let emoji: String
    let size: CGFloat

    var body: some View {
        if let image = MetaEmojiStore.shared.image(for: emoji) {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(width: size, height: size)
                .accessibilityLabel(emoji)
        } else {
            Text(emoji)
                .font(.system(size: size))
                .frame(width: size, height: size)
        }
    }
}
