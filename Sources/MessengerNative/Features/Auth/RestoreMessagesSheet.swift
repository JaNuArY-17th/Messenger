import AppKit
import SwiftUI

struct RestoreMessagesSheet: View {
    @Bindable var store: MessengerStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled
    @Environment(\.colorScheme) private var colorScheme

    enum RestoreMethod: String, CaseIterable, Identifiable {
        case pin
        case recoveryCode
        case oneTimeCode

        var id: String { rawValue }

        var label: String {
            switch self {
            case .pin: return "6-Digit PIN"
            case .recoveryCode: return "40-Char Code"
            case .oneTimeCode: return "One-Time Code"
            }
        }

        var bridgeMethod: String {
            rawValue
        }
    }

    private enum Field: Hashable {
        case pin
        case recoveryCode
        case oneTimeCode
    }

    @State private var selectedMethod: RestoreMethod = .pin
    @State private var pinCode: String = ""
    @State private var recoveryCode: String = ""
    @State private var oneTimeCode: String = ""
    @FocusState private var focusedField: Field?

    private var accent: Color {
        store.accentTheme.color
    }

    private var activeCode: String {
        switch selectedMethod {
        case .pin: return pinCode
        case .recoveryCode: return recoveryCode
        case .oneTimeCode: return oneTimeCode
        }
    }

    private var isSubmitDisabled: Bool {
        if store.isSubmittingRestore { return true }
        switch selectedMethod {
        case .pin:
            return pinCode.trimmingCharacters(in: .whitespacesAndNewlines).count < 6
        case .recoveryCode:
            return recoveryCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .oneTimeCode:
            return oneTimeCode.trimmingCharacters(in: .whitespacesAndNewlines).count < 6
        }
    }

    var body: some View {
        ZStack {
            LiquidGlassBackground(accent: accent)

            VStack(spacing: 18) {
                header

                methodPicker

                if let error = store.restoreErrorMessage, !error.isEmpty {
                    errorBanner(error)
                }

                inputSection

                actionButtons
            }
            .padding(24)
            .frame(width: 440)
            .liquidGlassSurface(cornerRadius: 14, shadowRadius: 22, shadowY: 10)
            .padding(18)
        }
        .onAppear {
            focusCurrentField()
        }
        .onChange(of: selectedMethod) { _, newMethod in
            store.switchRestoreMethod(newMethod.bridgeMethod)
            focusCurrentField()
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(liquidGlassEnabled ? AnyShapeStyle(LinearGradient(
                        colors: [accent.opacity(0.95), Color.indigo.opacity(0.92), Color(red: 0.85, green: 0.26, blue: 0.65).opacity(0.88)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )) : AnyShapeStyle(accent))
                    .frame(width: 44, height: 44)
                    .overlay {
                        if liquidGlassEnabled {
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(
                                    LinearGradient(
                                        colors: [Color.white.opacity(0.65), Color.white.opacity(0.10)],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    ),
                                    lineWidth: 1
                                )
                        }
                    }
                    .shadow(color: liquidGlassEnabled ? accent.opacity(0.38) : .clear, radius: 10, y: 4)

                SolarIcon(name: .shieldLock, size: 20)
                    .foregroundStyle(.white)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text("Restore Encrypted Messages")
                    .font(.googleSans(size: 17, weight: .bold))
                Text("Unlock end-to-end encrypted chat history")
                    .font(.googleSans(size: 12, weight: .regular))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button {
                store.showRestoreSheet = false
                dismiss()
            } label: {
                SolarIcon(name: .close, size: 12)
                    .foregroundStyle(.secondary)
                    .padding(7)
                    .liquidGlassPill(accent: accent)
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)
        }
    }

    // MARK: - Segmented Liquid Glass Picker

    private var methodPicker: some View {
        HStack(spacing: 6) {
            ForEach(RestoreMethod.allCases) { method in
                let isSelected = selectedMethod == method
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        selectedMethod = method
                    }
                } label: {
                    Text(method.label)
                        .font(.googleSans(size: 12, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? accent : .secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .liquidGlassPill(selected: isSelected, accent: accent)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .liquidGlassInputContainer(cornerRadius: 14, isFocused: false, accent: accent)
    }

    // MARK: - Method Inputs

    @ViewBuilder
    private var inputSection: some View {
        switch selectedMethod {
        case .pin:
            pinInputView
        case .recoveryCode:
            recoveryCodeInputView
        case .oneTimeCode:
            oneTimeCodeInputView
        }
    }

    private var pinInputView: some View {
        let digits = Array(pinCode.prefix(6))

        return VStack(spacing: 14) {
            Text("Enter your 6-digit Messenger PIN for secure storage.")
                .font(.googleSans(size: 12.5, weight: .regular))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            HStack(spacing: 8) {
                ForEach(0..<6, id: \.self) { idx in
                    ZStack {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(liquidGlassEnabled ? AnyShapeStyle(.thinMaterial) : AnyShapeStyle(MessengerSolidPalette.input(for: colorScheme)))
                            .overlay {
                                if liquidGlassEnabled {
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .strokeBorder(
                                            idx < digits.count ? accent.opacity(0.75) : Color.white.opacity(0.22),
                                            lineWidth: idx < digits.count ? 1.3 : 0.8
                                        )
                                }
                            }
                            .frame(width: 44, height: 48)

                        if idx < digits.count {
                            Circle()
                                .fill(Color.primary)
                                .frame(width: 10, height: 10)
                        }
                    }
                }
            }

            SecureField("6-digit PIN", text: $pinCode)
                .textFieldStyle(.plain)
                .font(.googleSans(size: 12, weight: .semibold))
                .multilineTextAlignment(.center)
                .focused($focusedField, equals: .pin)
                .onChange(of: pinCode) { _, newValue in
                    let filtered = newValue.filter(\.isNumber)
                    if filtered != newValue || filtered.count > 6 {
                        pinCode = String(filtered.prefix(6))
                    }
                }
                .onSubmit { submitIfValid() }
                .padding(.horizontal, 12)
                .liquidGlassSingleLineInput(cornerRadius: 14, isFocused: focusedField == .pin, accent: accent)
        }
    }

    private var recoveryCodeInputView: some View {
        VStack(spacing: 12) {
            Text("Enter or paste your 40-character recovery code.")
                .font(.googleSans(size: 12.5, weight: .regular))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            HStack(spacing: 8) {
                TextField("40-character recovery code", text: $recoveryCode)
                    .textFieldStyle(.plain)
                    .font(.googleSans(size: 12, weight: .medium))
                    .focused($focusedField, equals: .recoveryCode)
                    .onSubmit { submitIfValid() }

                Button {
                    if let pasted = NSPasteboard.general.string(forType: .string) {
                        recoveryCode = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                } label: {
                    Label { Text("Paste") } icon: { SolarIcon(name: .clipboardPaste, size: 13) }
                        .font(.googleSans(size: 11.5, weight: .semibold))
                        .foregroundStyle(accent)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .liquidGlassPill(selected: true, accent: accent)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12)
            .liquidGlassSingleLineInput(cornerRadius: 14, isFocused: focusedField == .recoveryCode, accent: accent)
        }
    }

    private var oneTimeCodeInputView: some View {
        VStack(spacing: 12) {
            Text("Enter the 6-digit one-time code sent to your trusted device.")
                .font(.googleSans(size: 12.5, weight: .regular))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            TextField("6-digit one-time code", text: $oneTimeCode)
                .textFieldStyle(.plain)
                .font(.googleSans(size: 12, weight: .semibold))
                .multilineTextAlignment(.center)
                .focused($focusedField, equals: .oneTimeCode)
                .onChange(of: oneTimeCode) { _, newValue in
                    let filtered = newValue.filter(\.isNumber)
                    if filtered != newValue || filtered.count > 6 {
                        oneTimeCode = String(filtered.prefix(6))
                    }
                }
                .onSubmit { submitIfValid() }
                .padding(.horizontal, 12)
                .liquidGlassSingleLineInput(cornerRadius: 14, isFocused: focusedField == .oneTimeCode, accent: accent)
        }
    }

    // MARK: - Actions & Error Banner

    private var actionButtons: some View {
        VStack(spacing: 8) {
            Button {
                submitIfValid()
            } label: {
                HStack(spacing: 8) {
                    if store.isSubmittingRestore {
                        ProgressView()
                            .controlSize(.small)
                            .tint(.white)
                    }
                    Text(store.isSubmittingRestore ? "Restoring…" : "Restore Messages")
                }
            }
            .buttonStyle(LiquidGlassPrimaryButtonStyle(accent: accent))
            .disabled(isSubmitDisabled)
            .opacity(isSubmitDisabled ? 0.65 : 1.0)

            Button {
                store.engine.openE2EERestore()
            } label: {
                Label { Text("Open Prompt in Engine") } icon: { SolarIcon(name: .refresh, size: 14) }
            }
            .buttonStyle(LiquidGlassSecondaryButtonStyle())
            .disabled(store.isSubmittingRestore)
        }
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(spacing: 8) {
            SolarIcon(name: .dangerTriangle, size: 13)
                .foregroundStyle(liquidGlassEnabled ? Color.red : Color.white)
            Text(message)
                .font(.googleSans(size: 12, weight: .medium))
                .foregroundStyle(liquidGlassEnabled ? Color.red : Color.white)
                .multilineTextAlignment(.leading)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(liquidGlassEnabled ? Color.red.opacity(0.12) : Color.red, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            if liquidGlassEnabled {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.red.opacity(0.28), lineWidth: 0.8)
            }
        }
    }

    private func submitIfValid() {
        let trimmed = activeCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !isSubmitDisabled, !trimmed.isEmpty else { return }
        store.submitRestoreCode(trimmed)
    }

    private func focusCurrentField() {
        switch selectedMethod {
        case .pin: focusedField = .pin
        case .recoveryCode: focusedField = .recoveryCode
        case .oneTimeCode: focusedField = .oneTimeCode
        }
    }
}
