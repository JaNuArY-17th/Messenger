import Foundation

struct CustomStickerStyle: Codable, Equatable, Sendable {
    var cutout: Bool
    var outlineWidth: Int
    var outlineColor: String
    var shadow: Bool

    static let `default` = CustomStickerStyle(
        cutout: true,
        outlineWidth: 10,
        outlineColor: "#FFFFFF",
        shadow: true
    )

    static let raw = CustomStickerStyle(
        cutout: false,
        outlineWidth: 0,
        outlineColor: "#FFFFFF",
        shadow: false
    )
}

struct CustomSticker: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    var name: String
    var tags: [String]
    var filename: String
    var thumbFilename: String
    var width: Int
    var height: Int
    var style: CustomStickerStyle
    var createdAt: Int64
    var lastUsedAt: Int64

    var aspectRatio: Double {
        guard width > 0, height > 0 else { return 1.0 }
        return Double(width) / Double(height)
    }
}

struct CustomStickerLibraryIndex: Codable, Equatable, Sendable {
    var schemaVersion: Int
    var stickers: [CustomSticker]

    static let currentSchemaVersion = 1

    static let empty = CustomStickerLibraryIndex(
        schemaVersion: currentSchemaVersion,
        stickers: []
    )
}
