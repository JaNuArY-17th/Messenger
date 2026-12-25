import AppKit
import Observation
import SwiftUI

extension Color {
    init(categoryHex hex: String) {
        let digits = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard digits.count == 6, let value = UInt64(digits, radix: 16) else {
            self = .secondary
            return
        }
        self = Color(.sRGB, red: Double((value >> 16) & 0xff) / 255, green: Double((value >> 8) & 0xff) / 255, blue: Double(value & 0xff) / 255, opacity: 1)
    }
}

struct AppMenuAvatar {
    let url: String?
    let name: String
}

struct AppMenuTrailingAction {
    let title: String
    let icon: SolarIconName
    let action: () -> Void
}

struct AppMenuAction: Identifiable {
    let id = UUID()
    let title: String
    let icon: SolarIconName
    var iconColor: Color? = nil
    var destructive = false
    var startsSection = false
    var isSelected = false
    var showsCheckmark = false
    var children: [AppMenuAction] = []
    var avatar: AppMenuAvatar? = nil
    var trailingAction: AppMenuTrailingAction? = nil
    var action: () -> Void = {}
}

@Observable
final class AppActionMenuController {
    var presentation: Presentation?

    struct Presentation {
        var point: CGPoint
        var actions: [AppMenuAction]
        var ownerMessageID: String? = nil
        var width: CGFloat = 184
        var title: String? = nil
        var anchorBottom = false
        var submenuActionID: UUID? = nil
        var submenuActions: [AppMenuAction]? = nil
        var submenuTopGlobal: CGFloat? = nil
    }

    func show(at point: CGPoint, actions: [AppMenuAction], ownerMessageID: String? = nil, width: CGFloat = 184, title: String? = nil, anchorBottom: Bool = false) {
        guard !actions.isEmpty else { return }
        presentation = Presentation(point: point, actions: actions, ownerMessageID: ownerMessageID, width: width, title: title, anchorBottom: anchorBottom)
    }

    func showSubmenu(for action: AppMenuAction, topGlobal: CGFloat) {
        guard !action.children.isEmpty, var current = presentation else { return }
        current.submenuActionID = action.id
        current.submenuActions = action.children
        current.submenuTopGlobal = topGlobal
        presentation = current
    }

    func dismiss() { presentation = nil }
}

/// Displays menus inside the app window so their surface follows app appearance.
struct AppActionMenuLayer: View {
    let controller: AppActionMenuController
    @State private var monitor: Any?
    @State private var menuGlobalFrames: [String: CGRect] = [:]
    @State private var rowGlobalFrames: [UUID: CGRect] = [:]
    private let panelGap: CGFloat = 7

    var body: some View {
        GeometryReader { geometry in
            if let presentation = controller.presentation {
                let frame = geometry.frame(in: .global)
                let width = min(presentation.width, max(100, geometry.size.width - 12))
                let availableHeight = presentation.anchorBottom
                    ? max(0, min(geometry.size.height - 12, presentation.point.y - frame.minY - 6))
                    : max(0, geometry.size.height - 12)
                let height = min(availableHeight, panelHeight(for: presentation.actions, available: availableHeight) + (presentation.title == nil ? 0 : 29))
                let x = min(max(presentation.point.x - frame.minX, 6), max(6, geometry.size.width - width - 6))
                let requestedY = presentation.point.y - frame.minY - (presentation.anchorBottom ? height : 0)
                let y = min(max(requestedY, 6), max(6, geometry.size.height - height - 6))
                let submenu = presentation.submenuActions
                let childWidth = min(width, max(100, geometry.size.width - 18 - width - panelGap))
                let childHeight = submenu.map { panelHeight(for: $0, available: geometry.size.height - 12) } ?? 0
                let requestedChildY = presentation.submenuTopGlobal.map { $0 - frame.minY } ?? y
                let childY = min(max(requestedChildY, 6), max(6, geometry.size.height - childHeight - 6))
                let fitsRight = x + width + panelGap + childWidth <= geometry.size.width - 6
                let childX = fitsRight ? x + width + panelGap : max(6, x - childWidth - panelGap)
                let backdropX = submenu == nil ? x : min(x, childX)
                let backdropY = submenu == nil ? y : min(y, childY)
                let backdropWidth = submenu == nil ? width : max(x + width, childX + childWidth) - backdropX
                let backdropHeight = submenu == nil ? height : max(y + height, childY + childHeight) - backdropY
                ZStack(alignment: .topLeading) {
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture { controller.dismiss() }

                    AppActionMenuBackdrop(
                        childRect: submenu == nil ? nil : CGRect(x: childX - backdropX, y: childY - backdropY, width: childWidth, height: childHeight),
                        parentRect: CGRect(x: x - backdropX, y: y - backdropY, width: width, height: height)
                    )
                    .frame(width: backdropWidth, height: backdropHeight)
                    .offset(x: backdropX, y: backdropY)
                    .allowsHitTesting(false)

                    menuPanel(actions: presentation.actions, width: width, height: height, submenuActionID: presentation.submenuActionID, title: presentation.title)
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
                            menuGlobalFrames["root"] = $0
                            OverlayOcclusionRegistry.shared.setPanelFrame($0, id: "appActionMenu.root")
                        }
                        .offset(x: x, y: y)

                    if let submenu {
                        menuPanel(actions: submenu, width: childWidth, height: childHeight, submenuActionID: nil)
                            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
                                menuGlobalFrames["child"] = $0
                                OverlayOcclusionRegistry.shared.setPanelFrame($0, id: "appActionMenu.child")
                            }
                            .offset(x: childX, y: childY)
                    }
                }
                .onAppear { installMonitor() }
                .onDisappear {
                    removeMonitor()
                    OverlayOcclusionRegistry.shared.removeAllPanels(withPrefix: "appActionMenu.")
                }
            }
        }
    }

    private func panelHeight(for actions: [AppMenuAction], available: CGFloat) -> CGFloat {
        let rows = actions.count
        let sections = actions.filter(\.startsSection).count
        return max(0, min(available, CGFloat(rows) * 32 + CGFloat(max(0, rows - 1)) * 3 + 12 + CGFloat(sections) * 12))
    }

    private func menuPanel(actions: [AppMenuAction], width: CGFloat, height: CGFloat, submenuActionID: UUID?, title: String? = nil) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 3) {
                if let title {
                    Text(title)
                        .font(.googleSans(size: 13.5, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .padding(.horizontal, 8)
                        .frame(height: 26, alignment: .leading)
                        .accessibilityAddTraits(.isHeader)
                }
                ForEach(actions) { item in
                    if item.startsSection {
                        Rectangle().fill(Color.primary.opacity(0.13))
                            .frame(height: 0.5)
                            .padding(.horizontal, 8)
                            .frame(height: 9)
                    }
                    HStack(spacing: 2) {
                    Button {
                        if !item.children.isEmpty {
                            let top = rowGlobalFrames[item.id]?.minY ?? controller.presentation?.point.y ?? 6
                            controller.showSubmenu(for: item, topGlobal: top)
                        } else {
                            controller.dismiss()
                            item.action()
                        }
                    } label: {
                        HStack(spacing: 9) {
                            if let avatar = item.avatar {
                                CachedAvatarView(urlString: avatar.url, title: avatar.name, size: 22)
                                    .frame(width: 22)
                            } else {
                                SolarIcon(name: item.icon, size: 15)
                                    .foregroundStyle(item.iconColor ?? (item.destructive ? Color.red : Color.primary))
                                    .frame(width: 17)
                            }
                            Text(item.title).lineLimit(1)
                            Spacer(minLength: 0)
                            if item.showsCheckmark && item.trailingAction == nil {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(Color.accentColor)
                            } else if !item.children.isEmpty {
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .foregroundStyle(item.destructive ? Color.red : Color.primary)
                        .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                    }
                    .buttonStyle(AppMenuRowStyle(isSelected: item.isSelected || submenuActionID == item.id,
                                                 drawsBackground: item.trailingAction == nil))
                    .accessibilityAddTraits(item.isSelected ? .isSelected : [])
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                        if rowGlobalFrames[item.id] != frame { rowGlobalFrames[item.id] = frame }
                    }
                    if let trailing = item.trailingAction {
                        Button {
                            controller.dismiss()
                            trailing.action()
                        } label: {
                            SolarIcon(name: trailing.icon, size: 15)
                                .foregroundStyle(.secondary)
                                .frame(width: 28, height: 28)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .padding(.trailing, 4)
                        .help(trailing.title)
                        .accessibilityLabel(trailing.title)
                    }
                    }
                    .modifier(AppMenuCombinedRowBackground(enabled: item.trailingAction != nil,
                                                           isSelected: item.isSelected || submenuActionID == item.id))
                }
            }
            .padding(6)
            .frame(width: width)
        }
        .scrollIndicators(.hidden)
        .frame(width: width, height: max(0, height))
        .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
    }

    private func installMonitor() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown]) { event in
            if event.type == .keyDown {
                guard event.keyCode == 53 else { return event }
                controller.dismiss()
                return nil
            }
            if event.type == .leftMouseDown, let window = event.window, let contentView = window.contentView {
                let pointInWindow = event.locationInWindow
                let topLeftPoint = CGPoint(x: pointInWindow.x, y: contentView.bounds.height - pointInWindow.y)
                if menuGlobalFrames.values.contains(where: { $0.contains(topLeftPoint) }) {
                    return event
                }
            }
            controller.dismiss()
            return event
        }
    }

    private func removeMonitor() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}

private struct AppActionMenuBackdrop: View {
    let childRect: CGRect?
    let parentRect: CGRect
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var shape: AppActionMenuPanelsShape {
        AppActionMenuPanelsShape(parentRect: parentRect, childRect: childRect)
    }

    var body: some View {
        shape
            .fill(Color.clear)
            .background {
                if liquidGlassEnabled && !reduceTransparency {
                    Color.clear.modifier(NativeGlass(shape: shape))
                } else {
                    shape.fill(colorScheme == .dark ? Color(red: 0.18, green: 0.18, blue: 0.20) : Color(white: 0.97))
                }
            }
            .overlay {
                if liquidGlassEnabled && !reduceTransparency {
                    shape.stroke(Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.09), lineWidth: 0.75)
                }
            }
            .shadow(color: .black.opacity(liquidGlassEnabled && !reduceTransparency ? (colorScheme == .dark ? 0.26 : 0.10) : (colorScheme == .dark ? 0.32 : 0.12)), radius: 12, y: 4)
    }
}

private struct AppActionMenuPanelsShape: Shape {
    let parentRect: CGRect
    let childRect: CGRect?

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.addRoundedRect(in: parentRect, cornerSize: CGSize(width: 13, height: 13), style: .continuous)
        if let childRect {
            path.addRoundedRect(in: childRect, cornerSize: CGSize(width: 13, height: 13), style: .continuous)
        }
        return path
    }
}

private struct AppMenuRowStyle: ButtonStyle {
    var isSelected = false
    var drawsBackground = true
    @State private var hovering = false
    @Environment(\.colorScheme) private var colorScheme

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.googleSans(size: 13, weight: .medium))
            .padding(.horizontal, 8)
            .background {
                if drawsBackground {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.primary.opacity(configuration.isPressed ? 0.20 : isSelected ? (colorScheme == .dark ? 0.17 : 0.12) : hovering ? 0.09 : 0))
                }
            }
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
    }
}

private struct AppMenuCombinedRowBackground: ViewModifier {
    let enabled: Bool
    let isSelected: Bool
    @State private var hovering = false
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content
            .background {
                if enabled {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.primary.opacity(isSelected ? (colorScheme == .dark ? 0.17 : 0.12) : hovering ? 0.09 : 0))
                }
            }
            .onHover { if enabled { hovering = $0 } }
    }
}

/// Handles secondary clicks while letting primary clicks reach the SwiftUI view.
struct AppContextMenuTrigger: View {
    let onOpen: (CGPoint) -> Void

    var body: some View {
        GeometryReader { geometry in
            SecondaryClickView { localPoint in
                let frame = geometry.frame(in: .global)
                onOpen(CGPoint(x: frame.minX + localPoint.x, y: frame.minY + localPoint.y))
            }
        }
    }
}

private struct SecondaryClickView: NSViewRepresentable {
    let onClick: (CGPoint) -> Void

    func makeNSView(context: Context) -> ClickView {
        let view = ClickView()
        view.onClick = onClick
        return view
    }

    func updateNSView(_ view: ClickView, context: Context) { view.onClick = onClick }

    final class ClickView: NSView {
        var onClick: ((CGPoint) -> Void)?
        nonisolated override var isFlipped: Bool { true }

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let event = NSApp.currentEvent,
                  event.type == .rightMouseDown ||
                    (event.type == .leftMouseDown && event.modifierFlags.contains(.control)) else { return nil }
            return super.hitTest(point)
        }

        override func mouseDown(with event: NSEvent) {
            guard event.modifierFlags.contains(.control) else { return }
            rightMouseDown(with: event)
        }

        override func rightMouseDown(with event: NSEvent) {
            onClick?(convert(event.locationInWindow, from: nil))
        }
    }
}
