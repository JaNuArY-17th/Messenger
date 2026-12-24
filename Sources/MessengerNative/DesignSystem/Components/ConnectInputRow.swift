import SwiftUI

enum ConnectFormMetrics {
    static let controlHeight: CGFloat = 44
    static let fontSize: CGFloat = 14
    static let cornerRadius = controlHeight / 2
}

struct ConnectInputRow<Content: View>: View {
    let icon: SolarIconName
    let accent: Color
    let isFocused: Bool
    @ViewBuilder var content: () -> Content

    var body: some View {
        HStack(spacing: 9) {
            SolarIcon(name: icon, size: 13)
                .foregroundStyle(.secondary)
                .frame(width: 18)
            content()
                .textFieldStyle(.plain)
                .font(.googleSans(size: ConnectFormMetrics.fontSize))
        }
        .padding(.horizontal, 12)
        .frame(height: ConnectFormMetrics.controlHeight)
        .liquidGlassInputContainer(cornerRadius: ConnectFormMetrics.cornerRadius, cornerStyle: .circular, isFocused: isFocused, accent: accent)
    }
}

struct ConnectHelpPanel: View {
    let lines: [String]
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(lines, id: \.self) { line in Text(line) }
        }
        .font(.googleSans(size: 11.5, weight: .regular))
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 13)
        .padding(.vertical, 11)
        .nativeGlass(13)
        .overlay {
            if liquidGlassEnabled && !reduceTransparency {
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.08), lineWidth: 0.75)
            }
        }
    }
}
