import SwiftUI

struct SettingsView: View {
    @Bindable var store: MessengerStore

    var body: some View {
        TabView {
            appearanceTab
                .tabItem {
                    Label {
                        Text("Appearance")
                    } icon: {
                        SolarIcon(name: .paintBrush, size: 15)
                    }
                }

            engineTab
                .tabItem {
                    Label {
                        Text("Engine")
                    } icon: {
                        SolarIcon(name: .cpu, size: 15)
                    }
                }
        }
        .frame(width: 480, height: 370)
        .padding(16)
    }

    private var appearanceTab: some View {
        Form {
            Section("Liquid Glass & Typography") {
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
                    Text("Squircle Roundness (\(Int(store.bubbleCornerRadius)) pt)")
                }
            }

            Section("Icon Credits") {
                Text("Solar Icons by 480 Design")
                Link("Creative Commons Attribution 4.0", destination: URL(string: "https://creativecommons.org/licenses/by/4.0/")!)
            }
        }
        .formStyle(.grouped)
    }

    private var engineTab: some View {
        Form {
            Section("Headless Native Engine") {
                Toggle("Ultra-Lite Mode (block hidden fonts, video & image paint)", isOn: $store.ultraLiteMode)

                LabeledContent("DOM Nodes", value: "\(store.metrics.domNodeCount)")
                LabeledContent("Hidden Images / SVGs", value: "\(store.metrics.imageCount) / \(store.metrics.svgCount)")
                LabeledContent("Synced Threads / Messages", value: "\(store.metrics.threadCount) / \(store.metrics.messageCount)")
            }

            Section("Session & Maintenance") {
                HStack(spacing: 8) {
                    Button("Reload Hidden Engine") {
                        store.engine.reload()
                    }
                    Button("Force Sync") {
                        store.engine.forceSync()
                    }
                    Button("Clear Image Cache") {
                        NativeMediaCache.shared.clear()
                    }
                }

                Button("Restore Encrypted Messages") {
                    store.openRestoreMessagesSheet()
                }

                HStack {
                    Spacer()
                    Button("Sign Out", role: .destructive) {
                        store.engine.clearSessionData()
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}
