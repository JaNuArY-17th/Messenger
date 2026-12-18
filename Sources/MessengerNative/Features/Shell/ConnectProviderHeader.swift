import SwiftUI

struct ConnectProviderHeader: View {
    let route: WorkspaceRoute
    let title: String
    let movingForward: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(provider: MessagingProviderID, movingForward: Bool) {
        self.route = .provider(provider)
        self.title = provider.title
        self.movingForward = movingForward
    }

    init(route: WorkspaceRoute, title: String, movingForward: Bool) {
        self.route = route
        self.title = title
        self.movingForward = movingForward
    }

    var body: some View {
        ZStack {
            HStack(spacing: 6) {
                switch route {
                case .provider(let provider):
                    ProviderMark(provider: provider, size: 18)
                case .unified:
                    SolarIcon(name: .inboxIn, size: 18)
                }
                Text(title)
                    .font(.googleSans(size: 13.5, weight: .semibold))
            }
            .fixedSize()
            .id(route)
            .transition(.asymmetric(
                insertion: .offset(x: movingForward ? 22 : -22).combined(with: .opacity),
                removal: .offset(x: movingForward ? -22 : 22).combined(with: .opacity)
            ))
        }
        .frame(width: 156, height: 24)
        .mask {
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0),
                    .init(color: .black, location: 0.16),
                    .init(color: .black, location: 0.84),
                    .init(color: .clear, location: 1)
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
        }
        .animation(reduceMotion ? nil : .timingCurve(0.22, 0.75, 0.25, 1, duration: 0.24), value: route)
        .transaction { if reduceMotion { $0.animation = nil } }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
    }
}
