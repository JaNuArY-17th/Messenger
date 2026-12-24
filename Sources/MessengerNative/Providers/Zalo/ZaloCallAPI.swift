import Foundation
import OSLog

indirect enum ZaloCallValue: Codable, Sendable, Equatable {
    case string(String), integer(Int64), unsigned(UInt64), decimal(Double), bool(Bool)
    case object([String: ZaloCallValue]), array([ZaloCallValue]), null

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Int64.self) { self = .integer(v) }
        else if let v = try? c.decode(UInt64.self) { self = .unsigned(v) }
        else if let v = try? c.decode(Double.self) { self = .decimal(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode([String: Self].self) { self = .object(v) }
        else if let v = try? c.decode([Self].self) { self = .array(v) }
        else { throw DecodingError.dataCorruptedError(in: c, debugDescription: "Invalid call value") }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .string(let v): try c.encode(v)
        case .integer(let v): try c.encode(v)
        case .unsigned(let v): try c.encode(v)
        case .decimal(let v): try c.encode(v)
        case .bool(let v): try c.encode(v)
        case .object(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .null: try c.encodeNil()
        }
    }

    var text: String? {
        switch self {
        case .string(let v): v
        case .integer(let v): String(v)
        case .unsigned(let v): String(v)
        default: nil
        }
    }
    var object: [String: Self] { if case .object(let v) = self { v } else { [:] } }
    var array: [Self] { if case .array(let v) = self { v } else { [] } }
    var int: Int64? { text.flatMap(Int64.init) }
    var jsonString: String? {
        guard let data = try? JSONEncoder().encode(self) else { return nil }
        return String(data: data, encoding: .utf8)
    }
    static func parse(_ text: String?) -> Self {
        guard let text, let data = text.data(using: .utf8),
              let value = try? JSONDecoder().decode(Self.self, from: data) else { return .null }
        return value
    }
}

struct ZaloCallCursor: Codable, Sendable {
    struct Queue: Codable, Sendable { let lastId: String; let ids: [String] }
    let lastActionId: String
    let lastActionIdOther: String
    let queues: [String: Queue]
}

struct ZaloCallControlBatch: Decodable, Sendable {
    let cursor: ZaloCallCursor
    let events: [[String: ZaloCallValue]]
}

extension ZaloAPI {
    func prepareGroupCallSession() async throws {
        struct Response: Decodable, Sendable { let ready: Bool }
        let response: Response = try await client.request("POST", path: "/v1/zalo/calls/group-session", body: Data("{}".utf8))
        guard response.ready else { throw ZaloCallAudioError.groupSessionRequired }
    }
    func callSignal(_ command: Int, payload: [String: ZaloCallValue]) async throws -> [String: ZaloCallValue] {
        struct Request: Encodable { let command: Int; let payload: [String: ZaloCallValue] }
        do {
            return try await client.request("POST", path: "/v1/zalo/calls/signal",
                body: JSONEncoder().encode(Request(command: command, payload: payload)))
        } catch let error as DecodingError {
            ZaloCallDiagnostics.record(error, stage: "signal \(command)")
            throw error
        }
    }

    func callControls(cursor: ZaloCallCursor?) async throws -> ZaloCallControlBatch {
        struct Request: Encodable { let cursor: ZaloCallCursor? }
        do {
            return try await client.request("POST", path: "/v1/zalo/calls/controls",
                body: JSONEncoder().encode(Request(cursor: cursor)))
        } catch let error as DecodingError {
            ZaloCallDiagnostics.record(error, stage: "controls")
            throw error
        }
    }
}

private enum ZaloCallDiagnostics {
    static func record(_ error: DecodingError, stage: String) {
        let context: DecodingError.Context
        switch error {
        case .dataCorrupted(let c), .keyNotFound(_, let c), .typeMismatch(_, let c), .valueNotFound(_, let c):
            context = c
        @unknown default: return
        }
        let path = context.codingPath.map(\.stringValue).joined(separator: ".")
        Logger(subsystem: "MessengerNative", category: "ZaloCalls")
            .error("Decode failed at \(stage, privacy: .public), path \(path, privacy: .private)")
    }
}
