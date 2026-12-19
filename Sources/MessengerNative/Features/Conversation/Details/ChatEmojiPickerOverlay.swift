import SwiftUI

struct ChatEmojiPickerOverlay: View {
    @Bindable var store: WorkspaceStore
    let threadID: String
    let onDismiss: () -> Void

    @State private var isSaving = false
    @State private var errorMessage: String?

    var body: some View {
        GeometryReader { geometry in
            let width = min(384, max(220, geometry.size.width - 24))
            ZStack {
                Color.black.opacity(0.65)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture { if !isSaving { onDismiss() } }

                VStack(spacing: 0) {
                    HStack {
                        Spacer()
                        Text(store.l10n.text("Biểu tượng cảm xúc", "Emoji"))
                            .font(.googleSans(size: 18, weight: .bold))
                        Spacer()
                    }
                    .padding(.vertical, 16)
                    .overlay(alignment: .trailing) {
                        Button(action: onDismiss) {
                            Image(systemName: "xmark")
                                .font(.system(size: 13, weight: .semibold))
                                .frame(width: 30, height: 30)
                                .background(Color.primary.opacity(0.12), in: Circle())
                        }
                        .buttonStyle(.plain)
                        .disabled(isSaving)
                        .accessibilityLabel(store.l10n.text("Đóng", "Close"))
                        .padding(.trailing, 12)
                    }
                    Divider()
                    EmojiPickerView(width: width - 16, embedded: true, maxGridHeight: min(330, max(80, geometry.size.height - 110))) { emoji in
                        guard !isSaving else { return }
                        isSaving = true
                        errorMessage = nil
                        Task { @MainActor in
                            defer { isSaving = false }
                            do {
                                try await store.setThreadEmoji(emoji, threadID: threadID)
                                onDismiss()
                            } catch {
                                errorMessage = error.localizedDescription
                            }
                        }
                    }
                    .disabled(isSaving)
                    if isSaving { ProgressView().controlSize(.small).padding(.bottom, 8) }
                    if let errorMessage {
                        Text(errorMessage)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .padding(10)
                    }
                }
                .frame(width: width)
                .background {
                    RoundedRectangle(cornerRadius: 14)
                        .fill(Color(nsColor: .windowBackgroundColor))
                        .onTapGesture {}
                }
                .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(Color.primary.opacity(0.12)) }
                .shadow(color: .black.opacity(0.3), radius: 20, y: 8)
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .onExitCommand { if !isSaving { onDismiss() } }
    }
}
