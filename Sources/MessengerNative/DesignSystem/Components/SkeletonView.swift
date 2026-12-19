import SwiftUI

struct ShimmerModifier<S: Shape>: ViewModifier {
    let shape: S
    var tint: Color? = nil

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var phase: CGFloat = -0.8

    func body(content: Content) -> some View {
        let baseColor = tint ?? Color.primary.opacity(colorScheme == .dark ? 0.085 : 0.065)
        let highlightColor = Color.white.opacity(colorScheme == .dark ? 0.13 : 0.48)

        content
            .background(shape.fill(baseColor))
            .overlay {
                if !reduceMotion {
                    GeometryReader { _ in
                        LinearGradient(
                            stops: [
                                .init(color: .clear, location: 0),
                                .init(color: highlightColor, location: 0.5),
                                .init(color: .clear, location: 1)
                            ],
                            startPoint: UnitPoint(x: phase - 0.55, y: 0.2),
                            endPoint: UnitPoint(x: phase + 0.55, y: 0.8)
                        )
                    }
                    .clipShape(shape)
                    .allowsHitTesting(false)
                }
            }
            .clipShape(shape)
            .onAppear {
                guard !reduceMotion else { return }
                phase = -0.8
                withAnimation(.linear(duration: 1.35).repeatForever(autoreverses: false)) {
                    phase = 1.8
                }
            }
    }
}

struct SkeletonBone: View {
    var width: CGFloat? = nil
    let height: CGFloat
    var cornerRadius: CGFloat = 6
    var tint: Color? = nil

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        Color.clear
            .frame(width: width, height: height)
            .frame(maxWidth: width == nil ? .infinity : nil)
            .modifier(ShimmerModifier(shape: shape, tint: tint))
            .accessibilityHidden(true)
    }
}

struct SkeletonCircle: View {
    let size: CGFloat
    var tint: Color? = nil

    var body: some View {
        Color.clear
            .frame(width: size, height: size)
            .modifier(ShimmerModifier(shape: Circle(), tint: tint))
            .accessibilityHidden(true)
    }
}

// MARK: - Sidebar & Search Skeletons

struct ThreadRowSkeleton: View {
    var isCompact: Bool = false
    var titleWidth: CGFloat = 124
    var snippetWidth: CGFloat = 176

    var body: some View {
        HStack(spacing: 11) {
            SkeletonCircle(size: isCompact ? 36 : 44)

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    SkeletonBone(width: titleWidth, height: isCompact ? 11 : 12, cornerRadius: 5)
                    Spacer(minLength: 8)
                    SkeletonBone(width: 32, height: 9, cornerRadius: 4)
                }

                SkeletonBone(width: snippetWidth, height: 10, cornerRadius: 5)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, isCompact ? 6 : 8)
        .accessibilityHidden(true)
    }
}

struct ThreadListSkeletonView: View {
    var count: Int = 9
    var isCompact: Bool = false

    private static let titleWidths: [CGFloat] = [128, 96, 146, 112, 134, 88, 140, 106, 122]
    private static let snippetWidths: [CGFloat] = [178, 142, 192, 154, 168, 128, 184, 148, 164]

    var body: some View {
        VStack(spacing: 4) {
            ForEach(0..<count, id: \.self) { index in
                ThreadRowSkeleton(
                    isCompact: isCompact,
                    titleWidth: Self.titleWidths[index % Self.titleWidths.count],
                    snippetWidth: Self.snippetWidths[index % Self.snippetWidths.count]
                )
            }
        }
        .accessibilityHidden(true)
    }
}

struct RemoteSearchRowSkeleton: View {
    var titleWidth: CGFloat = 136

    var body: some View {
        HStack(spacing: 10) {
            SkeletonCircle(size: 34)
            SkeletonBone(width: titleWidth, height: 12, cornerRadius: 5)
            Spacer()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .accessibilityHidden(true)
    }
}

struct NewChatRecipientSkeleton: View {
    var titleWidth: CGFloat = 144
    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled

    var body: some View {
        HStack(spacing: 11) {
            SkeletonCircle(size: 38)
            SkeletonBone(width: titleWidth, height: 12.5, cornerRadius: 5)
            Spacer()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            liquidGlassEnabled ? Color.primary.opacity(0.035) : Color(nsColor: .controlBackgroundColor),
            in: RoundedRectangle(cornerRadius: 13, style: .continuous)
        )
        .accessibilityHidden(true)
    }
}

// MARK: - Chat Message Skeletons

struct ChatMessagesSkeletonView: View {
    let accent: Color
    @Environment(\.colorScheme) private var colorScheme

    private var outgoingTint: Color {
        accent.opacity(colorScheme == .dark ? 0.22 : 0.16)
    }

    var body: some View {
        VStack(spacing: 14) {
            Spacer(minLength: 16)

            incomingGroup(widths: [180, 240])
            outgoingGroup(widths: [150])
            incomingGroup(widths: [210])
            outgoingGroup(widths: [195, 128])
            incomingGroup(widths: [148, 220])
            outgoingGroup(widths: [172])
            incomingGroup(widths: [164])
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .accessibilityHidden(true)
    }

    private func incomingGroup(widths: [CGFloat]) -> some View {
        HStack(alignment: .bottom, spacing: 8) {
            SkeletonCircle(size: 28)

            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(widths.enumerated()), id: \.offset) { _, width in
                    SkeletonBone(width: width, height: 34, cornerRadius: 17)
                }
            }

            Spacer(minLength: 60)
        }
    }

    private func outgoingGroup(widths: [CGFloat]) -> some View {
        HStack {
            Spacer(minLength: 60)

            VStack(alignment: .trailing, spacing: 4) {
                ForEach(Array(widths.enumerated()), id: \.offset) { _, width in
                    SkeletonBone(width: width, height: 34, cornerRadius: 17, tint: outgoingTint)
                }
            }
        }
    }
}

struct OlderMessagesSkeletonView: View {
    static let height: CGFloat = 148
    let accent: Color
    @Environment(\.colorScheme) private var colorScheme

    private var outgoingTint: Color {
        accent.opacity(colorScheme == .dark ? 0.24 : 0.16)
    }

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.small)
                    .scaleEffect(0.7)
                SkeletonBone(
                    width: 72,
                    height: 9,
                    cornerRadius: 4.5,
                    tint: accent.opacity(colorScheme == .dark ? 0.24 : 0.16)
                )
            }

            HStack(alignment: .bottom, spacing: 8) {
                SkeletonCircle(size: 24)
                SkeletonBone(width: 168, height: 28, cornerRadius: 14)
                Spacer(minLength: 60)
            }

            HStack {
                Spacer(minLength: 60)
                SkeletonBone(width: 136, height: 28, cornerRadius: 14, tint: outgoingTint)
            }

            HStack(alignment: .bottom, spacing: 8) {
                SkeletonCircle(size: 24)
                SkeletonBone(width: 122, height: 26, cornerRadius: 13)
                Spacer(minLength: 60)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .frame(height: Self.height)
        .frame(maxWidth: .infinity)
        .accessibilityHidden(true)
    }
}
