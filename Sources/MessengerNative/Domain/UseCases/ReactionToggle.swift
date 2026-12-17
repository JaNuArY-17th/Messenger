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
    static func sendEmoji(tapped emoji: String, on message: ChatMessage, selfID: String?) -> String {
        guard let selfID, !selfID.isEmpty else { return emoji }
        let target = ReactionSummary.normalizeEmoji(emoji)
        let hasOwnReaction = message.reactions.contains { reaction in
            ReactionSummary.normalizeEmoji(reaction.emoji) == target
                && reaction.actorIDs.contains(selfID)
        }
        return hasOwnReaction ? "" : emoji
    }
}
