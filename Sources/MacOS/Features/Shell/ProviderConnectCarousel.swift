import SwiftUI

struct ProviderConnectCarousel: View {
    let store: WorkspaceStore
    @Binding var selected: MessagingProviderID
    @Binding var movingForward: Bool
    var available: [MessagingProviderID]? = nil
    var modal = false
    var onConnected: (() -> Void)? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var providers: [MessagingProviderID] {
        available ?? store.availableProviders
    }
    var body: some View {
        Group {
            if modal {
                GeometryReader { geometry in
                    CustomScrollView {
                        form
                            .frame(minHeight: geometry.size.height)
                    }
                }
            } else {
                form
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            if !modal {
                LiquidGlassBackground(accent: selected == .messenger ? store.accentTheme.color : selected.inboxThemeColor)
            }
        }
        .clipped()
        .overlay {
            if providers.count > 1 || (modal && !providers.isEmpty) {
                HStack {
                    arrow("chevron.left", label: "Previous platform") { move(-1) }
                        .disabled(providers.count < 2)
                    Spacer(minLength: 0)
                    arrow("chevron.right", label: "Next platform") { move(1) }
                        .disabled(providers.count < 2)
                }
                .padding(.horizontal, modal ? 16 : 28)
            }
        }
        .task(id: selected) {
            guard modal, selected == .zalo, let adapter = store.zaloAdapter,
                  !adapter.connectedStores.isEmpty, adapter.pendingLoginSlotID == nil,
                  !Task.isCancelled else { return }
            await adapter.addAccount()
        }
    }

    @ViewBuilder
    private var selectedForm: some View {
        if modal, selected == .zalo, let adapter = store.zaloAdapter,
           let slot = adapter.pendingLoginSlotID, let accountStore = adapter.storesBySlot[slot] {
            if accountStore.isStartingBackend {
                ProgressView().frame(maxWidth: .infinity, minHeight: 280)
            } else {
                ZaloConnectView(store: accountStore, onConnected: {
                    adapter.closePendingLogin()
                    onConnected?()
                })
            }
        } else if modal, selected == .zalo, let adapter = store.zaloAdapter {
            ZaloConnectView(store: adapter.store, onConnected: { onConnected?() })
        } else if let form = store.authenticationView(for: selected) {
            form
        }
    }

    private var form: some View {
        ZStack {
            selectedForm.environment(\.connectFormUsesSharedBackground, true)
                    .environment(\.connectLanguage, store.appLanguage)
                    .id(selected)
                    .transition(reduceMotion ? .identity : .asymmetric(
                        insertion: .offset(x: movingForward ? 36 : -36).combined(with: .opacity),
                        removal: .offset(x: movingForward ? -36 : 36).combined(with: .opacity)))
        }
        .frame(maxWidth: .infinity)
        .animation(reduceMotion ? nil : .timingCurve(0.22, 0.75, 0.25, 1, duration: 0.26), value: selected)
    }
    private func arrow(_ icon: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 25, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 52, height: 52)
                .nativeGlass(in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
    private func move(_ delta: Int) {
        guard let index = providers.firstIndex(of: selected), !providers.isEmpty else { return }
        movingForward = delta > 0
        selected = providers[(index + delta + providers.count) % providers.count]
    }
}
