import SwiftUI

// MARK: - Ambient Liquid Glass Backdrop

struct LiquidGlassBackground: View {
    var accent: Color = Color(red: 0.00, green: 0.52, blue: 1.00)
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            Rectangle()
                .fill(.ultraThinMaterial)

            if colorScheme == .dark {
                Color(red: 0.05, green: 0.06, blue: 0.09).opacity(0.62)
            } else {
                Color(red: 0.94, green: 0.96, blue: 0.99).opacity(0.58)
            }

            GeometryReader { geo in
                ZStack {
                    RadialGradient(
                        colors: [
                            accent.opacity(colorScheme == .dark ? 0.22 : 0.14),
                            accent.opacity(0.0)
                        ],
                        center: .topLeading,
                        startRadius: 20,
                        endRadius: max(geo.size.width, geo.size.height) * 0.72
                    )

                    RadialGradient(
                        colors: [
                            Color.indigo.opacity(colorScheme == .dark ? 0.18 : 0.10),
                            Color.purple.opacity(colorScheme == .dark ? 0.08 : 0.04),
                            Color.clear
                        ],
                        center: .bottomTrailing,
                        startRadius: 20,
                        endRadius: max(geo.size.width, geo.size.height) * 0.68
                    )

                    RadialGradient(
                        colors: [
                            Color.cyan.opacity(colorScheme == .dark ? 0.10 : 0.08),
                            Color.clear
                        ],
                        center: UnitPoint(x: 0.52, y: 0.14),
                        startRadius: 10,
                        endRadius: max(geo.size.width, geo.size.height) * 0.50
                    )
                }
            }
            .allowsHitTesting(false)
        }
        .ignoresSafeArea()
    }
}

// MARK: - Squircle Surface Styling Helpers

private struct SquircleSurfaceStyle {
    let cornerRadius: CGFloat
    let colorScheme: ColorScheme

    var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    }

    var rimGradient: LinearGradient {
        LinearGradient(
            colors: [
                Color.white.opacity(colorScheme == .dark ? 0.34 : 0.70),
                Color.white.opacity(colorScheme == .dark ? 0.07 : 0.16),
                Color.white.opacity(colorScheme == .dark ? 0.18 : 0.38)
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    var innerSheen: LinearGradient {
        LinearGradient(
            colors: [
                Color.white.opacity(colorScheme == .dark ? 0.08 : 0.30),
                Color.clear
            ],
            startPoint: .top,
            endPoint: .center
        )
    }
}

// MARK: - Frosted Squircle Surface (No Edge Refraction)

struct FrostedSquircleModifier: ViewModifier {
    let cornerRadius: CGFloat
    let tint: Color?
    let shadowRadius: CGFloat
    let shadowY: CGFloat

    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let style = SquircleSurfaceStyle(cornerRadius: cornerRadius, colorScheme: colorScheme)
        let shape = style.shape

        content
            .background {
                ZStack {
                    shape.fill(.ultraThinMaterial)
                    if let tint {
                        shape.fill(tint.opacity(colorScheme == .dark ? 0.14 : 0.10))
                    }
                    shape.fill(style.innerSheen)
                }
            }
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(style.rimGradient, lineWidth: 0.85)
                    .allowsHitTesting(false)
            }
            .shadow(
                color: Color.black.opacity(colorScheme == .dark ? 0.30 : 0.12),
                radius: shadowRadius,
                y: shadowY
            )
    }
}

// MARK: - Squircle Liquid Glass Surface

struct SquircleGlassModifier: ViewModifier {
    let cornerRadius: CGFloat
    let tint: Color?
    let isInteractive: Bool
    let shadowRadius: CGFloat
    let shadowY: CGFloat

    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let style = SquircleSurfaceStyle(cornerRadius: cornerRadius, colorScheme: colorScheme)
        let shape = style.shape

        if #available(macOS 26.0, *) {
            content
                .background {
                    if let tint {
                        shape.fill(tint.opacity(colorScheme == .dark ? 0.14 : 0.10))
                    }
                }
                .glassEffect(isInteractive ? .regular.interactive() : .regular, in: shape)
                .overlay {
                    shape.strokeBorder(style.rimGradient, lineWidth: 0.75)
                        .allowsHitTesting(false)
                }
                .shadow(
                    color: Color.black.opacity(colorScheme == .dark ? 0.28 : 0.10),
                    radius: shadowRadius,
                    y: shadowY
                )
        } else {
            content
                .modifier(
                    FrostedSquircleModifier(
                        cornerRadius: cornerRadius,
                        tint: tint,
                        shadowRadius: shadowRadius,
                        shadowY: shadowY
                    )
                )
        }
    }
}

// MARK: - Liquid Glass Pill

struct LiquidGlassPillModifier: ViewModifier {
    let selected: Bool
    let accent: Color

    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let strokeColor: Color = selected
            ? accent.opacity(colorScheme == .dark ? 0.55 : 0.40)
            : Color.white.opacity(colorScheme == .dark ? 0.18 : 0.45)

        if #available(macOS 26.0, *) {
            content
                .background {
                    if selected {
                        Capsule().fill(accent.opacity(colorScheme == .dark ? 0.24 : 0.16))
                    }
                }
                .glassEffect(.regular, in: Capsule())
                .overlay {
                    Capsule()
                        .strokeBorder(strokeColor, lineWidth: 0.75)
                        .allowsHitTesting(false)
                }
        } else {
            content
                .background {
                    ZStack {
                        Capsule().fill(.ultraThinMaterial)
                        if selected {
                            Capsule().fill(accent.opacity(colorScheme == .dark ? 0.24 : 0.16))
                        } else {
                            Capsule().fill(Color.primary.opacity(colorScheme == .dark ? 0.05 : 0.03))
                        }
                    }
                }
                .clipShape(Capsule())
                .overlay {
                    Capsule()
                        .strokeBorder(strokeColor, lineWidth: 0.75)
                        .allowsHitTesting(false)
                }
        }
    }
}

// MARK: - Squircle Glass Input Container & TextFieldStyle

struct LiquidGlassInputContainerModifier: ViewModifier {
    let cornerRadius: CGFloat
    let isFocused: Bool
    let accent: Color

    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let borderColor: Color = isFocused
            ? accent.opacity(0.65)
            : Color.white.opacity(colorScheme == .dark ? 0.16 : 0.48)

        content
            .background {
                ZStack {
                    shape.fill(.thinMaterial)
                    shape.fill(Color.primary.opacity(colorScheme == .dark ? 0.06 : 0.03))
                }
            }
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(borderColor, lineWidth: isFocused ? 1.25 : 0.8)
                    .allowsHitTesting(false)
            }
    }
}

struct LiquidGlassTextFieldStyle: TextFieldStyle {
    var cornerRadius: CGFloat = 14
    var accent: Color = .accentColor

    func _body(configuration: TextField<Self._Label>) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        configuration
            .textFieldStyle(.plain)
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(.thinMaterial, in: shape)
            .overlay {
                shape.strokeBorder(Color.white.opacity(0.28), lineWidth: 0.8)
                    .allowsHitTesting(false)
            }
    }
}

// MARK: - Squircle Glass Buttons

struct LiquidGlassPrimaryButtonStyle: ButtonStyle {
    var accent: Color = Color(red: 0.00, green: 0.52, blue: 1.00)
    var cornerRadius: CGFloat = 14

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        configuration.label
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 11)
            .padding(.horizontal, 16)
            .background(
                LinearGradient(
                    colors: [accent.opacity(0.95), accent],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                in: shape
            )
            .overlay {
                shape.strokeBorder(
                    LinearGradient(
                        colors: [Color.white.opacity(0.45), Color.white.opacity(0.08)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.8
                )
            }
            .shadow(color: accent.opacity(configuration.isPressed ? 0.15 : 0.30), radius: configuration.isPressed ? 4 : 10, y: configuration.isPressed ? 2 : 5)
            .scaleEffect(configuration.isPressed ? 0.985 : 1.0)
            .animation(.easeOut(duration: 0.14), value: configuration.isPressed)
    }
}

struct LiquidGlassSecondaryButtonStyle: ButtonStyle {
    var cornerRadius: CGFloat = 14
    @Environment(\.colorScheme) private var colorScheme

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        configuration.label
            .font(.system(size: 13.5, weight: .medium))
            .foregroundStyle(.primary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .padding(.horizontal, 14)
            .background(.ultraThinMaterial, in: shape)
            .overlay {
                shape.strokeBorder(
                    Color.white.opacity(colorScheme == .dark ? 0.20 : 0.50),
                    lineWidth: 0.8
                )
            }
            .scaleEffect(configuration.isPressed ? 0.985 : 1.0)
            .animation(.easeOut(duration: 0.14), value: configuration.isPressed)
    }
}

// MARK: - View Extensions

extension View {
    func frostedSquircleSurface(
        cornerRadius: CGFloat = 22,
        tint: Color? = nil,
        shadowRadius: CGFloat = 14,
        shadowY: CGFloat = 6
    ) -> some View {
        modifier(
            FrostedSquircleModifier(
                cornerRadius: cornerRadius,
                tint: tint,
                shadowRadius: shadowRadius,
                shadowY: shadowY
            )
        )
    }

    func liquidGlassSurface(
        cornerRadius: CGFloat = 22,
        tint: Color? = nil,
        isInteractive: Bool = false,
        shadowRadius: CGFloat = 14,
        shadowY: CGFloat = 6
    ) -> some View {
        modifier(
            SquircleGlassModifier(
                cornerRadius: cornerRadius,
                tint: tint,
                isInteractive: isInteractive,
                shadowRadius: shadowRadius,
                shadowY: shadowY
            )
        )
    }

    func liquidGlassPill(selected: Bool = false, accent: Color = .accentColor) -> some View {
        modifier(LiquidGlassPillModifier(selected: selected, accent: accent))
    }

    func liquidGlassInputContainer(
        cornerRadius: CGFloat = 14,
        isFocused: Bool = false,
        accent: Color = .accentColor
    ) -> some View {
        modifier(
            LiquidGlassInputContainerModifier(
                cornerRadius: cornerRadius,
                isFocused: isFocused,
                accent: accent
            )
        )
    }
}
