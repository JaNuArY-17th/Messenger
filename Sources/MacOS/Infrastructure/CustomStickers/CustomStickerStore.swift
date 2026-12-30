import Foundation

enum CustomStickerStoreError: LocalizedError {
    case invalidImage
    case writeFailed(String)
    case stickerNotFound

    var errorDescription: String? {
        switch self {
        case .invalidImage: "Could not encode sticker image as PNG."
        case .writeFailed(let detail): "Failed to save custom sticker: \(detail)"
        case .stickerNotFound: "Custom sticker not found."
        }
    }
}

/// Workspace-level persistent library of user-created transparent PNG stickers.
/// Stored at app-data level so a single sticker works across Messenger, Instagram, and Zalo
/// and shares the exact `index.json` schema with the Windows client.
final class CustomStickerStore: Sendable {
    static let shared = CustomStickerStore()

    let rootURL: URL
    let assetsURL: URL
    let thumbsURL: URL
    let indexURL: URL

    init(rootURL: URL? = nil) {
        let base: URL
        if let rootURL {
            base = rootURL
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
            base = appSupport.appendingPathComponent("MessengerNative/CustomStickers", isDirectory: true)
        }
        self.rootURL = base
        self.assetsURL = base.appendingPathComponent("assets", isDirectory: true)
        self.thumbsURL = base.appendingPathComponent("thumbs", isDirectory: true)
        self.indexURL = base.appendingPathComponent("index.json")
    }

    func assetURL(for sticker: CustomSticker) -> URL {
        Self.safeChildURL(parent: assetsURL, filename: sticker.filename)
            ?? assetsURL.appendingPathComponent("invalid-\(sticker.id.uuidString.lowercased()).png")
    }

    func thumbURL(for sticker: CustomSticker) -> URL {
        Self.safeChildURL(parent: thumbsURL, filename: sticker.thumbFilename)
            ?? thumbsURL.appendingPathComponent("invalid-\(sticker.id.uuidString.lowercased()).png")
    }

    static func safeChildURL(parent: URL, filename: String) -> URL? {
        guard !filename.isEmpty,
              filename != ".",
              filename != "..",
              !filename.contains("/"),
              !filename.contains("\\"),
              !filename.contains("\0") else {
            return nil
        }
        let candidate = parent.appendingPathComponent(filename, isDirectory: false)
        let resolvedParent = parent.standardizedFileURL.path
        let resolvedChildParent = candidate.standardizedFileURL.deletingLastPathComponent().path
        guard resolvedChildParent == resolvedParent else { return nil }
        return candidate
    }

    func loadAll() -> [CustomSticker] {
        guard let data = try? Data(contentsOf: indexURL) else { return [] }
        guard let index = try? JSONDecoder().decode(CustomStickerLibraryIndex.self, from: data) else {
            return []
        }
        return index.stickers.sorted {
            if $0.lastUsedAt != $1.lastUsedAt { return $0.lastUsedAt > $1.lastUsedAt }
            return $0.createdAt > $1.createdAt
        }
    }

    @discardableResult
    func save(
        pngData: Data,
        width: Int,
        height: Int,
        name: String,
        tags: [String] = [],
        style: CustomStickerStyle,
        existingID: UUID? = nil
    ) throws -> CustomSticker {
        guard !pngData.isEmpty else { throw CustomStickerStoreError.invalidImage }
        try ensureDirectories()

        var index = loadIndex()
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        let id = existingID ?? UUID()
        let filename = "\(id.uuidString.lowercased()).png"
        let assetTarget = assetsURL.appendingPathComponent(filename)
        let thumbTarget = thumbsURL.appendingPathComponent(filename)

        do {
            try pngData.write(to: assetTarget, options: .atomic)
            try pngData.write(to: thumbTarget, options: .atomic)
        } catch {
            throw CustomStickerStoreError.writeFailed(error.localizedDescription)
        }

        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanTags = tags
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        let sticker: CustomSticker
        if let idx = index.stickers.firstIndex(where: { $0.id == id }) {
            var updated = index.stickers[idx]
            updated.name = cleanName.isEmpty ? updated.name : cleanName
            updated.tags = cleanTags
            updated.filename = filename
            updated.thumbFilename = filename
            updated.width = max(1, width)
            updated.height = max(1, height)
            updated.style = style
            updated.lastUsedAt = now
            index.stickers[idx] = updated
            sticker = updated
        } else {
            sticker = CustomSticker(
                id: id,
                name: cleanName.isEmpty ? "Sticker" : cleanName,
                tags: cleanTags,
                filename: filename,
                thumbFilename: filename,
                width: max(1, width),
                height: max(1, height),
                style: style,
                createdAt: now,
                lastUsedAt: now
            )
            index.stickers.insert(sticker, at: 0)
        }

        try persistIndex(index)
        return sticker
    }

    func markUsed(id: UUID) {
        var index = loadIndex()
        guard let idx = index.stickers.firstIndex(where: { $0.id == id }) else { return }
        index.stickers[idx].lastUsedAt = Int64(Date().timeIntervalSince1970 * 1000)
        try? persistIndex(index)
    }

    func rename(id: UUID, name: String, tags: [String]) throws -> CustomSticker {
        var index = loadIndex()
        guard let idx = index.stickers.firstIndex(where: { $0.id == id }) else {
            throw CustomStickerStoreError.stickerNotFound
        }
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanName.isEmpty {
            index.stickers[idx].name = cleanName
        }
        index.stickers[idx].tags = tags
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        try persistIndex(index)
        return index.stickers[idx]
    }

    func delete(id: UUID) {
        var index = loadIndex()
        guard let idx = index.stickers.firstIndex(where: { $0.id == id }) else { return }
        let removed = index.stickers.remove(at: idx)
        if let asset = Self.safeChildURL(parent: assetsURL, filename: removed.filename) {
            try? FileManager.default.removeItem(at: asset)
        }
        if let thumb = Self.safeChildURL(parent: thumbsURL, filename: removed.thumbFilename) {
            try? FileManager.default.removeItem(at: thumb)
        }
        try? persistIndex(index)
    }

    private func loadIndex() -> CustomStickerLibraryIndex {
        guard let data = try? Data(contentsOf: indexURL),
              var index = try? JSONDecoder().decode(CustomStickerLibraryIndex.self, from: data) else {
            return .empty
        }
        index.stickers.removeAll {
            Self.safeChildURL(parent: assetsURL, filename: $0.filename) == nil ||
            Self.safeChildURL(parent: thumbsURL, filename: $0.thumbFilename) == nil
        }
        return index
    }

    private func persistIndex(_ index: CustomStickerLibraryIndex) throws {
        try ensureDirectories()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            let data = try encoder.encode(index)
            try data.write(to: indexURL, options: .atomic)
        } catch {
            throw CustomStickerStoreError.writeFailed(error.localizedDescription)
        }
    }

    private func ensureDirectories() throws {
        let fm = FileManager.default
        try fm.createDirectory(at: rootURL, withIntermediateDirectories: true)
        try fm.createDirectory(at: assetsURL, withIntermediateDirectories: true)
        try fm.createDirectory(at: thumbsURL, withIntermediateDirectories: true)
    }
}
