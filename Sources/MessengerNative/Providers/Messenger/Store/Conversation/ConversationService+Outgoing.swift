import Foundation

extension ConversationService {
    func recordOutgoingSend(in threadID: String) {
        outgoingSendThreadID = threadID
        outgoingSendRevision &+= 1
    }
}
