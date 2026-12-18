import SwiftUI

/// The translucent rim follows the platform mark's silhouette.
struct ProviderAvatarMark: View {
    let provider: MessagingProviderID
    let size: CGFloat
    private let rim: CGFloat = 1.5

    var body: some View {
        ProviderMark(provider: provider, size: size)
            .frame(width: size + rim * 2, height: size + rim * 2)
            .background {
                Color(nsColor: .windowBackgroundColor).opacity(0.78)
                    .mask { ProviderMark(provider: provider, size: size + rim * 2) }
            }
            .accessibilityHidden(true)
    }
}
