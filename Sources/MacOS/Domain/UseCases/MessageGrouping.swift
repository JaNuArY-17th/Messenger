import SwiftUI

public enum BubbleGroupPosition: Equatable, Sendable {
    case single
    case top
    case middle
    case bottom
}

public struct MessageGroupInfo: Equatable, Sendable {
    public let position: BubbleGroupPosition
    public let samePrev: Bool
    public let sameNext: Bool
    public let isThreadFinal: Bool
}

enum DeliveryTickStyle: Equatable, Sendable {
    case none
    case sending
    case sent
    case delivered
    case read
    case played

    var isBlue: Bool {
        self == .read || self == .played
    }

    var accessibilityLabel: String {
        switch self {
        case .none: ""
        case .sending: "Sending"
        case .sent: "Sent"
        case .delivered: "Delivered"
        case .read: "Read"
        case .played: "Played"
        }
    }
}

enum DeliveryStatusPresentation {
    static let readBlueColor = Color(red: 0x53 / 255.0, green: 0xBD / 255.0, blue: 0xEB / 255.0)

    static func tickStyle(for raw: String?, isVoiceNote: Bool = false) -> DeliveryTickStyle {
        switch raw?.lowercased() {
        case "sending": .sending
        case "sent": .sent
        case "delivered": .delivered
        case "read": .read
        case "played": .played
        default: .none
        }
    }

    /// Localized delivery status text. "sending" shows on every outgoing message,
    /// while "sent"/"delivered"/"read"/"played" only surface on the thread-final outgoing message
    /// and are suppressed once read receipts (viewer avatars) exist.
    static func text(
        raw: String?,
        isOptimistic: Bool,
        isOutgoing: Bool,
        isThreadFinal: Bool,
        hasReadReceipts: Bool,
        l10n: L10n
    ) -> String? {
        if isOptimistic { return l10n.sendingStatus }
        guard let raw, !raw.isEmpty else { return nil }
        switch raw.lowercased() {
        case "sending": return l10n.sendingStatus
        case "sent":
            guard isOutgoing, isThreadFinal, !hasReadReceipts else { return nil }
            return l10n.sentStatus
        case "delivered":
            guard isOutgoing, isThreadFinal, !hasReadReceipts else { return nil }
            return l10n.deliveredStatus
        case "read":
            guard isOutgoing, isThreadFinal, !hasReadReceipts else { return nil }
            return "Read"
        case "played":
            guard isOutgoing, isThreadFinal, !hasReadReceipts else { return nil }
            return "Played"
        default: return raw
        }
    }
}

public enum MessageGrouping {
    public static func indexByMessageID(for messages: [Message]) -> [String: MessageGroupInfo] {
        let groups = compute(for: messages)
        var result: [String: MessageGroupInfo] = [:]
        result.reserveCapacity(messages.count)
        for index in messages.indices where index < groups.count {
            result[messages[index].id] = groups[index]
        }
        return result
    }

    public static func compute(for messages: [Message]) -> [MessageGroupInfo] {
        guard !messages.isEmpty else { return [] }

        var sameAsPrevious = Array(repeating: false, count: messages.count)
        var lastIncomingSender = ""
        var previousResolvedSender = ""
        for idx in messages.indices {
            let msg = messages[idx]
            let resolvedSender: String
            if msg.isOutgoing {
                lastIncomingSender = ""
                resolvedSender = "__self__"
            } else if !msg.senderName.isEmpty {
                lastIncomingSender = msg.senderName
                resolvedSender = msg.senderName
            } else if idx > 0, !messages[idx - 1].isOutgoing, (msg.sectionTimestamp ?? "").isEmpty {
                resolvedSender = lastIncomingSender
            } else {
                lastIncomingSender = ""
                resolvedSender = ""
            }
            if idx > 0 {
                sameAsPrevious[idx] = canGroup(
                    messages[idx - 1],
                    msg,
                    firstSender: previousResolvedSender,
                    secondSender: resolvedSender
                )
            }
            previousResolvedSender = resolvedSender
        }

        return messages.indices.map { idx in
            let samePrev = sameAsPrevious[idx]
            let sameNext = idx + 1 < messages.count && sameAsPrevious[idx + 1]
            let pos: BubbleGroupPosition = switch (samePrev, sameNext) {
            case (false, false): .single
            case (false, true): .top
            case (true, true): .middle
            case (true, false): .bottom
            }
            return MessageGroupInfo(
                position: pos,
                samePrev: samePrev,
                sameNext: sameNext,
                isThreadFinal: idx == messages.count - 1
            )
        }
    }

    static func prependedPageUpdates(
        _ older: [Message],
        existing: [Message],
        existingFirstGrouping: MessageGroupInfo?
    ) -> [String: MessageGroupInfo]? {
        guard !older.isEmpty,
              !existing.isEmpty,
              let existingFirstGrouping,
              let olderFirst = older.first,
              olderFirst.isOutgoing || !olderFirst.senderName.isEmpty else { return nil }

        let olderIDs = Set(older.map(\.id))
        guard olderIDs.count == older.count else { return nil }

        let boundaryWindow = older + [existing[0]]
        let boundaryGroupings = compute(for: boundaryWindow)
        guard boundaryGroupings.count == boundaryWindow.count,
              let updatedExistingFirst = boundaryGroupings.last else { return nil }

        var updates: [String: MessageGroupInfo] = [:]
        updates.reserveCapacity(older.count + 1)
        for index in older.indices {
            updates[older[index].id] = boundaryGroupings[index]
        }
        updates[existing[0].id] = MessageGroupInfo(
            position: position(samePrev: updatedExistingFirst.samePrev, sameNext: existingFirstGrouping.sameNext),
            samePrev: updatedExistingFirst.samePrev,
            sameNext: existingFirstGrouping.sameNext,
            isThreadFinal: false
        )
        return updates
    }

    private static func position(samePrev: Bool, sameNext: Bool) -> BubbleGroupPosition {
        switch (samePrev, sameNext) {
        case (false, false): .single
        case (false, true): .top
        case (true, true): .middle
        case (true, false): .bottom
        }
    }

    private static func canGroup(
        _ first: Message,
        _ second: Message,
        firstSender: String,
        secondSender: String
    ) -> Bool {
        guard !first.isSystemMessage && !second.isSystemMessage else { return false }
        guard first.isOutgoing == second.isOutgoing else { return false }
        guard (second.sectionTimestamp ?? "").isEmpty else { return false }
        if let a = first.senderID, let b = second.senderID, a != b { return false }
        guard firstSender == secondSender else { return false }
        guard first.seenByAvatars.isEmpty && first.readReceipts.isEmpty else { return false }
        guard first.reactions.isEmpty && second.reactions.isEmpty else { return false }
        if let status = first.deliveryStatus, !status.isEmpty {
            let normalized = status.lowercased()
            guard first.isOutgoing && (normalized == "sent" || normalized == "delivered") else { return false }
        }
        guard second.replyTo == nil else { return false }
        guard !first.isStandaloneBigEmoji && !second.isStandaloneBigEmoji else { return false }
        return true
    }
}

