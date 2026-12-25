import Foundation

struct BackendHealth: Decodable, Sendable {
    let status: String
    let connectionStatus: String
    let protocolVersion: Int
}

struct BackendSessionCredentials: Decodable, Sendable {
    let userID: Int64
    let platform: String
    let cookies: [String: String]
    let nativeSession: StoredNativeSession?
}

struct BackendLoginResult: Decodable, Sendable {
    let status: String
    let userID: Int64
    let name: String
    let username: String
    let avatarURL: String?
    let initialTableLoaded: Bool
}

struct BackendNativeLoginResponse: Decodable, Sendable {
    let state: String
    let step: NativeLoginStep?
    let userID: Int64?
    let name: String?
    let username: String?
    let avatarURL: String?
    let platform: String?
    let cookies: [String: String]?
    let nativeSession: StoredNativeSession?
}

struct NativeLoginStep: Decodable, Sendable {
    let type: String
    let stepID: String?
    let txnID: String?
    private let instructionText: NativeDisplayText?
    var instructions: String? { instructionText?.text }
    let userInput: NativeLoginUserInput?
    let displayAndWait: NativeLoginDisplayAndWait?

    enum CodingKeys: String, CodingKey {
        case type
        case instructionText = "instructions"
        case stepID = "step_id"
        case txnID = "txn_id"
        case userInput = "user_input"
        case displayAndWait = "display_and_wait"
    }

    var displayInstructions: String {
        instructions ?? ""
    }

    var inputFields: [NativeLoginField] {
        userInput?.fields ?? []
    }

    var inputAttachments: [NativeLoginAttachment] {
        userInput?.attachments ?? []
    }

    var hasNativeInputFields: Bool {
        type == "user_input" && !inputFields.isEmpty
    }

    var canCancelStep: Bool {
        if type == "display_and_wait" {
            return displayAndWait?.canCancel == true
        }
        return userInput?.canCancel == true
    }

    var stepIdentity: String {
        let fieldIDs = inputFields.map(\.id).joined(separator: ",")
        return [type, stepID ?? "", txnID ?? "", fieldIDs, displayInstructions].joined(separator: "|")
    }
}

struct NativeLoginDisplayAndWait: Decodable, Sendable {
    let type: String?
    let data: String?
    let imageURL: String?
    let canCancel: Bool?

    enum CodingKeys: String, CodingKey {
        case type, data
        case imageURL = "image_url"
        case canCancel = "can_cancel"
    }
}

struct NativeLoginUserInput: Decodable, Sendable {
    let fields: [NativeLoginField]?
    let attachments: [NativeLoginAttachment]?
    let canCancel: Bool?

    enum CodingKeys: String, CodingKey {
        case fields, attachments
        case canCancel = "can_cancel"
    }
}

struct NativeLoginAttachment: Decodable, Sendable {
    let type: String?
    let filename: String?
    let content: Data?
    let info: NativeLoginAttachmentInfo?
}

struct NativeLoginAttachmentInfo: Decodable, Sendable {
    let mimetype: String?
    let width: Int?
    let height: Int?
    let size: Int?

    enum CodingKeys: String, CodingKey {
        case mimetype, size
        case width = "w"
        case height = "h"
    }
}

struct NativeLoginField: Decodable, Identifiable, Sendable {
    let id: String
    private let nameText: NativeDisplayText
    var name: String { nameText.text }
    let type: String
    private let descriptionText: NativeDisplayText?
    var description: String? { descriptionText?.text }
    let defaultValue: String?
    let optional: Bool?
    let pattern: String?
    let minLength: Int?
    let maxLength: Int?
    let options: [NativeLoginOption]?

    enum CodingKeys: String, CodingKey {
        case id, type, options, optional, pattern
        case nameText = "name"
        case descriptionText = "description"
        case defaultValue = "default_value"
        case minLength = "min_length"
        case maxLength = "max_length"
    }
}

struct LoginRequest: Encodable, Sendable {
    let platform: String
    let cookies: [String: String]
    let nativeSession: StoredNativeSession?
}

struct NativeLoginRequest: Encodable, Sendable {
    let userInput: [String: String]
    let reset: Bool
}

struct NativeLoginOption: Decodable, Sendable {
 let value: String
 let label: String
 init(from decoder: Decoder) throws {
 let c = try decoder.singleValueContainer()
 if let s = try? c.decode(String.self) { value = s; label = s; return }
 let obj = try decoder.container(keyedBy: Keys.self)
 value = try obj.decode(String.self, forKey: .value)
 label = (try? obj.decode(NativeDisplayText.self, forKey: .label).text) ?? value
 }
 enum Keys: String, CodingKey { case value, label }
}

struct NativeDisplayText: Decodable, Sendable {
 let text: String
 init(from decoder: Decoder) throws {
  let c = try decoder.singleValueContainer()
  if let value = try? c.decode(String.self) { text = value; return }
  let obj = try decoder.container(keyedBy: Keys.self)
  text = try obj.decode(String.self, forKey: .text)
 }
 enum Keys: String, CodingKey { case text }
}
