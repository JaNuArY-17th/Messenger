import Foundation

/// Splits overly long text messages into consecutive grouped display bubbles
/// matching Messenger web's behavior (`~2,000` characters) without mutating
/// stored message records, IDs, replies, reactions, or backend state.
enum LongMessageSplitter {
    static let defaultMaxLength = 2000

    struct Chunk {
        let rowID: String
        let message: Message
        let chunkIndex: Int
        let chunkCount: Int
    }

    static func split(
        _ message: Message,
        maxLength: Int = defaultMaxLength
    ) -> [Chunk] {
        guard maxLength > 0,
              message.attachments.isEmpty,
              message.poll == nil,
              !message.isSystemMessage,
              !message.isStandaloneBigEmoji,
              message.text.count > maxLength else {
            return [Chunk(rowID: message.id, message: message, chunkIndex: 0, chunkCount: 1)]
        }

        let ranges = splitRanges(in: message.text, maxLength: maxLength)
        guard ranges.count > 1 else {
            return [Chunk(rowID: message.id, message: message, chunkIndex: 0, chunkCount: 1)]
        }

        let lastIndex = ranges.count - 1
        return ranges.enumerated().map { index, stringRange in
            let chunkText = String(message.text[stringRange])
            let chunkMentions = remapMentions(
                message.mentions,
                originalText: message.text,
                chunkRange: stringRange
            )
            let chunkMsg = Message(
                id: message.id,
                senderName: message.senderName,
                senderID: message.senderID,
                senderAvatarURL: message.senderAvatarURL,
                isOutgoing: message.isOutgoing,
                text: chunkText,
                timestampText: message.timestampText,
                timestampMs: message.timestampMs,
                offlineThreadingID: message.offlineThreadingID,
                sectionTimestamp: index == 0 ? message.sectionTimestamp : nil,
                attachments: [],
                reactions: index == lastIndex ? message.reactions : [],
                replyTo: index == 0 ? message.replyTo : nil,
                deliveryStatus: index == lastIndex ? message.deliveryStatus : nil,
                seenByAvatars: index == lastIndex ? message.seenByAvatars : [],
                readReceipts: index == lastIndex ? message.readReceipts : [],
                dataSource: message.dataSource,
                isOptimistic: message.isOptimistic,
                isEdited: index == lastIndex ? message.isEdited : false,
                isPinned: index == 0 ? message.isPinned : false,
                canForward: message.canForward,
                isAdmin: message.isAdmin,
                poll: nil,
                mentions: chunkMentions,
                optimisticCreatedAt: message.optimisticCreatedAt,
                optimisticBaselineCount: message.optimisticBaselineCount
            )

            let rowID = index == 0 ? message.id : "\(message.id)#part\(index)"
            return Chunk(rowID: rowID, message: chunkMsg, chunkIndex: index, chunkCount: ranges.count)
        }
    }

    /// Computes sequential grapheme-safe ranges up to `maxLength` characters,
    /// preferring `\n\n` → `\n` → sentence ending → space → hard boundary.
    static func splitRanges(in text: String, maxLength: Int) -> [Range<String.Index>] {
        guard maxLength > 0, !text.isEmpty else { return [] }
        var result: [Range<String.Index>] = []
        var cursor = text.startIndex

        while cursor < text.endIndex {
            let remaining = text.distance(from: cursor, to: text.endIndex)
            if remaining <= maxLength {
                result.append(cursor..<text.endIndex)
                break
            }

            let candidateEnd = text.index(cursor, offsetBy: maxLength)
            let window = cursor..<candidateEnd
            let minPreferredOffset = max(1, maxLength / 2)
            let minPreferredIndex = text.index(cursor, offsetBy: minPreferredOffset)

            let splitEnd = bestSplitIndex(in: text, window: window, minIndex: minPreferredIndex) ?? candidateEnd
            let chunkEnd = splitEnd > cursor ? splitEnd : candidateEnd
            result.append(cursor..<chunkEnd)

            var nextStart = chunkEnd
            while nextStart < text.endIndex && text[nextStart].isWhitespace {
                // Skip leading newlines/spaces between split bubbles so chunks start cleanly.
                nextStart = text.index(after: nextStart)
            }
            cursor = nextStart
        }

        return result
    }

    private static func bestSplitIndex(
        in text: String,
        window: Range<String.Index>,
        minIndex: String.Index
    ) -> String.Index? {
        let searchRange = minIndex..<window.upperBound
        // 1. Paragraph break
        if let range = text.range(of: "\n\n", options: .backwards, range: searchRange) {
            return range.lowerBound
        }
        // 2. Single line break
        if let range = text.range(of: "\n", options: .backwards, range: searchRange) {
            return range.lowerBound
        }
        // 3. Sentence ending
        for punct in [". ", "! ", "? ", "。", "！", "？"] {
            if let range = text.range(of: punct, options: .backwards, range: searchRange) {
                return punct.hasSuffix(" ") ? text.index(before: range.upperBound) : range.upperBound
            }
        }
        // 4. Word space
        if let range = text.range(of: " ", options: .backwards, range: searchRange) {
            return range.lowerBound
        }
        return nil
    }

    private static func remapMentions(
        _ mentions: [MessageMention]?,
        originalText: String,
        chunkRange: Range<String.Index>
    ) -> [MessageMention]? {
        guard let mentions, !mentions.isEmpty else { return mentions }
        let chunkNS = NSRange(chunkRange, in: originalText)
        let remapped: [MessageMention] = mentions.compactMap { mention in
            let mentionNS = NSRange(location: mention.offset, length: mention.length)
            let overlap = NSIntersectionRange(chunkNS, mentionNS)
            guard overlap.length > 0 else { return nil }
            return MessageMention(
                userID: mention.userID,
                offset: overlap.location - chunkNS.location,
                length: overlap.length,
                type: mention.type
            )
        }
        return remapped.isEmpty ? nil : remapped
    }

    /// Computes grouped `MessageGroupInfo` for a chunk inside an original message's group.
    static func groupingInfo(
        original: MessageGroupInfo,
        chunkIndex: Int,
        chunkCount: Int
    ) -> MessageGroupInfo {
        guard chunkCount > 1 else { return original }
        let isFirst = chunkIndex == 0
        let isLast = chunkIndex == chunkCount - 1
        let samePrev = isFirst ? original.samePrev : true
        let sameNext = isLast ? original.sameNext : true
        let position: BubbleGroupPosition
        if !samePrev && !sameNext {
            position = .single
        } else if !samePrev && sameNext {
            position = .top
        } else if samePrev && sameNext {
            position = .middle
        } else {
            position = .bottom
        }
        return MessageGroupInfo(
            position: position,
            samePrev: samePrev,
            sameNext: sameNext,
            isThreadFinal: isLast ? original.isThreadFinal : false
        )
    }
}
