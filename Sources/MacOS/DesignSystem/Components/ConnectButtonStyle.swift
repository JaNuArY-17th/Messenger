import SwiftUI

struct ConnectButtonStyle: ButtonStyle {
    let tint: Color
    var fillsWidth = true
    var isSecondary = false
    var solidSecondaryFill = Color(nsColor: .controlBackgroundColor)
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.googleSans(size: ConnectFormMetrics.fontSize, weight: .semibold))
            .frame(height: ConnectFormMetrics.controlHeight)
            .foregroundStyle(isSecondary ? Color.primary : Color.white)
            .padding(.horizontal, 18)
            .frame(maxWidth: fillsWidth ? .infinity : nil)
            .background {
                if isSecondary {
                    if liquidGlassEnabled && !reduceTransparency {
                        Color.clear.modifier(NativeGlass(shape: Capsule()))
                    } else {
                        Capsule().fill(solidSecondaryFill)
                    }
                } else {
                    Capsule().fill(tint)
                }
            }
            .overlay {
                if liquidGlassEnabled && !reduceTransparency {
                    Capsule()
                        .strokeBorder(
                            isSecondary
                                ? Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.10)
                                : Color.white.opacity(0.24),
                            lineWidth: 0.75
                        )
                }
            }
            .opacity(configuration.isPressed ? 0.88 : 1)
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
            .animation(.easeOut(duration: 0.14), value: configuration.isPressed)
    }
}
