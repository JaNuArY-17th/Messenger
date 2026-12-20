import SwiftUI

struct ConnectButtonStyle: ButtonStyle {
    let tint: Color
    var fillsWidth = true
    var isSecondary = false
    var solidSecondaryFill = Color(nsColor: .controlBackgroundColor)
    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.googleSans(size: ConnectFormMetrics.fontSize, weight: .semibold))
            .frame(height: ConnectFormMetrics.controlHeight)
            .foregroundStyle(isSecondary ? Color.primary : Color.white)
            .padding(.horizontal, 18)
            .frame(maxWidth: fillsWidth ? .infinity : nil)
            .background {
                if isSecondary {
                    if liquidGlassEnabled {
                        Capsule().fill(.thinMaterial)
                    } else {
                        Capsule().fill(solidSecondaryFill)
                    }
                } else if liquidGlassEnabled {
                    Capsule()
                        .fill(.ultraThinMaterial)
                        .overlay {
                            Capsule().fill(
                                LinearGradient(
                                    colors: [tint.opacity(0.88), tint.opacity(0.68)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                        }
                } else {
                    Capsule().fill(tint)
                }
            }
            .overlay {
                if liquidGlassEnabled {
                    Capsule()
                        .strokeBorder(
                            LinearGradient(
                                colors: [Color.white.opacity(0.62), Color.white.opacity(0.13)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 0.9
                        )
                }
            }
            .shadow(color: liquidGlassEnabled && !isSecondary ? tint.opacity(configuration.isPressed ? 0.20 : 0.34) : .clear, radius: configuration.isPressed ? 5 : 12, y: configuration.isPressed ? 2 : 6)
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
            .animation(.easeOut(duration: 0.14), value: configuration.isPressed)
    }
}
