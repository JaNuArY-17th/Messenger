import SwiftUI

/// Animate the current surface without retaining a second copy of its content.
struct PlatformSwitchMotion<Selection: Equatable & Sendable>: ViewModifier {
    let selection: Selection
    let forward: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        if reduceMotion {
            content
        } else {
            content.keyframeAnimator(initialValue: CGFloat.zero, trigger: selection) { view, offset in
                view.offset(x: offset)
            } keyframes: { _ in
                KeyframeTrack(\.self) {
                    MoveKeyframe(forward ? CGFloat(10) : -10)
                    CubicKeyframe(0, duration: 0.24)
                }
            }
        }
    }
}

extension View {
    func platformSwitchMotion<Selection: Equatable & Sendable>(_ selection: Selection, forward: Bool) -> some View {
        modifier(PlatformSwitchMotion(selection: selection, forward: forward))
    }
}

private struct ConnectFormSharedBackgroundKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var connectFormUsesSharedBackground: Bool {
        get { self[ConnectFormSharedBackgroundKey.self] }
        set { self[ConnectFormSharedBackgroundKey.self] = newValue }
    }
}
