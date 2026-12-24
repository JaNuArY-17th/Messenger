import Foundation

enum ThreadNicknameDisplay {
    static func apply(_ participants: [ThreadParticipant], to messages: [Message]) -> [Message] {
        let names = Dictionary(participants.map { ($0.contactID, $0.displayName) }, uniquingKeysWith: { first, _ in first })
        let senderByMessage = Dictionary(messages.compactMap { message in
            message.senderID.map { (message.id, $0) }
        }, uniquingKeysWith: { first, _ in first })
        return messages.map { message in
            var updated = message
            if !message.isOutgoing, let id = message.senderID, let name = names[id] {
                updated.senderName = name
            }
            if let reply = message.replyTo, let target = reply.targetID,
               let sender = senderByMessage[target], let name = names[sender] {
                updated.replyTo = ReplyPreview(senderName: name, snippet: reply.snippet, targetID: target, attachment: reply.attachment)
            }
            return updated
        }
    }
}
