import AppKit
import SwiftUI
import UniformTypeIdentifiers
import UserNotifications

struct SettingsView: View {
    @AppStorage("messenger.navigationPosition") private var navigationPosition = NavigationPosition.left.rawValue
    @AppStorage("messenger.navigationTabStyle") private var navigationTabStyle = NavigationTabStyle.iconAndName.rawValue
    @AppStorage("messenger.headerTabAlignment") private var headerTabAlignment = HeaderTabAlignment.left.rawValue
    @Bindable var store: WorkspaceStore
    @Binding var appearanceColorScheme: String
    @Binding var liquidGlassEnabled: Bool
    var onClose: (() -> Void)? = nil
    var size = CGSize(width: 900, height: 620)
    @Environment(\.liquidGlassEnabled) private var glassIsEnabled
    @Environment(\.colorScheme) private var colorScheme

    @State private var selectedSection: SettingsSection = .general
    @State private var fontImportError: String?
    @State private var settingsProvider: MessagingProviderID?
    @State private var notificationTestStatus: String?
    @State private var showCustomAccentPicker = false
    @State private var videoCacheStats = VideoCacheStats(bytes: 0, count: 0)
    @State private var dbVideoBlobStats: BackendAPIClient.MediaStorageStats?
    @State private var isClearingStorage = false
    @State private var storageStatusMessage: String?
    @State private var feedbackCategory: FeedbackCategory = .bug
    @State private var feedbackTitle = ""
    @State private var feedbackBody = ""
    @State private var includeFeedbackDiagnostics = true
    @State private var feedbackStatusMessage: String?
    @AppStorage(VideoDiskCacheSettings.maxBytesKey) private var videoCacheMaxBytes = VideoDiskCacheSettings.defaultMaxBytesInt
    @AppStorage(VideoDiskCacheSettings.maxAgeDaysKey) private var videoCacheMaxAgeDays = VideoDiskCacheSettings.defaultMaxAgeDays
    private let fontManager = AppFontManager.shared
    private let loginItemManager = LoginItemManager.shared
    @AppStorage(AppDelegate.keepRunningKey) private var keepRunningInBackground = true
    @AppStorage(AppDelegate.hideDockIconKey) private var hideDockIconInBackground = true
    private let notificationManager = NotificationManager.shared

    private var accent: Color { store.accentTheme.color }

    var body: some View {
        HStack(spacing: 0) {
            sidebarColumn

            Rectangle()
                .fill(Color.primary.opacity(0.08))
                .frame(width: 0.5)

            VStack(spacing: 0) {
                headerBar

                Rectangle()
                    .fill(Color.primary.opacity(0.08))
                    .frame(height: 0.5)

                CustomScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        switch selectedSection {
                        case .general:
                            generalContent
                        case .appearance:
                            appearanceContent
                        case .notifications:
                            notificationContent
                        case .platform:
                            platformContent
                        case .feedback:
                            feedbackContent
                        }
                    }
                    .padding(22)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: size.width, height: size.height)
        .liquidGlassSurface(cornerRadius: 14, shadowRadius: 26, shadowY: 12)
    }

    private var sidebarColumn: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(store.l10n.common.settings)
                .font(.googleSans(size: 19, weight: .bold))
                .padding(.horizontal, 12)
                .padding(.top, 8)
                .padding(.bottom, 10)

            ForEach(SettingsSection.allCases) { section in
                sidebarSectionButton(section)
                if section == .platform, !store.connectedProviders.isEmpty {
                    platformSubitems
                }
            }

            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(width: 224)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .background(glassIsEnabled ? Color.primary.opacity(0.035) : Color.primary.opacity(colorScheme == .dark ? 0.03 : 0.02))
    }

    private var headerBar: some View {
        let headerTitle: String = {
            if selectedSection == .platform, !store.connectedProviders.isEmpty {
                return "\(store.l10n.platformLabel) · \(activeSettingsProvider.title)"
            }
            return selectedSection.title(store.l10n)
        }()
        return HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text(headerTitle)
                    .font(.googleSans(size: 18, weight: .bold))
                Text(selectedSection.subtitle(store.l10n))
                    .font(.googleSans(size: 11.5))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if let onClose {
                CloseCircleButton(
                    size: 30,
                    iconSize: 13,
                    accessibilityLabelText: "Close Settings",
                    action: onClose
                )
                .keyboardShortcut(.cancelAction)
            }
        }
        .padding(.horizontal, 22)
        .padding(.top, 18)
        .padding(.bottom, 12)
    }

    // MARK: - General Tab

    private var generalContent: some View {
        VStack(alignment: .leading, spacing: 18) {
            settingsCard(title: store.l10n.generalTitle) {
                settingsRow(
                    title: store.l10n.startAtLoginLabel,
                    subtitle: startAtLoginSubtitle
                ) {
                    Toggle(
                        "",
                        isOn: Binding(
                            get: { loginItemManager.isEnabled },
                            set: { loginItemManager.setEnabled($0) }
                        )
                    )
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(accent)
                    .disabled(!loginItemManager.isBundledApp)
                }

                if let error = loginItemManager.lastError {
                    rowDivider
                    Text(error)
                        .font(.googleSans(size: 11.5, weight: .medium))
                        .foregroundStyle(.red)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                }

                rowDivider
                settingsRow(
                    title: store.l10n.text("Giữ chạy nền khi đóng app", "Keep running in background"),
                    subtitle: store.l10n.text(
                        "Khi nhấn Cmd+Q hoặc đóng cửa sổ, app ẩn vào thanh menu để tiếp tục nhận thông báo.",
                        "When pressing Cmd+Q or closing the window, keep running in the menu bar to receive notifications."
                    )
                ) {
                    Toggle("", isOn: $keepRunningInBackground)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(accent)
                }

                rowDivider
                settingsRow(
                    title: store.l10n.text("Ẩn biểu tượng trên Dock khi chạy nền", "Hide Dock icon in background"),
                    subtitle: store.l10n.text(
                        "Chỉ hiển thị biểu tượng trên thanh menu khi ứng dụng đang chạy nền.",
                        "Only show the menu bar icon while running in the background."
                    )
                ) {
                    Toggle("", isOn: $hideDockIconInBackground)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(accent)
                        .disabled(!keepRunningInBackground)
                }

                rowDivider
                settingsRow(
                    title: store.l10n.text("Phiên bản", "Version"),
                    subtitle: "Messenger \(AppVersion.displayName)"
                ) {
                    EmptyView()
                }
            }
            .onAppear {
                loginItemManager.refresh()
            }

            videoStorageCard
                .task {
                    await refreshStorageStats()
                }
        }
    }

    private var videoStorageCard: some View {
        settingsCard(title: store.l10n.text("Bộ nhớ & Video Cache", "Storage & Video Cache")) {
            settingsRow(
                title: store.l10n.text("Cache video tạm", "Temporary video cache"),
                subtitle: store.l10n.text(
                    "\(ByteCountFormatter.string(fromByteCount: videoCacheStats.bytes, countStyle: .file)) · \(videoCacheStats.count) video",
                    "\(ByteCountFormatter.string(fromByteCount: videoCacheStats.bytes, countStyle: .file)) · \(videoCacheStats.count) videos"
                )
            ) {
                actionPill(store.l10n.text("Xóa cache", "Clear cache"), emphasized: videoCacheStats.count > 0) {
                    Task {
                        isClearingStorage = true
                        await VideoDiskCache.shared.clearAll()
                        storageStatusMessage = store.l10n.text("Đã xóa cache video.", "Video cache cleared.")
                        await refreshStorageStats()
                        isClearingStorage = false
                    }
                }
                .disabled(isClearingStorage || videoCacheStats.count == 0)
            }

            rowDivider

            settingsRow(
                title: store.l10n.text("Giới hạn dung lượng cache", "Cache size limit")
            ) {
                let options = VideoDiskCacheSettings.allowedMaxBytesOptions.map(IdentifiableInt.init)
                segmentedPills(
                    items: options,
                    selection: Binding(
                        get: {
                            IdentifiableInt(value: VideoDiskCacheSettings.allowedMaxBytesOptions.contains(videoCacheMaxBytes)
                                ? videoCacheMaxBytes : VideoDiskCacheSettings.defaultMaxBytesInt)
                        },
                        set: { newValue in
                            videoCacheMaxBytes = newValue.value
                            Task {
                                await VideoDiskCache.shared.pruneIfNeeded()
                                await refreshStorageStats()
                            }
                        }
                    ),
                    label: { ByteCountFormatter.string(fromByteCount: Int64($0.value), countStyle: .binary) }
                )
            }

            rowDivider

            settingsRow(
                title: store.l10n.text("Tự động xóa sau", "Auto-expire after")
            ) {
                let options = VideoDiskCacheSettings.allowedMaxAgeDaysOptions.map(IdentifiableInt.init)
                segmentedPills(
                    items: options,
                    selection: Binding(
                        get: {
                            IdentifiableInt(value: VideoDiskCacheSettings.allowedMaxAgeDaysOptions.contains(videoCacheMaxAgeDays)
                                ? videoCacheMaxAgeDays : VideoDiskCacheSettings.defaultMaxAgeDays)
                        },
                        set: { newValue in
                            videoCacheMaxAgeDays = newValue.value
                            Task {
                                await VideoDiskCache.shared.pruneIfNeeded()
                                await refreshStorageStats()
                            }
                        }
                    ),
                    label: { store.l10n.text("\($0.value) ngày", "\($0.value)d") }
                )
            }

            if let dbStats = dbVideoBlobStats, dbStats.dbVideoBlobCount > 0 {
                rowDivider
                settingsRow(
                    title: store.l10n.text("Video cũ trong DB Messenger", "Legacy videos in Messenger DB"),
                    subtitle: store.l10n.text(
                        "\(ByteCountFormatter.string(fromByteCount: dbStats.dbVideoBlobBytes, countStyle: .file)) · \(dbStats.dbVideoBlobCount) video có thể dọn an toàn (vẫn tải lại được)",
                        "\(ByteCountFormatter.string(fromByteCount: dbStats.dbVideoBlobBytes, countStyle: .file)) · \(dbStats.dbVideoBlobCount) videos safe to clear (re-downloadable)"
                    )
                ) {
                    actionPill(store.l10n.text("Dọn DB", "Clear DB"), emphasized: true) {
                        Task {
                            await clearLegacyDBVideoBlobs()
                        }
                    }
                    .disabled(isClearingStorage)
                }
            }

            if let storageStatusMessage {
                rowDivider
                Text(storageStatusMessage)
                    .font(.googleSans(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
            }
        }
    }

    private func refreshStorageStats() async {
        videoCacheStats = await VideoDiskCache.shared.totalSize()
        if let socketPath = BackendProcess.shared.socketPath {
            dbVideoBlobStats = try? await BackendAPIClient(
                socketPath: socketPath,
                accountID: BackendProcess.shared.activeAccountID
            ).mediaStorageStats()
        }
    }

    private func clearLegacyDBVideoBlobs() async {
        guard let socketPath = BackendProcess.shared.socketPath else { return }
        isClearingStorage = true
        defer { isClearingStorage = false }
        do {
            let result = try await BackendAPIClient(
                socketPath: socketPath,
                accountID: BackendProcess.shared.activeAccountID
            ).clearMediaVideoBlobs()
            let freed = ByteCountFormatter.string(fromByteCount: result.freedBytes, countStyle: .file)
            storageStatusMessage = store.l10n.text(
                "Đã dọn \(result.clearedCount) video (\(freed)) khỏi DB.",
                "Cleared \(result.clearedCount) videos (\(freed)) from DB."
            )
            await refreshStorageStats()
        } catch {
            storageStatusMessage = error.localizedDescription
        }
    }

    private var startAtLoginSubtitle: String {
        if !loginItemManager.isBundledApp {
            return store.l10n.startAtLoginUnavailable
        }
        if loginItemManager.requiresApproval {
            return store.l10n.startAtLoginRequiresApproval
        }
        return store.l10n.startAtLoginHint
    }

    // MARK: - Appearance Tab

    private var appearanceContent: some View {
        VStack(alignment: .leading, spacing: 18) {
            settingsCard(title: store.l10n.appearanceTitle) {
                settingsRow(title: store.l10n.languageLabel) {
                    segmentedPills(
                        items: AppLanguage.allCases,
                        selection: $store.appLanguage,
                        label: { $0.title(for: store.appLanguage) }
                    )
                }

                rowDivider

                settingsRow(title: store.l10n.colorSchemeLabel) {
                    segmentedPills(
                        items: AppearanceColorScheme.allCases,
                        selection: Binding(
                            get: { AppearanceColorScheme(rawValue: appearanceColorScheme) ?? .system },
                            set: { appearanceColorScheme = $0.rawValue }
                        ),
                        label: { $0.title }
                    )
                }

                rowDivider

                settingsRow(title: store.l10n.text("Vị trí điều hướng", "Navigation position")) {
                    segmentedPills(
                        items: NavigationPosition.allCases,
                        selection: Binding(
                            get: { NavigationPosition(rawValue: navigationPosition) ?? .left },
                            set: { navigationPosition = $0.rawValue }
                        ),
                        label: { $0 == .left ? store.l10n.text("Bên trái", "Left") : store.l10n.text("Trên header", "Header") }
                    )
                }

                if navigationPosition == NavigationPosition.header.rawValue {
                    rowDivider
                    settingsRow(title: store.l10n.text("Tab điều hướng", "Navigation tabs")) {
                        segmentedPills(
                            items: NavigationTabStyle.allCases,
                            selection: Binding(
                                get: { NavigationTabStyle(rawValue: navigationTabStyle) ?? .iconAndName },
                                set: { navigationTabStyle = $0.rawValue }
                            ),
                            label: { $0 == .iconOnly ? store.l10n.text("Chỉ icon", "Icon only") : store.l10n.text("Icon và tên", "Icon and name") }
                        )
                    }

                    rowDivider
                    settingsRow(title: store.l10n.text("Căn lề tab", "Tab alignment")) {
                        segmentedPills(
                            items: HeaderTabAlignment.allCases,
                            selection: Binding(
                                get: { HeaderTabAlignment(rawValue: headerTabAlignment) ?? .left },
                                set: { headerTabAlignment = $0.rawValue }
                            ),
                            label: { $0 == .left ? store.l10n.text("Bên trái", "Left") : store.l10n.text("Căn giữa", "Center") }
                        )
                    }
                }

                rowDivider

                settingsRow(
                    title: store.l10n.liquidGlassLabel,
                    subtitle: liquidGlassEnabled
                        ? "Translucent materials, highlights and glass edges enabled."
                        : "Uses solid adaptive surfaces without glass materials or borders."
                ) {
                    Toggle("", isOn: $liquidGlassEnabled)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(accent)
                }
            }

            settingsCard(title: "Chat Appearance") {
                settingsRow(title: "Accent Theme") {
                    HStack(spacing: 8) {
                        ForEach(AccentTheme.presets) { theme in
                            let selected = store.accentTheme == theme
                            Button {
                                store.accentTheme = theme
                            } label: {
                                Circle()
                                    .fill(theme.color)
                                    .frame(width: 20, height: 20)
                                    .overlay {
                                        if selected {
                                            Circle()
                                                .strokeBorder(Color.white, lineWidth: 2)
                                                .padding(2)
                                        }
                                    }
                                    .shadow(color: selected ? theme.color.opacity(0.45) : .clear, radius: 5)
                            }
                            .buttonStyle(.plain)
                            .help(theme.displayName)
                            .accessibilityLabel(theme.displayName)
                        }

                        customAccentCircleButton
                    }
                }

                rowDivider

                settingsRow(title: "Bubble Density") {
                    segmentedPills(
                        items: BubbleDensity.allCases,
                        selection: $store.bubbleDensity,
                        label: { $0.rawValue }
                    )
                }

                rowDivider

                settingsRow(
                    title: "Font Size",
                    badge: "\(String(format: "%.1f", store.messageFontSize)) pt"
                ) {
                    Slider(value: $store.messageFontSize, in: 12...18, step: 0.5)
                        .tint(accent)
                        .frame(width: 200)
                }

                rowDivider

                settingsRow(
                    title: "Bubble Roundness",
                    badge: "\(Int(store.bubbleCornerRadius)) pt"
                ) {
                    Slider(value: $store.bubbleCornerRadius, in: 14...24, step: 1)
                        .tint(accent)
                        .frame(width: 200)
                }
            }

            fontSettingsCard

            settingsCard(title: "Icon Credits") {
                settingsRow(title: "Solar Icons by 480 Design") {
                    Link(destination: URL(string: "https://creativecommons.org/licenses/by/4.0/")!) {
                        Text("CC BY 4.0")
                            .font(.googleSans(size: 12, weight: .semibold))
                            .foregroundStyle(accent)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(accent.opacity(0.12), in: Capsule())
                    }
                }
            }
        }
    }

    private var customAccentCircleButton: some View {
        let isSelected = store.accentTheme.isCustom
        let rainbowGradient = AngularGradient(
            gradient: Gradient(colors: [
                Color(red: 1.0, green: 0.23, blue: 0.19),
                Color(red: 1.0, green: 0.80, blue: 0.00),
                Color(red: 0.20, green: 0.78, blue: 0.35),
                Color(red: 0.00, green: 0.78, blue: 0.75),
                Color(red: 0.00, green: 0.48, blue: 1.00),
                Color(red: 0.69, green: 0.32, blue: 0.87),
                Color(red: 1.0, green: 0.23, blue: 0.19)
            ]),
            center: .center
        )

        return Button {
            if !store.accentTheme.isCustom {
                store.accentTheme = .custom(hex: store.lastCustomAccentHex)
            }
            showCustomAccentPicker = true
        } label: {
            Circle()
                .fill(rainbowGradient)
                .frame(width: 20, height: 20)
                .overlay {
                    if isSelected {
                        Circle()
                            .strokeBorder(Color.white, lineWidth: 1.8)
                            .padding(2.5)
                        Circle()
                            .fill(accent)
                            .frame(width: 8, height: 8)
                    }
                }
                .shadow(color: isSelected ? accent.opacity(0.45) : .clear, radius: 5)
        }
        .buttonStyle(.plain)
        .help(store.accentTheme.isCustom ? store.accentTheme.displayName : "Custom Color")
        .accessibilityLabel("Custom Accent Color")
        .popover(isPresented: $showCustomAccentPicker, arrowEdge: .bottom) {
            AccentColorPickerPopover(store: store)
        }
    }

    private func sidebarSectionButton(_ section: SettingsSection) -> some View {
        let isSelected = selectedSection == section
        let highlight = isSelected && section != .platform
        return Button {
            withAnimation(.easeOut(duration: 0.14)) {
                selectedSection = section
                if section == .platform, settingsProvider == nil {
                    settingsProvider = activeSettingsProvider
                }
            }
        } label: {
            HStack(spacing: 10) {
                SolarIcon(name: section.icon, size: 15)
                    .frame(width: 20)
                Text(section.title(store.l10n))
                    .font(.googleSans(size: 13, weight: isSelected ? .semibold : .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(isSelected ? accent : Color.primary.opacity(0.78))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background {
                if highlight {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(accent.opacity(colorScheme == .dark ? 0.18 : 0.12))
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private var platformSubitems: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(store.connectedProviders) { provider in
                let isProviderSelected = selectedSection == .platform && activeSettingsProvider == provider
                Button {
                    withAnimation(.easeOut(duration: 0.14)) {
                        selectedSection = .platform
                        settingsProvider = provider
                    }
                } label: {
                    HStack(spacing: 8) {
                        ProviderMark(provider: provider, size: 15)
                            .frame(width: 18, height: 18)
                        Text(provider.title)
                            .font(.googleSans(size: 12.5, weight: isProviderSelected ? .semibold : .medium))
                            .lineLimit(1)
                    }
                    .foregroundStyle(isProviderSelected ? accent : Color.primary.opacity(0.75))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background {
                        if isProviderSelected {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(accent.opacity(colorScheme == .dark ? 0.18 : 0.12))
                        }
                    }
                    .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.leading, 18)
        .padding(.top, 2)
    }

    private var activeSettingsProvider: MessagingProviderID {
        if let settingsProvider, store.connectedProviders.contains(settingsProvider) {
            return settingsProvider
        }
        if store.connectedProviders.contains(store.activeProviderID) {
            return store.activeProviderID
        }
        return store.connectedProviders.first ?? store.activeProviderID
    }

    private var notificationPermissionSubtitle: String {
        switch notificationManager.authorizationStatus {
        case .authorized, .provisional:
            return store.l10n.notificationPermissionGranted
        case .notDetermined:
            return store.l10n.notificationPermissionNotDetermined
        case .denied:
            return store.l10n.notificationPermissionDenied
        @unknown default:
            return store.l10n.notificationPermissionNotDetermined
        }
    }

    private var notificationContent: some View {
        let providers = store.connectedProviders.isEmpty ? store.availableProviders : store.connectedProviders
        let status = notificationManager.authorizationStatus
        return VStack(alignment: .leading, spacing: 18) {
            settingsCard(title: store.l10n.notificationsSection) {
                settingsRow(title: store.l10n.enableNotificationsLabel, subtitle: store.l10n.notificationsHint) {
                    Toggle("", isOn: $store.notificationsEnabled)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(accent)
                }
                rowDivider
                settingsRow(title: store.l10n.notificationPermissionStatusLabel, subtitle: notificationTestStatus ?? notificationPermissionSubtitle) {
                    HStack(spacing: 8) {
                        if status == .authorized || status == .provisional {
                            Button(store.l10n.sendTestNotificationButton) {
                                Task {
                                    do {
                                        try await notificationManager.sendTestNotification()
                                        notificationTestStatus = store.l10n.testNotificationSent
                                    } catch {
                                        notificationTestStatus = error.localizedDescription
                                    }
                                }
                            }
                            .buttonStyle(.bordered)
                        } else if status == .notDetermined {
                            Button(store.l10n.requestNotificationPermissionButton) {
                                Task {
                                    let updated = await notificationManager.requestAuthorizationFromUser()
                                    if updated == .denied {
                                        notificationTestStatus = store.l10n.notificationPermissionDenied
                                    } else {
                                        notificationTestStatus = nil
                                    }
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(accent)
                        } else {
                            Button(store.l10n.openSystemNotificationSettingsButton) {
                                notificationManager.openSystemNotificationSettings()
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                }
            }
            .task {
                await notificationManager.refreshAuthorizationStatus()
            }

            settingsCard(title: store.l10n.perPlatformNotificationsSection) {
                ForEach(Array(providers.enumerated()), id: \.element.id) { index, provider in
                    if index > 0 {
                        rowDivider
                    }
                    HStack(spacing: 12) {
                        ProviderMark(provider: provider, size: 18)
                            .frame(width: 22, height: 22)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(provider.title)
                                .font(.googleSans(size: 13, weight: .medium))
                                .foregroundStyle(.primary)
                            Text(store.l10n.perPlatformNotificationsHint)
                                .font(.googleSans(size: 11.5))
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 12)
                        Toggle("", isOn: Binding(
                            get: { store.isPlatformNotificationToggleOn(for: provider) },
                            set: { store.setNotificationsEnabled($0, for: provider) }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(accent)
                        .disabled(!store.notificationsEnabled)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)
                    .opacity(store.notificationsEnabled ? 1 : 0.55)
                }
            }
        }
    }

    private var platformContent: some View {
        VStack(alignment: .leading, spacing: 18) {
            if !store.connectedProviders.isEmpty,
               let view = store.providerSettingsView(for: activeSettingsProvider) {
                view
            } else {
                settingsCard(title: store.l10n.platformLabel) {
                    settingsRow(title: "No provider settings available") {
                        EmptyView()
                    }
                }
            }
        }
    }

    // MARK: - Font Settings

    private var fontSettingsCard: some View {
        settingsCard(title: store.l10n.fontSectionTitle) {
            settingsRow(
                title: store.l10n.fontSectionTitle,
                subtitle: store.l10n.fontImportSubtitle
            ) {
                actionPill(store.l10n.importFontButton, emphasized: true) {
                    pickAndImportFonts()
                }
            }

            if let fontImportError {
                rowDivider
                Text(fontImportError)
                    .font(.googleSans(size: 11.5, weight: .medium))
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
            }

            rowDivider

            fontOptionRow(
                title: store.l10n.defaultFontName,
                previewFont: Font(AppFontManager.googleSansCTFont(size: 13, weight: .medium)),
                isSelected: fontManager.activeFontID == AppFontManager.defaultFontID,
                badgeText: store.l10n.vietnameseSupportedBadge,
                badgeColor: .green,
                onSelect: {
                    fontManager.selectFont(id: AppFontManager.defaultFontID)
                }
            )

            ForEach(fontManager.importedFonts) { record in
                rowDivider
                fontOptionRow(
                    title: record.displayName,
                    previewFont: Font(fontManager.previewCTFont(for: record, size: 13, weight: .medium)),
                    isSelected: fontManager.activeFontID == record.id,
                    badgeText: record.hasVietnameseSupport
                        ? store.l10n.vietnameseSupportedBadge
                        : store.l10n.vietnameseFallbackBadge,
                    badgeColor: record.hasVietnameseSupport ? .green : .orange,
                    onSelect: {
                        fontManager.selectFont(id: record.id)
                    },
                    onRemove: {
                        fontManager.removeFont(id: record.id)
                    }
                )
            }
        }
    }

    private func fontOptionRow(
        title: String,
        previewFont: Font,
        isSelected: Bool,
        badgeText: String,
        badgeColor: Color,
        onSelect: @escaping () -> Void,
        onRemove: (() -> Void)? = nil
    ) -> some View {
        HStack(spacing: 12) {
            Button(action: onSelect) {
                HStack(spacing: 10) {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(isSelected ? accent : .secondary.opacity(0.6))

                    Text(title)
                        .font(previewFont)
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    Text(badgeText)
                        .font(.googleSans(size: 10.5, weight: .semibold))
                        .foregroundStyle(badgeColor)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(badgeColor.opacity(0.12), in: Capsule())

                    Spacer(minLength: 8)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if let onRemove {
                Button(action: onRemove) {
                    Image(systemName: "trash")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(6)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(store.l10n.removeFontHelp)
                .accessibilityLabel(store.l10n.removeFontHelp)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }

    private func pickAndImportFonts() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.font]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true

        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        do {
            fontImportError = nil
            try fontManager.importFonts(from: panel.urls)
        } catch {
            fontImportError = error.localizedDescription
        }
    }

    // MARK: - Feedback Tab

    private var currentFeedbackDiagnostics: FeedbackDiagnostics {
        FeedbackDiagnostics.current(
            languageCode: store.l10n.isVietnamese ? "vi" : "en",
            connectedProviders: store.connectedProviders
        )
    }

    private var feedbackContent: some View {
        let diagnostics = currentFeedbackDiagnostics
        return VStack(alignment: .leading, spacing: 18) {
            settingsCard(title: store.l10n.text("Gửi phản hồi qua GitHub Issues", "Send feedback via GitHub Issues")) {
                settingsRow(
                    title: store.l10n.text("Loại phản hồi", "Category"),
                    subtitle: store.l10n.text("Nhãn sẽ được tự động gắn khi mở GitHub Issue.", "Label applied automatically when opening GitHub Issue.")
                ) {
                    segmentedPills(
                        items: FeedbackCategory.allCases,
                        selection: $feedbackCategory,
                        label: { $0.title(store.l10n) }
                    )
                }

                rowDivider

                VStack(alignment: .leading, spacing: 8) {
                    Text(store.l10n.text("Tiêu đề (tùy chọn)", "Title (optional)"))
                        .font(.googleSans(size: 12.5, weight: .medium))
                        .foregroundStyle(.secondary)
                    TextField(
                        store.l10n.text("Ví dụ: Không tải được ảnh trên Instagram", "e.g., Images fail to load on Instagram"),
                        text: $feedbackTitle
                    )
                    .textFieldStyle(.plain)
                    .font(.googleSans(size: 13))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(
                        Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.05),
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                    )
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)

                rowDivider

                VStack(alignment: .leading, spacing: 8) {
                    Text(store.l10n.text("Nội dung (tùy chọn)", "Description (optional)"))
                        .font(.googleSans(size: 12.5, weight: .medium))
                        .foregroundStyle(.secondary)
                    ZStack(alignment: .topLeading) {
                        if feedbackBody.isEmpty {
                            Text(feedbackCategory.messagePlaceholder(store.l10n))
                                .font(.googleSans(size: 13))
                                .foregroundStyle(.tertiary)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 10)
                                .allowsHitTesting(false)
                        }
                        TextEditor(text: $feedbackBody)
                            .font(.googleSans(size: 13))
                            .scrollContentBackground(.hidden)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 5)
                            .frame(minHeight: 110, maxHeight: 160)
                    }
                    .background(
                        Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.05),
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                    )
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)

                rowDivider

                settingsRow(
                    title: store.l10n.text("Đính kèm thông tin môi trường", "Include environment info"),
                    subtitle: store.l10n.text(
                        "Chỉ gửi phiên bản app, macOS, kiến trúc CPU, ngôn ngữ và tên nền tảng kết nối. Không gồm cookie hay tin nhắn.",
                        "Only includes app version, macOS, CPU arch, language, and connected platform names. Never cookies or messages."
                    )
                ) {
                    Toggle("", isOn: $includeFeedbackDiagnostics)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(accent)
                }

                rowDivider

                settingsRow(
                    title: store.l10n.text("Mở trang tạo Issue trên GitHub", "Open GitHub Issue"),
                    subtitle: store.l10n.text(
                        "Nội dung bạn nhập sẽ được điền sẵn vào trình duyệt để bạn kiểm tra trước khi đăng.",
                        "Your text is pre-filled in the browser so you can review before submitting."
                    )
                ) {
                    HStack(spacing: 8) {
                        actionPill(store.l10n.text("Xem các Issue", "Browse Issues")) {
                            if let url = URL(string: FeedbackService.repositoryIssuesListURL) {
                                NSWorkspace.shared.open(url)
                            }
                        }
                        actionPill(store.l10n.text("Mở GitHub Issue", "Open GitHub Issue"), emphasized: true) {
                            let opened = FeedbackService.openGitHubIssue(
                                category: feedbackCategory,
                                title: feedbackTitle,
                                message: feedbackBody,
                                includeDiagnostics: includeFeedbackDiagnostics,
                                diagnostics: diagnostics
                            )
                            feedbackStatusMessage = opened
                                ? store.l10n.text("Đã mở trang tạo GitHub Issue trong trình duyệt.", "Opened GitHub Issue form in your browser.")
                                : store.l10n.text("Không thể mở trình duyệt.", "Could not open browser.")
                        }
                    }
                }

                if let feedbackStatusMessage {
                    rowDivider
                    Text(feedbackStatusMessage)
                        .font(.googleSans(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                }
            }

            settingsCard(title: store.l10n.text("Thông tin chẩn đoán", "Diagnostics")) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(diagnostics.markdownBlock)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .background(
                            Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.045),
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                        )
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)

                rowDivider

                settingsRow(
                    title: store.l10n.text("Sao chép thông tin chẩn đoán", "Copy diagnostics"),
                    subtitle: store.l10n.text("Sao chép nhanh để dán vào Issue hoặc bình luận.", "Quickly copy to paste into an Issue or comment.")
                ) {
                    actionPill(store.l10n.text("Sao chép", "Copy")) {
                        let pasteboard = NSPasteboard.general
                        pasteboard.clearContents()
                        pasteboard.setString(diagnostics.markdownBlock, forType: .string)
                        feedbackStatusMessage = store.l10n.text("Đã sao chép thông tin chẩn đoán.", "Diagnostics copied to clipboard.")
                    }
                }

                rowDivider

                settingsRow(
                    title: store.l10n.text("Xuất log backend đã lọc", "Export redacted backend log"),
                    subtitle: store.l10n.text(
                        "Lưu 200 dòng cuối backend.log (đã che token, cookie, email) để tự đính kèm khi báo lỗi.",
                        "Saves the last 200 lines of backend.log (tokens, cookies, emails redacted) to attach manually."
                    )
                ) {
                    actionPill(store.l10n.text("Xuất file...", "Export...")) {
                        exportRedactedBackendLog()
                    }
                }
            }
        }
    }

    private func exportRedactedBackendLog() {
        guard let logURL = FeedbackService.defaultBackendLogURL(),
              let redacted = FeedbackService.readRedactedLogTail(from: logURL, maxLines: 200) else {
            feedbackStatusMessage = store.l10n.text("Chưa tìm thấy file backend.log.", "No backend.log file found yet.")
            return
        }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "messenger-backend-log-redacted.txt"
        panel.allowedContentTypes = [.plainText]
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        do {
            try redacted.write(to: destination, atomically: true, encoding: .utf8)
            feedbackStatusMessage = store.l10n.text("Đã xuất log đã lọc.", "Exported redacted log.")
        } catch {
            feedbackStatusMessage = error.localizedDescription
        }
    }

    // MARK: - Design Helpers

    private func settingsCard<Content: View>(title: String, @ViewBuilder content: @escaping () -> Content) -> some View {
        SettingsCard(title: title, content: content)
    }

    private func settingsRow<Control: View>(
        title: String,
        subtitle: String? = nil,
        badge: String? = nil,
        @ViewBuilder control: @escaping () -> Control
    ) -> some View {
        SettingsRow(title: title, subtitle: subtitle, badge: badge, accent: accent, control: control)
    }

    private var rowDivider: some View {
        SettingsRowDivider()
    }

    private func segmentedPills<T: Hashable & Identifiable>(
        items: [T],
        selection: Binding<T>,
        label: @escaping (T) -> String
    ) -> some View {
        SettingsSegmentedPills(items: items, selection: selection, accent: accent, label: label)
    }

    private func actionPill(_ title: String, emphasized: Bool = false, action: @escaping () -> Void) -> some View {
        SettingsActionPill(title: title, emphasized: emphasized, accent: accent, action: action)
    }
}

private enum SettingsSection: String, CaseIterable, Identifiable {
    case general
    case appearance
    case notifications
    case platform
    case feedback

    var id: String { rawValue }
    func title(_ l10n: L10n) -> String {
        switch self {
        case .general: l10n.generalTitle
        case .appearance: l10n.appearanceTitle
        case .notifications: l10n.notificationsTitle
        case .platform: l10n.platformLabel
        case .feedback: l10n.text("Phản hồi", "Feedback")
        }
    }
    func subtitle(_ l10n: L10n) -> String {
        switch self {
        case .general: l10n.generalSubtitle
        case .appearance: l10n.appearanceSubtitle
        case .notifications: l10n.notificationsSubtitle
        case .platform: l10n.platformSubtitle
        case .feedback: l10n.text("Báo lỗi và đề xuất tính năng trên GitHub", "Report bugs and suggest features on GitHub")
        }
    }
    var icon: SolarIconName {
        switch self {
        case .general: .settings
        case .appearance: .paintBrush
        case .notifications: .bell
        case .platform: .layersMinimalistic
        case .feedback: .chatRoundDots
        }
    }
}

private struct IdentifiableInt: Hashable, Identifiable {
    let value: Int
    var id: Int { value }
}
