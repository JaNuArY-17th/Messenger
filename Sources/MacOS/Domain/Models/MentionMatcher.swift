import Foundation

enum MentionCandidate: Identifiable, Hashable, Sendable {
    case participant(participant: ThreadParticipant, insertName: String, score: Int)
    case everyone(title: String, subtitle: String, score: Int)

    var id: String {
        switch self {
        case let .participant(participant, _, _):
            return "p:" + participant.contactID
        case .everyone:
            return "everyone"
        }
    }

    var userID: String {
        switch self {
        case let .participant(participant, _, _):
            return participant.contactID
        case .everyone:
            return "-1"
        }
    }

    var kind: MentionKind {
        switch self {
        case .participant:
            return .person
        case .everyone:
            return .everyone
        }
    }

    var primaryTitle: String {
        switch self {
        case let .participant(participant, _, _):
            return participant.name.isEmpty ? participant.displayName : participant.name
        case let .everyone(title, _, _):
            return title
        }
    }

    var secondarySubtitle: String? {
        switch self {
        case let .participant(participant, _, _):
            guard !participant.nickname.isEmpty, participant.nickname != primaryTitle else { return nil }
            return participant.nickname
        case let .everyone(_, subtitle, _):
            return subtitle
        }
    }

    var insertDisplayName: String {
        switch self {
        case let .participant(_, insertName, _):
            return insertName
        case let .everyone(title, _, _):
            return title
        }
    }
}

enum MentionMatcher {
    static func fold(_ text: String) -> String {
        text
            .replacingOccurrences(of: "đ", with: "d")
            .replacingOccurrences(of: "Đ", with: "D")
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Computes a match quality score (higher = closer match, nil = no match).
    /// Prefix match on the full string > prefix match on any word > substring match.
    private static func matchScore(target: String, foldedQuery: String) -> Int? {
        let trimmed = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if foldedQuery.isEmpty { return 10 }
        let foldedTarget = fold(trimmed)
        if foldedTarget == foldedQuery { return 100 }
        if foldedTarget.hasPrefix(foldedQuery) { return 80 }
        let words = foldedTarget.split(whereSeparator: { $0.isWhitespace })
        if words.contains(where: { $0.hasPrefix(foldedQuery) }) { return 60 }
        if foldedTarget.contains(foldedQuery) { return 30 }
        return nil
    }

    /// Picks real name by default; switches to nickname only when the user's query
    /// matches the nickname closer (strictly higher score) than the real name.
    static func resolvedInsertName(for participant: ThreadParticipant, query: String) -> String {
        let realName = participant.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let nickname = participant.nickname.trimmingCharacters(in: .whitespacesAndNewlines)
        let foldedQuery = fold(query)
        if realName.isEmpty {
            return nickname.isEmpty ? participant.contactID : nickname
        }
        if foldedQuery.isEmpty || nickname.isEmpty || nickname == realName {
            return realName
        }
        let nameScore = matchScore(target: realName, foldedQuery: foldedQuery) ?? 0
        let nickScore = matchScore(target: nickname, foldedQuery: foldedQuery) ?? 0
        return nickScore > nameScore ? nickname : realName
    }

    static func candidates(
        participants: [ThreadParticipant],
        isGroup: Bool,
        query: String,
        everyoneTitle: String = "mọi người",
        everyoneSubtitle: String = "Nhắc đến mọi người trong cuộc trò chuyện này"
    ) -> [MentionCandidate] {
        let foldedQuery = fold(query)
        var results: [MentionCandidate] = []
        var seenIDs = Set<String>()

        for participant in participants where !participant.isSelf {
            guard seenIDs.insert(participant.contactID).inserted else { continue }
            let realName = participant.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let nickname = participant.nickname.trimmingCharacters(in: .whitespacesAndNewlines)

            if foldedQuery.isEmpty {
                let insertName = realName.isEmpty ? (nickname.isEmpty ? participant.contactID : nickname) : realName
                results.append(.participant(participant: participant, insertName: insertName, score: 10))
                continue
            }

            let nameScore = matchScore(target: realName, foldedQuery: foldedQuery)
            let nickScore = matchScore(target: nickname, foldedQuery: foldedQuery)
            guard nameScore != nil || nickScore != nil else { continue }

            let bestScore = max(nameScore ?? 0, nickScore ?? 0)
            let insertName: String
            if realName.isEmpty {
                insertName = nickname.isEmpty ? participant.contactID : nickname
            } else if !nickname.isEmpty && (nickScore ?? 0) > (nameScore ?? 0) {
                insertName = nickname
            } else {
                insertName = realName
            }
            results.append(.participant(participant: participant, insertName: insertName, score: bestScore))
        }

        results.sort { lhs, rhs in
            let ls = score(of: lhs)
            let rs = score(of: rhs)
            if ls != rs { return ls > rs }
            return lhs.primaryTitle.localizedCaseInsensitiveCompare(rhs.primaryTitle) == .orderedAscending
        }

        if isGroup {
            let everyoneTargets = [everyoneTitle, "mọi người", "moi nguoi", "everyone", "all"]
            let everyoneScore = foldedQuery.isEmpty
                ? 5
                : everyoneTargets.compactMap { matchScore(target: $0, foldedQuery: foldedQuery) }.max()
            if let everyoneScore {
                results.append(.everyone(title: everyoneTitle, subtitle: everyoneSubtitle, score: everyoneScore))
            }
        }
        return results
    }

    private static func score(of candidate: MentionCandidate) -> Int {
        switch candidate {
        case let .participant(_, _, s), let .everyone(_, _, s):
            return s
        }
    }

    /// Shifts or invalidates tracked mentions when `textStorage` changes in `affectedRange`
    /// with a replacement of `replacementLength` UTF-16 code units.
    static func adjustedMentions(
        _ mentions: [ComposerMention],
        editingRange affectedRange: NSRange,
        replacementLength: Int
    ) -> [ComposerMention] {
        let delta = replacementLength - affectedRange.length
        let editEnd = affectedRange.location + affectedRange.length
        var updated: [ComposerMention] = []
        for var mention in mentions {
            let mStart = mention.utf16Range.location
            let mEnd = mStart + mention.utf16Range.length
            if editEnd <= mStart {
                mention.utf16Range.location += delta
                updated.append(mention)
            } else if affectedRange.location >= mEnd {
                updated.append(mention)
            }
            // Any edit overlapping [mStart, mEnd) invalidates this mention token.
        }
        return updated
    }

    /// Trims leading/trailing whitespace and newlines from `draft` while shifting
    /// UTF-16 mention offsets to stay aligned with the trimmed string.
    static func trimmedDraft(_ draft: String, mentions: [MessageMention]) -> (text: String, mentions: [MessageMention]) {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !mentions.isEmpty else {
            return (trimmed, [])
        }
        let leadingPrefix = draft.prefix { char in
            char.unicodeScalars.allSatisfy { CharacterSet.whitespacesAndNewlines.contains($0) }
        }
        let leadingUTF16 = leadingPrefix.utf16.count
        let trimmedUTF16 = trimmed.utf16.count
        let adjusted = mentions.compactMap { mention -> MessageMention? in
            let offset = mention.offset - leadingUTF16
            guard offset >= 0, mention.length > 0, offset + mention.length <= trimmedUTF16 else {
                return nil
            }
            return MessageMention(
                userID: mention.userID,
                offset: offset,
                length: mention.length,
                type: mention.type
            )
        }
        return (trimmed, adjusted)
    }

    /// Returns sorted, non-overlapping mention ranges whose UTF-16 bounds align cleanly
    /// with valid Swift `String` indices inside `text`.
    static func normalizedRanges(
        in text: String,
        mentions: [MessageMention]?
    ) -> [(mention: MessageMention, nsRange: NSRange, stringRange: Range<String.Index>)] {
        guard let mentions, !mentions.isEmpty, !text.isEmpty else { return [] }
        let utf16 = text.utf16
        let totalUTF16 = utf16.count
        let valid: [(mention: MessageMention, nsRange: NSRange, stringRange: Range<String.Index>)] = mentions.compactMap { mention in
            guard mention.offset >= 0,
                  mention.length > 0,
                  mention.offset + mention.length <= totalUTF16,
                  let startU16 = utf16.index(utf16.startIndex, offsetBy: mention.offset, limitedBy: utf16.endIndex),
                  let endU16 = utf16.index(startU16, offsetBy: mention.length, limitedBy: utf16.endIndex),
                  let start = String.Index(startU16, within: text),
                  let end = String.Index(endU16, within: text),
                  start < end else {
                return nil
            }
            let nsRange = NSRange(location: mention.offset, length: mention.length)
            return (mention, nsRange, start..<end)
        }
        .sorted { lhs, rhs in
            if lhs.nsRange.location != rhs.nsRange.location {
                return lhs.nsRange.location < rhs.nsRange.location
            }
            return lhs.nsRange.length > rhs.nsRange.length
        }

        var result: [(mention: MessageMention, nsRange: NSRange, stringRange: Range<String.Index>)] = []
        var lastEnd = 0
        for item in valid {
            if item.nsRange.location >= lastEnd {
                result.append(item)
                lastEnd = NSMaxRange(item.nsRange)
            }
        }
        return result
    }
}
