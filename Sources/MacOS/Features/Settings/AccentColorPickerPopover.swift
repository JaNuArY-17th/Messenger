import AppKit
import SwiftUI

struct AccentColorPickerPopover: View {
    @Bindable var store: WorkspaceStore
    @Environment(\.colorScheme) private var colorScheme

    enum ColorFormat: String, CaseIterable, Identifiable {
        case hex = "HEX"
        case rgb = "RGB"
        case hsl = "HSL"

        var id: String { rawValue }
    }

    @State private var hue: Double = 0.0
    @State private var saturation: Double = 0.64
    @State private var brightness: Double = 1.0
    @State private var format: ColorFormat = .hex
    @State private var hexInput: String = AccentTheme.defaultCustomHex
    @State private var redInput: String = "255"
    @State private var greenInput: String = "94"
    @State private var blueInput: String = "91"
    @State private var hslHInput: String = "1"
    @State private var hslSInput: String = "100"
    @State private var hslLInput: String = "68"
    @State private var copiedFeedback = false
    @State private var didInitialize = false
    @State private var isSyncingFromModel = false

    private var currentValue: AccentColorValue {
        AccentColorValue(hue: hue, saturation: saturation, brightness: brightness)
    }

    private var currentHex: String {
        currentValue.hexString
    }

    private var pureHueColor: Color {
        AccentColorValue(hue: hue, saturation: 1, brightness: 1).swiftUIColor
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            headerRow
            saturationBrightnessArea
            hueSlider
            formatSwitcher
            formatFields
            if !store.recentAccentColors.isEmpty {
                recentColorsSection
            }
        }
        .padding(14)
        .frame(width: 272)
        .onAppear {
            guard !didInitialize else { return }
            didInitialize = true
            let initialHex = store.accentTheme.customHex ?? store.lastCustomAccentHex
            loadHex(initialHex, applyToStore: false)
        }
        .onDisappear {
            store.recordRecentAccentColor(currentHex)
        }
    }

    private var headerRow: some View {
        HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(currentValue.swiftUIColor)
                .frame(width: 28, height: 28)
                .overlay {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.18 : 0.14), lineWidth: 1)
                }
                .shadow(color: currentValue.swiftUIColor.opacity(0.32), radius: 5, y: 1)

            VStack(alignment: .leading, spacing: 1) {
                Text("Custom Color")
                    .font(.googleSans(size: 12.5, weight: .semibold))
                    .foregroundStyle(.primary)
                Text(currentHex)
                    .font(.googleSans(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 4)

            Button {
                sampleColorFromScreen()
            } label: {
                Image(systemName: "eyedropper")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.primary.opacity(0.85))
                    .frame(width: 28, height: 28)
                    .background(
                        Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.06),
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.75)
                    }
            }
            .buttonStyle(.plain)
            .help("Pick color from screen")
            .accessibilityLabel("Pick color from screen")
        }
    }

    private var saturationBrightnessArea: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let knobX = min(max(saturation, 0), 1) * size.width
            let knobY = (1 - min(max(brightness, 0), 1)) * size.height

            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(pureHueColor)

                LinearGradient(
                    colors: [.white, .white.opacity(0)],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                LinearGradient(
                    colors: [.clear, .black],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                Circle()
                    .fill(currentValue.swiftUIColor)
                    .frame(width: 14, height: 14)
                    .overlay {
                        Circle()
                            .strokeBorder(Color.white, lineWidth: 2)
                    }
                    .shadow(color: .black.opacity(0.45), radius: 3, y: 1)
                    .position(x: knobX, y: knobY)
                    .allowsHitTesting(false)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.75)
            }
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let newS = min(max(value.location.x / max(size.width, 1), 0), 1)
                        let newV = 1 - min(max(value.location.y / max(size.height, 1), 0), 1)
                        saturation = newS
                        brightness = newV
                        syncInputsAndApply()
                    }
            )
        }
        .frame(height: 144)
    }

    private var hueSlider: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let height = proxy.size.height
            let thumbDiameter: CGFloat = 16
            let travel = max(width - thumbDiameter, 1)
            let centerX = (thumbDiameter / 2) + min(max(hue, 0), 1) * travel

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(
                        LinearGradient(
                            stops: [
                                .init(color: Color(red: 1, green: 0, blue: 0), location: 0.00),
                                .init(color: Color(red: 1, green: 1, blue: 0), location: 1.0 / 6.0),
                                .init(color: Color(red: 0, green: 1, blue: 0), location: 2.0 / 6.0),
                                .init(color: Color(red: 0, green: 1, blue: 1), location: 3.0 / 6.0),
                                .init(color: Color(red: 0, green: 0, blue: 1), location: 4.0 / 6.0),
                                .init(color: Color(red: 1, green: 0, blue: 1), location: 5.0 / 6.0),
                                .init(color: Color(red: 1, green: 0, blue: 0), location: 1.00)
                            ],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .frame(height: 12)
                    .overlay {
                        Capsule()
                            .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.75)
                    }

                Circle()
                    .fill(pureHueColor)
                    .frame(width: thumbDiameter, height: thumbDiameter)
                    .overlay {
                        Circle()
                            .strokeBorder(Color.white, lineWidth: 2.2)
                    }
                    .shadow(color: .black.opacity(0.32), radius: 2.5, y: 1)
                    .position(x: centerX, y: height / 2)
                    .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let newH = min(max((value.location.x - thumbDiameter / 2) / travel, 0), 1)
                        hue = newH
                        syncInputsAndApply()
                    }
            )
        }
        .frame(height: 18)
    }

    private var formatSwitcher: some View {
        HStack(spacing: 4) {
            ForEach(ColorFormat.allCases) { item in
                let isSelected = format == item
                Button {
                    withAnimation(.easeOut(duration: 0.12)) {
                        format = item
                    }
                } label: {
                    Text(item.rawValue)
                        .font(.googleSans(size: 11, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? .primary : .secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                        .background(
                            isSelected
                                ? Color.primary.opacity(colorScheme == .dark ? 0.16 : 0.10)
                                : Color.clear,
                            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                        )
                        .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(
            Color.primary.opacity(colorScheme == .dark ? 0.07 : 0.05),
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
    }

    @ViewBuilder
    private var formatFields: some View {
        switch format {
        case .hex:
            HStack(spacing: 8) {
                TextField("#RRGGBB", text: $hexInput)
                    .textFieldStyle(.plain)
                    .font(.googleSans(size: 12, weight: .medium).monospacedDigit())
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(
                        Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.055),
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.75)
                    }
                    .onChange(of: hexInput) { _, newValue in
                        guard !isSyncingFromModel else { return }
                        let stripped = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                            .replacingOccurrences(of: "#", with: "")
                        if stripped.count == 6, let parsed = AccentColorValue(hex: stripped) {
                            applyColorValue(parsed, updateHexField: false)
                        }
                    }
                    .onSubmit {
                        if let parsed = AccentColorValue(hex: hexInput) {
                            applyColorValue(parsed, updateHexField: true)
                        } else {
                            syncTextFieldsFromCurrent()
                        }
                    }

                Button {
                    copyHexToPasteboard()
                } label: {
                    Image(systemName: copiedFeedback ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(copiedFeedback ? currentValue.swiftUIColor : .secondary)
                        .frame(width: 30, height: 29)
                        .background(
                            Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.055),
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                        )
                        .overlay {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.75)
                        }
                }
                .buttonStyle(.plain)
                .help("Copy HEX")
                .accessibilityLabel("Copy HEX")
            }

        case .rgb:
            HStack(spacing: 6) {
                channelField(label: "R", text: $redInput) { commitRGBInputs() }
                channelField(label: "G", text: $greenInput) { commitRGBInputs() }
                channelField(label: "B", text: $blueInput) { commitRGBInputs() }
            }

        case .hsl:
            HStack(spacing: 6) {
                channelField(label: "H°", text: $hslHInput) { commitHSLInputs() }
                channelField(label: "S%", text: $hslSInput) { commitHSLInputs() }
                channelField(label: "L%", text: $hslLInput) { commitHSLInputs() }
            }
        }
    }

    private func channelField(label: String, text: Binding<String>, onCommit: @escaping () -> Void) -> some View {
        VStack(spacing: 3) {
            TextField("", text: text)
                .textFieldStyle(.plain)
                .multilineTextAlignment(.center)
                .font(.googleSans(size: 12, weight: .medium).monospacedDigit())
                .padding(.vertical, 6)
                .padding(.horizontal, 4)
                .background(
                    Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.055),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.75)
                }
                .onChange(of: text.wrappedValue) { _, _ in
                    guard !isSyncingFromModel else { return }
                    onCommit()
                }
                .onSubmit {
                    onCommit()
                    syncTextFieldsFromCurrent()
                }

            Text(label)
                .font(.googleSans(size: 10, weight: .medium))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    private var recentColorsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Recent Colors")
                .font(.googleSans(size: 10.5, weight: .semibold))
                .foregroundStyle(.secondary)

            HStack(spacing: 7) {
                ForEach(store.recentAccentColors.prefix(8), id: \.self) { hex in
                    let isSelected = currentHex == hex
                    let swatchColor = AccentColorValue(hex: hex)?.swiftUIColor ?? .accentColor
                    Button {
                        loadHex(hex, applyToStore: true)
                    } label: {
                        Circle()
                            .fill(swatchColor)
                            .frame(width: 20, height: 20)
                            .overlay {
                                Circle()
                                    .strokeBorder(
                                        isSelected ? Color.white : Color.primary.opacity(0.12),
                                        lineWidth: isSelected ? 2 : 0.75
                                    )
                                    .padding(isSelected ? 2 : 0)
                            }
                            .shadow(color: isSelected ? swatchColor.opacity(0.45) : .clear, radius: 4)
                    }
                    .buttonStyle(.plain)
                    .help(hex)
                    .accessibilityLabel("Recent color \(hex)")
                }
                Spacer(minLength: 0)
            }
        }
        .padding(.top, 2)
    }

    private func loadHex(_ hex: String, applyToStore: Bool) {
        guard let parsed = AccentColorValue(hex: hex) else { return }
        let hsv = parsed.hsv
        if hsv.s > 0.001 {
            hue = hsv.h
        }
        saturation = hsv.s
        brightness = hsv.v
        syncTextFieldsFromCurrent()
        if applyToStore {
            store.accentTheme = .custom(hex: parsed.hexString)
        }
    }

    private func applyColorValue(_ parsed: AccentColorValue, updateHexField: Bool) {
        let hsv = parsed.hsv
        if hsv.s > 0.001 {
            hue = hsv.h
        }
        saturation = hsv.s
        brightness = hsv.v
        isSyncingFromModel = true
        if updateHexField {
            hexInput = parsed.hexString
        }
        let c = parsed.rgb
        redInput = "\(c.r)"
        greenInput = "\(c.g)"
        blueInput = "\(c.b)"
        let hsl = parsed.hsl
        hslHInput = "\(hsl.h)"
        hslSInput = "\(hsl.s)"
        hslLInput = "\(hsl.l)"
        isSyncingFromModel = false
        store.accentTheme = .custom(hex: parsed.hexString)
    }

    private func syncInputsAndApply() {
        syncTextFieldsFromCurrent()
        store.accentTheme = .custom(hex: currentHex)
    }

    private func syncTextFieldsFromCurrent() {
        let value = currentValue
        isSyncingFromModel = true
        hexInput = value.hexString
        let c = value.rgb
        redInput = "\(c.r)"
        greenInput = "\(c.g)"
        blueInput = "\(c.b)"
        let hsl = value.hsl
        hslHInput = "\(hsl.h)"
        hslSInput = "\(hsl.s)"
        hslLInput = "\(hsl.l)"
        isSyncingFromModel = false
    }

    private func commitRGBInputs() {
        guard let r = Int(redInput.trimmingCharacters(in: .whitespaces)),
              let g = Int(greenInput.trimmingCharacters(in: .whitespaces)),
              let b = Int(blueInput.trimmingCharacters(in: .whitespaces)) else { return }
        guard (0...255).contains(r), (0...255).contains(g), (0...255).contains(b) else { return }
        let parsed = AccentColorValue(redInt: r, greenInt: g, blueInt: b)
        let hsv = parsed.hsv
        if hsv.s > 0.001 {
            hue = hsv.h
        }
        saturation = hsv.s
        brightness = hsv.v
        isSyncingFromModel = true
        hexInput = parsed.hexString
        let hsl = parsed.hsl
        hslHInput = "\(hsl.h)"
        hslSInput = "\(hsl.s)"
        hslLInput = "\(hsl.l)"
        isSyncingFromModel = false
        store.accentTheme = .custom(hex: parsed.hexString)
    }

    private func commitHSLInputs() {
        guard let h = Int(hslHInput.trimmingCharacters(in: .whitespaces)),
              let s = Int(hslSInput.trimmingCharacters(in: .whitespaces)),
              let l = Int(hslLInput.trimmingCharacters(in: .whitespaces)) else { return }
        guard (0...360).contains(h), (0...100).contains(s), (0...100).contains(l) else { return }
        let parsed = AccentColorValue(hslHue: h, saturation: s, lightness: l)
        hue = Double(h % 360) / 360.0
        saturation = parsed.hsv.s
        brightness = parsed.hsv.v
        isSyncingFromModel = true
        hexInput = parsed.hexString
        let c = parsed.rgb
        redInput = "\(c.r)"
        greenInput = "\(c.g)"
        blueInput = "\(c.b)"
        isSyncingFromModel = false
        store.accentTheme = .custom(hex: parsed.hexString)
    }

    private func copyHexToPasteboard() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(currentHex, forType: .string)
        withAnimation(.easeOut(duration: 0.14)) {
            copiedFeedback = true
        }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.2))
            withAnimation(.easeOut(duration: 0.14)) {
                copiedFeedback = false
            }
        }
    }

    private func sampleColorFromScreen() {
        let sampler = NSColorSampler()
        sampler.show { sampled in
            guard let srgb = sampled?.usingColorSpace(.sRGB) else { return }
            let value = AccentColorValue(
                red: Double(srgb.redComponent),
                green: Double(srgb.greenComponent),
                blue: Double(srgb.blueComponent)
            )
            Task { @MainActor in
                applyColorValue(value, updateHexField: true)
                store.recordRecentAccentColor(value.hexString)
            }
        }
    }
}
