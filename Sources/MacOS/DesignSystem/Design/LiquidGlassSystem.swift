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

// MARK: - Minimalist macOS 26/27 Neutral Glass Primitives (zalolite-aligned)

struct NativeGlass<S: Shape>: ViewModifier {
    let shape: S
    var clear: Bool = false

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @ViewBuilder
    func body(content: Content) -> some View {
        if !liquidGlassEnabled || reduceTransparency {
            content.background(
                colorScheme == .dark
                    ? Color(white: 0.20)
                    : Color(red: 0.89, green: 0.90, blue: 0.92),
                in: shape
            )
        } else if #available(macOS 26.0, *) {
            content.glassEffect(clear ? .clear : .regular, in: shape)
        } else {
            content.background {
                shape.fill(clear ? AnyShapeStyle(.ultraThinMaterial) : AnyShapeStyle(.regularMaterial))
                    .overlay {
                        shape.fill(
                            (colorScheme == .dark ? Color.black : Color.white)
                                .opacity(colorScheme == .dark ? 0.18 : 0.42)
                        )
                    }
            }
        }
    }
}

struct ReadableGlassSurface<S: InsettableShape>: ViewModifier {
    let shape: S
    var isFocused: Bool = false
    var accent: Color = .accentColor

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        let borderColor: Color = isFocused
            ? accent.opacity(0.60)
            : Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.10)

        Group {
            if !liquidGlassEnabled || reduceTransparency {
                content
                    .background(MessengerSolidPalette.input(for: colorScheme), in: shape)
                    .overlay {
                        if isFocused {
                            shape.strokeBorder(borderColor, lineWidth: 1.15)
                                .allowsHitTesting(false)
                        }
                    }
            } else {
                content
                    .modifier(NativeGlass(shape: shape))
                    .background(
                        Color(nsColor: .textBackgroundColor)
                            .opacity(colorScheme == .dark ? 0.58 : 0.62),
                        in: shape
                    )
                    .overlay {
                        shape.strokeBorder(borderColor, lineWidth: isFocused ? 1.15 : 0.75)
                            .allowsHitTesting(false)
                    }
            }
        }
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
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    #if DEBUG && INJECTION
    @ObservedObject var injection = InjectionObserver.shared
    #endif

    var body: some View {
        Button(action: action) {
            SolarIcon(name: .close, size: iconSize)
                .foregroundStyle(.primary.opacity(isHovering ? 0.95 : 0.72))
                .frame(width: size, height: size)
                .modifier(NativeGlass(shape: Circle()))
                .overlay {
                    if isHovering {
                        Circle().fill(Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.07))
                    }
                }
                .overlay {
                    if liquidGlassEnabled && !reduceTransparency {
                        Circle()
                            .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.08), lineWidth: 0.75)
                    }
                }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .help(accessibilityLabelText)
        .accessibilityLabel(accessibilityLabelText)
    }
}

// MARK: - Minimalist Neutral Backdrop

struct LiquidGlassBackground: View {
    var accent: Color = Color(red: 0.00, green: 0.52, blue: 1.00)
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    #if DEBUG && INJECTION
    @ObservedObject var injection = InjectionObserver.shared
    #endif

    var body: some View {
        Group {
            if liquidGlassEnabled && !reduceTransparency {
                ZStack {
                    Rectangle().fill(.ultraThinMaterial)
                    (colorScheme == .dark ? Color(white: 0.20) : Color(white: 0.95))
                        .opacity(0.10)
                }
            } else {
                colorScheme == .dark ? Color(white: 0.105) : Color(white: 0.92)
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}

// MARK: - Frosted Squircle Surface (Neutral White / Dark Glass)

struct FrostedSquircleModifier: ViewModifier {
    let cornerRadius: CGFloat
    let tint: Color?
    let shadowRadius: CGFloat
    let shadowY: CGFloat

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

        Group {
            if liquidGlassEnabled && !reduceTransparency {
                content
                    .modifier(NativeGlass(shape: shape))
                    .clipShape(shape)
                    .overlay {
                        shape.strokeBorder(
                            Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.08),
                            lineWidth: 0.75
                        )
                        .allowsHitTesting(false)
                    }
                    .shadow(
                        color: Color.black.opacity(colorScheme == .dark ? 0.24 : 0.08),
                        radius: shadowRadius,
                        y: shadowY
                    )
            } else {
                content
                    .background(
                        shape.fill(colorScheme == .dark ? Color(white: 0.155) : Color.white)
                    )
                    .clipShape(shape)
                    .overlay {
                        shape.strokeBorder(
                            Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.08),
                            lineWidth: 0.75
                        )
                        .allowsHitTesting(false)
                    }
                    .shadow(
                        color: Color.black.opacity(colorScheme == .dark ? 0.24 : 0.06),
                        radius: shadowRadius,
                        y: shadowY
                    )
            }
        }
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
                    tint: nil,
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
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        let shape = Capsule()
        let strokeColor: Color = selected
            ? Color.primary.opacity(colorScheme == .dark ? 0.28 : 0.18)
            : Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.09)

        Group {
            if liquidGlassEnabled && !reduceTransparency {
                content
                    .modifier(NativeGlass(shape: shape))
                    .overlay {
                        if selected {
                            shape.fill(
                                (colorScheme == .dark ? Color.white : Color.white)
                                    .opacity(colorScheme == .dark ? 0.12 : 0.55)
                            )
                            .allowsHitTesting(false)
                        }
                    }
                    .clipShape(shape)
                    .overlay {
                        shape.strokeBorder(strokeColor, lineWidth: 0.75)
                            .allowsHitTesting(false)
                    }
            } else {
                content
                    .background(
                        selected
                            ? Color.primary.opacity(colorScheme == .dark ? 0.16 : 0.08)
                            : Color(nsColor: .controlBackgroundColor),
                        in: shape
                    )
                    .clipShape(shape)
            }
        }
    }
}

// MARK: - Squircle Glass Input Container & TextFieldStyle

struct LiquidGlassInputContainerModifier: ViewModifier {
    let cornerRadius: CGFloat
    var cornerStyle: RoundedCornerStyle = .continuous
    let isFocused: Bool
    let accent: Color

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: cornerStyle)
        content
            .modifier(ReadableGlassSurface(shape: shape, isFocused: isFocused, accent: accent))
            .clipShape(shape)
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
            .padding(.vertical, 4)
            .frame(height: cornerRadius * 2)
            .modifier(ReadableGlassSurface(shape: shape, isFocused: false, accent: accent))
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
            .background(accent, in: shape)
            .overlay {
                if liquidGlassEnabled {
                    shape.strokeBorder(Color.white.opacity(0.22), lineWidth: 0.75)
                }
            }
            .opacity(configuration.isPressed ? 0.88 : 1.0)
            .scaleEffect(configuration.isPressed ? 0.985 : 1.0)
            .animation(.easeOut(duration: 0.14), value: configuration.isPressed)
    }
}

struct LiquidGlassSecondaryButtonStyle: ButtonStyle {
    var cornerRadius: CGFloat = 14
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        configuration.label
            .font(.googleSans(size: 13.5, weight: .medium))
            .foregroundStyle(.primary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .padding(.horizontal, 14)
            .modifier(NativeGlass(shape: shape))
            .overlay {
                if liquidGlassEnabled && !reduceTransparency {
                    shape.strokeBorder(
                        Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.10),
                        lineWidth: 0.75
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
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        configuration.label
            .font(.googleSans(size: 12.5, weight: .medium))
            .foregroundStyle(accent == nil ? Color.primary : Color.white)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background {
                if let accent {
                    shape.fill(accent)
                } else {
                    Color.clear.modifier(NativeGlass(shape: shape))
                }
            }
            .overlay {
                if liquidGlassEnabled && !reduceTransparency {
                    shape.strokeBorder(
                        accent == nil
                            ? Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.10)
                            : Color.white.opacity(0.24),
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
    func nativeGlass(_ radius: CGFloat = 20, clear: Bool = false) -> some View {
        modifier(NativeGlass(shape: RoundedRectangle(cornerRadius: radius, style: .continuous), clear: clear))
    }

    func nativeGlass<S: Shape>(in shape: S, clear: Bool = false) -> some View {
        modifier(NativeGlass(shape: shape, clear: clear))
    }

    func readableGlassSurface(
        cornerRadius: CGFloat = 22,
        isFocused: Bool = false,
        accent: Color = .accentColor
    ) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return modifier(ReadableGlassSurface(shape: shape, isFocused: isFocused, accent: accent))
            .clipShape(shape)
    }

    @ViewBuilder
    func glassGroup(spacing: CGFloat = 8) -> some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) { self }
        } else {
            self
        }
    }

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
