import Foundation

public struct AuthPromptInfo: Codable, Equatable, Sendable {
    public let stage: String
    public let title: String
    public let message: String
    public let errorMessage: String?
    public let continueAsName: String?
    public let requiresCodeInput: Bool
    public let canSwitchAccount: Bool

    public init(
        stage: String,
        title: String,
        message: String,
        errorMessage: String? = nil,
        continueAsName: String? = nil,
        requiresCodeInput: Bool = false,
        canSwitchAccount: Bool = false
    ) {
        self.stage = stage
        self.title = title
        self.message = message
        self.errorMessage = errorMessage
        self.continueAsName = continueAsName
        self.requiresCodeInput = requiresCodeInput
        self.canSwitchAccount = canSwitchAccount
    }
}


public enum AuthState: Equatable, Sendable {
    case loading
    case needsAuth(AuthPromptInfo)
    case ready
}
