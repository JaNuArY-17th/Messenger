import SwiftUI

struct SettingsView: View {
    @Bindable var store: MessengerStore
    @Binding var appearanceColorScheme: String
    @Binding var liquidGlassEnabled: Bool
    var onClose: (() -> Void)? = nil
    var size = CGSize(width: 900, height: 620)
    @Environment(\.liquidGlassEnabled) private var glassIsEnabled

    @State private var selectedSection: SettingsSection = .appearance
    @State private var backendHealth = "Not checked"
    @State private var isCheckingBackend = false

    private var accent: Color { store.accentTheme.color }

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Text(store.l10n.settings)
                    .font(.googleSans(size: 19, weight: .bold))
                    .padding(.horizontal, 12)
                    .padding(.top, 8)
                    .padding(.bottom, 10)

                ForEach(SettingsSection.allCases) { section in
                    Button {
                        selectedSection = section
                    } label: {
                        Label {
                            Text(section.title(store.l10n))
                                .font(.googleSans(size: 13, weight: selectedSection == section ? .semibold : .medium))
                        } icon: {
                            SolarIcon(name: section.icon, size: 15)
                                .frame(width: 20)
                        }
                        .foregroundStyle(selectedSection == section ? accent : Color.primary.opacity(0.78))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background {
                            if selectedSection == section {
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(accent.opacity(0.14))
                            }
                        }
                        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }

                Spacer(minLength: 0)
            }
            .padding(12)
            .frame(width: 190)
            .frame(maxHeight: .infinity, alignment: .topLeading)
            .background(glassIsEnabled ? Color.primary.opacity(0.035) : Color(nsColor: .controlBackgroundColor))

            Rectangle()
                .fill(Color.primary.opacity(0.08))
                .frame(width: 1)

            VStack(spacing: 0) {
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
                        Button(action: onClose) {
                            SolarIcon(name: .close, size: 14)
                                .foregroundStyle(.secondary)
                                .frame(width: 30, height: 30)
                                .background(glassIsEnabled ? Color.primary.opacity(0.07) : Color(nsColor: .controlBackgroundColor), in: Circle())
                        }
                        .buttonStyle(.plain)
                        .help("Close Settings")
                        .accessibilityLabel("Close Settings")
                        .keyboardShortcut(.cancelAction)
                    }
                }
                .padding(.horizontal, 24)
                .padding(.top, 20)
                .padding(.bottom, 12)

                Rectangle()
                    .fill(Color.primary.opacity(0.08))
                    .frame(height: 0.5)

                ScrollView {
                    Group {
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

    private var appearanceContent: some View {
        Form {
            Section(store.l10n.appearanceTitle) {
                Picker(store.l10n.languageLabel, selection: $store.appLanguage) {
                    ForEach(AppLanguage.allCases) { lang in
                        Text(lang.title(for: store.appLanguage)).tag(lang)
                    }
                }

                Picker(store.l10n.colorSchemeLabel, selection: $appearanceColorScheme) {
                    ForEach(AppearanceColorScheme.allCases) { mode in
                        Text(mode.title).tag(mode.rawValue)
                    }
                }
                .pickerStyle(.segmented)

                Toggle(store.l10n.liquidGlassLabel, isOn: $liquidGlassEnabled)

                Text(liquidGlassEnabled
                     ? "Translucent materials, highlights and glass edges are enabled throughout the app."
                     : "Uses solid adaptive surfaces without glass materials or borders.")
                    .font(.googleSans(size: 11.5))
                    .foregroundStyle(.secondary)
            }

            Section("Chat Appearance") {
                Picker("Accent Theme", selection: $store.accentTheme) {
                    ForEach(AccentTheme.allCases) { theme in
                        HStack {
                            Circle()
                                .fill(theme.color)
                                .frame(width: 10, height: 10)
                            Text(theme.rawValue)
                        }
                        .tag(theme)
                    }
                }

                Picker("Bubble Density", selection: $store.bubbleDensity) {
                    ForEach(BubbleDensity.allCases) { density in
                        Text(density.rawValue).tag(density)
                    }
                }
                .pickerStyle(.segmented)

                Slider(value: $store.messageFontSize, in: 12...18, step: 0.5) {
                    Text("Font Size (\(String(format: "%.1f", store.messageFontSize)) pt)")
                }

                Slider(value: $store.bubbleCornerRadius, in: 14...24, step: 1) {
                    Text("Bubble Roundness (\(Int(store.bubbleCornerRadius)) pt)")
                }
            }

            Section("Icon Credits") {
                Text("Solar Icons by 480 Design")
                Link("Creative Commons Attribution 4.0", destination: URL(string: "https://creativecommons.org/licenses/by/4.0/")!)
            }
        }
        .formStyle(.grouped)
    }

    private var engineContent: some View {
        Form {
            Section(store.l10n.notificationsSection) {
                Toggle(store.l10n.enableNotificationsLabel, isOn: $store.notificationsEnabled)
                Text(store.l10n.notificationsHint)
                    .font(.googleSans(size: 11.5))
                    .foregroundStyle(.secondary)
            }

            Section("Local Backend") {
                LabeledContent("Cached Threads", value: "\(store.threads.count)")
                LabeledContent("Cached Messages", value: "\(store.messagesByThread.values.reduce(0) { $0 + $1.count })")
                LabeledContent("Connection", value: backendHealth)
                Button(isCheckingBackend ? "Checking…" : "Check Backend") {
                    guard !isCheckingBackend else { return }
                    isCheckingBackend = true
                    Task { @MainActor in
                        backendHealth = await store.backendHealthSummary()
                        isCheckingBackend = false
                    }
                }
                .disabled(isCheckingBackend)
            }

            Section("Session & Maintenance") {
                HStack(spacing: 8) {
                    Button("Force Sync") { store.forceSync() }
                    Button("Clear Image Cache") { NativeMediaCache.shared.clear() }
                }

                Button("Restore Encrypted Messages") {
                    store.openRestoreMessagesSheet()
                }

                HStack {
                    Spacer()
                    Button("Sign Out", role: .destructive) {
                        store.signOut()
                    }
                }
            }
        }
        .formStyle(.grouped)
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
