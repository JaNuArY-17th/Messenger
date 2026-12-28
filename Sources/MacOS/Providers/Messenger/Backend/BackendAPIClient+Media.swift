import Foundation

extension BackendAPIClient {
    func media(attachmentID: String, variant: String? = nil) async throws -> Data {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        let encoded = attachmentID.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
        var path = "/v1/media/\(encoded)"
        if let variant, !variant.isEmpty {
            let encodedVariant = variant.addingPercentEncoding(withAllowedCharacters: allowed) ?? variant
            path += "?variant=\(encodedVariant)"
        }
        return try await Task.detached(priority: .userInitiated) {
            try UnixHTTPTransport(socketPath: socketPath).request("GET", path: path, body: nil, accountID: accountID)
        }.value
    }

    struct MediaStorageStats: Decodable, Sendable {
        let dbVideoBlobCount: Int64
        let dbVideoBlobBytes: Int64
    }

    struct MediaStorageClearResult: Decodable, Sendable {
        let clearedCount: Int64
        let freedBytes: Int64
    }

    func mediaStorageStats() async throws -> MediaStorageStats {
        try await get("/v1/media/storage-stats")
    }

    func clearMediaVideoBlobs() async throws -> MediaStorageClearResult {
        try await request("POST", path: "/v1/media/storage-clear", body: nil)
    }

    func media(url: String) async throws -> Data {
        var components = URLComponents()
        components.path = "/v1/media/proxy"
        components.queryItems = [URLQueryItem(name: "url", value: url)]
        guard let path = components.string else { throw BackendTransportError.invalidResponse }
        return try await Task.detached(priority: .userInitiated) {
            try UnixHTTPTransport(socketPath: socketPath).request("GET", path: path, body: nil, accountID: accountID)
        }.value
    }

    func sendFile(threadID: String, clientRequestID: String, fileURL: URL, filename: String, mimeType: String, stagingDirectory: URL) async throws -> BackendSendResult {
        let ext = fileURL.pathExtension
        let stagedName = ext.isEmpty ? UUID().uuidString : "\(UUID().uuidString).\(ext)"
        let stagedURL = stagingDirectory.appendingPathComponent(stagedName)
        let didStartAccess = fileURL.startAccessingSecurityScopedResource()
        defer {
            if didStartAccess { fileURL.stopAccessingSecurityScopedResource() }
            try? FileManager.default.removeItem(at: stagedURL)
        }
        try await Task.detached(priority: .userInitiated) {
            try FileManager.default.copyItem(at: fileURL, to: stagedURL)
        }.value
        let payload = try JSONEncoder().encode(SendFileRequest(
            clientRequestID: clientRequestID,
            threadID: threadID,
            stagingPath: stagedURL.path,
            filename: filename,
            mimeType: mimeType
        ))
        return try await request("POST", path: "/v1/messages/media", body: payload)
    }

    func stickers() async throws -> [StickerItem] {
        try await get("/v1/stickers")
    }

    func stickerPacks() async throws -> [StickerPack] {
        try await get("/v1/sticker-packs")
    }

    func stickerPack(_ id: String) async throws -> [PackSticker] {
        try await get("/v1/sticker-packs/\(encodedPathSegment(id))")
    }

    func searchStickers(_ query: String) async throws -> StickerSearchResult {
        var components = URLComponents()
        components.path = "/v1/sticker-search"
        components.queryItems = [URLQueryItem(name: "q", value: query)]
        guard let path = components.string else { throw BackendTransportError.invalidResponse }
        return try await get(path)
    }

    func giphyEnabled() async throws -> Bool {
        struct Status: Decodable, Sendable { let enabled: Bool }
        let status: Status = try await get("/v1/giphy/status")
        return status.enabled
    }

    func searchGiphy(_ query: String) async throws -> [RemoteGIF] {
        var components = URLComponents()
        components.path = "/v1/giphy/search"
        components.queryItems = [URLQueryItem(name: "q", value: query)]
        guard let path = components.string else { throw BackendTransportError.invalidResponse }
        return try await get(path)
    }

    func giphyPreview(id: String) async throws -> Data {
        let encoded = encodedPathSegment(id)
        return try await Task.detached(priority: .utility) {
            try UnixHTTPTransport(socketPath: socketPath).request("GET", path: "/v1/giphy/gifs/\(encoded)/preview", body: nil, accountID: accountID)
        }.value
    }

    func gifs() async throws -> [RecentGIF] {
        try await get("/v1/gifs")
    }

    func sendSticker(threadID: String, clientRequestID: String, stickerID: String, packID: String? = nil, replyTo: String? = nil) async throws -> BackendSendResult {
        struct StickerRequest: Encodable, Sendable {
            let clientRequestID: String
            let stickerID: String
            let packID: String?
            let replyToMessageID: String?
        }
        let payload = try JSONEncoder().encode(StickerRequest(clientRequestID: clientRequestID, stickerID: stickerID, packID: packID, replyToMessageID: replyTo))
        return try await request("POST", path: "/v1/threads/\(encodedPathSegment(threadID))/stickers", body: payload)
    }

    func sendCustomSticker(threadID: String, clientRequestID: String, fileURL: URL, width: Int, height: Int, stagingDirectory: URL, replyTo: String? = nil) async throws -> BackendSendResult {
        let ext = fileURL.pathExtension.isEmpty ? "png" : fileURL.pathExtension
        let stagedURL = stagingDirectory.appendingPathComponent("\(UUID().uuidString).\(ext)")
        defer { try? FileManager.default.removeItem(at: stagedURL) }
        try await Task.detached(priority: .userInitiated) {
            try FileManager.default.copyItem(at: fileURL, to: stagedURL)
        }.value
        struct CustomStickerRequest: Encodable, Sendable {
            let clientRequestID: String
            let stagingPath: String
            let filename: String
            let replyToMessageID: String?
            let width: Int
            let height: Int
        }
        let payload = try JSONEncoder().encode(CustomStickerRequest(
            clientRequestID: clientRequestID,
            stagingPath: stagedURL.path,
            filename: fileURL.lastPathComponent,
            replyToMessageID: replyTo,
            width: width,
            height: height
        ))
        return try await request("POST", path: "/v1/threads/\(encodedPathSegment(threadID))/custom-sticker", body: payload)
    }

    func sendGif(threadID: String, clientRequestID: String, attachmentID: String) async throws -> BackendSendResult {
        struct GifRequest: Encodable, Sendable {
            let clientRequestID: String
            let attachmentID: String
        }
        let payload = try JSONEncoder().encode(GifRequest(clientRequestID: clientRequestID, attachmentID: attachmentID))
        return try await request("POST", path: "/v1/threads/\(encodedPathSegment(threadID))/gifs", body: payload)
    }
}
