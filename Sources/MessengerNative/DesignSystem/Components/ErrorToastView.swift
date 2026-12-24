import SwiftUI

struct ErrorToastView: View {
    let message: String
    let onDismiss: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled

    private var softRed: Color {
        colorScheme == .dark
            ? Color(red: 0.68, green: 0.24, blue: 0.25)
            : Color(red: 0.78, green: 0.28, blue: 0.28)
    }

    var body: some View {
        let card = HStack(alignment: .center, spacing: 10) {
            SolarIcon(name: .dangerTriangle, size: 15)
                .foregroundStyle(Color.white)

            Text(message)
                .font(.googleSans(size: 12.5, weight: .medium))
                .foregroundStyle(Color.white)
                .multilineTextAlignment(.leading)
                .lineLimit(3)

            Button(action: onDismiss) {
                SolarIcon(name: .closeCircle, size: 15)
                    .foregroundStyle(Color.white.opacity(0.82))
            }
            .buttonStyle(.plain)
            .help("Dismiss")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .frame(maxWidth: 360, alignment: .leading)

        Group {
            if liquidGlassEnabled {
                card
                    .background(softRed.opacity(colorScheme == .dark ? 0.58 : 0.68))
                    .liquidGlassSurface(
                        cornerRadius: 14,
                        tint: softRed,
                        isInteractive: true,
                        shadowRadius: 16,
                        shadowY: 8
                    )
            } else {
                card
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(softRed)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(Color.white.opacity(colorScheme == .dark ? 0.14 : 0.22), lineWidth: 1)
                    )
                    .shadow(
                        color: Color.black.opacity(colorScheme == .dark ? 0.42 : 0.16),
                        radius: 14,
                        x: 0,
                        y: 6
                    )
            }
        }
    }
}

struct ErrorToastOverlayModifier: ViewModifier {
    let message: String?
    let onDismiss: () -> Void

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottomTrailing) {
                if let message {
                    ErrorToastView(message: message, onDismiss: onDismiss)
                        .padding(.trailing, 20)
                        .padding(.bottom, 20)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .animation(.spring(response: 0.28, dampingFraction: 0.86), value: message)
            .task(id: message) {
                guard let current = message else { return }
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled, message == current else { return }
                onDismiss()
            }
    }
}

extension View {
    func errorToast(message: String?, onDismiss: @escaping () -> Void) -> some View {
        modifier(ErrorToastOverlayModifier(message: message, onDismiss: onDismiss))
    }
}
