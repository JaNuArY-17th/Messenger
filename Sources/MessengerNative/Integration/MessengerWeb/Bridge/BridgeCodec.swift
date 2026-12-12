import Foundation

enum BridgeCodecError: Error, LocalizedError {
    case invalidMessageBody
    case unsupportedProtocolVersion(Int?)
    case missingRequiredField(event: BridgeEvent, field: String)

    var errorDescription: String? {
        switch self {
        case .invalidMessageBody:
            return "Messenger bridge message was not a JSON object."
        case .unsupportedProtocolVersion(let version):
            return "Unsupported Messenger bridge protocol version: \(version.map { String($0) } ?? "missing")."
        case .missingRequiredField(let event, let field):
            return "Messenger bridge event \(event.rawValue) is missing required field \(field)."
        }
    }
}

enum BridgeCodec {
    static func decodePayload(from messageBody: Any) throws -> BridgePayload {
        guard JSONSerialization.isValidJSONObject(messageBody),
              let object = messageBody as? [String: Any],
              let data = try? JSONSerialization.data(withJSONObject: messageBody) else {
            throw BridgeCodecError.invalidMessageBody
        }
        let payload = try JSONDecoder().decode(BridgePayload.self, from: data)
        guard payload.protocolVersion == BridgePayload.currentProtocolVersion else {
            throw BridgeCodecError.unsupportedProtocolVersion(payload.protocolVersion)
        }
        try payload.validateRequiredFields(presentFields: Set(object.keys))
        return payload
    }
}
