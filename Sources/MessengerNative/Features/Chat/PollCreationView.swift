import SwiftUI

/// Composer popover for creating a Messenger poll. Polls are group-only
/// (pinned mautrix-meta ROADMAP.md); the entry point is gated by
/// `MessengerStore.canCreatePollInActiveThread`.
struct PollCreationView: View {
    @Bindable var store: MessengerStore
    var onClose: () -> Void = {}

    @State private var question: String = ""
    @State private var options: [String] = ["", ""]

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
        VStack(alignment: .leading, spacing: 10) {
            Text(store.l10n.createPoll)
                .font(.googleSans(size: 13, weight: .semibold))

            TextField(store.l10n.pollQuestionPlaceholder, text: $question)
                .textFieldStyle(.roundedBorder)
                .font(.googleSans(size: 12.5))

            ForEach(options.indices, id: \.self) { index in
                HStack(spacing: 6) {
                    TextField("\(store.l10n.pollOptionPlaceholder) \(index + 1)", text: $options[index])
                        .textFieldStyle(.roundedBorder)
                        .font(.googleSans(size: 12.5))
                    if options.count > 2 {
                        Button {
                            options.remove(at: index)
                        } label: {
                            SolarIcon(name: .closeCircle, size: 14)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            HStack {
                if options.count < 50 {
                    Button {
                        options.append("")
                    } label: {
                        Label(store.l10n.addPollOption, systemImage: "plus")
                            .font(.googleSans(size: 11.5, weight: .medium))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    store.submitPoll(question: question, options: options)
                    if store.pollSendErrorMessage == nil {
                        onClose()
                    }
                } label: {
                    if store.isPollSending {
                        ProgressView().controlSize(.small)
                    } else {
                        Text(store.l10n.sendPoll)
                            .font(.googleSans(size: 12, weight: .semibold))
                    }
                }
                .buttonStyle(.plain)
                .foregroundStyle(canSend ? Color.accentColor : Color.secondary)
                .disabled(!canSend)
            }

            if let error = store.pollSendErrorMessage {
                Text(error)
                    .font(.googleSans(size: 11, weight: .medium))
                    .foregroundStyle(.red)
                    .lineLimit(3)
            } else if trimmedOptions.contains(where: \.isEmpty) && trimmedOptions.count >= 2 {
                Text(store.l10n.pollOptionCountHint)
                    .font(.googleSans(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .frame(width: 320)
    }
}
