import SwiftUI

/// Messenger's color logo, rendered from the bundled vector PDF.
struct MessengerBubbleLogo: View {
    var size: CGFloat = 18
    @MainActor private static let logo = NativeResourceLoader.loadImage(named: "provider-messenger-color", ext: "pdf")

    #if DEBUG && INJECTION
    @ObservedObject var injection = InjectionObserver.shared
    #endif

    var body: some View {
        Group {
            if let logo = Self.logo {
                Image(nsImage: logo)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
            } else {
                SolarIcon(name: .chatRound, size: size)
                    .foregroundStyle(
                        LinearGradient(
                            colors: [
                                Color(red: 0.00, green: 0.62, blue: 1.00),
                                Color(red: 0.24, green: 0.36, blue: 1.00),
                                Color(red: 0.63, green: 0.20, blue: 1.00),
                                Color(red: 1.00, green: 0.32, blue: 0.50)
                            ],
                            startPoint: .bottomLeading,
                            endPoint: .topTrailing
                        )
                    )
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
