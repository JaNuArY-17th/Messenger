import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @Bindable var store: MessengerStore
    @Binding var appearanceColorScheme: String
    @Binding var liquidGlassEnabled: Bool
    var onClose: (() -> Void)? = nil
    var size = CGSize(width: 900, height: 620)
    @Environment(\.liquidGlassEnabled) private var glassIsEnabled
    @Environment(\.colorScheme) private var colorScheme

    @State private var selectedSection: SettingsSection = .appearance
    @State private var fontImportError: String?
    @State private var backendHealth = "Not checked"
    @State private var isCheckingBackend = false
    private let fontManager = AppFontManager.shared

    private var accent: Color { store.accentTheme.color }

    var body: some View {
        HStack(spacing: 0) {
            sidebarColumn

            Rectangle()
                .fill(Color.primary.opacity(0.08))
                .frame(width: 0.5)

            VStack(spacing: 0) {
                headerBar

                Rectangle()
                    .fill(Color.primary.opacity(0.08))
                    .frame(height: 0.5)

                CustomScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        switch selectedSection {
                        case .appearance:
                            appearanceContent
                        case .engine:
                            engineContent
                        }
                    }
                    .padding(22)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: size.width, height: size.height)
        .liquidGlassSurface(cornerRadius: 14, shadowRadius: 26, shadowY: 12)
    }

    private var sidebarColumn: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(store.l10n.settings)
                .font(.googleSans(size: 19, weight: .bold))
                .padding(.horizontal, 12)
                .padding(.top, 8)
                .padding(.bottom, 10)

            ForEach(SettingsSection.allCases) { section in
                let isSelected = selectedSection == section
                Button {
                    withAnimation(.easeOut(duration: 0.14)) {
                        selectedSection = section
                    }
                } label: {
                    HStack(spacing: 10) {
                        SolarIcon(name: section.icon, size: 15)
                            .frame(width: 20)
                        Text(section.title(store.l10n))
                            .font(.googleSans(size: 13, weight: isSelected ? .semibold : .medium))
                            .lineLimit(1)
                    }
                    .foregroundStyle(isSelected ? accent : Color.primary.opacity(0.78))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background {
                        if isSelected {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(accent.opacity(colorScheme == .dark ? 0.18 : 0.12))
                        }
                    }
                    .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
            }

            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(width: 200)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .background(glassIsEnabled ? Color.primary.opacity(0.035) : Color.primary.opacity(colorScheme == .dark ? 0.03 : 0.02))
    }

    private var headerBar: some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text(selectedSection.title(store.l10n))
                    .font(.googleSans(size: 18, weight: .bold))
                Text(selectedSection.subtitle(store.l10n))
                    .font(.googleSans(size: 11.5))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if let onClose {
                CloseCircleButton(
                    size: 30,
                    iconSize: 13,
                    accessibilityLabelText: "Close Settings",
                    action: onClose
                )
                .keyboardShortcut(.cancelAction)
            }
        }
        .padding(.horizontal, 22)
        .padding(.top, 18)
        .padding(.bottom, 12)
    }

    // MARK: - Appearance Tab

    private var appearanceContent: some View {
        VStack(alignment: .leading, spacing: 18) {
            settingsCard(title: store.l10n.appearanceTitle) {
                settingsRow(title: store.l10n.languageLabel) {
                    segmentedPills(
                        items: AppLanguage.allCases,
                        selection: $store.appLanguage,
                        label: { $0.title(for: store.appLanguage) }
                    )
                }

                rowDivider

                settingsRow(title: store.l10n.colorSchemeLabel) {
                    segmentedPills(
                        items: AppearanceColorScheme.allCases,
                        selection: Binding(
                            get: { AppearanceColorScheme(rawValue: appearanceColorScheme) ?? .system },
                            set: { appearanceColorScheme = $0.rawValue }
                        ),
                        label: { $0.title }
                    )
                }

                rowDivider

                settingsRow(
                    title: store.l10n.liquidGlassLabel,
                    subtitle: liquidGlassEnabled
                        ? "Translucent materials, highlights and glass edges enabled."
                        : "Uses solid adaptive surfaces without glass materials or borders."
                ) {
                    Toggle("", isOn: $liquidGlassEnabled)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(accent)
                }
            }

            settingsCard(title: "Chat Appearance") {
                settingsRow(title: "Accent Theme") {
                    HStack(spacing: 8) {
                        ForEach(AccentTheme.allCases) { theme in
                            let selected = store.accentTheme == theme
                            Button {
                                store.accentTheme = theme
                            } label: {
                                Circle()
                                    .fill(theme.color)
                                    .frame(width: 20, height: 20)
                                    .overlay {
                                        if selected {
                                            Circle()
                                                .strokeBorder(Color.white, lineWidth: 2)
                                                .padding(2)
                                        }
                                    }
                                    .shadow(color: selected ? theme.color.opacity(0.45) : .clear, radius: 5)
                            }
                            .buttonStyle(.plain)
                            .help(theme.rawValue)
                            .accessibilityLabel(theme.rawValue)
                        }
                    }
                }

                rowDivider

                settingsRow(title: "Bubble Density") {
                    segmentedPills(
                        items: BubbleDensity.allCases,
                        selection: $store.bubbleDensity,
                        label: { $0.rawValue }
                    )
                }

                rowDivider

                settingsRow(
                    title: "Font Size",
                    badge: "\(String(format: "%.1f", store.messageFontSize)) pt"
                ) {
                    Slider(value: $store.messageFontSize, in: 12...18, step: 0.5)
                        .tint(accent)
                        .frame(width: 200)
                }

                rowDivider

                settingsRow(
                    title: "Bubble Roundness",
                    badge: "\(Int(store.bubbleCornerRadius)) pt"
                ) {
                    Slider(value: $store.bubbleCornerRadius, in: 14...24, step: 1)
                        .tint(accent)
                        .frame(width: 200)
                }
            }

            fontSettingsCard

            settingsCard(title: "Icon Credits") {
                settingsRow(title: "Solar Icons by 480 Design") {
                    Link(destination: URL(string: "https://creativecommons.org/licenses/by/4.0/")!) {
                        Text("CC BY 4.0")
                            .font(.googleSans(size: 12, weight: .semibold))
                            .foregroundStyle(accent)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(accent.opacity(0.12), in: Capsule())
                    }
                }
            }
        }
    }

    // MARK: - Engine Tab

    private var engineContent: some View {
        VStack(alignment: .leading, spacing: 18) {
            settingsCard(title: store.l10n.notificationsSection) {
                settingsRow(
                    title: store.l10n.enableNotificationsLabel,
                    subtitle: store.l10n.notificationsHint
                ) {
                    Toggle("", isOn: $store.notificationsEnabled)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(accent)
                }
            }

            settingsCard(title: "Local Backend") {
                settingsRow(title: "Cached Threads") {
                    metricBadge("\(store.threads.count)")
                }

                rowDivider

                settingsRow(title: "Cached Messages") {
                    metricBadge("\(store.messagesByThread.values.reduce(0) { $0 + $1.count })")
                }

                rowDivider

                settingsRow(
                    title: "Thread Backfill Pages",
                    subtitle: "Status: \(store.threadBackfillStatus)\(store.threadBackfillPagesLoaded > 0 ? " (\(store.threadBackfillPagesLoaded) pages)" : "")"
                ) {
                    Picker("", selection: Binding(
                        get: { store.threadBackfillBatchCount },
                        set: { store.updateThreadBackfillSettings(batchCount: $0, batchDelayMs: store.threadBackfillDelayMs) }
                    )) {
                        Text("Unlimited (-1)").tag(-1)
                        Text("Off (0)").tag(0)
                        Text("5 pages").tag(5)
                        Text("10 pages").tag(10)
                        Text("25 pages").tag(25)
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(width: 140)
                }

                rowDivider

                settingsRow(
                    title: "Backfill Delay",
                    subtitle: "Pause between pages to avoid Meta rate limits"
                ) {
                    Picker("", selection: Binding(
                        get: { store.threadBackfillDelayMs },
                        set: { store.updateThreadBackfillSettings(batchCount: store.threadBackfillBatchCount, batchDelayMs: $0) }
                    )) {
                        Text("1s").tag(1000)
                        Text("2s (Default)").tag(2000)
                        Text("3s").tag(3000)
                        Text("5s").tag(5000)
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(width: 140)
                }

                rowDivider

                settingsRow(title: "Connection", subtitle: backendHealth) {
                    actionPill(isCheckingBackend ? "Checking…" : "Check Backend", emphasized: !isCheckingBackend) {
                        guard !isCheckingBackend else { return }
                        isCheckingBackend = true
                        Task { @MainActor in
                            backendHealth = await store.backendHealthSummary()
                            store.refreshThreadBackfillSettings()
                            isCheckingBackend = false
                        }
                    }
                    .disabled(isCheckingBackend)
                }
            }
            .onAppear {
                store.refreshThreadBackfillSettings()
            }

            settingsCard(title: "Session & Maintenance") {
                settingsRow(title: "Backend Actions") {
                    HStack(spacing: 8) {
                        actionPill("Force Sync") { store.forceSync() }
                        actionPill("Clear Image Cache") { NativeMediaCache.shared.clear() }
                    }
                }

                rowDivider

                settingsRow(title: "Encrypted History") {
                    actionPill("Restore Encrypted Messages", emphasized: true) {
                        store.openRestoreMessagesSheet()
                    }
                }

                rowDivider

                settingsRow(title: "Account Session") {
                    Button {
                        store.signOut()
                    } label: {
                        Text("Sign Out")
                            .font(.googleSans(size: 12, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 6)
                            .background(Color.red.opacity(0.88), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: - Font Settings

    private var fontSettingsCard: some View {
        settingsCard(title: store.l10n.fontSectionTitle) {
            settingsRow(
                title: store.l10n.fontSectionTitle,
                subtitle: store.l10n.fontImportSubtitle
            ) {
                actionPill(store.l10n.importFontButton, emphasized: true) {
                    pickAndImportFonts()
                }
            }

            if let fontImportError {
                rowDivider
                Text(fontImportError)
                    .font(.googleSans(size: 11.5, weight: .medium))
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
            }

            rowDivider

            fontOptionRow(
                title: store.l10n.defaultFontName,
                previewFont: Font(
                    CTFontCreateWithName(
                        AppFontManager.googleSansFaceName(for: .medium) as CFString,
                        13,
                        nil
                    )
                ),
                isSelected: fontManager.activeFontID == AppFontManager.defaultFontID,
                badgeText: store.l10n.vietnameseSupportedBadge,
                badgeColor: .green,
                onSelect: {
                    fontManager.selectFont(id: AppFontManager.defaultFontID)
                }
            )

            ForEach(fontManager.importedFonts) { record in
                rowDivider
                fontOptionRow(
                    title: record.displayName,
                    previewFont: Font(fontManager.previewCTFont(for: record, size: 13, weight: .medium)),
                    isSelected: fontManager.activeFontID == record.id,
                    badgeText: record.hasVietnameseSupport
                        ? store.l10n.vietnameseSupportedBadge
                        : store.l10n.vietnameseFallbackBadge,
                    badgeColor: record.hasVietnameseSupport ? .green : .orange,
                    onSelect: {
                        fontManager.selectFont(id: record.id)
                    },
                    onRemove: {
                        fontManager.removeFont(id: record.id)
                    }
                )
            }
        }
    }

    private func fontOptionRow(
        title: String,
        previewFont: Font,
        isSelected: Bool,
        badgeText: String,
        badgeColor: Color,
        onSelect: @escaping () -> Void,
        onRemove: (() -> Void)? = nil
    ) -> some View {
        HStack(spacing: 12) {
            Button(action: onSelect) {
                HStack(spacing: 10) {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(isSelected ? accent : .secondary.opacity(0.6))

                    Text(title)
                        .font(previewFont)
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    Text(badgeText)
                        .font(.googleSans(size: 10.5, weight: .semibold))
                        .foregroundStyle(badgeColor)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(badgeColor.opacity(0.12), in: Capsule())

                    Spacer(minLength: 8)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if let onRemove {
                Button(action: onRemove) {
                    Image(systemName: "trash")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(6)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(store.l10n.removeFontHelp)
                .accessibilityLabel(store.l10n.removeFontHelp)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }

    private func pickAndImportFonts() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.font]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true

        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        do {
            fontImportError = nil
            try fontManager.importFonts(from: panel.urls)
        } catch {
            fontImportError = error.localizedDescription
        }
    }

    // MARK: - Design Helpers

    private func settingsCard<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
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

    private func settingsRow<Control: View>(
        title: String,
        subtitle: String? = nil,
        badge: String? = nil,
        @ViewBuilder control: () -> Control
    ) -> some View {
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

    private var rowDivider: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.065))
            .frame(height: 0.5)
            .padding(.horizontal, 14)
    }

    private func segmentedPills<T: Hashable & Identifiable>(
        items: [T],
        selection: Binding<T>,
        label: @escaping (T) -> String
    ) -> some View {
        HStack(spacing: 4) {
            ForEach(items) { item in
                let isSelected = selection.wrappedValue == item
                Button {
                    withAnimation(.easeOut(duration: 0.14)) {
                        selection.wrappedValue = item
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

    private func metricBadge(_ value: String) -> some View {
        Text(value)
            .font(.googleSans(size: 12, weight: .semibold).monospacedDigit())
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.06), in: Capsule())
    }

    private func actionPill(_ title: String, emphasized: Bool = false, action: @escaping () -> Void) -> some View {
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

private enum SettingsSection: String, CaseIterable, Identifiable {
    case appearance
    case engine

    var id: String { rawValue }
    func title(_ l10n: L10n) -> String {
        switch self {
        case .appearance: l10n.appearanceTitle
        case .engine: l10n.engineTitle
        }
    }
    func subtitle(_ l10n: L10n) -> String {
        switch self {
        case .appearance: l10n.appearanceSubtitle
        case .engine: l10n.engineSubtitle
        }
    }
    var icon: SolarIconName {
        switch self {
        case .appearance: .paintBrush
        case .engine: .cpu
        }
    }
}
