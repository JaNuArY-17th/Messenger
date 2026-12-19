import SwiftUI

/// Unified surface styling for floating chat overlays (reaction picker bar,
/// hover timestamp pill, and action menu) across Liquid Glass / Solid and Dark / Light modes.
struct MessengerFloatingPanelModifier<S: InsettableShape>: ViewModifier {
    let shape: S
    var shadowRadius: CGFloat = 10
    var shadowY: CGFloat = 3

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled

    func body(content: Content) -> some View {
        content
            .background {
                if liquidGlassEnabled {
                    shape
                        .fill(.ultraThinMaterial)
                        .overlay {
                            shape.fill(
                                colorScheme == .dark
                                    ? Color.black.opacity(0.35)
                                    : Color.white.opacity(0.45)
                            )
                        }
                } else {
                    shape.fill(
                        colorScheme == .dark
                            ? Color(red: 0.18, green: 0.18, blue: 0.20)
                            : Color(white: 0.97)
                    )
                }
            }
            .overlay {
                if liquidGlassEnabled {
                    shape
                        .strokeBorder(
                            Color.white.opacity(colorScheme == .dark ? 0.18 : 0.55),
                            lineWidth: 0.75
                        )
                        .allowsHitTesting(false)
                }
            }
            .shadow(
                color: .black.opacity(
                    liquidGlassEnabled
                        ? (colorScheme == .dark ? 0.34 : 0.14)
                        : (colorScheme == .dark ? 0.32 : 0.12)
                ),
                radius: shadowRadius,
                y: shadowY
            )
    }
}

extension View {
    func messengerFloatingPanel<S: InsettableShape>(
        _ shape: S,
        shadowRadius: CGFloat = 10,
        shadowY: CGFloat = 3
    ) -> some View {
        modifier(MessengerFloatingPanelModifier(shape: shape, shadowRadius: shadowRadius, shadowY: shadowY))
    }
}
