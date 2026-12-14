import Foundation

public enum ReplyPreparationStatus: String, Sendable, Equatable {
    case prepared
    case busy
    case wrongThread
    case targetNotFound
    case noViewport
    case replyActionNotFound
    case bannerNotConfirmed
    case cancelled
    case bridgeError

    var isPrepared: Bool { self == .prepared }

    func message(using l10n: L10n) -> String {
        switch self {
        case .prepared:
            return ""
        case .busy:
            return l10n.text("Tin nhắn đang được gửi. Hãy thử lại sau.", "A message is being sent. Try again shortly.")
        case .wrongThread:
            return l10n.text("Đoạn chat đã thay đổi. Hãy thử lại.", "The conversation changed. Please try again.")
        case .targetNotFound:
            return l10n.text("Không tìm thấy tin nhắn cần trả lời.", "Could not find the message to reply to.")
        case .noViewport:
            return l10n.text("Không thể định vị vùng tin nhắn. Hãy thử lại.", "Could not locate the message list. Please retry.")
        case .replyActionNotFound:
            return l10n.text("Không tìm thấy nút Trả lời của tin nhắn.", "Could not find the Reply action for this message.")
        case .bannerNotConfirmed:
            return l10n.text("Messenger chưa xác nhận tin nhắn được chọn để trả lời.", "Messenger did not confirm the selected reply target.")
        case .cancelled:
            return l10n.text("Thao tác trả lời đã bị hủy. Hãy thử lại.", "The reply action was cancelled. Please retry.")
        case .bridgeError:
            return l10n.text("Không thể chuẩn bị trả lời với Messenger. Hãy thử lại.", "Messenger could not prepare the reply. Please retry.")
        }
    }
}
