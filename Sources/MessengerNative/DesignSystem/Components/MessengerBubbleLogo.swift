import SwiftUI

/// Solar Bold chat mark used in the window toolbar.
struct MessengerBubbleLogo: View {
    var size: CGFloat = 18
    @MainActor private static let logo = NativeResourceLoader.loadImage(named: "messenger-logo", ext: "png")

    #if DEBUG && INJECTION
    @ObservedObject var injection = InjectionObserver.shared
    #endif

    var body: some View {
        Group {
            if let logo = Self.logo {
                Image(nsImage: logo)
                    .resizable()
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
