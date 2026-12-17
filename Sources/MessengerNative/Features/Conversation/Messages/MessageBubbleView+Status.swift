import AppKit
import SwiftUI

extension MessageBubbleView {
    var localizedDeliveryStatus: String? {
        DeliveryStatusPresentation.text(
            raw: message.deliveryStatus,
            isOptimistic: message.isOptimistic,
            isOutgoing: message.isOutgoing,
            isThreadFinal: isThreadFinal,
            hasReadReceipts: !effectiveReadReceipts.isEmpty,
            l10n: l10n
        )
    }

    var effectiveReadReceipts: [MessageReadReceipt] {
        if !message.readReceipts.isEmpty {
            return message.readReceipts
        }
        if !message.seenByAvatars.isEmpty {
            return message.seenByAvatars.enumerated().map { idx, url in
                MessageReadReceipt(userID: "dom_seen_\(idx)", name: nil, readTimestampMs: nil, avatarURL: url)
            }
        }
        return []
    }

    var readReceiptsTooltip: String {
        let names = effectiveReadReceipts
            .compactMap { $0.name?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !names.isEmpty else { return "" }
        return l10n.seenBy(names.joined(separator: ", "))
    }

    var readReceiptsRow: some View {
        let receipts = effectiveReadReceipts
        let maxVisible = 5
        let visible = Array(receipts.prefix(maxVisible))
        let overflow = max(0, receipts.count - maxVisible)

        return HStack(spacing: -3) {
            ForEach(visible) { receipt in
                CachedAvatarView(
                    urlString: receipt.avatarURL,
                    title: (receipt.name?.isEmpty == false ? receipt.name! : incomingTitle),
                    size: 14
                )
                .overlay {
                    Circle()
                        .strokeBorder(Color(nsColor: .windowBackgroundColor), lineWidth: 1)
                }
            }

            if overflow > 0 {
                Text("+\(overflow)")
                    .font(.googleSans(size: 8.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
                    .frame(height: 14)
                    .background(Capsule().fill(Color.primary.opacity(0.08)))
                    .padding(.leading, 5)
            }
        }
        .help(readReceiptsTooltip)
        .padding(.top, 2)
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    var hoverToolbarSlot: some View {
        hoverActions
            .popover(isPresented: $showFullEmojiPicker, arrowEdge: .top) {
                EmojiPickerView { emoji in
                    onReact(emoji)
                    showFullEmojiPicker = false
                }
            }
            .opacity(showHoverToolbar ? 1 : 0)
            .allowsHitTesting(showHoverToolbar)
            .onHover { hovering in
                isHoveringToolbar = hovering
            }
            .overlay(alignment: message.isOutgoing ? .trailing : .leading) {
                if showBubbleTimestamp && !chatMoving,
                   let ts = formattedHoverTimestamp, !ts.isEmpty {
                    hoverTimestampBox(ts)
                        .fixedSize(horizontal: true, vertical: false)
                        .frame(height: singleLineMessageBoxHeight)
                        .offset(x: message.isOutgoing ? 4 : -4)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
            }
            .zIndex(showBubbleTimestamp ? 20 : 0)
    }

    func updateBubbleHover(_ hovering: Bool) {
        isHoveringBubble = hovering
        bubbleTimestampTask?.cancel()
        bubbleTimestampTask = nil
        if !hovering || chatMoving || message.isOptimistic || message.id.hasPrefix("failed_") {
            showBubbleTimestamp = false
            return
        }
        bubbleTimestampTask = Task {
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard isHoveringBubble && !chatMoving else { return }
                withAnimation(.easeOut(duration: 0.14)) {
                    showBubbleTimestamp = true
                }
            }
        }
    }

    var formattedHoverTimestamp: String? {
        Self.formatHoverTimestamp(
            timestampMs: message.timestampMs,
            fallbackText: message.timestampText,
            isVietnamese: l10n.isVietnamese
        )
    }

    static func formatHoverTimestamp(
        timestampMs: Int64?,
        fallbackText: String,
        isVietnamese: Bool,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> String? {
        if let tsMs = timestampMs, tsMs > 0 {
            let date = Date(timeIntervalSince1970: TimeInterval(tsMs) / 1000.0)
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: isVietnamese ? "vi_VN" : "en_US")
            formatter.calendar = calendar
            formatter.timeZone = calendar.timeZone

            if calendar.isDate(date, inSameDayAs: now) {
                formatter.dateFormat = "HH:mm"
                return formatter.string(from: date)
            }
            if let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day,
               days >= 1 && days < 7 {
                formatter.dateFormat = "EEE HH:mm"
                return formatter.string(from: date)
            }
            if calendar.component(.year, from: date) == calendar.component(.year, from: now) {
                formatter.dateFormat = "dd/MM HH:mm"
                return formatter.string(from: date)
            }
            formatter.dateFormat = "dd/MM/yyyy HH:mm"
            return formatter.string(from: date)
        }
        let trimmed = fallbackText.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    var singleLineMessageBoxHeight: CGFloat {
        ceil(fontSize * 1.25) + (isCompact ? 14 : 18)
    }

    func hoverTimestampBox(_ text: String) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        return Text(text)
            .font(.googleSans(size: 11, weight: .medium))
            .foregroundStyle(
                liquidGlassEnabled
                    ? Color.primary.opacity(0.92)
                    : (colorScheme == .dark ? Color.white.opacity(0.92) : Color.primary.opacity(0.88))
            )
            .lineLimit(1)
            .padding(.horizontal, 9)
            .frame(maxHeight: .infinity)
            .background {
                if liquidGlassEnabled {
                    shape
                        .fill(.ultraThinMaterial)
                        .overlay {
                            shape.fill(
                                colorScheme == .dark
                                    ? Color.black.opacity(0.32)
                                    : Color.white.opacity(0.45)
                            )
                        }
                } else {
                    shape.fill(
                        colorScheme == .dark
                            ? Color(red: 0.20, green: 0.20, blue: 0.22)
                            : MessengerSolidPalette.input(for: colorScheme)
                    )
                }
            }
            .overlay {
                shape.strokeBorder(
                    liquidGlassEnabled
                        ? Color.white.opacity(colorScheme == .dark ? 0.18 : 0.50)
                        : Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.08),
                    lineWidth: liquidGlassEnabled ? 0.75 : 0.5
                )
            }
            .shadow(
                color: .black.opacity(liquidGlassEnabled ? (colorScheme == .dark ? 0.26 : 0.10) : 0.08),
                radius: liquidGlassEnabled ? 6 : 3,
                y: 1
            )
    }
}
