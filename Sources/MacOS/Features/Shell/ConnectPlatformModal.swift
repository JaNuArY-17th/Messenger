import SwiftUI

enum ConnectPlatformOptions {
    static func available(_ providers: [MessagingProviderID], connected: [MessagingProviderID]) -> [MessagingProviderID] {
        providers.filter { $0 == .zalo || !connected.contains($0) }
    }
}

struct ConnectModalStateObserver: ViewModifier {
    let store: WorkspaceStore
    @Binding var selected: MessagingProviderID
    @Binding var movingForward: Bool
    @Binding var isPresented: Bool

    func body(content: Content) -> some View {
        content
            .onChange(of: store.zaloAdapter?.pendingLoginSlotID) { previous, pending in
                if pending != nil {
                    selected = .zalo
                    movingForward = true
                    withAnimation(.easeInOut(duration: 0.18)) { isPresented = true }
                } else if previous != nil, isPresented, selected == .zalo {
                    withAnimation(.easeInOut(duration: 0.18)) { isPresented = false }
                }
            }
            .onChange(of: selected) { previous, selected in
                if previous == .zalo, selected != .zalo {
                    store.zaloAdapter?.closePendingLogin()
                }
            }
            .onChange(of: store.connectedProviders) { previous, connected in
                store.reconcileConnectedProviders()
                guard isPresented, !previous.contains(selected), connected.contains(selected) else { return }
                if selected == .zalo {
                    guard let adapter = store.zaloAdapter, adapter.pendingLoginSlotID == nil,
                          adapter.store.account != nil, !adapter.store.needsPostLoginImportPrompt else { return }
                }
                isPresented = false
            }
    }
}

/// An in-window connect surface with a fixed size and scrollable form content.
struct ConnectPlatformModal: View {
    let store: WorkspaceStore
    @Binding var selected: MessagingProviderID
    @Binding var movingForward: Bool
    let onClose: () -> Void

    private var available: [MessagingProviderID] {
        ConnectPlatformOptions.available(store.availableProviders, connected: store.connectedProviders)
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
                                    .nativeGlass(in: Circle())
                            }
                            .buttonStyle(.plain)
                            .keyboardShortcut(.cancelAction)
                            .accessibilityLabel(store.l10n.common.close)
                        }
                    }
                    .padding(.horizontal, 16)
                    .frame(height: 44)

                    ProviderConnectCarousel(store: store, selected: $selected, movingForward: $movingForward,
                                            available: available, modal: true, onConnected: onClose)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(width: max(0, min(760, geometry.size.width - 40)),
                       height: max(0, min(720, geometry.size.height - 40)))
                .background {
                    LiquidGlassBackground()
                }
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
