import AppKit
import Observation
import SwiftUI

struct AppMenuAction: Identifiable {
    let id = UUID()
    let title: String
    let icon: SolarIconName
    var destructive = false
    var startsSection = false
    var isSelected = false
    var children: [AppMenuAction] = []
    var action: () -> Void = {}
}

@Observable
final class AppActionMenuController {
    var presentation: Presentation?

    struct Presentation {
        var point: CGPoint
        var actions: [AppMenuAction]
        var parentActions: [AppMenuAction]? = nil
        var ownerMessageID: String? = nil
        var width: CGFloat = 184
    }

    func show(at point: CGPoint, actions: [AppMenuAction], ownerMessageID: String? = nil, width: CGFloat = 184) {
        guard !actions.isEmpty else { return }
        presentation = Presentation(point: point, actions: actions, ownerMessageID: ownerMessageID, width: width)
    }

    func dismiss() { presentation = nil }
}

/// Displays menus inside the app window so their surface follows app appearance.
struct AppActionMenuLayer: View {
    let controller: AppActionMenuController
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled
    @State private var monitor: Any?

    var body: some View {
        GeometryReader { geometry in
            if let presentation = controller.presentation {
                let frame = geometry.frame(in: .global)
                let width = min(presentation.width, max(100, geometry.size.width - 12))
                let rows = presentation.actions.count + (presentation.parentActions == nil ? 0 : 1)
                let sections = presentation.actions.filter(\.startsSection).count
                let height = min(geometry.size.height - 12, CGFloat(rows) * 32 + CGFloat(max(0, rows - 1)) * 3 + 12 + CGFloat(sections) * 12)
                let x = min(max(presentation.point.x - frame.minX, 6), max(6, geometry.size.width - width - 6))
                let y = min(max(presentation.point.y - frame.minY, 6), max(6, geometry.size.height - height - 6))
                ZStack(alignment: .topLeading) {
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture { controller.dismiss() }

                    ScrollView {
                    VStack(alignment: .leading, spacing: 3) {
                        if let parent = presentation.parentActions {
                            Button {
                                    controller.presentation = .init(point: presentation.point, actions: parent, ownerMessageID: presentation.ownerMessageID, width: presentation.width)
                            } label: {
                                HStack(spacing: 9) {
                                    SolarIcon(name: .reply, size: 15)
                                    Text("‹")
                                }
                                .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                            }
                            .buttonStyle(AppMenuRowStyle())
                        }
                        ForEach(presentation.actions) { item in
                            if item.startsSection {
                                Rectangle().fill(Color.primary.opacity(0.13))
                                    .frame(height: 0.5)
                                    .padding(.horizontal, 8)
                                    .frame(height: 9)
                            }
                            Button {
                                if !item.children.isEmpty {
                                    controller.presentation = .init(point: presentation.point, actions: item.children, parentActions: presentation.actions, ownerMessageID: presentation.ownerMessageID, width: presentation.width)
                                } else {
                                    controller.dismiss()
                                    item.action()
                                }
                            } label: {
                                HStack(spacing: 9) {
                                    SolarIcon(name: item.icon, size: 15)
                                        .frame(width: 17)
                                    Text(item.title)
                                        .lineLimit(1)
                                    Spacer(minLength: 0)
                                    if !item.children.isEmpty { Text("›") }
                                }
                                .foregroundStyle(item.destructive ? Color.red : Color.primary)
                                .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                            }
                            .buttonStyle(AppMenuRowStyle(isSelected: item.isSelected))
                            .accessibilityAddTraits(item.isSelected ? .isSelected : [])
                        }
                    }
                    .padding(6)
                    .frame(width: width)
                    }
                    .scrollIndicators(.hidden)
                    .frame(width: width, height: max(0, height))
                    .background {
                        let shape = RoundedRectangle(cornerRadius: 13, style: .continuous)
                        ZStack {
                            if liquidGlassEnabled {
                                shape.fill(.ultraThinMaterial)
                                shape.fill(colorScheme == .dark ? Color.black.opacity(0.35) : Color.white.opacity(0.40))
                            } else {
                                shape.fill(colorScheme == .dark ? Color(white: 0.16) : Color(white: 0.98))
                            }
                        }
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: 13, style: .continuous)
                            .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.18 : 0.12), lineWidth: 0.8)
                            .allowsHitTesting(false)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                    .shadow(color: .black.opacity(colorScheme == .dark ? 0.36 : 0.16), radius: 12, y: 4)
                    .offset(x: x, y: y)
                }
                .onAppear { installMonitor() }
                .onDisappear { removeMonitor() }
            }
        }
    }

    private func installMonitor() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .rightMouseDown]) { event in
            if event.type == .keyDown {
                guard event.keyCode == 53 else { return event }
                controller.dismiss()
                return nil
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

private struct AppMenuRowStyle: ButtonStyle {
    var isSelected = false
    @State private var hovering = false
    @Environment(\.colorScheme) private var colorScheme

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.googleSans(size: 13, weight: .medium))
            .padding(.horizontal, 8)
            .background {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.primary.opacity(configuration.isPressed ? 0.20 : isSelected ? (colorScheme == .dark ? 0.17 : 0.12) : hovering ? 0.09 : 0))
            }
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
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
        override var isFlipped: Bool { true }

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
