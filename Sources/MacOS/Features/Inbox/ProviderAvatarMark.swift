import SwiftUI

/// Logo nền tảng, vẽ trực tiếp, không có viền hay nền phía sau.
struct ProviderAvatarMark: View {
    let provider: MessagingProviderID
    let size: CGFloat

    var body: some View {
        let renderSize = provider == .messenger ? size * 1.10 : size
        ProviderMark(provider: provider, size: renderSize)
            .frame(width: size, height: size)
            .clipShape(Circle())
            .accessibilityHidden(true)
    }
}

extension View {
    /// Đục avatar theo hình tròn của badge (nở ra `gap`), rồi vẽ badge tròn đè lên.
    /// Phần gap trong suốt thật, nên thấy màu nền của row phía sau.
    @ViewBuilder
    func providerBadgeCutout(
        provider: MessagingProviderID?,
        markSize: CGFloat,
        offset: CGSize,
        gap: CGFloat = 1
    ) -> some View {
        if let provider {
            self
                .mask {
                    Rectangle()
                        .overlay {
                            ProviderCutoutShape(markSize: markSize, gap: gap)
                                .offset(offset)
                                .blendMode(.destinationOut)
                        }
                        .compositingGroup()
                }
                .overlay {
                    ProviderAvatarMark(provider: provider, size: markSize)
                        .offset(offset)
                        .allowsHitTesting(false)
                }
        } else {
            self
        }
    }
}

/// Hình tròn cutout nở ra bán kính `gap` so với badge tròn.
private struct ProviderCutoutShape: View {
    let markSize: CGFloat
    let gap: CGFloat

    var body: some View {
        let cutoutSize = markSize + gap * 2
        Circle()
            .frame(width: cutoutSize, height: cutoutSize)
    }
}