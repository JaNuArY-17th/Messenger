import AppKit
import SwiftUI

struct E2EEPinOverlayView: View {
    @Bindable var store: MessengerStore
    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled
    @Environment(\.colorScheme) private var colorScheme

    @State private var pinCode: String = ""
    @State private var pinFocusTrigger: Int = 0

    private var accent: Color {
        store.accentTheme.color
    }

    #if DEBUG && INJECTION
    @ObservedObject var injection = InjectionObserver.shared
    #endif

    var body: some View {
        ZStack {
            Color(nsColor: .windowBackgroundColor)

            if liquidGlassEnabled {
                RadialGradient(
                    colors: [accent.opacity(0.12), .clear],
                    center: .top,
                    startRadius: 8,
                    endRadius: 280
                )
                .allowsHitTesting(false)
            }

            VStack(spacing: 18) {
                Spacer(minLength: 8)

                ZStack {
                    Circle()
                        .fill(accent.opacity(0.14))
                        .frame(width: 56, height: 56)
                    SolarIcon(name: .shieldLock, size: 23)
                        .foregroundStyle(accent)
                }

                VStack(spacing: 7) {
                    Text("Mở khóa đoạn chat")
                        .font(.googleSans(size: 18, weight: .bold))
                        .multilineTextAlignment(.center)

                    Text("Nhập mã PIN 6 chữ số để đồng bộ và mở khóa lịch sử chat được mã hóa đầu cuối.")
                        .font(.googleSans(size: 12.5))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let error = store.restoreErrorMessage, !error.isEmpty {
                    errorBanner(error)
                }

                E2EEPinInputView(
                    code: $pinCode,
                    accent: accent,
                    isDisabled: store.isSubmittingRestore,
                    focusTrigger: pinFocusTrigger,
                    boxWidth: 34,
                    boxHeight: 44,
                    boxSpacing: 7,
                    cornerRadius: 11,
                    onEdit: {
                        store.restoreErrorMessage = nil
                    },
                    onComplete: { completedCode in
                        guard !store.isSubmittingRestore else { return }
                        store.submitRestoreCode(completedCode)
                    }
                )

                HStack(spacing: 8) {
                    if store.isSubmittingRestore {
                        ProgressView()
                            .controlSize(.small)
                            .tint(accent)
                        Text("Đang xác minh mã PIN…")
                    } else {
                        Text("Mã PIN sẽ được xác minh khi nhập đủ 6 số")
                    }
                }
                .font(.googleSans(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

                VStack(spacing: 8) {
                    Button("Dùng mã khôi phục") {
                        store.openRestoreMessagesSheet()
                    }
                    .buttonStyle(.plain)
                    .font(.googleSans(size: 12, weight: .medium))
                    .foregroundStyle(accent)
                    .disabled(store.isSubmittingRestore)

                    Button("Bỏ qua tạm thời") {
                        store.dismissE2EEPinChallenge()
                    }
                    .buttonStyle(.plain)
                    .font(.googleSans(size: 11.5, weight: .regular))
                    .foregroundStyle(.secondary)
                    .disabled(store.isSubmittingRestore)
                }
                .padding(.top, 4)

                Spacer(minLength: 8)
            }
            .padding(.horizontal, 20)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .contentShape(Rectangle())
        .onAppear {
            pinFocusTrigger += 1
        }
        .onChange(of: store.isSubmittingRestore) { _, isSubmitting in
            if !isSubmitting, store.restoreErrorMessage != nil {
                pinCode = ""
                pinFocusTrigger += 1
            }
        }
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 7) {
            SolarIcon(name: .dangerTriangle, size: 13)
                .foregroundStyle(liquidGlassEnabled ? Color.red : Color.white)
            Text(message)
                .font(.googleSans(size: 11.5, weight: .medium))
                .foregroundStyle(liquidGlassEnabled ? Color.red : Color.white)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(liquidGlassEnabled ? Color.red.opacity(0.10) : Color.red, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay {
            if liquidGlassEnabled {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(Color.red.opacity(0.24), lineWidth: 0.8)
            }
        }
    }
}
