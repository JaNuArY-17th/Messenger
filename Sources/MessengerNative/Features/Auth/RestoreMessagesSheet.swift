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

        var id: String { rawValue }

        var label: String {
            switch self {
            case .pin: return "6-Digit PIN"
            case .recoveryCode: return "40-Char Code"
            }
        }

        var bridgeMethod: String {
            rawValue
        }
    }

    private enum Field: Hashable {
        case recoveryCode
    }

    @State private var selectedMethod: RestoreMethod = .pin
    @State private var pinDigits = Array(repeating: "", count: 6)
    @State private var recoveryCode: String = ""
    @FocusState private var focusedField: Field?
    @FocusState private var focusedPinDigit: Int?

    private var accent: Color {
        store.accentTheme.color
    }

    private var activeCode: String {
        switch selectedMethod {
        case .pin: return pinDigits.joined()
        case .recoveryCode: return recoveryCode
        }
    }

    private var isSubmitDisabled: Bool {
        if store.isSubmittingRestore || store.encryptedHistoryStatus?.available != true || store.encryptedHistoryStatus?.enrolled == true { return true }
        switch selectedMethod {
        case .pin:
            return pinDigits.contains(where: \.isEmpty)
        case .recoveryCode:
            return recoveryCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    #if DEBUG && INJECTION
    @ObservedObject var injection = InjectionObserver.shared
    #endif

    var body: some View {
        ZStack {
            LiquidGlassBackground(accent: accent)

            VStack(spacing: 18) {
                header

                if let historyStatus = store.encryptedHistoryStatus, !historyStatus.available {
                    Text("This Messenger account has no secure history backup.")
                        .font(.googleSans(size: 12.5))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                } else if let historyStatus = store.encryptedHistoryStatus, historyStatus.enrolled {
                    Text(backfillDescription(historyStatus.backfillState))
                        .font(.googleSans(size: 12.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                } else {
                    methodPicker
                }

                if let error = store.restoreErrorMessage, !error.isEmpty {
                    errorBanner(error)
                }

                if store.encryptedHistoryStatus?.available == true,
                   store.encryptedHistoryStatus?.enrolled != true {
                    inputSection
                }

                if selectedMethod != .pin,
                   store.encryptedHistoryStatus?.available == true,
                   store.encryptedHistoryStatus?.enrolled != true {
                    actionButtons
                }
            }
            .padding(24)
            .frame(width: 400)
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
        .onChange(of: store.isSubmittingRestore) { _, isSubmitting in
            if !isSubmitting, store.restoreErrorMessage != nil, selectedMethod == .pin {
                pinDigits = Array(repeating: "", count: 6)
                focusedPinDigit = 0
            }
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(accent.opacity(0.14))
                    .frame(width: 44, height: 44)
                SolarIcon(name: .shieldLock, size: 20)
                    .foregroundStyle(accent)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text("Restore Encrypted Messages")
                    .font(.googleSans(size: 17, weight: .bold))
                Text("Unlock end-to-end encrypted chat history")
                    .font(.googleSans(size: 12, weight: .regular))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            CloseCircleButton(size: 28, iconSize: 12, accessibilityLabelText: "Close") {
                store.showRestoreSheet = false
                dismiss()
            }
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
        }
    }

    private var pinInputView: some View {
        VStack(spacing: 14) {
            Text("Enter your 6-digit Messenger PIN for secure storage.")
                .font(.googleSans(size: 12.5, weight: .regular))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            HStack(spacing: 8) {
                ForEach(0..<6, id: \.self) { index in
                    SecureField("", text: pinDigitBinding(at: index))
                        .textFieldStyle(.plain)
                        .font(.googleSans(size: 17, weight: .semibold))
                        .multilineTextAlignment(.center)
                        .focused($focusedPinDigit, equals: index)
                        .frame(width: 42, height: 48)
                        .background(
                            liquidGlassEnabled ? AnyShapeStyle(.thinMaterial) : AnyShapeStyle(MessengerSolidPalette.input(for: colorScheme)),
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                        )
                        .overlay {
                            if liquidGlassEnabled {
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .strokeBorder(
                                        focusedPinDigit == index || !pinDigits[index].isEmpty
                                            ? accent.opacity(0.75)
                                            : Color.primary.opacity(0.12),
                                        lineWidth: focusedPinDigit == index ? 1.4 : 0.9
                                    )
                            }
                        }
                        .accessibilityLabel("PIN digit \(index + 1)")
                        .disabled(store.isSubmittingRestore)
                }
            }

            HStack(spacing: 8) {
                if store.isSubmittingRestore {
                    ProgressView()
                        .controlSize(.small)
                        .tint(accent)
                    Text("Verifying PIN…")
                } else {
                    Text("PIN is verified automatically when all 6 digits are entered")
                }
            }
            .font(.googleSans(size: 11.5, weight: .medium))
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
        }
    }

    private func pinDigitBinding(at index: Int) -> Binding<String> {
        Binding(
            get: { pinDigits[index] },
            set: { updatePinDigits(with: $0, startingAt: index) }
        )
    }

    private func updatePinDigits(with input: String, startingAt index: Int) {
        let filtered = input.filter(MessengerStore.isASCIIDigit)
        let incoming = Array(filtered)
        store.restoreErrorMessage = nil

        if incoming.isEmpty {
            pinDigits[index] = ""
            if index > 0 {
                focusedPinDigit = index - 1
            }
            return
        }

        for (offset, character) in incoming.enumerated() {
            let target = index + offset
            guard target < pinDigits.count else { break }
            pinDigits[target] = String(character)
        }

        if let nextEmpty = pinDigits.firstIndex(where: \.isEmpty) {
            focusedPinDigit = nextEmpty
        } else {
            focusedPinDigit = nil
            guard !store.isSubmittingRestore else { return }
            store.submitRestoreCode(pinDigits.joined())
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
        case .pin:
            focusedField = nil
            focusedPinDigit = 0
        case .recoveryCode:
            focusedPinDigit = nil
            focusedField = .recoveryCode
        }
    }

    private func backfillDescription(_ state: String) -> String {
        switch state {
        case "complete": return "Encrypted history is synchronized."
        case "failed": return "Some encrypted history could not be synchronized. Check your connection and retry sync."
        case "pending": return "Secure-history device enrolled. Encrypted history is waiting to sync."
        default: return "Encrypted history is syncing in the background."
        }
    }
}
