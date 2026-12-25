import AppKit
import Observation
import SwiftUI

@MainActor
@Observable
final class OverlayOcclusionRegistry {
    static let shared = OverlayOcclusionRegistry()

    private(set) var blockingModalIDs: Set<String> = []
    private(set) var floatingPanelFrames: [String: CGRect] = [:]

    var hasBlockingModal: Bool { !blockingModalIDs.isEmpty }

    func setModalBlocked(_ blocked: Bool, id: String) {
        if blocked {
            blockingModalIDs.insert(id)
        } else {
            blockingModalIDs.remove(id)
        }
    }

    func setPanelFrame(_ frame: CGRect?, id: String) {
        if let frame, frame.width > 0, frame.height > 0 {
            floatingPanelFrames[id] = frame
        } else {
            floatingPanelFrames.removeValue(forKey: id)
        }
    }

    func removeAllPanels(withPrefix prefix: String) {
        floatingPanelFrames = floatingPanelFrames.filter { !$0.key.hasPrefix(prefix) }
    }

    func isOccluded(locationInWindow: NSPoint, window: NSWindow) -> Bool {
        if hasBlockingModal { return true }
        guard !floatingPanelFrames.isEmpty else { return false }
        let contentHeight = window.contentView?.bounds.height ?? window.frame.height
        let swiftUIGlobalPoint = CGPoint(x: locationInWindow.x, y: contentHeight - locationInWindow.y)
        return Self.isPoint(
            swiftUIGlobalPoint,
            occludedBy: Array(floatingPanelFrames.values),
            hasModal: false
        )
    }

    static func isPoint(_ point: CGPoint, occludedBy frames: [CGRect], hasModal: Bool) -> Bool {
        if hasModal { return true }
        return frames.contains { $0.contains(point) }
    }
}

private struct OverlayOcclusionFrameModifier: ViewModifier {
    let id: String

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGRect.self) { proxy in
                proxy.frame(in: .global)
            } action: { frame in
                OverlayOcclusionRegistry.shared.setPanelFrame(frame, id: id)
            }
            .onDisappear {
                OverlayOcclusionRegistry.shared.setPanelFrame(nil, id: id)
            }
    }
}

private struct BackgroundModalBlockerModifier: ViewModifier {
    let id: String

    func body(content: Content) -> some View {
        content
            .onAppear {
                OverlayOcclusionRegistry.shared.setModalBlocked(true, id: id)
            }
            .onDisappear {
                OverlayOcclusionRegistry.shared.setModalBlocked(false, id: id)
            }
    }
}

extension View {
    func registerOverlayOcclusionFrame(id: String) -> some View {
        modifier(OverlayOcclusionFrameModifier(id: id))
    }

    func blocksBackgroundWhilePresented(id: String) -> some View {
        modifier(BackgroundModalBlockerModifier(id: id))
    }
}
