import AppKit
import SwiftUI

enum PhotoViewerZoomMath {
    static let minScale: CGFloat = 1.0
    static let maxScale: CGFloat = 6.0
    static let doubleTapScale: CGFloat = 2.5

    static func clampedScale(_ scale: CGFloat) -> CGFloat {
        guard scale.isFinite else { return minScale }
        return min(maxScale, max(minScale, scale))
    }

    static func fittedSize(imageSize: CGSize, availableSize: CGSize) -> CGSize {
        guard imageSize.width > 0, imageSize.height > 0,
              availableSize.width > 0, availableSize.height > 0 else {
            return .zero
        }
        let scale = min(availableSize.width / imageSize.width, availableSize.height / imageSize.height)
        return CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
    }

    static func clampedOffset(
        _ offset: CGSize,
        scale: CGFloat,
        fittedSize: CGSize,
        viewportSize: CGSize
    ) -> CGSize {
        guard scale > minScale + 0.001,
              fittedSize.width > 0,
              fittedSize.height > 0 else {
            return .zero
        }
        let maxX = max(0, (fittedSize.width * scale - viewportSize.width) / 2)
        let maxY = max(0, (fittedSize.height * scale - viewportSize.height) / 2)
        return CGSize(
            width: min(maxX, max(-maxX, offset.width)),
            height: min(maxY, max(-maxY, offset.height))
        )
    }

    static func zoomedState(
        currentScale: CGFloat,
        currentOffset: CGSize,
        targetScale: CGFloat,
        anchorFromCenter: CGPoint,
        fittedSize: CGSize,
        viewportSize: CGSize
    ) -> (scale: CGFloat, offset: CGSize) {
        let clampedTarget = clampedScale(targetScale)
        let safeCurrent = max(currentScale, 0.0001)
        let factor = clampedTarget / safeCurrent
        let rawOffset = CGSize(
            width: currentOffset.width * factor + anchorFromCenter.x * (1 - factor),
            height: currentOffset.height * factor + anchorFromCenter.y * (1 - factor)
        )
        let clamped = clampedOffset(
            rawOffset,
            scale: clampedTarget,
            fittedSize: fittedSize,
            viewportSize: viewportSize
        )
        return (clampedTarget, clamped)
    }
}

struct PhotoViewerScrollMagnifyMonitor: NSViewRepresentable {
    var isEnabled: Bool
    var isZoomed: () -> Bool
    var onMagnify: (CGFloat, CGPoint) -> Void
    var onWheelZoom: (CGFloat, Bool, CGPoint) -> Void
    var onTrackpadPan: (CGSize) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> PassthroughAnchorView {
        let view = PassthroughAnchorView()
        context.coordinator.attach(to: view)
        updateCallbacks(context.coordinator)
        return view
    }

    func updateNSView(_ nsView: PassthroughAnchorView, context: Context) {
        context.coordinator.attach(to: nsView)
        updateCallbacks(context.coordinator)
    }

    static func dismantleNSView(_ nsView: PassthroughAnchorView, coordinator: Coordinator) {
        coordinator.detach()
    }

    private func updateCallbacks(_ coordinator: Coordinator) {
        coordinator.isEnabled = isEnabled
        coordinator.isZoomed = isZoomed
        coordinator.onMagnify = onMagnify
        coordinator.onWheelZoom = onWheelZoom
        coordinator.onTrackpadPan = onTrackpadPan
    }

    final class PassthroughAnchorView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? {
            nil
        }
    }

    @MainActor
    final class Coordinator {
        weak var anchorView: NSView?
        nonisolated(unsafe) private var eventMonitor: Any?

        var isEnabled = false
        var isZoomed: () -> Bool = { false }
        var onMagnify: (CGFloat, CGPoint) -> Void = { _, _ in }
        var onWheelZoom: (CGFloat, Bool, CGPoint) -> Void = { _, _, _ in }
        var onTrackpadPan: (CGSize) -> Void = { _ in }

        func attach(to view: NSView) {
            anchorView = view
            guard eventMonitor == nil else { return }
            eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .magnify]) { [weak self] event in
                guard let self else { return event }
                return self.handle(event)
            }
        }

        func detach() {
            if let eventMonitor {
                NSEvent.removeMonitor(eventMonitor)
                self.eventMonitor = nil
            }
            anchorView = nil
        }

        deinit {
            if let eventMonitor {
                NSEvent.removeMonitor(eventMonitor)
            }
        }

        private func handle(_ event: NSEvent) -> NSEvent? {
            guard isEnabled,
                  let view = anchorView,
                  let window = view.window,
                  event.window === window else {
                return event
            }

            let localPoint = view.convert(event.locationInWindow, from: nil)
            guard view.bounds.contains(localPoint) else {
                return event
            }

            let topLeftPoint = CGPoint(
                x: localPoint.x,
                y: view.isFlipped ? localPoint.y : view.bounds.height - localPoint.y
            )

            switch event.type {
            case .magnify:
                guard abs(event.magnification) > 0.0001 else { return event }
                onMagnify(event.magnification, topLeftPoint)
                return nil

            case .scrollWheel:
                let hasZoomModifier = event.modifierFlags.contains(.option) || event.modifierFlags.contains(.command)
                let isPrecise = event.hasPreciseScrollingDeltas

                if !isPrecise || hasZoomModifier {
                    let delta = isPrecise
                        ? event.scrollingDeltaY
                        : (event.deltaY != 0 ? event.deltaY : event.scrollingDeltaY)
                    guard abs(delta) > 0.0001 else { return event }
                    onWheelZoom(delta, isPrecise, topLeftPoint)
                    return nil
                }

                if isZoomed() {
                    let panDelta = CGSize(width: event.scrollingDeltaX, height: event.scrollingDeltaY)
                    guard abs(panDelta.width) > 0.0001 || abs(panDelta.height) > 0.0001 else { return event }
                    onTrackpadPan(panDelta)
                    return nil
                }

                return event

            default:
                return event
            }
        }
    }
}
