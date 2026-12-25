import AppKit
import SwiftUI

func inboxHoverOverlayColor(isSelected: Bool, selectionColor: Color, liquidGlassEnabled: Bool, colorScheme: ColorScheme) -> Color {
    let appearance = NSAppearance(named: colorScheme == .dark ? .darkAqua : .aqua)
    var base = NSColor(white: colorScheme == .dark ? 0.155 : 1.0, alpha: 1.0)
    var tint = isSelected
        ? NSColor(selectionColor)
        : NSColor(white: colorScheme == .dark ? 1.0 : 0.0, alpha: 1.0)
    appearance?.performAsCurrentDrawingAppearance {
        if let resolvedBase = base.usingColorSpace(.sRGB) { base = resolvedBase }
        if let resolvedTint = tint.usingColorSpace(.sRGB) { tint = resolvedTint }
    }
    let amount: CGFloat = isSelected
        ? (liquidGlassEnabled ? (colorScheme == .dark ? 0.22 : 0.26) : (colorScheme == .dark ? 0.18 : 0.22))
        : (colorScheme == .dark ? 0.07 : 0.16)
    return Color(nsColor: base.blended(withFraction: amount, of: tint) ?? base)
}

/// Shared hover treatment for conversation actions in every inbox.
struct InboxHoverActionsOverlay: View {
    let isVisible: Bool
    let overlayColor: Color
    let onOpen: (CGPoint) -> Void
    private let menuDiameter: CGFloat = 30
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .trailing) {
                Rectangle().fill(overlayColor)
                    .frame(width: menuDiameter * 3)
                    .mask {
                        LinearGradient(
                            stops: [
                                .init(color: .clear, location: 0.0),
                                .init(color: .black.opacity(colorScheme == .dark ? 0.7 : 0.85), location: 0.52),
                                .init(color: .black, location: 1.0)
                            ],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    }
                    .scaleEffect(x: isVisible ? 1 : 0, y: 1, anchor: .trailing)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: isVisible)
                    .allowsHitTesting(false)

                Button {
                    let frame = geometry.frame(in: .global)
                    onOpen(CGPoint(x: frame.maxX - 244, y: frame.maxY + 4))
                } label: {
                    SolarIcon(name: .menuDots, size: 16)
                        .foregroundStyle(colorScheme == .dark ? Color(white: 0.15) : Color.white)
                        .frame(width: menuDiameter, height: menuDiameter)
                        .background { menuButtonSurface }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n(language: AppLanguage(rawValue: UserDefaults.standard.string(forKey: SettingsService.PrefKey.appLanguage) ?? "") ?? .system).inbox.chatActions)
                .scaleEffect(isVisible ? 1 : 0.72)
                .opacity(isVisible ? 1 : 0)
                .animation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.72).delay(isVisible ? 0.10 : 0), value: isVisible)
                .allowsHitTesting(isVisible)
                .accessibilityHidden(!isVisible)
                .padding(.trailing, 7)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
        }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    @ViewBuilder
    private var menuButtonSurface: some View {
        if liquidGlassEnabled {
            Color.clear
                .nativeGlass(in: Circle())
                .overlay {
                    Circle().strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.18 : 0.12), lineWidth: 0.75)
                }
                .shadow(color: .black.opacity(0.16), radius: 3, y: 1)
        } else {
            Circle()
                .fill(Color(white: colorScheme == .dark ? 0.72 : 0.58))
                .overlay {
                    Circle().strokeBorder(
                        colorScheme == .dark ? Color.white.opacity(0.5) : Color.black.opacity(0.22),
                        lineWidth: 0.75
                    )
                }
                .shadow(color: .black.opacity(0.12), radius: 3, y: 1)
        }
    }
}
