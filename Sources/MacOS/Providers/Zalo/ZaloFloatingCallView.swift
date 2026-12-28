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
    var onDragChanged: (CGSize) -> Void = { _ in }
    var onDragEnded: (CGSize) -> Void = { _ in }

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled
    @State private var showDevices = false
    @State private var isHoveringHandle = false
    @State private var didPushDragCursor = false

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
        .animation(.spring(response: 0.28, dampingFraction: 0.86), value: mode)
        .onChange(of: isDragging) { _, dragging in
            if dragging && showDevices {
                showDevices = false
            }
            updateDragCursor(dragging: dragging)
        }
        .onChange(of: calls.phase) { _, newPhase in
            if case .failed = newPhase, mode == .compact {
                withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                    mode = .full
                }
            }
        }
        .onDisappear {
            if didPushDragCursor {
                NSCursor.pop()
                didPushDragCursor = false
            }
            if isHoveringHandle {
                isHoveringHandle = false
                NSCursor.arrow.set()
            }
        }
    }

    private func updateDragCursor(dragging: Bool) {
        if dragging {
            if !didPushDragCursor {
                NSCursor.closedHand.push()
                didPushDragCursor = true
            }
        } else {
            if didPushDragCursor {
                NSCursor.pop()
                didPushDragCursor = false
            }
            isHoveringHandle = false
            NSCursor.arrow.set()
        }
    }

    private func dragGesture(minimumDistance: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: minimumDistance, coordinateSpace: .global)
            .onChanged { value in
                onDragChanged(value.translation)
            }
            .onEnded { value in
                onDragEnded(value.translation)
            }
    }

    private func dragHandle(width: CGFloat) -> some View {
        ZStack {
            Capsule()
                .fill(handleColor)
                .frame(width: width, height: 4)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 18)
        .contentShape(Rectangle())
        .onHover { hovering in
            guard !isDragging else { return }
            if isHoveringHandle != hovering {
                isHoveringHandle = hovering
            }
            if hovering {
                NSCursor.openHand.set()
            } else {
                NSCursor.arrow.set()
            }
        }
        .gesture(dragGesture(minimumDistance: 0))
        .accessibilityLabel("Kéo để di chuyển")
    }

    private var handleColor: Color {
        if isDragging || isHoveringHandle {
            return colorScheme == .dark ? Color.white.opacity(0.62) : Color.black.opacity(0.48)
        }
        return colorScheme == .dark ? Color.white.opacity(0.36) : Color.black.opacity(0.28)
    }

    // MARK: - Full Mode

    private var fullCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            dragHandle(width: 38)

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
        }
        .padding(.top, 6)
        .padding(.horizontal, 14)
        .padding(.bottom, 14)
        .frame(width: calls.remoteFrames.isEmpty ? 286 : 320)
        .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .zaloFloatingCallSurface(
            RoundedRectangle(cornerRadius: 20, style: .continuous),
            accent: accent,
            isDragging: isDragging
        )
    }

    private var headerRow: some View {
        HStack(spacing: 10) {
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
            }
            .contentShape(Rectangle())
            .gesture(dragGesture(minimumDistance: 3))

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
        VStack(spacing: 6) {
            dragHandle(width: 30)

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
        }
        .padding(.top, 5)
        .padding(.horizontal, 10)
        .padding(.bottom, 9)
        .fixedSize()
        .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .zaloFloatingCallSurface(
            RoundedRectangle(cornerRadius: 20, style: .continuous),
            accent: accent,
            isDragging: isDragging
        )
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
        .appPopover(isPresented: $showDevices) {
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

// MARK: - High-Contrast Floating Call Surface (No Bright Border)

private struct ZaloFloatingCallSurfaceModifier<S: InsettableShape>: ViewModifier {
    let shape: S
    let accent: Color
    let isDragging: Bool

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var usesGlass: Bool {
        liquidGlassEnabled && !reduceTransparency
    }

    func body(content: Content) -> some View {
        content
            .background {
                if usesGlass {
                    Color.clear.nativeGlass(in: shape)
                } else {
                    shape.fill(
                        colorScheme == .dark
                            ? Color(red: 0.16, green: 0.17, blue: 0.21)
                            : Color(white: 0.98)
                    )
                }
            }
            .clipShape(shape)
            .shadow(
                color: .black.opacity(colorScheme == .dark ? 0.44 : 0.16),
                radius: 18,
                y: 8
            )
    }
}

private extension View {
    func zaloFloatingCallSurface<S: InsettableShape>(
        _ shape: S,
        accent: Color,
        isDragging: Bool
    ) -> some View {
        modifier(ZaloFloatingCallSurfaceModifier(shape: shape, accent: accent, isDragging: isDragging))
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
            Circle().fill(
                Color.primary.opacity(
                    colorScheme == .dark
                        ? (isHovering ? 0.18 : 0.11)
                        : (isHovering ? 0.12 : 0.07)
                )
            )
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
