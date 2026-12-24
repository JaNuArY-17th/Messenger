import SwiftUI

/// Single-field 6-digit PIN input rendered as six masked boxes.
/// Keeping one `SecureField` avoids re-entrant `@FocusState` / `NSSecureTextView`
/// teardown crashes on macOS when typing the first digit.
struct E2EEPinInputView: View {
    @Binding var code: String
    let accent: Color
    let isDisabled: Bool
    var focusTrigger: Int = 0
    var boxWidth: CGFloat = 42
    var boxHeight: CGFloat = 48
    var boxSpacing: CGFloat = 8
    var cornerRadius: CGFloat = 12
    var onEdit: () -> Void = {}
    var onComplete: (String) -> Void

    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled
    @Environment(\.colorScheme) private var colorScheme
    @FocusState private var isFocused: Bool

    var body: some View {
        ZStack {
            SecureField("", text: pinBinding)
                .textFieldStyle(.plain)
                .font(.googleSans(size: 17, weight: .semibold))
                .focused($isFocused)
                .disabled(isDisabled)
                .opacity(0.015)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityLabel("6-digit PIN")

            HStack(spacing: boxSpacing) {
                ForEach(0..<6, id: \.self) { index in
                    let isFilled = index < code.count
                    let isActive = isFocused && !isDisabled && index == min(code.count, 5)

                    ZStack {
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .fill(
                                liquidGlassEnabled
                                    ? AnyShapeStyle(.thinMaterial)
                                    : AnyShapeStyle(MessengerSolidPalette.input(for: colorScheme))
                            )
                            .overlay {
                                if liquidGlassEnabled {
                                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                                        .strokeBorder(
                                            isActive || isFilled
                                                ? accent.opacity(0.75)
                                                : Color.primary.opacity(0.12),
                                            lineWidth: isActive ? 1.4 : 0.9
                                        )
                                }
                            }

                        if isFilled {
                            Text("•")
                                .font(.googleSans(size: 17, weight: .semibold))
                        }
                    }
                    .frame(width: boxWidth, height: boxHeight)
                    .allowsHitTesting(false)
                }
            }
        }
        .frame(width: boxWidth * 6 + boxSpacing * 5, height: boxHeight)
        .contentShape(Rectangle())
        .onTapGesture {
            if !isDisabled {
                isFocused = true
            }
        }
        .onAppear {
            if !isDisabled {
                isFocused = true
            }
        }
        .onChange(of: focusTrigger) { _, _ in
            if !isDisabled {
                isFocused = true
            }
        }
    }

    private var pinBinding: Binding<String> {
        Binding(
            get: { code },
            set: { newValue in
                let normalized = Self.normalizedPIN(newValue)
                guard normalized != code else { return }
                code = normalized
                onEdit()
                if normalized.count == 6 {
                    Task { @MainActor in
                        onComplete(normalized)
                    }
                }
            }
        )
    }

    static func normalizedPIN(_ input: String) -> String {
        String(input.filter(MessengerStore.isASCIIDigit).prefix(6))
    }
}
