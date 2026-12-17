import Foundation

extension ConversationService {
    func messageGroupingInfo(for messageID: String, threadID tid: String?) -> MessageGroupInfo {
        guard let tid else {
            return MessageGroupInfo(position: .single, samePrev: false, sameNext: false, isThreadFinal: false)
        }
        // Reading the revision makes SwiftUI observe in-place changes to the reference cache.
        _ = groupingRevisionByThread[tid]
        return groupingByMessageIDByThread[tid]?.info(for: messageID)
            ?? MessageGroupInfo(position: .single, samePrev: false, sameNext: false, isThreadFinal: false)
    }
}
