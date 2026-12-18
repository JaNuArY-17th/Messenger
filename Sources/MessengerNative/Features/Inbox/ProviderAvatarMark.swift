import SwiftUI

/// Logo nền tảng, vẽ trực tiếp, không có viền hay nền phía sau.
struct ProviderAvatarMark: View {
    let provider: MessagingProviderID
    let size: CGFloat

    var body: some View {
        ProviderMark(provider: provider, size: size)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

extension View {
    /// Đục avatar theo silhouette của logo (nở ra `gap`), rồi vẽ logo đè lên.
    /// Phần gap trong suốt thật, nên thấy màu nền của row phía sau.
    @ViewBuilder
    func providerBadgeCutout(
        provider: MessagingProviderID?,
        markSize: CGFloat,
        offset: CGSize,
        gap: CGFloat = 2
    ) -> some View {
        if let provider {
            self
                .mask {
                    Rectangle()
                        .overlay {
                            ProviderCutoutShape(provider: provider, markSize: markSize, gap: gap)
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

/// Silhouette logo được "dilate" bằng cách vẽ nhiều bản sao lệch theo vòng tròn bán kính `gap`.
/// Bám đúng viền logo (tròn, bo góc...) thay vì chỉ phóng to.
private struct ProviderCutoutShape: View {
    let provider: MessagingProviderID
    let markSize: CGFloat
    let gap: CGFloat
    private let steps = 16

    var body: some View {
        ZStack {
            ProviderMark(provider: provider, size: markSize)
            ForEach(0..<steps, id: \.self) { i in
                let angle = Double(i) / Double(steps) * 2 * .pi
                ProviderMark(provider: provider, size: markSize)
                    .offset(x: CGFloat(cos(angle)) * gap, y: CGFloat(sin(angle)) * gap)
            }
        }
        .frame(width: markSize, height: markSize)
    }
}