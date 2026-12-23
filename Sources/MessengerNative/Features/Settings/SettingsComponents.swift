import SwiftUI

struct SettingsCard<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content
    @Environment(\.liquidGlassEnabled) private var glassIsEnabled
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.googleSans(size: 12.5, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)

            VStack(spacing: 0) {
                content()
            }
            .background(
                Color.primary.opacity(colorScheme == .dark ? 0.055 : 0.035),
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
            .overlay {
                if glassIsEnabled {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color.white.opacity(colorScheme == .dark ? 0.10 : 0.32), lineWidth: 0.75)
                }
            }
        }
    }
}

struct SettingsRow<Control: View>: View {
    let title: String
    var subtitle: String? = nil
    var badge: String? = nil
    var accent: Color = .accentColor
    @ViewBuilder let control: () -> Control

    var body: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(title)
                        .font(.googleSans(size: 13, weight: .medium))
                        .foregroundStyle(.primary)

                    if let badge {
                        Text(badge)
                            .font(.googleSans(size: 11, weight: .semibold))
                            .foregroundStyle(accent)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(accent.opacity(0.12), in: Capsule())
                    }
                }

                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.googleSans(size: 11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: 12)

            control()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }
}

struct SettingsRowDivider: View {
    var body: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.065))
            .frame(height: 0.5)
            .padding(.horizontal, 14)
    }
}

struct SettingsSegmentedPills<T: Hashable & Identifiable>: View {
    let items: [T]
    @Binding var selection: T
    let accent: Color
    let label: (T) -> String
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 4) {
            ForEach(items) { item in
                let isSelected = selection == item
                Button {
                    withAnimation(.easeOut(duration: 0.14)) {
                        selection = item
                    }
                } label: {
                    Text(label(item))
                        .font(.googleSans(size: 11.5, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? .white : .secondary)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 5)
                        .background(
                            isSelected ? accent : Color.clear,
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                        )
                        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

struct SettingsMenuPill<T: Hashable>: View {
    let options: [(value: T, label: String)]
    let selection: T
    let accent: Color
    let onSelect: (T) -> Void
    @Environment(\.colorScheme) private var colorScheme

    private var selectedLabel: String {
        options.first(where: { $0.value == selection })?.label ?? ""
    }

    var body: some View {
        Menu {
            ForEach(Array(options.enumerated()), id: \.offset) { _, option in
                Button {
                    onSelect(option.value)
                } label: {
                    HStack {
                        Text(option.label)
                        if option.value == selection {
                            Image(systemName: "checkmark")
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 6) {
                Text(selectedLabel)
                    .font(.googleSans(size: 12, weight: .semibold))
                    .foregroundStyle(.primary.opacity(0.9))
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(
                Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.07),
                in: Capsule()
            )
            .overlay {
                Capsule()
                    .strokeBorder(accent.opacity(0.18), lineWidth: 0.75)
            }
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
    }
}

struct SettingsMetricBadge: View {
    let value: String
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Text(value)
            .font(.googleSans(size: 12, weight: .semibold).monospacedDigit())
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.06), in: Capsule())
    }
}

struct SettingsActionPill: View {
    let title: String
    var emphasized: Bool = false
    var accent: Color = .accentColor
    let action: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.googleSans(size: 12, weight: .semibold))
                .foregroundStyle(emphasized ? accent : .primary.opacity(0.88))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(
                    emphasized
                        ? accent.opacity(colorScheme == .dark ? 0.18 : 0.12)
                        : Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.07),
                    in: Capsule()
                )
        }
        .buttonStyle(.plain)
    }
}

struct SettingsDestructivePill: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.googleSans(size: 12, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(Color.red.opacity(0.88), in: Capsule())
        }
        .buttonStyle(.plain)
    }
}
