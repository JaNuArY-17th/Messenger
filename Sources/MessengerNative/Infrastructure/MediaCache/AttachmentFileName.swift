import Foundation
import ImageIO
import UniformTypeIdentifiers

enum AttachmentFileName {
    static func make(mimeType: String?, originalName: String?, data: Data? = nil, id: UUID = UUID()) -> String {
        let normalizedMIME = mimeType?
            .split(separator: ";", maxSplits: 1)
            .first?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let mimeExtension = normalizedMIME
            .flatMap { $0 == "application/octet-stream" ? nil : $0 }
            .flatMap { UTType(mimeType: $0)?.preferredFilenameExtension }
            .flatMap(validExtension)
        let imageExtension = data.flatMap { data -> String? in
            guard mimeExtension == nil,
                  let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let type = CGImageSourceGetType(source),
                  let ext = UTType(type as String)?.preferredFilenameExtension else { return nil }
            return validExtension(ext)
        }
        let originalExtension = originalName
            .flatMap { validExtension(URL(fileURLWithPath: $0).pathExtension) }
        guard let fileExtension = mimeExtension ?? imageExtension ?? originalExtension else {
            return id.uuidString
        }
        return "\(id.uuidString).\(fileExtension)"
    }

    private static func validExtension(_ value: String) -> String? {
        let bytes = value.utf8
        guard !bytes.isEmpty, bytes.count <= 16,
              bytes.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) })
        else { return nil }
        return value.lowercased()
    }
}
