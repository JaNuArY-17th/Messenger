import AppKit
import SwiftUI

/// Edge where the popover's arrow tip sits (matching SwiftUI's `popover(..., arrowEdge:)` semantics).
enum PopoverTipEdge {
    case top
    case bottom
    case leading
    case trailing

    init(_ edge: Edge) {
        switch edge {
        case .top: self = .top
        case .bottom: self = .bottom
        case .leading: self = .leading
        case .trailing: self = .trailing
        }
    }
}

/// Single continuous path combining a rounded rectangle and a smooth curved arrow tip
/// so Solid Mode fills and borders the entire popover silhouette uniformly with zero seam.
struct PopoverBubbleShape: InsettableShape {
    var tipEdge: PopoverTipEdge
    var cornerRadius: CGFloat = 14
    var tipWidth: CGFloat = 18
    var tipHeight: CGFloat = 9
    /// Offset of the tip center along its edge relative to the edge's midpoint.
    var arrowOffset: CGFloat = 0
    var insetAmount: CGFloat = 0

    func inset(by amount: CGFloat) -> PopoverBubbleShape {
        var copy = self
        copy.insetAmount += amount
        return copy
    }

    func path(in rect: CGRect) -> Path {
        let r = rect.insetBy(dx: insetAmount, dy: insetAmount)
        let bodyRect: CGRect
        switch tipEdge {
        case .top:
            bodyRect = CGRect(x: r.minX, y: r.minY + tipHeight, width: r.width, height: max(0, r.height - tipHeight))
        case .bottom:
            bodyRect = CGRect(x: r.minX, y: r.minY, width: r.width, height: max(0, r.height - tipHeight))
        case .leading:
            bodyRect = CGRect(x: r.minX + tipHeight, y: r.minY, width: max(0, r.width - tipHeight), height: r.height)
        case .trailing:
            bodyRect = CGRect(x: r.minX, y: r.minY, width: max(0, r.width - tipHeight), height: r.height)
        }

        let cr = min(cornerRadius, min(bodyRect.width, bodyRect.height) / 2)
        let halfTip = tipWidth / 2
        let tipApexRadius: CGFloat = 2.0

        var path = Path()

        // Start right after top-left corner curve on the top edge
        path.move(to: CGPoint(x: bodyRect.minX + cr, y: bodyRect.minY))

        // Top edge (with optional arrow pointing up)
        if tipEdge == .top {
            let minCenter = bodyRect.minX + cr + halfTip
            let maxCenter = bodyRect.maxX - cr - halfTip
            let cx = max(minCenter, min(maxCenter, bodyRect.midX + arrowOffset))
            path.addLine(to: CGPoint(x: cx - halfTip, y: bodyRect.minY))
            path.addCurve(
                to: CGPoint(x: cx - tipApexRadius, y: r.minY + 1),
                control1: CGPoint(x: cx - halfTip * 0.45, y: bodyRect.minY),
                control2: CGPoint(x: cx - halfTip * 0.25, y: r.minY + tipHeight * 0.35)
            )
            path.addQuadCurve(
                to: CGPoint(x: cx + tipApexRadius, y: r.minY + 1),
                control: CGPoint(x: cx, y: r.minY - 0.5)
            )
            path.addCurve(
                to: CGPoint(x: cx + halfTip, y: bodyRect.minY),
                control1: CGPoint(x: cx + halfTip * 0.25, y: r.minY + tipHeight * 0.35),
                control2: CGPoint(x: cx + halfTip * 0.45, y: bodyRect.minY)
            )
        }

        path.addLine(to: CGPoint(x: bodyRect.maxX - cr, y: bodyRect.minY))
        path.addArc(
            center: CGPoint(x: bodyRect.maxX - cr, y: bodyRect.minY + cr),
            radius: cr,
            startAngle: .degrees(-90),
            endAngle: .degrees(0),
            clockwise: false
        )

        // Right edge (with optional arrow pointing right)
        if tipEdge == .trailing {
            let minCenter = bodyRect.minY + cr + halfTip
            let maxCenter = bodyRect.maxY - cr - halfTip
            let cy = max(minCenter, min(maxCenter, bodyRect.midY + arrowOffset))
            path.addLine(to: CGPoint(x: bodyRect.maxX, y: cy - halfTip))
            path.addCurve(
                to: CGPoint(x: r.maxX - 1, y: cy - tipApexRadius),
                control1: CGPoint(x: bodyRect.maxX, y: cy - halfTip * 0.45),
                control2: CGPoint(x: r.maxX - tipHeight * 0.35, y: cy - halfTip * 0.25)
            )
            path.addQuadCurve(
                to: CGPoint(x: r.maxX - 1, y: cy + tipApexRadius),
                control: CGPoint(x: r.maxX + 0.5, y: cy)
            )
            path.addCurve(
                to: CGPoint(x: bodyRect.maxX, y: cy + halfTip),
                control1: CGPoint(x: r.maxX - tipHeight * 0.35, y: cy + halfTip * 0.25),
                control2: CGPoint(x: bodyRect.maxX, y: cy + halfTip * 0.45)
            )
        }

        path.addLine(to: CGPoint(x: bodyRect.maxX, y: bodyRect.maxY - cr))
        path.addArc(
            center: CGPoint(x: bodyRect.maxX - cr, y: bodyRect.maxY - cr),
            radius: cr,
            startAngle: .degrees(0),
            endAngle: .degrees(90),
            clockwise: false
        )

        // Bottom edge (with optional arrow pointing down)
        if tipEdge == .bottom {
            let minCenter = bodyRect.minX + cr + halfTip
            let maxCenter = bodyRect.maxX - cr - halfTip
            let cx = max(minCenter, min(maxCenter, bodyRect.midX + arrowOffset))
            path.addLine(to: CGPoint(x: cx + halfTip, y: bodyRect.maxY))
            path.addCurve(
                to: CGPoint(x: cx + tipApexRadius, y: r.maxY - 1),
                control1: CGPoint(x: cx + halfTip * 0.45, y: bodyRect.maxY),
                control2: CGPoint(x: cx + halfTip * 0.25, y: r.maxY - tipHeight * 0.35)
            )
            path.addQuadCurve(
                to: CGPoint(x: cx - tipApexRadius, y: r.maxY - 1),
                control: CGPoint(x: cx, y: r.maxY + 0.5)
            )
            path.addCurve(
                to: CGPoint(x: cx - halfTip, y: bodyRect.maxY),
                control1: CGPoint(x: cx - halfTip * 0.25, y: r.maxY - tipHeight * 0.35),
                control2: CGPoint(x: cx - halfTip * 0.45, y: bodyRect.maxY)
            )
        }

        path.addLine(to: CGPoint(x: bodyRect.minX + cr, y: bodyRect.maxY))
        path.addArc(
            center: CGPoint(x: bodyRect.minX + cr, y: bodyRect.maxY - cr),
            radius: cr,
            startAngle: .degrees(90),
            endAngle: .degrees(180),
            clockwise: false
        )

        // Left edge (with optional arrow pointing left)
        if tipEdge == .leading {
            let minCenter = bodyRect.minY + cr + halfTip
            let maxCenter = bodyRect.maxY - cr - halfTip
            let cy = max(minCenter, min(maxCenter, bodyRect.midY + arrowOffset))
            path.addLine(to: CGPoint(x: bodyRect.minX, y: cy + halfTip))
            path.addCurve(
                to: CGPoint(x: r.minX + 1, y: cy + tipApexRadius),
                control1: CGPoint(x: bodyRect.minX, y: cy + halfTip * 0.45),
                control2: CGPoint(x: r.minX + tipHeight * 0.35, y: cy + halfTip * 0.25)
            )
            path.addQuadCurve(
                to: CGPoint(x: r.minX + 1, y: cy - tipApexRadius),
                control: CGPoint(x: r.minX - 0.5, y: cy)
            )
            path.addCurve(
                to: CGPoint(x: bodyRect.minX, y: cy - halfTip),
                control1: CGPoint(x: r.minX + tipHeight * 0.35, y: cy - halfTip * 0.25),
                control2: CGPoint(x: bodyRect.minX, y: cy - halfTip * 0.45)
            )
        }

        path.addLine(to: CGPoint(x: bodyRect.minX, y: bodyRect.minY + cr))
        path.addArc(
            center: CGPoint(x: bodyRect.minX + cr, y: bodyRect.minY + cr),
            radius: cr,
            startAngle: .degrees(180),
            endAngle: .degrees(270),
            clockwise: false
        )

        path.closeSubpath()
        return path
    }
}

private final class SolidPopoverPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

private final class SolidPopoverAnchorView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Pure placement helper for `SolidPopoverController`, exposed internally for unit testing.
enum SolidPopoverLayout {
    struct Placement: Equatable {
        let origin: NSPoint
        let tipEdge: PopoverTipEdge
        let arrowOffset: CGFloat
    }

    static func resolve(
        panelSize: NSSize,
        anchor: NSRect,
        bounds: NSRect,
        screen: NSRect,
        preferredTipEdge: PopoverTipEdge,
        shadowPad: CGFloat,
        gap: CGFloat,
        margin: CGFloat
    ) -> Placement {
        let bubbleWidth = panelSize.width - shadowPad * 2
        let bubbleHeight = panelSize.height - shadowPad * 2

        let spaceBelow = anchor.minY - gap - (bounds.minY + margin)
        let spaceAbove = (bounds.maxY - margin) - (anchor.maxY + gap)

        let resolvedTipEdge: PopoverTipEdge
        switch preferredTipEdge {
        case .top:
            resolvedTipEdge = (bubbleHeight > spaceBelow && spaceAbove > spaceBelow) ? .bottom : .top
        case .bottom:
            resolvedTipEdge = (bubbleHeight > spaceAbove && spaceBelow > spaceAbove) ? .top : .bottom
        case .leading, .trailing:
            resolvedTipEdge = preferredTipEdge
        }

        var bubbleX: CGFloat
        var bubbleY: CGFloat
        var arrowOffset: CGFloat = 0

        switch resolvedTipEdge {
        case .top:
            bubbleX = anchor.midX - bubbleWidth / 2
            bubbleY = anchor.minY - gap - bubbleHeight
            let clampedX = max(screen.minX + margin, min(screen.maxX - margin - bubbleWidth, bubbleX))
            let minY = screen.minY + margin
            let maxY = max(minY, screen.maxY - margin - bubbleHeight)
            bubbleY = min(max(bubbleY, minY), maxY)
            arrowOffset = anchor.midX - (clampedX + bubbleWidth / 2)
            bubbleX = clampedX
        case .bottom:
            bubbleX = anchor.midX - bubbleWidth / 2
            bubbleY = anchor.maxY + gap
            let clampedX = max(screen.minX + margin, min(screen.maxX - margin - bubbleWidth, bubbleX))
            let minY = screen.minY + margin
            let maxY = max(minY, screen.maxY - margin - bubbleHeight)
            bubbleY = min(max(bubbleY, minY), maxY)
            arrowOffset = anchor.midX - (clampedX + bubbleWidth / 2)
            bubbleX = clampedX
        case .leading:
            bubbleX = anchor.maxX + gap
            bubbleY = anchor.midY - bubbleHeight / 2
            let clampedY = max(screen.minY + margin, min(screen.maxY - margin - bubbleHeight, bubbleY))
            arrowOffset = (clampedY + bubbleHeight / 2) - anchor.midY
            bubbleY = clampedY
        case .trailing:
            bubbleX = anchor.minX - gap - bubbleWidth
            bubbleY = anchor.midY - bubbleHeight / 2
            let clampedY = max(screen.minY + margin, min(screen.maxY - margin - bubbleHeight, bubbleY))
            arrowOffset = (clampedY + bubbleHeight / 2) - anchor.midY
            bubbleY = clampedY
        }

        return Placement(
            origin: NSPoint(x: bubbleX - shadowPad, y: bubbleY - shadowPad),
            tipEdge: resolvedTipEdge,
            arrowOffset: arrowOffset
        )
    }
}

@MainActor
private final class SolidPopoverController {
    private var panel: SolidPopoverPanel?
    private weak var parentWindow: NSWindow?
    private var eventMonitor: Any?
    private var keyMonitor: Any?
    private var onDismiss: (() -> Void)?
    private var resolvedTipEdge: PopoverTipEdge?

    private let tipHeight: CGFloat = 9
    private let shadowPad: CGFloat = 22
    private let screenMargin: CGFloat = 8
    private let gapFromAnchor: CGFloat = 2

    func show<Content: View>(
        from anchorView: NSView,
        arrowEdge: Edge,
        colorScheme: ColorScheme,
        content: Content,
        onDismiss: @escaping () -> Void
    ) {
        guard let window = anchorView.window else { return }

        dismiss(notify: false)
        self.onDismiss = onDismiss
        self.parentWindow = window

        let preferredTipEdge = Self.visualTipEdge(for: arrowEdge)
        let arrowOffsetBox = ArrowOffsetBox()
        let wrapped = SolidPopoverContentContainer(
            tipEdge: preferredTipEdge,
            tipHeight: tipHeight,
            shadowPad: shadowPad,
            arrowOffsetBox: arrowOffsetBox,
            colorScheme: colorScheme,
            content: content
        )

        let hosting = NSHostingView(rootView: wrapped)
        let fittingSize = hosting.fittingSize
        let panelWidth = max(44, ceil(fittingSize.width))
        let panelHeight = max(44, ceil(fittingSize.height))
        let panelSize = NSSize(width: panelWidth, height: panelHeight)

        let anchorRectInWindow = anchorView.convert(anchorView.bounds, to: nil)
        let anchorRectOnScreen = window.convertToScreen(anchorRectInWindow)
        let screenFrame = (window.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let windowIntersection = window.frame.intersection(screenFrame)
        let placementBounds = (!windowIntersection.isNull && !windowIntersection.isEmpty) ? windowIntersection : screenFrame

        let placement = SolidPopoverLayout.resolve(
            panelSize: panelSize,
            anchor: anchorRectOnScreen,
            bounds: placementBounds,
            screen: screenFrame,
            preferredTipEdge: preferredTipEdge,
            shadowPad: shadowPad,
            gap: gapFromAnchor,
            margin: screenMargin
        )
        arrowOffsetBox.value = placement.arrowOffset
        self.resolvedTipEdge = placement.tipEdge

        let updated = SolidPopoverContentContainer(
            tipEdge: placement.tipEdge,
            tipHeight: tipHeight,
            shadowPad: shadowPad,
            arrowOffsetBox: arrowOffsetBox,
            colorScheme: colorScheme,
            content: content
        )
        hosting.rootView = updated

        let panel = SolidPopoverPanel(
            contentRect: NSRect(origin: placement.origin, size: panelSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = window.level == .floating ? .floating : .popUpMenu
        panel.collectionBehavior = [.transient, .moveToActiveSpace, .ignoresCycle]
        panel.appearance = NSAppearance(named: colorScheme == .dark ? .darkAqua : .aqua)
        panel.contentView = hosting

        window.addChildWindow(panel, ordered: .above)
        panel.makeKeyAndOrderFront(nil)
        self.panel = panel

        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            guard let self, let panel = self.panel else { return event }
            if event.window === panel { return event }
            if let anchorWindow = self.parentWindow, event.window === anchorWindow {
                let pointInWindow = event.locationInWindow
                let anchorRect = anchorView.convert(anchorView.bounds, to: nil)
                if anchorRect.contains(pointInWindow) {
                    return event
                }
            }
            self.dismiss(notify: true)
            return event
        }

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            if event.keyCode == 53 { // Escape
                self.dismiss(notify: true)
                return nil
            }
            return event
        }
    }

    func updateContent<Content: View>(colorScheme: ColorScheme, arrowEdge: Edge, content: Content) {
        guard let panel, let hosting = panel.contentView as? NSHostingView<SolidPopoverContentContainer<Content>> else { return }
        let tipEdge = resolvedTipEdge ?? Self.visualTipEdge(for: arrowEdge)
        hosting.rootView = SolidPopoverContentContainer(
            tipEdge: tipEdge,
            tipHeight: tipHeight,
            shadowPad: shadowPad,
            arrowOffsetBox: hosting.rootView.arrowOffsetBox,
            colorScheme: colorScheme,
            content: content
        )
        panel.appearance = NSAppearance(named: colorScheme == .dark ? .darkAqua : .aqua)
    }

    func dismiss(notify: Bool) {
        if let eventMonitor {
            NSEvent.removeMonitor(eventMonitor)
            self.eventMonitor = nil
        }
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
        if let panel {
            parentWindow?.removeChildWindow(panel)
            panel.orderOut(nil)
            self.panel = nil
        }
        parentWindow = nil
        resolvedTipEdge = nil
        let callback = onDismiss
        onDismiss = nil
        if notify {
            callback?()
        }
    }

    /// Maps SwiftUI's `popover(..., arrowEdge:)` to the edge where the tip is drawn.
    /// In SwiftUI/AppKit macOS popovers, `.top` opens below (tip on top), `.bottom` opens above (tip on bottom),
    /// `.trailing` opens to the right (tip on leading/left), and `.leading` opens to the left (tip on trailing/right).
    private static func visualTipEdge(for edge: Edge) -> PopoverTipEdge {
        switch edge {
        case .top: return .top
        case .bottom: return .bottom
        case .trailing: return .leading
        case .leading: return .trailing
        }
    }
}

private final class ArrowOffsetBox: @unchecked Sendable {
    var value: CGFloat = 0
}

private struct SolidPopoverContentContainer<Content: View>: View {
    let tipEdge: PopoverTipEdge
    let tipHeight: CGFloat
    let shadowPad: CGFloat
    let arrowOffsetBox: ArrowOffsetBox
    let colorScheme: ColorScheme
    let content: Content

    private var fillColor: Color {
        colorScheme == .dark ? Color(white: 0.165) : Color.white
    }

    private var borderColor: Color {
        Color.primary.opacity(colorScheme == .dark ? 0.16 : 0.12)
    }

    var body: some View {
        let shape = PopoverBubbleShape(
            tipEdge: tipEdge,
            cornerRadius: 14,
            tipWidth: 18,
            tipHeight: tipHeight,
            arrowOffset: arrowOffsetBox.value
        )

        content
            .padding(.top, tipEdge == .top ? tipHeight : 0)
            .padding(.bottom, tipEdge == .bottom ? tipHeight : 0)
            .padding(.leading, tipEdge == .leading ? tipHeight : 0)
            .padding(.trailing, tipEdge == .trailing ? tipHeight : 0)
            .clipShape(shape)
            .background {
                shape
                    .fill(fillColor)
                    .shadow(
                        color: Color.black.opacity(colorScheme == .dark ? 0.48 : 0.16),
                        radius: 14,
                        y: 6
                    )
            }
            .overlay {
                shape
                    .strokeBorder(borderColor, lineWidth: 0.75)
                    .allowsHitTesting(false)
            }
            .padding(shadowPad)
            .environment(\.colorScheme, colorScheme)
            .environment(\.liquidGlassEnabled, false)
    }
}

private struct SolidPopoverAnchorRepresentable<PopoverContent: View>: NSViewRepresentable {
    @Binding var isPresented: Bool
    let arrowEdge: Edge
    let colorScheme: ColorScheme
    let content: () -> PopoverContent

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> NSView {
        SolidPopoverAnchorView()
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        let coordinator = context.coordinator
        if isPresented {
            let builtContent = content()
            if !coordinator.isShowing {
                coordinator.isShowing = true
                DispatchQueue.main.async { [weak nsView] in
                    guard let nsView, isPresented else {
                        coordinator.isShowing = false
                        return
                    }
                    coordinator.controller.show(
                        from: nsView,
                        arrowEdge: arrowEdge,
                        colorScheme: colorScheme,
                        content: builtContent
                    ) {
                        coordinator.isShowing = false
                        isPresented = false
                    }
                }
            } else {
                coordinator.controller.updateContent(
                    colorScheme: colorScheme,
                    arrowEdge: arrowEdge,
                    content: builtContent
                )
            }
        } else if coordinator.isShowing {
            coordinator.isShowing = false
            coordinator.controller.dismiss(notify: false)
        }
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.isShowing = false
        coordinator.controller.dismiss(notify: false)
    }

    @MainActor
    final class Coordinator {
        let controller = SolidPopoverController()
        var isShowing = false
    }
}

struct AppPopoverModifier<PopoverContent: View>: ViewModifier {
    @Binding var isPresented: Bool
    var arrowEdge: Edge = .bottom
    let content: () -> PopoverContent

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var usesGlass: Bool {
        liquidGlassEnabled && !reduceTransparency
    }

    func body(content base: Content) -> some View {
        if usesGlass {
            base.popover(isPresented: $isPresented, arrowEdge: arrowEdge, content: content)
        } else {
            base.background {
                SolidPopoverAnchorRepresentable(
                    isPresented: $isPresented,
                    arrowEdge: arrowEdge,
                    colorScheme: colorScheme,
                    content: content
                )
                .allowsHitTesting(false)
            }
        }
    }
}

struct AppItemPopoverModifier<Item: Identifiable, PopoverContent: View>: ViewModifier {
    @Binding var item: Item?
    var arrowEdge: Edge = .bottom
    let content: (Item) -> PopoverContent

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var usesGlass: Bool {
        liquidGlassEnabled && !reduceTransparency
    }

    func body(content base: Content) -> some View {
        if usesGlass {
            base.popover(item: $item, arrowEdge: arrowEdge, content: content)
        } else {
            base.background {
                SolidPopoverAnchorRepresentable(
                    isPresented: Binding(
                        get: { item != nil },
                        set: { if !$0 { item = nil } }
                    ),
                    arrowEdge: arrowEdge,
                    colorScheme: colorScheme,
                    content: {
                        Group {
                            if let current = item {
                                content(current)
                            }
                        }
                    }
                )
                .allowsHitTesting(false)
            }
        }
    }
}

extension View {
    func appPopover<Content: View>(
        isPresented: Binding<Bool>,
        arrowEdge: Edge = .bottom,
        @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        modifier(AppPopoverModifier(isPresented: isPresented, arrowEdge: arrowEdge, content: content))
    }

    func appPopover<Item: Identifiable, Content: View>(
        item: Binding<Item?>,
        arrowEdge: Edge = .bottom,
        @ViewBuilder content: @escaping (Item) -> Content
    ) -> some View {
        modifier(AppItemPopoverModifier(item: item, arrowEdge: arrowEdge, content: content))
    }
}
