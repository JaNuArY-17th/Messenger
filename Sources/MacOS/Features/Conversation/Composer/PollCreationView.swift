import SwiftUI

/// Composer popover for creating a Messenger poll. Polls are group-only
/// (pinned mautrix-meta ROADMAP.md); the entry point is gated by
/// `WorkspaceStore.canCreatePollInActiveThread`.
struct PollCreationView: View {
    @Bindable var store: WorkspaceStore
    var onClose: () -> Void = {}

    @State private var question: String = ""
    @State private var options: [String] = ["", ""]
    @State private var submitting = false
    @FocusState private var focusedField: Field?

    private enum Field: Hashable {
        case question
        case option(Int)
    }

    private var accent: Color {
        let theme = store.activeHeader?.threadId == store.selectedThreadID ? store.activeHeader?.theme : nil
        return theme?.color(theme?.controls) ?? theme?.color(theme?.outgoing) ?? store.accentTheme.color
    }

    private var trimmedQuestion: String {
        question.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedOptions: [String] {
        options.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    private var canSend: Bool {
        !trimmedQuestion.isEmpty
            && trimmedOptions.count >= 2
            && trimmedOptions.allSatisfy { !$0.isEmpty }
            && Set(trimmedOptions).count == trimmedOptions.count
            && !store.isPollSending
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                SolarIcon(name: .layersMinimalistic, size: 20)
                    .foregroundStyle(accent)
                Text(store.l10n.createPoll)
                    .font(.googleSans(size: 16, weight: .bold))
                Spacer()
                CloseCircleButton(size: 28, iconSize: 11, accessibilityLabelText: store.l10n.close, action: onClose)
                    .keyboardShortcut(.cancelAction)
            }

            pollField(store.l10n.pollQuestionPlaceholder, text: $question, field: .question)

            ScrollViewReader { proxy in
                CustomScrollView {
                    VStack(spacing: 8) {
                        ForEach(options.indices, id: \.self) { index in
                            HStack(spacing: 6) {
                                pollField(
                                    "\(store.l10n.pollOptionPlaceholder) \(index + 1)",
                                    text: $options[index],
                                    field: .option(index)
                                )
                                if options.count > 2 {
                                    CloseCircleButton(size: 24, iconSize: 10, accessibilityLabelText: store.l10n.close) {
                                        focusedField = nil
                                        options.remove(at: index)
                                    }
                                }
                            }
                            .id(index)
                        }
                    }
                }
                .onChange(of: options.count) { oldCount, newCount in
                    if newCount > oldCount {
                        proxy.scrollTo(newCount - 1, anchor: .bottom)
                    }
                }
            }
            .frame(height: min(CGFloat(options.count) * 36 + CGFloat(options.count - 1) * 8, 212))

            if options.count < 50 {
                Button {
                    options.append("")
                    focusedField = .option(options.count - 1)
                } label: {
                    Label {
                        Text(store.l10n.addPollOption)
                    } icon: {
                        SolarIcon(name: .addCircle, size: 16)
                    }
                    .font(.googleSans(size: 12, weight: .semibold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .liquidGlassPill(accent: accent)
                }
                .buttonStyle(.plain)
                .foregroundStyle(accent)
            }

            if let error = store.pollSendErrorMessage {
                Text(error)
                    .font(.googleSans(size: 11, weight: .medium))
                    .foregroundStyle(.red)
                    .lineLimit(3)
            } else if trimmedOptions.contains(where: \.isEmpty) {
                Text(store.l10n.pollOptionCountHint)
                    .font(.googleSans(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
            }

            Button {
                submitting = true
                store.submitPoll(question: question, options: options)
                if !store.isPollSending {
                    submitting = false
                }
            } label: {
                HStack {
                    Spacer()
                    if store.isPollSending {
                        ProgressView().controlSize(.small)
                    } else {
                        Text(store.l10n.sendPoll)
                    }
                    Spacer()
                }
            }
            .buttonStyle(LiquidGlassPrimaryButtonStyle(accent: accent, cornerRadius: 12))
            .opacity(canSend ? 1 : 0.5)
            .disabled(!canSend)
        }
        .padding(16)
        .frame(width: 320)
        .liquidGlassSurface(cornerRadius: 14, shadowRadius: 0, shadowY: 0)
        .onAppear { focusedField = .question }
        .onChange(of: store.isPollSending) { _, isSending in
            if submitting && !isSending {
                submitting = false
                if store.pollSendErrorMessage == nil {
                    onClose()
                }
            }
        }
        .task(id: store.pollSendErrorMessage) {
            guard let current = store.pollSendErrorMessage else { return }
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled, store.pollSendErrorMessage == current else { return }
            store.pollSendErrorMessage = nil
        }
    }

    private func pollField(_ placeholder: String, text: Binding<String>, field: Field) -> some View {
        TextField(placeholder, text: text)
            .textFieldStyle(.plain)
            .font(.googleSans(size: 13))
            .focused($focusedField, equals: field)
            .padding(.horizontal, 12)
            .liquidGlassSingleLineInput(cornerRadius: 18, isFocused: focusedField == field, accent: accent)
    }
}
