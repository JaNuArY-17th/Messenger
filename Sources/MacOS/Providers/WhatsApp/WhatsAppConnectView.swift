import AppKit
import CoreImage.CIFilterBuiltins
import SwiftUI

struct WhatsAppConnectView: View {
    @Bindable var store: WhatsAppStore
    var onConnected: (() -> Void)? = nil

    @Environment(\.connectFormUsesSharedBackground) private var sharedBackground
    @Environment(\.connectLanguage) private var connectLanguage
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @FocusState private var isPhoneFocused: Bool

    enum LinkMode: Int, CaseIterable {
        case qrCode = 0
        case phoneNumber = 1
    }

    @State private var mode: LinkMode = .qrCode
    @State private var phoneInput = ""
    @State private var showPushNotification = true
    @State private var copiedPairCode = false
    @State private var qrPollTask: Task<Void, Never>?
    @State private var authTransitionTask: Task<Void, Never>?
    @State private var qrRecoveryActive = false

    /// Brand green reserved for the app logo and decorative artwork only.
    static let brand = Color(red: 0x25 / 255.0, green: 0xD3 / 255.0, blue: 0x66 / 255.0)
    /// WCAG AA button fill (`5.41:1` with white foreground across all 4 modes).
    static let tint = Color(red: 0x0F / 255.0, green: 0x7A / 255.0, blue: 0x41 / 255.0)
    /// Dark-mode default read-receipt blue (`8.05:1` on dark surfaces).
    static let readBlue = Color(red: 0x53 / 255.0, green: 0xBD / 255.0, blue: 0xEB / 255.0)

    /// Accessible green foreground for text and icons on light vs dark surfaces.
    static func accentText(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark
            ? brand
            : Color(red: 0x0E / 255.0, green: 0x7A / 255.0, blue: 0x3D / 255.0)
    }

    /// Accessible read-receipt blue across light (`≥4.9:1` on `#EAEAEA`) and dark (`8.05:1`).
    static func readBlue(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark
            ? readBlue
            : Color(red: 0x00 / 255.0, green: 0x6A / 255.0, blue: 0xA3 / 255.0)
    }

    private var l10n: L10n { L10n(language: connectLanguage) }
    private var wa: L10n.WhatsApp { l10n.whatsapp }
    private var accentText: Color { Self.accentText(for: colorScheme) }
    private var cardStroke: Color { Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.10) }

    var body: some View {
        ZStack {
            if !sharedBackground {
                LiquidGlassBackground(accent: Self.tint)
                    .ignoresSafeArea(.container, edges: .top)
            }
            ScrollView {
                VStack(spacing: 18) {
                    ProviderMark(provider: .whatsapp, size: 78)

                    VStack(spacing: 6) {
                        Text(wa.linkTitle)
                            .font(.googleSans(size: 23, weight: .bold))
                        Text(wa.linkSubtitle)
                            .font(.googleSans(size: 13))
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }

                    modePicker

                    if mode == .qrCode && store.authStep != "awaiting_pair_code" {
                        qrSection
                    } else {
                        pairPhoneSection
                    }

                    if let sync = store.historySync, sync.isActive {
                        WhatsAppHistorySyncCard(sync: sync, onRefresh: {
                            Task { await store.refreshSyncStatus() }
                        })
                    }

                    if let error = store.authError, !error.isEmpty, !(mode == .qrCode && store.authStep == "idle") {
                        errorBanner(error)
                    }
                }
                .padding(28)
                .frame(maxWidth: 440)
            }
        }
        .onAppear {
            if store.authStep == "awaiting_pair_code" {
                mode = .phoneNumber
            } else if case .needsAuth = store.authState, mode == .qrCode {
                startQRFlow()
            }
        }
        .onChange(of: store.authState) { _, next in
            if case .ready = next {
                qrPollTask?.cancel()
                onConnected?()
            }
        }
        .onDisappear {
            qrPollTask?.cancel()
            qrRecoveryActive = false
            if case .ready = store.authState {} else if store.authStep == "awaiting_qr" || store.isAuthBusy {
                authTransitionTask = Task { await store.cancelAuth() }
            }
        }
    }

    private var modePicker: some View {
        HStack(spacing: 4) {
            modeSegment(.qrCode, title: wa.modeQR)
            modeSegment(.phoneNumber, title: wa.modePhone)
        }
        .padding(3)
        .modifier(NativeGlass(shape: Capsule()))
        .overlay {
            if liquidGlassEnabled && !reduceTransparency {
                Capsule().strokeBorder(cardStroke, lineWidth: 0.75)
                    .allowsHitTesting(false)
            }
        }
        .frame(maxWidth: 340)
        .onChange(of: mode) { previous, next in
            qrPollTask?.cancel()
            qrRecoveryActive = false
            copiedPairCode = false
            if previous != next {
                authTransitionTask = Task { await store.cancelAuth() }
            }
            switch next {
            case .qrCode:
                startQRFlow()
            case .phoneNumber:
                isPhoneFocused = true
            }
        }
    }

    private func modeSegment(_ value: LinkMode, title: String) -> some View {
        let isSelected = mode == value
        return Button {
            withAnimation(.easeOut(duration: 0.14)) {
                mode = value
            }
        } label: {
            Text(title)
                .font(.googleSans(size: 12.5, weight: isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected ? .white : .primary.opacity(0.82))
                .frame(maxWidth: .infinity)
                .frame(height: 32)
                .background {
                    if isSelected {
                        Capsule().fill(Self.tint)
                    }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var qrSection: some View {
        VStack(spacing: 14) {
            if let qr = store.qrCode, let image = renderQRCode(from: qr) {
                Image(nsImage: image)
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 204, height: 204)
                    .padding(16)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(cardStroke, lineWidth: 0.75)
                            .allowsHitTesting(false)
                    }
                    .shadow(
                        color: .black.opacity(colorScheme == .dark ? 0.28 : 0.08),
                        radius: 12,
                        y: 4
                    )
            } else if store.authStep == "idle" && !qrRecoveryActive {
                VStack(spacing: 12) {
                    Text(store.authError == nil ? wa.modeQR : wa.qrLoadFailed)
                        .font(.googleSans(size: 12.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Button(l10n.common.retry) {
                        startQRFlow()
                    }
                    .buttonStyle(ConnectButtonStyle(tint: Self.tint, fillsWidth: false))
                }
                .padding(18)
                .frame(width: 236, height: 236)
                .liquidGlassSurface(cornerRadius: 16, shadowRadius: 10, shadowY: 4)
            } else {
                ZStack {
                    SkeletonBone(width: 204, height: 204, cornerRadius: 12)
                    VStack(spacing: 10) {
                        ProgressView()
                            .controlSize(.small)
                        Text(wa.generatingQR)
                            .font(.googleSans(size: 12, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(16)
                .frame(width: 236, height: 236)
                .liquidGlassSurface(cornerRadius: 16, shadowRadius: 10, shadowY: 4)
            }

            if let expiresAt = store.authExpiresAt, expiresAt > 0 {
                let expiryDate = Date(timeIntervalSince1970: expiresAt > 10_000_000_000 ? Double(expiresAt) / 1000.0 : Double(expiresAt))
                Text("\(wa.qrExpiresPrefix) \(expiryDate, style: .relative)")
                    .font(.googleSans(size: 11.5))
                    .foregroundStyle(.secondary)
            }

            Text(wa.qrInstructions)
                .font(.googleSans(size: 12))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            if store.authStep == "awaiting_qr" {
                Button(l10n.common.cancel) {
                    qrPollTask?.cancel()
                    qrRecoveryActive = false
                    authTransitionTask = Task { await store.cancelAuth() }
                }
                .buttonStyle(
                    ConnectButtonStyle(
                        tint: Self.tint,
                        fillsWidth: false,
                        isSecondary: true,
                        solidSecondaryFill: MessengerSolidPalette.input(for: colorScheme)
                    )
                )
            }
        }
    }

    private var pairPhoneSection: some View {
        let trimmedPhone = phoneInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let canRequest = !store.isAuthBusy && !trimmedPhone.isEmpty

        return VStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 10) {
                Text(wa.phoneLabel)
                    .font(.googleSans(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)

                ConnectInputRow(icon: .phone, accent: Self.tint, isFocused: isPhoneFocused) {
                    TextField("+1 415 555 1234", text: $phoneInput)
                        .focused($isPhoneFocused)
                        .onSubmit {
                            guard canRequest else { return }
                            copiedPairCode = false
                            startPairFlow()
                        }
                }

                Toggle(wa.pushNotificationToggle, isOn: $showPushNotification)
                    .font(.googleSans(size: 12))
                    .tint(Self.tint)
                    .padding(.horizontal, 4)
            }
            .padding(14)
            .liquidGlassSurface(cornerRadius: 16, shadowRadius: 8, shadowY: 3)

            if let rawCode = store.pairCode, !rawCode.isEmpty {
                let formatted = WhatsAppFormatting.formatPairCode(rawCode)
                VStack(spacing: 12) {
                    Text(wa.pairCodeInstructions)
                        .font(.googleSans(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)

                    Text(formatted)
                        .font(.googleSans(size: 28, weight: .bold).monospaced())
                        .tracking(2.0)
                        .foregroundStyle(accentText)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 10)
                        .background(
                            Self.tint.opacity(colorScheme == .dark ? 0.22 : 0.10),
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                        )
                        .overlay {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(accentText.opacity(0.28), lineWidth: 0.75)
                        }
                        .textSelection(.enabled)

                    HStack(spacing: 10) {
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(formatted, forType: .string)
                            copiedPairCode = true
                        } label: {
                            HStack(spacing: 6) {
                                SolarIcon(name: copiedPairCode ? .checkCircle : .clipboardCopy, size: 13)
                                Text(copiedPairCode ? wa.copied : wa.copyCode)
                            }
                        }
                        .buttonStyle(LiquidGlassCompactButtonStyle())

                        Button(l10n.common.cancel) {
                            qrPollTask?.cancel()
                            Task { await store.cancelAuth() }
                        }
                        .buttonStyle(LiquidGlassCompactButtonStyle())
                    }

                    Text(wa.pairPhoneHelp)
                        .font(.googleSans(size: 11.5))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding(14)
                .frame(maxWidth: .infinity)
                .liquidGlassSurface(cornerRadius: 16, shadowRadius: 8, shadowY: 3)
            }

            Button {
                copiedPairCode = false
                startPairFlow()
            } label: {
                HStack(spacing: 8) {
                    if store.isAuthBusy {
                        ProgressView().controlSize(.small).tint(.white)
                    }
                    Text(store.isAuthBusy ? wa.requestingCode : (store.pairCode == nil ? wa.getPairingCode : wa.requestNewCode))
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(
                ConnectButtonStyle(
                    tint: Self.tint,
                    isSecondary: !canRequest && !store.isAuthBusy,
                    solidSecondaryFill: MessengerSolidPalette.input(for: colorScheme)
                )
            )
            .disabled(!canRequest)
            .opacity(canRequest || store.isAuthBusy ? 1 : 0.62)
            .frame(maxWidth: 340)
        }
    }

    private func errorBanner(_ message: String) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return HStack(alignment: .top, spacing: 8) {
            SolarIcon(name: .dangerTriangle, size: 14)
                .foregroundStyle(.red)
                .padding(.top, 1)
            Text(message)
                .font(.googleSans(size: 12, weight: .medium))
                .foregroundStyle(.primary)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            Color.red.opacity(colorScheme == .dark ? 0.16 : 0.10),
            in: shape
        )
        .overlay {
            shape.strokeBorder(Color.red.opacity(0.32), lineWidth: 0.75)
        }
    }

    private func startQRFlow() {
        qrPollTask?.cancel()
        qrRecoveryActive = true
        let transition = authTransitionTask
        qrPollTask = Task {
            defer { if !Task.isCancelled { qrRecoveryActive = false } }
            await transition?.value
            var needsStart = true
            var failures = 0
            var emptyPolls = 0
            while !Task.isCancelled && mode == .qrCode {
                if case .ready = store.authState { return }
                if store.authStep == "syncing" { return }
                if needsStart {
                    await store.startQRAuth()
                    guard !Task.isCancelled else { return }
                    needsStart = false
                } else {
                    do { try await Task.sleep(for: .seconds(2)) } catch { return }
                    if let expiresAt = store.authExpiresAt, expiresAt > 0 {
                        let expirySec = expiresAt > 10_000_000_000 ? Double(expiresAt) / 1000.0 : Double(expiresAt)
                        if Date().timeIntervalSince1970 >= expirySec {
                            // The backend rotates codes on the existing channel.
                            store.qrCode = nil
                        }
                    }
                    await store.pollQRAuth()
                    guard !Task.isCancelled else { return }
                }
                if case .ready = store.authState { return }
                if store.authStep == "syncing" { return }
                if store.qrCode == nil {
                    emptyPolls += 1
                } else if let expiry = store.authExpiresAt, expiry > 0 {
                    let seconds = expiry > 10_000_000_000 ? Double(expiry) / 1000 : Double(expiry)
                    if Date().timeIntervalSince1970 >= seconds { store.qrCode = nil; emptyPolls += 1 }
                    else { emptyPolls = 0 }
                } else {
                    emptyPolls = 0
                }
                let stalled = store.authStep == "awaiting_qr" && emptyPolls >= 5
                if stalled || store.authError != nil || !["awaiting_qr", "connected"].contains(store.authStep) {
                    failures += 1
                    if failures >= 5 {
                        store.qrCode = nil
                        store.authExpiresAt = nil
                        store.authStep = "idle"
                        if store.authError == nil { store.authError = wa.qrLoadFailed }
                        return
                    }
                    needsStart = stalled || store.authStep != "awaiting_qr" || store.authError != nil && store.qrCode == nil
                    if needsStart { emptyPolls = 0 }
                    let delay = min(15, 1 << (failures - 1))
                    do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                } else if store.qrCode != nil {
                    failures = 0
                }
            }
        }
    }

    private func startPairFlow() {
        qrPollTask?.cancel()
        let transition = authTransitionTask
        qrPollTask = Task {
            await transition?.value
            guard !Task.isCancelled else { return }
            await store.startPairPhone(phone: phoneInput, showPushNotification: showPushNotification)
            while !Task.isCancelled && (store.authStep == "awaiting_pair_code" || store.authStep == "syncing") {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { break }
                await store.pollQRAuth()
            }
        }
    }

    private func renderQRCode(from string: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(string.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        let rep = NSCIImageRep(ciImage: scaled)
        let image = NSImage(size: rep.size)
        image.addRepresentation(rep)
        return image
    }
}

/// Non-blocking multi-device history sync progress card.
struct WhatsAppHistorySyncCard: View {
    let sync: WhatsAppHistorySync
    var compact: Bool = false
    var onRefresh: (() -> Void)? = nil
    var onRequestOlder: (() -> Void)? = nil

    @AppStorage(SettingsService.PrefKey.appLanguage) private var appLanguageRaw = AppLanguage.system.rawValue
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var l10n: L10n { L10n(language: AppLanguage(rawValue: appLanguageRaw) ?? .system) }
    private var wa: L10n.WhatsApp { l10n.whatsapp }
    private var accentText: Color { WhatsAppConnectView.accentText(for: colorScheme) }
    private var progressPercent: Int { Int(sync.normalizedProgress * 100) }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: compact ? 10 : 12, style: .continuous)

        Group {
            if compact {
                HStack(spacing: 8) {
                    SolarIcon(name: sync.isComplete ? .checkCircle : .refresh, size: 12)
                        .foregroundStyle(accentText)
                    Text(wa.syncStatus(sync.phase))
                        .font(.googleSans(size: 11.5, weight: .semibold))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if let progress = sync.progress, progress >= 0 {
                        Text("\(progressPercent)%")
                            .font(.googleSans(size: 10.5, weight: .semibold).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    if let onRefresh {
                        Button(action: onRefresh) {
                            SolarIcon(name: .refresh, size: 11)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help(wa.settingsRefresh)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        SolarIcon(name: sync.isComplete ? .checkCircle : .refresh, size: 14)
                            .foregroundStyle(accentText)
                        Text(wa.syncStatus(sync.phase))
                            .font(.googleSans(size: 12.5, weight: .semibold))
                        Spacer()
                        if let progress = sync.progress, progress >= 0 {
                            Text("\(progressPercent)%")
                                .font(.googleSans(size: 11, weight: .semibold).monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }

                    if !sync.isComplete {
                        ProgressView(value: sync.normalizedProgress)
                            .tint(WhatsAppConnectView.tint)
                    }

                    HStack(spacing: 12) {
                        HStack(spacing: 4) {
                            SolarIcon(name: .chatRoundDots, size: 11)
                            Text(wa.syncChatsCount(sync.syncedChats ?? 0))
                        }
                        .font(.googleSans(size: 11))
                        .foregroundStyle(.secondary)

                        HStack(spacing: 4) {
                            SolarIcon(name: .chatRound, size: 11)
                            Text(wa.syncMessagesCount(sync.syncedMessages ?? 0))
                        }
                        .font(.googleSans(size: 11))
                        .foregroundStyle(.secondary)

                        Spacer()
                        if let onRequestOlder {
                            Button(wa.loadOlder, action: onRequestOlder)
                                .font(.googleSans(size: 11, weight: .semibold))
                                .buttonStyle(.plain)
                                .foregroundStyle(accentText)
                        }
                        if let onRefresh {
                            Button(action: onRefresh) {
                                SolarIcon(name: .refresh, size: 11)
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .help(wa.settingsRefresh)
                        }
                    }
                }
                .padding(12)
            }
        }
        .modifier(NativeGlass(shape: shape))
        .overlay {
            if liquidGlassEnabled && !reduceTransparency {
                shape.strokeBorder(
                    Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.08),
                    lineWidth: 0.75
                )
                .allowsHitTesting(false)
            }
        }
    }
}
