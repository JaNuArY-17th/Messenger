import SwiftUI

private struct LiquidGlassEnabledKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    var liquidGlassEnabled: Bool {
        get { self[LiquidGlassEnabledKey.self] }
        set { self[LiquidGlassEnabledKey.self] = newValue }
    }
}

enum AppearanceColorScheme: String, CaseIterable, Identifiable {
    case system
    case light
    case dark

    var id: String { rawValue }
    var title: String { rawValue.capitalized }

    var preferredColorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

enum MessengerSolidPalette {
    static func input(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark
            ? Color(red: 0.22, green: 0.22, blue: 0.22)
            : Color(red: 0.90, green: 0.91, blue: 0.93)
    }
}

struct CloseCircleButton: View {
    var size: CGFloat = 28
    var iconSize: CGFloat = 12
    var accessibilityLabelText: String = "Close"
    let action: () -> Void

    @State private var isHovering = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled

    #if DEBUG && INJECTION
    @ObservedObject var injection = InjectionObserver.shared
    #endif

    var body: some View {
        Button(action: action) {
            SolarIcon(name: .close, size: iconSize)
                .foregroundStyle(.primary.opacity(isHovering ? 0.95 : 0.72))
                .frame(width: size, height: size)
                .background(backgroundFill, in: Circle())
                .overlay {
                    if liquidGlassEnabled {
                        Circle()
                            .strokeBorder(Color.white.opacity(colorScheme == .dark ? 0.16 : 0.40), lineWidth: 0.75)
                    }
                }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .help(accessibilityLabelText)
        .accessibilityLabel(accessibilityLabelText)
    }

    private var backgroundFill: Color {
        let baseOpacity: Double = colorScheme == .dark ? 0.13 : 0.08
        let hoverOpacity: Double = colorScheme == .dark ? 0.21 : 0.14
        return Color.primary.opacity(isHovering ? hoverOpacity : baseOpacity)
    }
}

// MARK: - Ambient Liquid Glass Backdrop

struct LiquidGlassBackground: View {
    var accent: Color = Color(red: 0.00, green: 0.52, blue: 1.00)
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled

    #if DEBUG && INJECTION
    @ObservedObject var injection = InjectionObserver.shared
    #endif

    var body: some View {
        Group {
            if liquidGlassEnabled {
                glassBackground
            } else {
                Color(nsColor: .windowBackgroundColor)
            }
        }
        .ignoresSafeArea()
    }

    private var glassBackground: some View {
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
    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled

    func body(content: Content) -> some View {
        let style = SquircleSurfaceStyle(cornerRadius: cornerRadius, colorScheme: colorScheme)
        let shape = style.shape

        Group {
            if liquidGlassEnabled {
                glassContent(content, style: style, shape: shape)
            } else {
                content
                    .background(shape.fill(Color(nsColor: .controlBackgroundColor)))
                    .clipShape(shape)
            }
        }
    }

    private func glassContent(_ content: Content, style: SquircleSurfaceStyle, shape: RoundedRectangle) -> some View {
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

    func body(content: Content) -> some View {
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

// MARK: - Liquid Glass Pill

struct LiquidGlassPillModifier: ViewModifier {
    let selected: Bool
    let accent: Color

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled

    func body(content: Content) -> some View {
        let strokeColor: Color = selected
            ? accent.opacity(colorScheme == .dark ? 0.55 : 0.40)
            : Color.white.opacity(colorScheme == .dark ? 0.18 : 0.45)

        Group {
            if liquidGlassEnabled {
                glassPillContent(content, strokeColor: strokeColor)
            } else {
                content
                    .background(Color(nsColor: .controlBackgroundColor))
                    .clipShape(Capsule())
            }
        }
    }

    private func glassPillContent(_ content: Content, strokeColor: Color) -> some View {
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

// MARK: - Squircle Glass Input Container & TextFieldStyle

struct LiquidGlassInputContainerModifier: ViewModifier {
    let cornerRadius: CGFloat
    var cornerStyle: RoundedCornerStyle = .continuous
    let isFocused: Bool
    let accent: Color

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: cornerStyle)
        let borderColor: Color = isFocused
            ? accent.opacity(0.65)
            : Color.white.opacity(colorScheme == .dark ? 0.16 : 0.48)

        Group {
            if liquidGlassEnabled {
                glassInputContent(content, shape: shape, borderColor: borderColor)
            } else {
                content
                    .background(shape.fill(MessengerSolidPalette.input(for: colorScheme)))
                    .clipShape(shape)
            }
        }
    }

    private func glassInputContent(_ content: Content, shape: RoundedRectangle, borderColor: Color) -> some View {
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
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled

    func _body(configuration: TextField<Self._Label>) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        configuration
            .textFieldStyle(.plain)
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
            .frame(height: cornerRadius * 2)
            .background {
                if liquidGlassEnabled {
                    shape.fill(.thinMaterial)
                } else {
                    shape.fill(MessengerSolidPalette.input(for: colorScheme))
                }
            }
            .overlay {
                if liquidGlassEnabled {
                    shape.strokeBorder(Color.white.opacity(0.28), lineWidth: 0.8)
                        .allowsHitTesting(false)
                }
            }
    }
}

// MARK: - Squircle Glass Buttons

struct LiquidGlassPrimaryButtonStyle: ButtonStyle {
    var accent: Color = Color(red: 0.00, green: 0.52, blue: 1.00)
    var cornerRadius: CGFloat = 14
    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        configuration.label
            .font(.googleSans(size: 14, weight: .semibold))
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 11)
            .padding(.horizontal, 16)
            .background {
                if liquidGlassEnabled {
                    LinearGradient(
                        colors: [accent.opacity(0.95), accent],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ).clipShape(shape)
                } else {
                    accent.clipShape(shape)
                }
            }
            .overlay {
                if liquidGlassEnabled {
                    shape.strokeBorder(
                        LinearGradient(
                            colors: [Color.white.opacity(0.45), Color.white.opacity(0.08)],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 0.8
                    )
                }
            }
            .shadow(color: liquidGlassEnabled ? accent.opacity(configuration.isPressed ? 0.15 : 0.30) : .clear, radius: configuration.isPressed ? 4 : 10, y: configuration.isPressed ? 2 : 5)
            .scaleEffect(configuration.isPressed ? 0.985 : 1.0)
            .animation(.easeOut(duration: 0.14), value: configuration.isPressed)
    }
}

struct LiquidGlassSecondaryButtonStyle: ButtonStyle {
    var cornerRadius: CGFloat = 14
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        configuration.label
            .font(.googleSans(size: 13.5, weight: .medium))
            .foregroundStyle(.primary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .padding(.horizontal, 14)
            .background(liquidGlassEnabled ? AnyShapeStyle(.ultraThinMaterial) : AnyShapeStyle(Color(nsColor: .controlBackgroundColor)), in: shape)
            .overlay {
                if liquidGlassEnabled {
                    shape.strokeBorder(
                        Color.white.opacity(colorScheme == .dark ? 0.20 : 0.50),
                        lineWidth: 0.8
                    )
                }
            }
            .scaleEffect(configuration.isPressed ? 0.985 : 1.0)
            .animation(.easeOut(duration: 0.14), value: configuration.isPressed)
    }
}

struct LiquidGlassCompactButtonStyle: ButtonStyle {
    var accent: Color? = nil
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        configuration.label
            .font(.googleSans(size: 12.5, weight: .medium))
            .foregroundStyle(accent == nil ? Color.primary : Color.white)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background {
                if liquidGlassEnabled {
                    ZStack {
                        shape.fill(.thinMaterial)
                        if let accent { shape.fill(accent.opacity(colorScheme == .dark ? 0.72 : 0.84)) }
                    }
                } else {
                    shape.fill(accent ?? Color(nsColor: .controlBackgroundColor))
                }
            }
            .overlay {
                if liquidGlassEnabled {
                    shape.strokeBorder(
                        Color.white.opacity(accent == nil ? (colorScheme == .dark ? 0.18 : 0.44) : 0.58),
                        lineWidth: 0.75
                    )
                    .allowsHitTesting(false)
                }
            }
            .opacity(isEnabled ? 1 : 0.52)
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(.easeOut(duration: 0.13), value: configuration.isPressed)
    }
}

// MARK: - View Extensions

extension View {
    func frostedSquircleSurface(
        cornerRadius: CGFloat = 14,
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
        cornerRadius: CGFloat = 14,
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
        cornerStyle: RoundedCornerStyle = .continuous,
        isFocused: Bool = false,
        accent: Color = .accentColor
    ) -> some View {
        modifier(
            LiquidGlassInputContainerModifier(
                cornerRadius: cornerRadius,
                cornerStyle: cornerStyle,
                isFocused: isFocused,
                accent: accent
            )
        )
    }

    func liquidGlassSingleLineInput(
        cornerRadius: CGFloat = 14,
        isFocused: Bool = false,
        accent: Color = .accentColor
    ) -> some View {
        frame(height: cornerRadius * 2)
            .liquidGlassInputContainer(cornerRadius: cornerRadius, isFocused: isFocused, accent: accent)
    }
}
