import AppKit
import SwiftUI

// MARK: - Contacts Design System (Liquid Glass / Solid × Dark / Light)

struct ContactsSidebarNavRow: View {
    let title: String
    let icon: SolarIconName
    let isSelected: Bool
    let accent: Color
    var count: Int? = nil
    let action: () -> Void

    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled
    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        Button(action: action) {
            HStack(spacing: 11) {
                SolarIcon(name: icon, size: 17)
                    .foregroundStyle(isSelected ? accent : .secondary)
                    .frame(width: 22)
                Text(title)
                    .font(.googleSans(size: 13.5, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer()
                if let count, count > 0 {
                    Text("\(count)")
                        .font(.googleSans(size: 11, weight: .semibold))
                        .foregroundStyle(isSelected ? accent : .secondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(
                            Capsule().fill(isSelected ? accent.opacity(0.16) : Color.primary.opacity(0.07))
                        )
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background {
                shape.fill(rowFill)
            }
            .overlay {
                if isSelected && liquidGlassEnabled {
                    shape.strokeBorder(accent.opacity(colorScheme == .dark ? 0.35 : 0.25), lineWidth: 0.75)
                }
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
    }

    private var rowFill: Color {
        if isSelected {
            return accent.opacity(colorScheme == .dark ? (liquidGlassEnabled ? 0.22 : 0.26) : (liquidGlassEnabled ? 0.14 : 0.16))
        }
        if isHovering {
            return Color.primary.opacity(colorScheme == .dark ? 0.06 : 0.04)
        }
        return .clear
    }
}

struct ContactsHeaderBar<TrailingContent: View>: View {
    let title: String
    let icon: SolarIconName
    let accent: Color
    var count: Int? = nil
    var isChatListCollapsed: Bool = false
    var showSidebarTooltip: String = "Show sidebar"
    var onExpandChatList: (() -> Void)? = nil
    @ViewBuilder var trailingContent: () -> TrailingContent

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                if isChatListCollapsed, let onExpandChatList {
                    ContactsIconButton(
                        systemName: "sidebar.left",
                        tooltip: showSidebarTooltip,
                        action: onExpandChatList
                    )
                }

                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(accent.opacity(0.14))
                        .frame(width: 30, height: 30)
                    SolarIcon(name: icon, size: 16)
                        .foregroundStyle(accent)
                }

                Text(title)
                    .font(.googleSans(size: 16, weight: .semibold))
                    .lineLimit(1)

                if let count {
                    Text("\(count)")
                        .font(.googleSans(size: 11.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2.5)
                        .background(Color.primary.opacity(0.07), in: Capsule())
                }

                Spacer()

                trailingContent()
            }
            .padding(.horizontal, 20)
            .frame(height: 56)

            Rectangle()
                .fill(Color.primary.opacity(0.08))
                .frame(height: 0.5)
        }
    }
}

struct ContactsCard<Content: View>: View {
    var cornerRadius: CGFloat = 14
    @ViewBuilder var content: () -> Content

    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content()
            .background {
                if liquidGlassEnabled && !reduceTransparency {
                    Color.clear
                        .nativeGlass(in: shape)
                        .overlay {
                            shape.strokeBorder(
                                colorScheme == .dark ? Color.white.opacity(0.12) : Color.black.opacity(0.08),
                                lineWidth: 0.75
                            )
                        }
                        .shadow(color: .black.opacity(colorScheme == .dark ? 0.20 : 0.05), radius: 8, y: 2)
                } else {
                    shape
                        .fill(colorScheme == .dark ? Color(white: 0.165) : Color.white)
                        .overlay {
                            shape.strokeBorder(
                                colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.08),
                                lineWidth: 0.75
                            )
                        }
                        .shadow(color: .black.opacity(colorScheme == .dark ? 0.18 : 0.04), radius: 4, y: 1)
                }
            }
            .clipShape(shape)
    }
}

struct ContactsSubCard<Content: View>: View {
    var cornerRadius: CGFloat = 12
    @ViewBuilder var content: () -> Content

    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content()
            .background {
                if liquidGlassEnabled && !reduceTransparency {
                    shape
                        .fill(colorScheme == .dark ? Color.white.opacity(0.05) : Color.white.opacity(0.58))
                        .overlay {
                            shape.strokeBorder(
                                colorScheme == .dark ? Color.white.opacity(0.10) : Color.black.opacity(0.07),
                                lineWidth: 0.75
                            )
                        }
                } else {
                    shape
                        .fill(colorScheme == .dark ? Color(white: 0.20) : Color(white: 0.965))
                        .overlay {
                            shape.strokeBorder(
                                colorScheme == .dark ? Color.white.opacity(0.07) : Color.black.opacity(0.07),
                                lineWidth: 0.75
                            )
                        }
                }
            }
            .clipShape(shape)
    }
}

struct ContactsSearchField: View {
    @Binding var text: String
    let placeholder: String
    let accent: Color
    var isLoading: Bool = false

    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 7) {
            SolarIcon(name: .magnifier, size: 13)
                .foregroundStyle(isFocused ? accent : .secondary)

            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .font(.googleSans(size: 12.5))
                .focused($isFocused)

            if isLoading {
                ProgressView()
                    .controlSize(.mini)
            }

            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    SolarIcon(name: .closeCircle, size: 13)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 11)
        .liquidGlassSingleLineInput(cornerRadius: 12, isFocused: isFocused, accent: accent)
        .frame(height: 34)
    }
}

struct ContactsMenuPill: View {
    let icon: String
    let text: String

    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var isHovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)
            Text(text)
                .font(.googleSans(size: 12.5, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
            Image(systemName: "chevron.down")
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 11)
        .frame(height: 34)
        .background {
            if liquidGlassEnabled && !reduceTransparency {
                Color.clear
                    .nativeGlass(in: shape)
                    .overlay {
                        if isHovering {
                            shape.fill(Color.primary.opacity(colorScheme == .dark ? 0.06 : 0.04))
                        }
                    }
            } else {
                shape.fill(
                    Color.primary.opacity(
                        colorScheme == .dark
                            ? (isHovering ? 0.14 : 0.09)
                            : (isHovering ? 0.09 : 0.05)
                    )
                )
            }
        }
        .overlay {
            shape.strokeBorder(
                Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.09),
                lineWidth: 0.75
            )
        }
        .onHover { isHovering = $0 }
    }
}

enum ContactsActionStyle {
    case primary
    case tinted
    case secondary
    case destructive
}

struct ContactsActionButton: View {
    let title: String
    var icon: SolarIconName? = nil
    var systemImage: String? = nil
    var style: ContactsActionStyle = .secondary
    var accent: Color = .accentColor
    var isDisabled: Bool = false
    let action: () -> Void

    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var isHovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        Button(action: action) {
            HStack(spacing: 5) {
                if let icon {
                    SolarIcon(name: icon, size: 13)
                } else if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 12, weight: .semibold))
                }
                Text(title)
                    .font(.googleSans(size: 12.5, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(foregroundColor)
            .padding(.horizontal, 12)
            .frame(height: 30)
            .background { backgroundView(shape: shape) }
            .overlay {
                if let borderColor {
                    shape.strokeBorder(borderColor, lineWidth: 0.75)
                }
            }
            .opacity(isDisabled ? 0.5 : 1)
            .contentShape(shape)
        }
        .buttonStyle(ContactsScaleButtonStyle())
        .disabled(isDisabled)
        .onHover { isHovering = $0 }
    }

    private var foregroundColor: Color {
        switch style {
        case .primary: .white
        case .tinted: accent
        case .secondary: .primary
        case .destructive: .red
        }
    }

    @ViewBuilder
    private func backgroundView(shape: RoundedRectangle) -> some View {
        switch style {
        case .primary:
            shape.fill(isHovering ? accent.opacity(0.90) : accent)
        case .tinted:
            shape.fill(accent.opacity(isHovering ? 0.19 : 0.13))
        case .secondary:
            if liquidGlassEnabled && !reduceTransparency {
                Color.clear
                    .nativeGlass(in: shape)
                    .overlay {
                        if isHovering {
                            shape.fill(Color.primary.opacity(colorScheme == .dark ? 0.06 : 0.04))
                        }
                    }
            } else {
                shape.fill(
                    Color.primary.opacity(
                        colorScheme == .dark
                            ? (isHovering ? 0.14 : 0.09)
                            : (isHovering ? 0.09 : 0.05)
                    )
                )
            }
        case .destructive:
            shape.fill(Color.red.opacity(isHovering ? 0.18 : 0.11))
        }
    }

    private var borderColor: Color? {
        switch style {
        case .primary:
            return liquidGlassEnabled ? Color.white.opacity(0.22) : nil
        case .tinted:
            return accent.opacity(colorScheme == .dark ? 0.30 : 0.22)
        case .secondary:
            return Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.09)
        case .destructive:
            return Color.red.opacity(0.22)
        }
    }
}

struct ContactsIconButton: View {
    let systemName: String
    var tooltip: String = ""
    var isDisabled: Bool = false
    let action: () -> Void

    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(.primary.opacity(0.85))
                .frame(width: 32, height: 32)
                .background {
                    if liquidGlassEnabled && !reduceTransparency {
                        Color.clear
                            .nativeGlass(in: Circle())
                            .overlay {
                                if isHovering {
                                    Circle().fill(Color.primary.opacity(colorScheme == .dark ? 0.06 : 0.04))
                                }
                            }
                    } else {
                        Circle().fill(
                            Color.primary.opacity(
                                colorScheme == .dark
                                    ? (isHovering ? 0.14 : 0.09)
                                    : (isHovering ? 0.09 : 0.05)
                            )
                        )
                    }
                }
                .overlay {
                    Circle().strokeBorder(
                        Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.09),
                        lineWidth: 0.75
                    )
                }
                .opacity(isDisabled ? 0.5 : 1)
                .contentShape(Circle())
        }
        .buttonStyle(ContactsScaleButtonStyle())
        .disabled(isDisabled)
        .help(tooltip)
        .onHover { isHovering = $0 }
    }
}

private struct ContactsScaleButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

struct ContactsListRow<Content: View>: View {
    var onTap: (() -> Void)? = nil
    @ViewBuilder var content: () -> Content

    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        content()
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(
                isHovering
                    ? Color.primary.opacity(colorScheme == .dark ? 0.06 : 0.04)
                    : Color.clear,
                in: shape
            )
            .padding(.horizontal, 6)
            .contentShape(Rectangle())
            .onHover { isHovering = $0 }
            .onTapGesture {
                onTap?()
            }
    }
}

struct ContactsSectionHeader: View {
    let title: String
    var isLoading: Bool = false

    var body: some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.googleSans(size: 13.5, weight: .semibold))
                .foregroundStyle(.primary)
            if isLoading {
                ProgressView()
                    .controlSize(.mini)
            }
        }
    }
}

struct ContactsAlphabetHeader: View {
    let letter: String

    var body: some View {
        Text(letter)
            .font(.googleSans(size: 12, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 18)
            .padding(.top, 10)
            .padding(.bottom, 4)
    }
}

struct ContactsEmptyState: View {
    let icon: SolarIconName
    let message: String

    var body: some View {
        VStack(spacing: 10) {
            SolarIcon(name: icon, size: 28)
                .foregroundStyle(.secondary.opacity(0.65))
            Text(message)
                .font(.googleSans(size: 13))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 36)
        .padding(.horizontal, 20)
    }
}

struct ContactsErrorBanner: View {
    let message: String
    let retryTitle: String
    let accent: Color
    let onRetry: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(message)
                .font(.googleSans(size: 12.5))
                .foregroundStyle(.primary)
            Spacer()
            ContactsActionButton(
                title: retryTitle,
                style: .tinted,
                accent: accent,
                action: onRetry
            )
        }
        .padding(12)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.28), lineWidth: 0.75)
        }
    }
}

struct ContactsOverflowMenuButton: View {
    let onOpen: (CGPoint) -> Void
    @State private var anchor = CGRect.zero
    @State private var isHovering = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Button {
            onOpen(CGPoint(x: anchor.maxX - 180, y: anchor.maxY + 4))
        } label: {
            SolarIcon(name: .menuDots, size: 15)
                .foregroundStyle(.secondary)
                .frame(width: 28, height: 28)
                .background(
                    isHovering
                        ? Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.06)
                        : Color.clear,
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .background {
            GeometryReader { geo in
                let frame = geo.frame(in: .global)
                Color.clear
                    .onAppear { anchor = frame }
                    .onChange(of: frame) { _, newValue in anchor = newValue }
            }
            .allowsHitTesting(false)
        }
    }
}
