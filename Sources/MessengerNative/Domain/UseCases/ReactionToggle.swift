import Foundation

/// Resolves the emoji payload for a reaction tap.
///
/// Messenger removes a reaction by sending an empty emoji: the backend
/// reaction route forwards it as `SendReactionTask{Reaction:""}` on
/// Lightspeed threads and as an empty-text `ConsumerApplication_ReactionMessage`
/// stanza on E2EE threads — the same payloads the upstream connector uses for
/// reaction removal (HandleMatrixReactionRemove). Tapping the reaction you
/// already placed on a message therefore removes it; any other tap
/// (re)sends the tapped emoji.
///
/// Ownership is proven by the actor IDs the backend reports per emoji
/// (`actorIDs`, which excludes `v2:`-scoped display IDs); without an
/// ownership proof the tap (re)sends the emoji and never removes.
enum ReactionToggle {
    /// Returns the normalized emojis that belong to `selfID` (or any ID in `aliases`).
    /// Without an ownership proof (`selfID` missing or `actorIDs` empty), nothing is
    /// considered the current user's reaction.
    static func ownNormalizedEmojis(
        on message: Message,
        selfID: String?,
        aliases: Set<String> = []
    ) -> Set<String> {
        var ids = aliases
        if let selfID, !selfID.isEmpty {
            ids.insert(selfID)
        }
        guard !ids.isEmpty else { return [] }
        return Set(
            message.reactions.compactMap { reaction in
                guard reaction.actorIDs.contains(where: { ids.contains($0) }) else { return nil }
                return ReactionSummary.normalizeEmoji(reaction.emoji)
            }
        )
    }

    static func sendEmoji(tapped emoji: String, on message: Message, selfID: String?) -> String {
        guard let selfID, !selfID.isEmpty else { return emoji }
        let target = ReactionSummary.normalizeEmoji(emoji)
        let hasOwnReaction = ownNormalizedEmojis(on: message, selfID: selfID).contains(target)
        return hasOwnReaction ? "" : emoji
    }
}
