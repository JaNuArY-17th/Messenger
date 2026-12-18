import SwiftUI

/// An in-window connect surface with a fixed size and scrollable form content.
struct ConnectPlatformModal: View {
    let store: WorkspaceStore
    @Binding var selected: MessagingProviderID
    @Binding var movingForward: Bool
    let onClose: () -> Void

    private var available: [MessagingProviderID] {
        store.availableProviders.filter { !store.connectedProviders.contains($0) }
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Color.black.opacity(0.52)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture(perform: onClose)

                VStack(spacing: 0) {
                    ZStack {
                        ConnectProviderHeader(provider: selected, movingForward: movingForward)
                        HStack {
                            Spacer()
                            Button(action: onClose) {
                                Image(systemName: "xmark")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 30, height: 30)
                                    .background(.thinMaterial, in: Circle())
                            }
                            .buttonStyle(.plain)
                            .keyboardShortcut(.cancelAction)
                            .accessibilityLabel(store.l10n.text("Đóng", "Close"))
                        }
                    }
                    .padding(.horizontal, 16)
                    .frame(height: 44)

                    ProviderConnectCarousel(store: store, selected: $selected, movingForward: $movingForward,
                                            available: available, modal: true)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(width: max(0, min(760, geometry.size.width - 40)),
                       height: max(0, min(720, geometry.size.height - 40)))
                .background(Color(nsColor: .windowBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
                        .allowsHitTesting(false)
                }
                .shadow(color: .black.opacity(0.3), radius: 24, y: 10)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .ignoresSafeArea()
    }
}
