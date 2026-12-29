import SwiftUI

struct NavigationRailView: View {
    @Environment(AppUpdateController.self) private var updates
    @AppStorage("messenger.headerTabAlignment") private var headerTabAlignment = HeaderTabAlignment.left.rawValue
    @Bindable var store: WorkspaceStore
    @Binding var isExpanded: Bool
    let onToggleExpand: () -> Void
    let onOpenSettings: () -> Void
    var onAddProvider: () -> Void = {}
    var headerMode = false
    var showsTabNames = true
    @State private var profileAnchor = CGRect.zero
    @State private var isProfileMenuPresented = false
    @State private var signOutError: String?
    @State private var pendingZaloSignOut: (slot: String, name: String)?
    @Environment(AppActionMenuController.self) private var actionMenu
    @State private var profileSkeletonTimedOut = false
    @State private var hoveredRoute: WorkspaceRoute?
    @State private var draggingProvider: MessagingProviderID?
    @State private var dragStartIndex: Int?
    @State private var dragStartPosition: CGFloat = 0
    @State private var dragCurrentPosition: CGFloat = 0
    @State private var suppressNextTap = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled
    @Environment(\.colorScheme) private var colorScheme

    private let selectionBlue = Color(red: 0.00, green: 0.52, blue: 1.00)
    private let selectionAnimation = Animation.timingCurve(0.22, 0.75, 0.25, 1, duration: 0.34)
    private let reorderSwapAnimation = Animation.spring(duration: 0.42, bounce: 0.08)
    private let reorderDropAnimation = Animation.spring(duration: 0.30, bounce: 0.08)
    private let rowPitch: CGFloat = 54
    /// Mức trộn với màu nền: càng lớn càng nhạt (màu luôn đặc, không trong suốt).
    private let selectionLightenAmount: Double = 0.57
    private let badgeTextYOffset: CGFloat = -0.5
    private let headerTabRadius: CGFloat = 8
    private var navigationRoutes: [WorkspaceRoute] { [.unified] + store.connectedProviders.map { .provider($0) } }
    private var selectionPosition: CGFloat { CGFloat(navigationRoutes.firstIndex(of: store.route) ?? 0) }
    private var railWidth: CGFloat { isExpanded ? 190 : 50 }
    private var profileName: String {
        guard let name = store.profile?.name, !name.isEmpty else { return "Messenger" }
        return name
    }
    private var secondaryProfileLine: String? {
        if let nickname = store.profile?.nickname, !nickname.isEmpty {
            return nickname
        }
        if let username = store.profile?.username, !username.isEmpty {
            return username
        }
        return nil
    }

    /// Màu chọn dạng đặc: trộn màu gốc với trắng (light) hoặc xám tối (dark).
    private var selectionFill: Color {
        selectionColor(for: store.route).blended(
            with: colorScheme == .dark ? Color(white: 0.12) : .white,
            amount: selectionLightenAmount
        )
    }

    var body: some View {
        Group {
            if headerMode {
                headerNavigation
            } else {
                railBody
            }
        }
        .alert(store.l10n.inbox.unableToSignOut, isPresented: Binding(
            get: { signOutError != nil }, set: { if !$0 { signOutError = nil } }
        )) {
            Button(store.l10n.close) { signOutError = nil }
        } message: {
            Text(signOutError ?? "")
        }
        .alert(
            store.l10n.inbox.signOutZaloTitle,
            isPresented: Binding(
                get: { pendingZaloSignOut != nil }, set: { if !$0 { pendingZaloSignOut = nil } }
            )
        ) {
            Button(store.l10n.common.cancel, role: .cancel) { pendingZaloSignOut = nil }
            Button(store.l10n.signOut, role: .destructive) {
                guard let target = pendingZaloSignOut, let adapter = store.zaloAdapter else { return }
                pendingZaloSignOut = nil
                Task {
                    do { try await adapter.signOut(slot: target.slot, wipeLocalData: true) }
                    catch { signOutError = error.localizedDescription }
                }
            }
        } message: {
            Text(store.l10n.inbox.signOutZaloMessage(pendingZaloSignOut?.name ?? "Zalo"))
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            store.lockZaloHiddenThreads()
        }
        .task(id: store.authState == .ready && store.profile == nil) {
            guard store.authState == .ready && store.profile == nil else {
                profileSkeletonTimedOut = false
                return
            }
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            profileSkeletonTimedOut = true
        }
    }

    private var railBody: some View {
        VStack(spacing: 8) {
            navigationItems
            if !ConnectPlatformOptions.available(store.availableProviders, connected: store.connectedProviders).isEmpty {
                Button(action: onAddProvider) {
                    Image(systemName: "plus")
                        .font(.system(size: 15.2, weight: .semibold))
                        .foregroundStyle(Color.primary.opacity(0.72))
                        .frame(width: 36.8, height: 36.8)
                        .background { inactiveItemBackground.clipShape(Circle()) }
                        .contentShape(Circle())
                        .frame(width: 46, height: 46, alignment: .center)
                }
                .buttonStyle(.plain)
                .frame(maxWidth: .infinity, alignment: .center)
                .help(store.l10n.inbox.addPlatform)
                .accessibilityLabel(store.l10n.inbox.addPlatform)
            }
            Spacer(minLength: 12)

            if !isExpanded { updateButton }
            footer
        }
        .padding(.horizontal, isExpanded ? 4 : 2)
        .padding(.top, 10)
        .padding(.bottom, 10)
        .frame(width: railWidth)
        .frame(maxHeight: .infinity)
    }

    private var headerNavigation: some View {
        HStack(spacing: 8) {
            GeometryReader { geometry in
                ScrollView(.horizontal, showsIndicators: false) {
                    headerTabs
                        .padding(.horizontal, 2)
                        .padding(.vertical, 4)
                        .frame(width: max(geometry.size.width, headerTabsWidth + 4),
                               alignment: headerTabAlignment == HeaderTabAlignment.center.rawValue ? .center : .leading)
                }
                .defaultScrollAnchor(.leading)
            }
            .frame(height: 40)
            if !ConnectPlatformOptions.available(store.availableProviders, connected: store.connectedProviders).isEmpty {
                headerAction("plus", label: store.l10n.inbox.addPlatform, action: onAddProvider)
            }
            headerAction("gearshape", label: store.l10n.common.settings, action: onOpenSettings)
            updateButton
                .scaleEffect(0.82)
                .frame(height: 30)
            profileAvatar(size: 28)
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity)
    }

    private func headerAction(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .semibold))
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }

    private func routeTitle(_ route: WorkspaceRoute) -> String {
        switch route {
        case .unified: return store.allInboxTitle
        case .provider(let provider): return provider.title
        }
    }

    private var headerTabWidth: CGFloat {
        guard showsTabNames else { return 30 }
        let font = GoogleSansFont.nsFont(size: 13, weight: .semibold)
        let longest = navigationRoutes.map {
            (routeTitle($0) as NSString).size(withAttributes: [.font: font]).width
        }.max() ?? 0
        // Icon, two gaps, padding and room for the largest unread badge.
        return ceil(longest) + 22 + 12 + 18 + 25
    }

    private var headerTabsWidth: CGFloat {
        CGFloat(navigationRoutes.count) * headerTabWidth + CGFloat(max(0, navigationRoutes.count - 1)) * 4
    }

    private var headerTabs: some View {
        let width = headerTabWidth
        return ZStack(alignment: .leading) {
            HeaderSelectionShape(position: selectionPosition, movingForward: store.headerMovingForward,
                                 count: navigationRoutes.count, tabWidth: width)
                .fill(selectionFill)
                .opacity(draggingProvider == nil ? 1 : 0)
                .animation(reduceMotion ? nil : selectionAnimation, value: store.route)
                .allowsHitTesting(false)
            HStack(spacing: 4) {
                headerTab(.unified, title: store.allInboxTitle, width: width)
                ForEach(store.connectedProviders) { provider in
                    headerDraggableTab(provider, width: width)
                }
            }
            .coordinateSpace(name: "navigationHeader")
        }
        .frame(width: CGFloat(navigationRoutes.count) * width + CGFloat(max(0, navigationRoutes.count - 1)) * 4,
               height: 30, alignment: .leading)
    }

    private func headerDraggableTab(_ provider: MessagingProviderID, width: CGFloat) -> some View {
        let dragging = draggingProvider == provider
        return headerTab(.provider(provider), title: provider.title, width: width)
            .scaleEffect(dragging ? 1.04 : 1)
            .shadow(color: .black.opacity(dragging ? 0.24 : 0), radius: 10, y: 5)
            .offset(x: dragOffset(for: provider, pitch: width + 4))
            .zIndex(dragging ? 10 : 0)
            .animation(reduceMotion ? nil : .spring(duration: 0.22, bounce: 0.12), value: dragging)
            .simultaneousGesture(reorderGesture(for: provider, horizontal: true, pitch: width + 4))
    }

    private func headerTab(_ route: WorkspaceRoute, title: String, width: CGFloat) -> some View {
        let selected = store.route == route
        return Button {
            if suppressNextTap {
                suppressNextTap = false
                return
            }
            store.navigate(to: route)
        } label: {
            HStack(spacing: 6) {
                Group {
                    if case .provider(let provider) = route {
                        if provider == .messenger {
                            MessengerBubbleLogo(size: 19)
                        } else {
                            ProviderMark(provider: provider, size: 22)
                        }
                    } else {
                        SolarIcon(name: .inboxIn, size: 18)
                    }
                }
                .frame(width: 22, height: 22)
                .overlay(alignment: .topTrailing) {
                    if !showsTabNames, (badgeCount(for: route) ?? 0) > 0 {
                        Circle().fill(Color.red)
                            .frame(width: 8, height: 8)
                            .overlay { Circle().strokeBorder(Color.black.opacity(0.2), lineWidth: 1) }
                            .offset(x: 3, y: -2)
                            .allowsHitTesting(false)
                    }
                }
                if showsTabNames {
                    Text(title)
                        .font(.googleSans(size: 13, weight: selected ? .semibold : .medium))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Group {
                        if let count = badgeCount(for: route), count > 0 {
                            unreadBadge(count)
                        }
                    }
                    .frame(width: 25, height: 25)
                }
            }
            .foregroundStyle(selected ? .white : Color.primary.opacity(0.72))
            .padding(.horizontal, showsTabNames ? 9 : 0)
            .frame(width: width, height: 30)
            .background {
                ZStack {
                    let shape = RoundedRectangle(cornerRadius: headerTabRadius, style: .continuous)
                    if case .provider(let provider) = route, draggingProvider == provider {
                        draggedItemBackground(for: route, radius: headerTabRadius)
                    } else if selected && draggingProvider != nil {
                        shape.fill(selectionFill)
                    } else if !selected {
                        Color.clear.nativeGlass(in: shape)
                    }
                    GeometryReader { geometry in
                        shape.fill(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.07))
                            .offset(x: !selected && draggingProvider == nil && hoveredRoute == route ? 0 : geometry.size.width)
                    }
                    .clipShape(shape)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: hoveredRoute)
                }
                .allowsHitTesting(false)
            }
            .contentShape(RoundedRectangle(cornerRadius: headerTabRadius, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            guard draggingProvider == nil else { hoveredRoute = nil; return }
            if hovering { hoveredRoute = route }
            else if hoveredRoute == route { hoveredRoute = nil }
        }
        .help(title)
        .accessibilityLabel(title)
        .accessibilityValue(badgeCount(for: route).map(String.init) ?? "")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func unreadBadge(_ count: Int) -> some View {
        let diameter: CGFloat = count > 99 ? 25 : (count > 9 ? 21 : 18)
        return ZStack {
            Circle().fill(Color.red)
            Text(count > 99 ? "99+" : String(count))
                .font(.system(size: 9, weight: .bold).monospacedDigit())
                .foregroundStyle(.white)
                .lineLimit(1)
                .fixedSize()
                .offset(y: badgeTextYOffset)
        }
        .frame(width: diameter, height: diameter)
        .accessibilityHidden(true)
    }

    private var navigationItems: some View {
        let isReordering = draggingProvider != nil
        return ZStack(alignment: .top) {
            RailSelectionShape(position: selectionPosition, movingDown: store.headerMovingForward,
                               rowCount: navigationRoutes.count)
                .fill(selectionFill)
                .opacity(isReordering ? 0 : 1)
                .animation(reduceMotion ? nil : selectionAnimation, value: store.route)
                .animation(reduceMotion ? nil : reorderSwapAnimation, value: selectionPosition)
                .allowsHitTesting(false)

            VStack(spacing: 8) {
                workspaceButton(title: store.allInboxTitle, icon: .inboxIn, route: .unified)
                ForEach(store.connectedProviders) { provider in
                    let isDragging = draggingProvider == provider
                    workspaceButton(title: provider.title, icon: .chatRound, route: .provider(provider), isDragging: isDragging)
                        .scaleEffect(isDragging ? 1.04 : 1.0)
                        .shadow(color: Color.black.opacity(isDragging ? 0.24 : 0), radius: 10, y: 5)
                        .offset(y: dragOffsetY(for: provider))
                        .zIndex(isDragging ? 10 : (store.route == .provider(provider) ? 1 : 0))
                        .animation(reduceMotion ? nil : .spring(duration: 0.22, bounce: 0.12), value: isDragging)
                        .simultaneousGesture(reorderGesture(for: provider))
                }
            }
        }
        .coordinateSpace(name: "navigationRail")
        .frame(height: CGFloat(navigationRoutes.count) * rowPitch - 8)
    }

    private func dragOffsetY(for provider: MessagingProviderID) -> CGFloat {
        dragOffset(for: provider, pitch: rowPitch)
    }

    private func dragOffset(for provider: MessagingProviderID, pitch: CGFloat) -> CGFloat {
        guard draggingProvider == provider,
              let startIndex = dragStartIndex,
              let currentIndex = store.connectedProviders.firstIndex(of: provider) else {
            return 0
        }
        let totalDelta = dragCurrentPosition - dragStartPosition
        let rawOffset = totalDelta - CGFloat(currentIndex - startIndex) * pitch
        let minOffset = -CGFloat(currentIndex) * pitch
        let maxOffset = CGFloat(max(0, store.connectedProviders.count - 1 - currentIndex)) * pitch
        return min(max(rawOffset, minOffset), maxOffset)
    }

    private func reorderGesture(for provider: MessagingProviderID, horizontal: Bool = false, pitch: CGFloat = 54) -> some Gesture {
        LongPressGesture(minimumDuration: 0.25)
            .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .named(horizontal ? "navigationHeader" : "navigationRail")))
            .onChanged { value in
                guard store.connectedProviders.count > 1 else { return }
                switch value {
                case .first(true):
                    break
                case .second(true, let drag):
                    guard let drag else { return }
                    if draggingProvider == nil {
                        draggingProvider = provider
                        dragStartIndex = store.connectedProviders.firstIndex(of: provider)
                        dragStartPosition = horizontal ? drag.location.x : drag.location.y
                        dragCurrentPosition = dragStartPosition
                        hoveredRoute = nil
                        suppressNextTap = true
                    }
                    guard draggingProvider == provider,
                          let startIndex = dragStartIndex else { return }
                    dragCurrentPosition = horizontal ? drag.location.x : drag.location.y
                    let totalDelta = dragCurrentPosition - dragStartPosition
                    let count = store.connectedProviders.count
                    let targetIndex = min(max(0, startIndex + Int((totalDelta / pitch).rounded())), count - 1)
                    if let currentIndex = store.connectedProviders.firstIndex(of: provider),
                       targetIndex != currentIndex {
                        withAnimation(reduceMotion ? nil : reorderSwapAnimation) {
                            store.moveConnectedProvider(provider, to: targetIndex)
                        }
                    }
                default:
                    break
                }
            }
            .onEnded { _ in
                endProviderDrag()
            }
    }

    private func endProviderDrag() {
        withAnimation(reduceMotion ? nil : reorderDropAnimation) {
            draggingProvider = nil
            dragStartIndex = nil
            dragStartPosition = 0
            dragCurrentPosition = 0
        }
        DispatchQueue.main.async {
            suppressNextTap = false
        }
    }

    private func draggedItemBackground(for route: WorkspaceRoute, radius: CGFloat = 14) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return Group {
            if store.route == route {
                shape.fill(selectionFill)
            } else {
                shape.fill(colorScheme == .dark
                    ? Color(red: 0.24, green: 0.25, blue: 0.27)
                    : Color(red: 0.89, green: 0.91, blue: 0.94))
            }
        }
    }

    private func selectionColor(for route: WorkspaceRoute) -> Color {
        if case .provider(let provider) = route { return provider.inboxThemeColor }
        return selectionBlue
    }

    private func workspaceButton(title: String, icon: SolarIconName, route: WorkspaceRoute, isDragging: Bool = false) -> some View {
        let selected = store.route == route
        return Button {
            if suppressNextTap {
                suppressNextTap = false
                return
            }
            store.navigate(to: route)
        } label: {
            HStack(spacing: 12) {
                Group {
                    if route == .provider(.messenger) {
                        MessengerBubbleLogo(size: 23.1)
                    } else if case .provider(let provider) = route {
                        ProviderMark(provider: provider, size: 28)
                    } else {
                        SolarIcon(name: icon, size: 20)
                    }
                }
                .frame(width: 28, height: 28)
                if isExpanded {
                    Text(title)
                        .font(.googleSans(size: 14, weight: selected ? .semibold : .medium))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                }
            }
            .foregroundStyle(selected ? .white : Color.primary.opacity(0.72))
            .padding(.horizontal, isExpanded ? 8 : 0)
            .frame(maxWidth: .infinity, minHeight: 46, alignment: isExpanded ? .leading : .center)
            .frame(width: isExpanded ? nil : 46, height: isExpanded ? nil : 46)
            .background {
                ZStack {
                    if isDragging {
                        draggedItemBackground(for: route)
                    } else if selected && draggingProvider != nil {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(selectionFill)
                    } else if !selected {
                        inactiveItemBackground
                    }
                    GeometryReader { geometry in
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.07))
                            .offset(x: !selected && draggingProvider == nil && hoveredRoute == route ? 0 : geometry.size.width)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: hoveredRoute)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: selected)
                }
                .allowsHitTesting(false)
            }
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            guard draggingProvider == nil else {
                hoveredRoute = nil
                return
            }
            if hovering {
                hoveredRoute = route
            } else if hoveredRoute == route {
                hoveredRoute = nil
            }
        }
        .zIndex(selected ? 1 : 0)
        .overlay(alignment: .topTrailing) {
            if let count = badgeCount(for: route), count > 0 {
                unreadBadge(count)
                .offset(x: 4, y: -5)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
        .help(title)
        .accessibilityLabel(title)
        .accessibilityValue(badgeCount(for: route).map { String($0) } ?? "")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func badgeCount(for route: WorkspaceRoute) -> Int? {
        switch route {
        case .unified: store.allInboxUnreadBadgeCount
        case .provider(let provider): store.unreadBadgeCount(for: provider)
        }
    }

    private var inactiveItemBackground: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return Color.clear.nativeGlass(in: shape)
    }

    @ViewBuilder
    private var updateButton: some View {
        if let version = updates.availableVersion {
            Button {
                updates.installUpdate()
            } label: {
                SolarIcon(name: .downloadMinimalistic, size: 14)
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
                    .background { updateButtonBackground }
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help(store.l10n.inbox.updateAvailable(version))
            .accessibilityLabel(store.l10n.inbox.updateAvailable(version))
        }
    }

    @ViewBuilder
    private var updateButtonBackground: some View {
        if !liquidGlassEnabled {
            Circle().fill(selectionBlue)
        } else if #available(macOS 26.0, *) {
            Circle()
                .fill(Color.clear)
                .glassEffect(.regular.tint(selectionBlue), in: Circle())
        } else {
            Circle()
                .fill(.regularMaterial)
                .overlay { Circle().fill(selectionBlue.opacity(0.75)) }
                .overlay { Circle().strokeBorder(Color.white.opacity(0.32), lineWidth: 0.75) }
        }
    }

    private var footer: some View {
        Group {
            if store.profile == nil && store.authState == .ready && !profileSkeletonTimedOut {
                if isExpanded {
                    HStack(spacing: 10) {
                        SkeletonCircle(size: 34)
                        VStack(alignment: .leading, spacing: 5) {
                            SkeletonBone(width: updates.availableVersion == nil ? 82 : 38, height: 11, cornerRadius: 4)
                            SkeletonBone(width: updates.availableVersion == nil ? 58 : 28, height: 9, cornerRadius: 4)
                        }
                        Spacer(minLength: 0)
                        updateButton
                        collapseButton
                    }
                    .padding(.horizontal, 4)
                } else {
                    VStack(spacing: 12) {
                        SkeletonCircle(size: 34)
                        collapseButton
                    }
                }
            } else if isExpanded {
                HStack(spacing: 10) {
                    profileAvatar(size: 34)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(profileName)
                            .font(.googleSans(size: 12.5, weight: .semibold))
                            .lineLimit(1)
                        if let secondary = secondaryProfileLine, !secondary.isEmpty {
                            Text(secondary)
                                .font(.googleSans(size: 11, weight: .regular))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                    updateButton
                    collapseButton
                }
                .padding(.horizontal, 4)
            } else {
                VStack(spacing: 12) {
                    profileAvatar(size: 34)
                    collapseButton
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private func profileAvatar(size: CGFloat) -> some View {
        Button {
            if store.activeProviderID == .zalo { showProfileMenu() }
            else { isProfileMenuPresented.toggle() }
        } label: {
            Group {
                if store.activeProviderID == .zalo, let zalo = store.zaloAdapter, !zalo.connectedStores.isEmpty {
                    let members = zalo.connectedStores.compactMap { accountStore -> ConversationAvatarMember? in
                        guard let account = accountStore.account else { return nil }
                        return ConversationAvatarMember(id: account, name: accountStore.profile?.name ?? "Zalo",
                                                        avatarURL: accountStore.profile?.avatarURL ?? "")
                    }
                    ConversationAvatarView(urlString: nil, title: "Zalo", members: members, size: size, memberCount: members.count)
                } else if let profile = store.profile,
                   !profile.name.isEmpty || profile.avatarURL != nil || profile.username != nil || profile.nickname != nil {
                    CachedAvatarView(
                        urlString: profile.avatarURL,
                        title: profile.name,
                        size: size,
                        fallbackColor: store.activeProviderID.inboxThemeColor,
                        onLoadFailure: {
                            store.refreshProfileAvatar()
                        }
                    )
                } else {
                    SolarIcon(name: .userCircle, size: size)
                        .foregroundStyle(.secondary)
                        .frame(width: size, height: size)
                }
            }
            .contentShape(Circle())
            .overlay(alignment: .topTrailing) {
                if store.activeProviderID == .zalo,
                   store.zaloSession?.inactiveUnreadCounts.values.contains(where: { $0 > 0 }) == true {
                    Circle().fill(.red).frame(width: 9, height: 9)
                        .overlay(Circle().stroke(.background, lineWidth: 1.5))
                        .offset(x: 1, y: -1)
                }
            }
        }
        .buttonStyle(.plain)
        .background {
            GeometryReader { geometry in
                let frame = geometry.frame(in: .global)
                Color.clear.onAppear { profileAnchor = frame }
                    .onChange(of: frame) { _, value in profileAnchor = value }
            }.allowsHitTesting(false)
        }
        .help(store.l10n.inbox.accountMenu)
        .accessibilityLabel(store.l10n.inbox.accountMenu)
        .appPopover(isPresented: $isProfileMenuPresented, arrowEdge: headerMode ? .top : .trailing) {
            VStack(alignment: .leading, spacing: 12) {
                Text(profileName)
                    .font(.googleSans(size: 13.5, weight: .semibold))
                    .lineLimit(1)
                Button {
                    isProfileMenuPresented = false
                    onOpenSettings()
                } label: {
                    Label(store.l10n.common.settings, systemImage: "gearshape")
                        .font(.googleSans(size: 12, weight: .medium))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }.buttonStyle(.plain)
                Divider()
                Button(role: .destructive) {
                    isProfileMenuPresented = false
                    store.signOut()
                } label: {
                    Label(store.l10n.signOut, systemImage: "rectangle.portrait.and.arrow.right")
                        .font(.googleSans(size: 12, weight: .medium))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }.buttonStyle(.plain)
            }
            .padding(14)
            .frame(width: 210)
        }
    }

    private func showProfileMenu() {
        var actions = [AppMenuAction(title: store.l10n.common.settings, icon: .settings) { onOpenSettings() }]
        if store.activeProviderID == .zalo, let zalo = store.zaloSession, let adapter = store.zaloAdapter {
            for accountStore in adapter.connectedStores {
                let slot = accountStore.fixedAccountSlot
                let name = accountStore.profile?.name ?? "Zalo"
                let avatar = AppMenuAvatar(url: accountStore.profile?.avatarURL, name: name)
                let signOut = AppMenuTrailingAction(title: "\(store.l10n.signOut) · \(name)", icon: .logout) {
                    pendingZaloSignOut = (slot: slot, name: name)
                }
                actions.append(AppMenuAction(title: name, icon: .userCircle, isSelected: slot == adapter.selectedSlotID,
                                             avatar: avatar, trailingAction: signOut) {
                    if slot != zalo.fixedAccountSlot { Task { await adapter.selectSlot(slot) } }
                })
            }
            actions.append(AppMenuAction(title: store.l10n.inbox.addAccount, icon: .addCircle, startsSection: true) {
                Task { await adapter.addAccount() }
            })
        }
        actionMenu.show(at: headerMode
            ? CGPoint(x: profileAnchor.maxX - 245, y: profileAnchor.maxY + 6)
            : CGPoint(x: profileAnchor.maxX + 6, y: profileAnchor.maxY), actions: actions, width: 245, anchorBottom: !headerMode)
    }

    private var collapseButton: some View {
        Button {
            onToggleExpand()
        } label: {
            SolarIcon(name: isExpanded ? .panelLeftClose : .panelLeftOpen, size: 14)
                .frame(width: 36, height: 36)
                .foregroundStyle(.secondary)
                .nativeGlass(in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(isExpanded ? "Collapse navigation" : "Expand navigation")
        .accessibilityLabel(isExpanded ? "Collapse navigation" : "Expand navigation")
    }
}

private extension Color {
    /// Trộn màu với `other` theo tỉ lệ `amount` (0...1). Kết quả luôn đặc (opacity = 1).
    func blended(with other: Color, amount: Double) -> Color {
        let a = NSColor(self).usingColorSpace(.sRGB) ?? .black
        let b = NSColor(other).usingColorSpace(.sRGB) ?? .white
        let t = min(max(amount, 0), 1)
        return Color(
            .sRGB,
            red:   Double(a.redComponent)   * (1 - t) + Double(b.redComponent)   * t,
            green: Double(a.greenComponent) * (1 - t) + Double(b.greenComponent) * t,
            blue:  Double(a.blueComponent)  * (1 - t) + Double(b.blueComponent)  * t,
            opacity: 1
        )
    }
}

/// A single path stretches between rows while the selection travels.
private struct RailSelectionShape: Shape {
    var position: CGFloat
    var movingDown: Bool
    var rowCount: Int
    var itemHeight: CGFloat = 46
    var pitch: CGFloat = 54
    var radius: CGFloat = 14

    var animatableData: CGFloat {
        get { position }
        set { position = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let p = min(max(0, position), CGFloat(max(0, rowCount - 1)))
        let fraction = p - floor(p)
        let stretch = sin(.pi * fraction) * 18
        let center = itemHeight / 2 + p * pitch
        let top = center - itemHeight / 2 - stretch / 2
        let bottom = center + itemHeight / 2 + stretch / 2
        let topInset = movingDown ? stretch * 0.65 : 0
        let bottomInset = movingDown ? 0 : stretch * 0.65
        let r = radius
        let w = rect.width
        let middle = (top + bottom) / 2
        var path = Path()
        path.move(to: CGPoint(x: topInset + r, y: top))
        path.addLine(to: CGPoint(x: w - topInset - r, y: top))
        path.addQuadCurve(to: CGPoint(x: w - topInset, y: top + r),
                          control: CGPoint(x: w - topInset, y: top))
        path.addCurve(to: CGPoint(x: w - bottomInset, y: bottom - r),
                      control1: CGPoint(x: w - topInset, y: middle),
                      control2: CGPoint(x: w - bottomInset, y: middle))
        path.addQuadCurve(to: CGPoint(x: w - bottomInset - r, y: bottom),
                          control: CGPoint(x: w - bottomInset, y: bottom))
        path.addLine(to: CGPoint(x: bottomInset + r, y: bottom))
        path.addQuadCurve(to: CGPoint(x: bottomInset, y: bottom - r),
                          control: CGPoint(x: bottomInset, y: bottom))
        path.addCurve(to: CGPoint(x: topInset, y: top + r),
                      control1: CGPoint(x: bottomInset, y: middle),
                      control2: CGPoint(x: topInset, y: middle))
        path.addQuadCurve(to: CGPoint(x: topInset + r, y: top),
                          control: CGPoint(x: topInset, y: top))
        path.closeSubpath()
        return path
    }
}

private struct HeaderSelectionShape: Shape {
    var position: CGFloat
    var movingForward: Bool
    var count: Int
    var tabWidth: CGFloat

    var animatableData: CGFloat {
        get { position }
        set { position = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let vertical = RailSelectionShape(position: position, movingDown: movingForward,
                                          rowCount: count, itemHeight: tabWidth,
                                          pitch: tabWidth + 4, radius: 8)
        let path = vertical.path(in: CGRect(x: 0, y: 0, width: rect.height, height: rect.width))
        return path.applying(CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: rect.height))
    }
}
