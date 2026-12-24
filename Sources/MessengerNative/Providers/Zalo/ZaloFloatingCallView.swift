import AppKit
import SwiftUI

enum ZaloCallCardMode: Equatable {
    case full
    case compact
}

struct ZaloFloatingCallView: View {
    @Bindable var calls: ZaloCallController
    var avatarURL: String?
    var members: [ConversationAvatarMember]?
    var memberCount: Int?
    var accent: Color = .accentColor
    @Binding var mode: ZaloCallCardMode
    var isDragging: Bool = false

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled
    @State private var showDevices = false

    var body: some View {
        Group {
            switch mode {
            case .full:
                fullCard
                    .transition(.scale(scale: 0.94, anchor: .topTrailing).combined(with: .opacity))
            case .compact:
                compactCard
                    .transition(.scale(scale: 0.92, anchor: .topTrailing).combined(with: .opacity))
            }
        }
        .scaleEffect(isDragging ? 1.025 : 1.0)
        .animation(.spring(response: 0.24, dampingFraction: 0.84), value: isDragging)
        .animation(.spring(response: 0.28, dampingFraction: 0.86), value: mode)
        .onHover { hovering in
            if isDragging {
                NSCursor.closedHand.set()
            } else if hovering {
                NSCursor.arrow.set()
            }
        }
        .onChange(of: isDragging) { _, dragging in
            if dragging {
                NSCursor.closedHand.set()
            } else {
                NSCursor.arrow.set()
            }
        }
        .onDisappear {
            if isDragging {
                NSCursor.arrow.set()
            }
        }
    }

    // MARK: - Full Mode

    private var fullCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            headerRow

            if case .failed(let error) = calls.phase {
                Text(error)
                    .font(.googleSans(size: 12, weight: .medium))
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        Color.red.opacity(colorScheme == .dark ? 0.16 : 0.10),
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                    )
            }

            if !calls.remoteFrames.isEmpty {
                videoGrid
            }

            fullControlsRow
                .allowsHitTesting(!isDragging)
        }
        .padding(14)
        .frame(width: calls.remoteFrames.isEmpty ? 286 : 320)
        .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .frostedSquircleSurface(
            cornerRadius: 20,
            tint: accent,
            shadowRadius: isDragging ? 24 : 16,
            shadowY: isDragging ? 12 : 8
        )
        .overlay {
            if isDragging {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(accent.opacity(0.65), lineWidth: 1.2)
                    .allowsHitTesting(false)
            }
        }
    }

    private var headerRow: some View {
        HStack(spacing: 10) {
            ZStack {
                ConversationAvatarView(
                    urlString: avatarURL,
                    title: calls.title.isEmpty ? "Zalo" : calls.title,
                    members: members,
                    size: 40,
                    memberCount: memberCount
                )
                .overlay {
                    Circle()
                        .strokeBorder(
                            statusRingColor.opacity(colorScheme == .dark ? 0.75 : 0.65),
                            lineWidth: 1.5
                        )
                }
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(calls.title.isEmpty ? "Cuộc gọi Zalo" : calls.title)
                    .font(.googleSans(size: 14, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                HStack(spacing: 5) {
                    SolarIcon(name: calls.video ? .videoCamera : .phone, size: 11)
                        .foregroundStyle(statusTextColor)

                    statusSubtitle
                }
            }

            Spacer(minLength: 4)

            ZaloCallCircleButton(
                systemImage: "arrow.down.right.and.arrow.up.left",
                helpText: "Thu gọn",
                size: 28,
                iconSize: 11
            ) {
                withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                    mode = .compact
                }
            }
            .allowsHitTesting(!isDragging)
        }
    }

    @ViewBuilder
    private var statusSubtitle: some View {
        switch calls.phase {
        case .dialing:
            Text("Đang kết nối…")
                .font(.googleSans(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)
        case .ringing:
            Text(calls.incoming ? "Cuộc gọi đến" : "Đang đổ chuông…")
                .font(.googleSans(size: 11.5, weight: .medium))
                .foregroundStyle(calls.incoming ? Color.green : .secondary)
        case .connecting:
            Text("Đang nhận cuộc gọi…")
                .font(.googleSans(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)
        case .connected:
            if let connectedAt = calls.connectedAt {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text(formatDuration(from: connectedAt, to: context.date))
                        .font(.googleSans(size: 11.5, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(Color.green)
                }
            } else {
                Text("Đang gọi")
                    .font(.googleSans(size: 11.5, weight: .semibold))
                    .foregroundStyle(Color.green)
            }
        case .failed:
            Text("Cuộc gọi thất bại")
                .font(.googleSans(size: 11.5, weight: .medium))
                .foregroundStyle(.red)
        case .idle:
            EmptyView()
        }
    }

    private var videoGrid: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 132), spacing: 8)], spacing: 8) {
            ForEach(calls.remoteFrames.keys.sorted(), id: \.self) { key in
                if let frame = calls.remoteFrames[key] {
                    Image(decorative: frame.image, scale: 1)
                        .resizable()
                        .scaledToFill()
                        .frame(height: 120)
                        .frame(maxWidth: .infinity)
                        .background(Color.black)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75)
                        }
                }
            }
        }
    }

    @ViewBuilder
    private var fullControlsRow: some View {
        if calls.phase == .ringing && calls.incoming {
            HStack(spacing: 8) {
                Button {
                    calls.answer(accept: false)
                } label: {
                    Label("Từ chối", systemImage: "phone.down.fill")
                }
                .buttonStyle(ZaloCallPillButtonStyle(tint: .red, prominent: false))

                Button {
                    calls.answer(accept: true)
                } label: {
                    Label("Nhận", systemImage: "phone.fill")
                }
                .buttonStyle(ZaloCallPillButtonStyle(tint: .green, prominent: true))
            }
        } else if case .failed = calls.phase {
            Button("Đóng") {
                calls.dismissFailure()
            }
            .buttonStyle(LiquidGlassSecondaryButtonStyle(cornerRadius: 12))
        } else {
            HStack(spacing: 8) {
                if calls.phase == .connected {
                    muteButton(size: 38, iconSize: 15)
                    cameraButton(size: 38, iconSize: 15)
                    deviceSettingsButton(size: 38, iconSize: 14)
                }
                Spacer(minLength: 0)
                endCallButton(size: 38, iconSize: 15, pillText: calls.phase == .connected ? nil : "Huỷ")
            }
        }
    }

    // MARK: - Compact Mode (Action Buttons Only)

    private var compactCard: some View {
        HStack(spacing: 8) {
            if calls.phase == .ringing && calls.incoming {
                ZaloCallCircleButton(
                    systemImage: "phone.fill",
                    helpText: "Nhận cuộc gọi",
                    tint: .green,
                    prominent: true,
                    size: 34,
                    iconSize: 14
                ) {
                    calls.answer(accept: true)
                }
                ZaloCallCircleButton(
                    systemImage: "phone.down.fill",
                    helpText: "Từ chối",
                    tint: .red,
                    prominent: true,
                    size: 34,
                    iconSize: 14
                ) {
                    calls.answer(accept: false)
                }
            } else if case .failed = calls.phase {
                ZaloCallCircleButton(
                    systemImage: "xmark",
                    helpText: "Đóng",
                    tint: .red,
                    prominent: false,
                    size: 34,
                    iconSize: 13
                ) {
                    calls.dismissFailure()
                }
            } else {
                if calls.phase == .connected {
                    muteButton(size: 34, iconSize: 14)
                    cameraButton(size: 34, iconSize: 14)
                    deviceSettingsButton(size: 34, iconSize: 13)
                }
                endCallButton(size: 34, iconSize: 14)
            }

            Divider()
                .frame(height: 18)
                .opacity(0.4)

            ZaloCallCircleButton(
                systemImage: "arrow.up.left.and.arrow.down.right",
                helpText: "Mở rộng",
                size: 34,
                iconSize: 12
            ) {
                withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                    mode = .full
                }
            }
        }
        .allowsHitTesting(!isDragging)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .contentShape(Capsule())
        .messengerFloatingPanel(
            Capsule(),
            shadowRadius: isDragging ? 22 : 12,
            shadowY: isDragging ? 10 : 5
        )
        .overlay {
            if isDragging {
                Capsule()
                    .strokeBorder(accent.opacity(0.65), lineWidth: 1.2)
                    .allowsHitTesting(false)
            }
        }
    }

    // MARK: - Shared Action Buttons

    private func muteButton(size: CGFloat, iconSize: CGFloat) -> some View {
        ZaloCallCircleButton(
            systemImage: calls.muted ? "mic.slash.fill" : "mic.fill",
            helpText: calls.muted ? "Bật micro" : "Tắt micro",
            tint: calls.muted ? .orange : nil,
            prominent: calls.muted,
            size: size,
            iconSize: iconSize
        ) {
            calls.toggleMute()
        }
    }

    private func cameraButton(size: CGFloat, iconSize: CGFloat) -> some View {
        ZaloCallCircleButton(
            systemImage: calls.cameraOn ? "video.fill" : "video.slash.fill",
            helpText: calls.cameraOn ? "Tắt camera" : "Bật camera",
            tint: calls.cameraOn ? accent : nil,
            prominent: calls.cameraOn,
            size: size,
            iconSize: iconSize
        ) {
            calls.toggleCamera()
        }
    }

    private func deviceSettingsButton(size: CGFloat, iconSize: CGFloat) -> some View {
        ZaloCallCircleButton(
            systemImage: "slider.horizontal.3",
            helpText: "Thiết bị cho cuộc gọi tiếp theo",
            size: size,
            iconSize: iconSize
        ) {
            showDevices = true
        }
        .popover(isPresented: $showDevices) {
            ZaloCallDeviceSettings()
                .padding(16)
                .frame(width: 300)
        }
    }

    @ViewBuilder
    private func endCallButton(size: CGFloat, iconSize: CGFloat, pillText: String? = nil) -> some View {
        if let pillText {
            Button {
                calls.end()
            } label: {
                Label(pillText, systemImage: "phone.down.fill")
            }
            .buttonStyle(ZaloCallPillButtonStyle(tint: .red, prominent: true))
        } else {
            ZaloCallCircleButton(
                systemImage: "phone.down.fill",
                helpText: "Kết thúc",
                tint: .red,
                prominent: true,
                size: size,
                iconSize: iconSize
            ) {
                calls.end()
            }
        }
    }

    // MARK: - Helpers

    private var statusRingColor: Color {
        switch calls.phase {
        case .connected: .green
        case .ringing where calls.incoming: .green
        case .failed: .red
        default: accent
        }
    }

    private var statusTextColor: Color {
        switch calls.phase {
        case .connected: .green
        case .ringing where calls.incoming: .green
        case .failed: .red
        default: .secondary
        }
    }

    private func formatDuration(from start: Date, to now: Date) -> String {
        let elapsed = max(0, Int(now.timeIntervalSince(start)))
        let hours = elapsed / 3600
        let minutes = (elapsed % 3600) / 60
        let seconds = elapsed % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%02d:%02d", minutes, seconds)
    }
}

// MARK: - Design-Matched Call Buttons

private struct ZaloCallCircleButton: View {
    let systemImage: String
    let helpText: String
    var tint: Color? = nil
    var prominent: Bool = false
    var size: CGFloat = 36
    var iconSize: CGFloat = 14
    let action: () -> Void

    @State private var isHovering = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: iconSize, weight: .semibold))
                .foregroundStyle(foregroundColor)
                .frame(width: size, height: size)
                .background(backgroundView)
                .overlay {
                    if liquidGlassEnabled {
                        Circle()
                            .strokeBorder(borderColor, lineWidth: 0.75)
                            .allowsHitTesting(false)
                    }
                }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .help(helpText)
        .accessibilityLabel(helpText)
    }

    private var foregroundColor: Color {
        if prominent { return .white }
        if let tint { return tint }
        return .primary.opacity(isHovering ? 0.96 : 0.80)
    }

    @ViewBuilder
    private var backgroundView: some View {
        if prominent, let tint {
            Circle().fill(tint.opacity(isHovering ? 0.92 : 1.0))
        } else if let tint {
            Circle().fill(tint.opacity(isHovering ? 0.24 : 0.16))
        } else if liquidGlassEnabled {
            Circle()
                .fill(.thinMaterial)
                .overlay {
                    Circle().fill(Color.primary.opacity(isHovering ? (colorScheme == .dark ? 0.12 : 0.08) : 0.03))
                }
        } else {
            Circle().fill(Color.primary.opacity(isHovering ? 0.15 : 0.09))
        }
    }

    private var borderColor: Color {
        if prominent {
            return Color.white.opacity(0.35)
        }
        if let tint {
            return tint.opacity(0.40)
        }
        return Color.white.opacity(colorScheme == .dark ? 0.18 : 0.45)
    }
}

private struct ZaloCallPillButtonStyle: ButtonStyle {
    var tint: Color
    var prominent: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.googleSans(size: 12.5, weight: .semibold))
            .foregroundStyle(prominent ? Color.white : tint)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background {
                if prominent {
                    Capsule().fill(tint.opacity(configuration.isPressed ? 0.82 : 0.95))
                } else {
                    Capsule().fill(tint.opacity(colorScheme == .dark ? 0.20 : 0.14))
                }
            }
            .overlay {
                if liquidGlassEnabled {
                    Capsule()
                        .strokeBorder(
                            prominent ? Color.white.opacity(0.32) : tint.opacity(0.42),
                            lineWidth: 0.75
                        )
                        .allowsHitTesting(false)
                }
            }
            .scaleEffect(configuration.isPressed ? 0.97 : 1.0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}
