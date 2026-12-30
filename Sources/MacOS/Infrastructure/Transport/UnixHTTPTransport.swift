import Foundation
import Darwin

enum BackendTransportError: LocalizedError {
    case invalidSocketPath
    case connectionFailed
    case requestFailed
    case invalidResponse
    case httpFailure(Int, String)

    var errorDescription: String? {
        switch self {
        case .invalidSocketPath: return "The local backend socket path is invalid."
        case .connectionFailed: return "Could not connect to the local Messenger backend."
        case .requestFailed: return "The local backend request failed."
        case .invalidResponse: return "The local backend returned an invalid response."
        case let .httpFailure(status, message):
            let detail = message.trimmingCharacters(in: .whitespacesAndNewlines)
            return detail.isEmpty ? "The local backend returned HTTP \(status)." : detail
        }
    }
}

enum BackendAPIError: LocalizedError {
    case notReady
    case invalidLoginResponse
    case fileSendUncertain

    var errorDescription: String? {
        switch self {
        case .notReady:
            "The local Messenger backend did not become ready."
        case .invalidLoginResponse:
            "The backend returned an incomplete sign-in response."
        case .fileSendUncertain:
            "The backend could not confirm that Messenger sent the attachment. Check the conversation before retrying."
        }
    }
}

struct UnixHTTPTransport: Sendable {
    let socketPath: String

    func request(_ method: String, path: String, body: Data?, accountID: String?) throws -> Data {
        guard socketPath.utf8.count < MemoryLayout.size(ofValue: sockaddr_un().sun_path) else {
            throw BackendTransportError.invalidSocketPath
        }

        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw BackendTransportError.connectionFailed }
        defer { close(descriptor) }

        var timeout = timeval(tv_sec: 90, tv_usec: 0)
        let receiveTimeout = withUnsafePointer(to: &timeout) {
            setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, $0, socklen_t(MemoryLayout<timeval>.size))
        }
        guard receiveTimeout == 0 else { throw BackendTransportError.connectionFailed }
        let sendTimeout = withUnsafePointer(to: &timeout) {
            setsockopt(descriptor, SOL_SOCKET, SO_SNDTIMEO, $0, socklen_t(MemoryLayout<timeval>.size))
        }
        guard sendTimeout == 0 else { throw BackendTransportError.connectionFailed }

        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { pathBuffer in
            pathBuffer.initializeMemory(as: CChar.self, repeating: 0)
            _ = socketPath.withCString { source in
                strlcpy(pathBuffer.baseAddress!.assumingMemoryBound(to: CChar.self), source, pathBuffer.count)
            }
        }

        let connectResult = withUnsafePointer(to: &address) { addressPointer in
            addressPointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connectResult == 0 else { throw BackendTransportError.connectionFailed }

        let allowedMethods: Set<String> = ["GET", "POST", "PUT", "PATCH", "DELETE", "HEAD"]
        let invalidHeaderChars = CharacterSet(charactersIn: "\r\n\0")
        let invalidRequestTargetChars = CharacterSet(charactersIn: "\r\n\0 \t")
        guard allowedMethods.contains(method),
              path.hasPrefix("/"),
              path.rangeOfCharacter(from: invalidRequestTargetChars) == nil,
              (accountID?.rangeOfCharacter(from: invalidHeaderChars) == nil) else {
            throw BackendTransportError.requestFailed
        }
        let requestID = UUID().uuidString
        var request = "\(method) \(path) HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\nX-Request-ID: \(requestID)\r\n"
        if let accountID {
            request += "X-Account-ID: \(accountID)\r\n"
        }
        if let body {
            request += "Content-Type: application/json\r\nContent-Length: \(body.count)\r\n"
        }
        request += "\r\n"
        var requestData = Data(request.utf8)
        if let body { requestData.append(body) }
        var sent = 0
        while sent < requestData.count {
            let written = requestData.withUnsafeBytes { bytes in
                write(descriptor, bytes.baseAddress!.advanced(by: sent), bytes.count - sent)
            }
            if written < 0 && errno == EINTR { continue }
            guard written > 0 else { throw BackendTransportError.requestFailed }
            sent += written
        }

        var response = Data()
        var buffer = [UInt8](repeating: 0, count: 16 * 1024)
        while true {
            let count = read(descriptor, &buffer, buffer.count)
            if count == 0 { break }
            if count < 0 && errno == EINTR { continue }
            guard count > 0 else { throw BackendTransportError.requestFailed }
            response.append(contentsOf: buffer.prefix(count))
            guard response.count <= 64 * 1024 * 1024 else { throw BackendTransportError.invalidResponse }
        }

        guard let separator = response.range(of: Data("\r\n\r\n".utf8)),
              let headerText = String(data: response[..<separator.lowerBound], encoding: .isoLatin1),
              let statusLine = headerText.components(separatedBy: "\r\n").first,
              statusLine.hasPrefix("HTTP/1."),
              let statusToken = statusLine.split(separator: " ").dropFirst().first,
              statusToken.count == 3,
              let status = Int(statusToken) else {
            throw BackendTransportError.invalidResponse
        }
        var responseHeaders: [String: String] = [:]
        for line in headerText.components(separatedBy: "\r\n").dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespacesAndNewlines)
            if let existing = responseHeaders[name] {
                responseHeaders[name] = existing + ", " + value
            } else {
                responseHeaders[name] = value
            }
        }
        let responseBody = try decodeHTTPResponseBody(Data(response[separator.upperBound...]), headers: responseHeaders)
        guard (200..<300).contains(status) else {
            throw BackendTransportError.httpFailure(status, backendHTTPErrorMessage(status: status, body: responseBody))
        }
        return responseBody
    }
}

func decodeHTTPResponseBody(_ framedBody: Data, headers: [String: String]) throws -> Data {
    let normalizedHeaders = Dictionary(headers.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { _, latest in latest })
    if let transferEncoding = normalizedHeaders["transfer-encoding"]?.lowercased() {
        let encodings = transferEncoding.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard encodings.last == "chunked" else { throw BackendTransportError.invalidResponse }
        return try decodeChunkedBody(framedBody)
    }
    if let contentLength = normalizedHeaders["content-length"] {
        guard let expectedLength = Int(contentLength), expectedLength >= 0, expectedLength <= 64 * 1024 * 1024,
              framedBody.count >= expectedLength else {
            throw BackendTransportError.invalidResponse
        }
        return Data(framedBody.prefix(expectedLength))
    }
    return framedBody
}

private func decodeChunkedBody(_ body: Data) throws -> Data {
    let crlf = Data("\r\n".utf8)
    var cursor = 0
    var decoded = Data()
    while cursor <= body.count {
        guard let lineEnd = body.range(of: crlf, in: cursor..<body.count),
              let sizeLine = String(data: body[cursor..<lineEnd.lowerBound], encoding: .ascii),
              let sizeToken = sizeLine.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false).first,
              let chunkSize = Int(sizeToken.trimmingCharacters(in: .whitespacesAndNewlines), radix: 16),
              chunkSize >= 0 else {
            throw BackendTransportError.invalidResponse
        }
        cursor = lineEnd.upperBound
        if chunkSize == 0 {
            while cursor <= body.count {
                guard let trailerEnd = body.range(of: crlf, in: cursor..<body.count) else {
                    throw BackendTransportError.invalidResponse
                }
                if trailerEnd.lowerBound == cursor { return decoded }
                cursor = trailerEnd.upperBound
            }
            throw BackendTransportError.invalidResponse
        }
        guard chunkSize <= 64 * 1024 * 1024 - decoded.count,
              body.count - cursor >= chunkSize + crlf.count else {
            throw BackendTransportError.invalidResponse
        }
        let chunkEnd = cursor + chunkSize
        decoded.append(body[cursor..<chunkEnd])
        guard body[chunkEnd..<chunkEnd + crlf.count] == crlf else {
            throw BackendTransportError.invalidResponse
        }
        cursor = chunkEnd + crlf.count
    }
    throw BackendTransportError.invalidResponse
}

func backendHTTPErrorMessage(status: Int, body: Data) -> String {
    if let envelope = try? JSONDecoder().decode(BackendHTTPErrorEnvelope.self, from: body) {
        let code = envelope.error.code.trimmingCharacters(in: .whitespacesAndNewlines)
        let message = envelope.error.message.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawReqID = envelope.error.requestID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let requestID = rawReqID.isEmpty ? "" : " (request ID: \(rawReqID))"
        if !code.isEmpty && !message.isEmpty {
            return "\(code): \(message)\(requestID)"
        }
        if !message.isEmpty {
            return "\(message)\(requestID)"
        }
        if !code.isEmpty {
            return "\(code)\(requestID)"
        }
    }
    let legacyMessage = String(data: body, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    return legacyMessage.isEmpty ? "The local backend returned HTTP \(status)." : legacyMessage
}

private struct BackendHTTPErrorEnvelope: Decodable {
    let error: Detail

    struct Detail: Decodable {
        let code: String
        let message: String
        let requestID: String?
    }
}
