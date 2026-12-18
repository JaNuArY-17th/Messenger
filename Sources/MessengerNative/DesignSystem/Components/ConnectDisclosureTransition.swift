import SwiftUI

private struct ConnectDisclosureReveal: ViewModifier, Animatable {
    nonisolated var progress: CGFloat

    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        let amount = min(1, max(0, progress))
        content
            .offset(y: -10 * (1 - amount))
            .mask {
                GeometryReader { geometry in
                    Rectangle()
                        .frame(height: geometry.size.height * amount)
                        .frame(maxHeight: .infinity, alignment: .top)
                }
            }
            .opacity(amount)
    }
}

extension AnyTransition {
    static var connectDisclosure: AnyTransition {
        .modifier(
            active: ConnectDisclosureReveal(progress: 0),
            identity: ConnectDisclosureReveal(progress: 1)
        )
    }
}
