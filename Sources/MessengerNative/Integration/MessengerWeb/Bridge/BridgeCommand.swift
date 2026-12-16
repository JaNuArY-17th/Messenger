import Foundation

/// Commands exposed by the page adapter to native Swift.
enum BridgeCommand: String, CaseIterable, Sendable {
    case setUltraLite
    case submitLogin
    case clickContinueAs
    case clickSwitchAccount
    case submitTwoFactorCode
    case submitE2EEPin
    case openE2EERestorePrompt
    case submitRestoreCode
    case switchRestoreMethod
    case forceSync
    case returnToMessengerHome
    case selectThread
    case openThread
    case sendMessage
    case selectSearchResult
    case sendText
    case sendQuickReaction
    case sendFile
    case replyToMessage
    case cancelReply
    case reactToMessage
    case fetchReactionDetails
    case loadOlderMessages
    case scrollToLatestMessages
    case loadMoreThreads
    case switchFolder
    case searchThreads
    case startCall
    case toggleMuteThread
    case probeLightspeed
    case queryLightspeedThreads
    case queryLightspeedMessages
    case queryLightspeedReactions

    func call(arguments: [String] = []) -> String {
        "window.__MessengerBridge?.\(rawValue)(\(arguments.joined(separator: ", ")))"
    }

    func statement(arguments: [String] = []) -> String {
        "\(call(arguments: arguments));"
    }

    func booleanStatement(arguments: [String] = []) -> String {
        "Boolean(\(call(arguments: arguments)));"
    }

    func asyncReturn(arguments: [String]) -> String {
        "return await \(call(arguments: arguments));"
    }
}
