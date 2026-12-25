import XCTest
@testable import MessengerNative

final class ReactionToggleTests: XCTestCase {
    private func message(reactions: [MessageReaction]) -> ChatMessage {
        ChatMessage(id: "m1", senderName: "Long", isOutgoing: true, text: "hi", reactions: reactions)
    }

    func testTappingOwnReactionRemovesIt() {
        let msg = message(reactions: [MessageReaction(emoji: "🔥", count: 1, actorIDs: ["100"])])
        XCTAssertEqual(ReactionToggle.sendEmoji(tapped: "🔥", on: msg, selfID: "100"), "")
    }

    func testTappingOtherReactionResendsEmoji() {
        let msg = message(reactions: [MessageReaction(emoji: "🔥", count: 1, actorIDs: ["200"])])
        XCTAssertEqual(ReactionToggle.sendEmoji(tapped: "🔥", on: msg, selfID: "100"), "🔥")
    }

    func testTappingAbsentEmojiResendsEmoji() {
        let msg = message(reactions: [MessageReaction(emoji: "🔥", count: 1, actorIDs: ["100"])])
        XCTAssertEqual(ReactionToggle.sendEmoji(tapped: "❤", on: msg, selfID: "100"), "❤")
    }

    func testMissingSelfIDNeverRemoves() {
        let msg = message(reactions: [MessageReaction(emoji: "🔥", count: 1, actorIDs: ["100"])])
        XCTAssertEqual(ReactionToggle.sendEmoji(tapped: "🔥", on: msg, selfID: nil), "🔥")
        XCTAssertEqual(ReactionToggle.sendEmoji(tapped: "🔥", on: msg, selfID: ""), "🔥")
    }

    func testVariationSelectorNormalizes() {
        // Stored with VS16 (U+FE0F), tapped without — and vice versa: the
        // same reaction either way, so the tap removes it.
        let storedWithVS16 = message(reactions: [MessageReaction(emoji: "❤\u{FE0F}", count: 1, actorIDs: ["100"])])
        XCTAssertEqual(ReactionToggle.sendEmoji(tapped: "❤", on: storedWithVS16, selfID: "100"), "")
        let storedPlain = message(reactions: [MessageReaction(emoji: "❤", count: 1, actorIDs: ["100"])])
        XCTAssertEqual(ReactionToggle.sendEmoji(tapped: "❤\u{FE0F}", on: storedPlain, selfID: "100"), "")
    }

    func testMixedActorsSameEmoji() {
        // Same emoji from self and another actor: the tap removes own reaction.
        let msg = message(reactions: [MessageReaction(emoji: "👍", count: 2, actorIDs: ["100", "200"])])
        XCTAssertEqual(ReactionToggle.sendEmoji(tapped: "👍", on: msg, selfID: "100"), "")
    }

    func testNoActorIDsNeverRemoves() {
        // The backend omits actorIDs when only v2:-scoped actors exist;
        // without an ownership proof the tap must not remove anything.
        let msg = message(reactions: [MessageReaction(emoji: "🔥", count: 1, actorIDs: [])])
        XCTAssertEqual(ReactionToggle.sendEmoji(tapped: "🔥", on: msg, selfID: "100"), "🔥")
    }

    func testOwnNormalizedEmojisExcludesOthersReactions() {
        let msg = message(reactions: [
            MessageReaction(emoji: "👍", count: 1, actorIDs: ["200"]),
            MessageReaction(emoji: "❤️", count: 1, actorIDs: ["300"]),
        ])
        XCTAssertEqual(ReactionToggle.ownNormalizedEmojis(on: msg, selfID: "100"), [])
    }

    func testOwnNormalizedEmojisIncludesOwnAndMixedReactions() {
        let msg = message(reactions: [
            MessageReaction(emoji: "👍", count: 2, actorIDs: ["100", "200"]),
            MessageReaction(emoji: "❤\u{FE0F}", count: 1, actorIDs: ["100"]),
            MessageReaction(emoji: "😆", count: 1, actorIDs: ["200"]),
        ])
        XCTAssertEqual(
            ReactionToggle.ownNormalizedEmojis(on: msg, selfID: "100"),
            Set([ReactionSummary.normalizeEmoji("👍"), ReactionSummary.normalizeEmoji("❤️")])
        )
    }

    func testOwnNormalizedEmojisHandlesMissingSelfIDAndEmptyActorIDs() {
        let msg = message(reactions: [
            MessageReaction(emoji: "👍", count: 1, actorIDs: ["100"]),
            MessageReaction(emoji: "🔥", count: 1, actorIDs: []),
        ])
        XCTAssertEqual(ReactionToggle.ownNormalizedEmojis(on: msg, selfID: nil), [])
        XCTAssertEqual(ReactionToggle.ownNormalizedEmojis(on: msg, selfID: ""), [])
        XCTAssertEqual(
            ReactionToggle.ownNormalizedEmojis(on: msg, selfID: "100"),
            Set([ReactionSummary.normalizeEmoji("👍")])
        )
    }

    func testOwnNormalizedEmojisSupportsAliases() {
        let msg = message(reactions: [
            MessageReaction(emoji: "👍", count: 1, actorIDs: ["0"]),
            MessageReaction(emoji: "😆", count: 1, actorIDs: ["200"]),
        ])
        XCTAssertEqual(ReactionToggle.ownNormalizedEmojis(on: msg, selfID: "100"), [])
        XCTAssertEqual(
            ReactionToggle.ownNormalizedEmojis(on: msg, selfID: "100", aliases: ["0"]),
            Set([ReactionSummary.normalizeEmoji("👍")])
        )
    }
}
