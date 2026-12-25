import AppKit
import UniformTypeIdentifiers

enum ComposerImageClipboard {
    static func image(from url: URL) -> PastedChatImage? {
        guard let type = UTType(filenameExtension: url.pathExtension), type.conforms(to: .image) else { return nil }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url), !data.isEmpty else { return nil }
        return makeImage(data: data, type: type)
    }

    static func images(from pasteboard: NSPasteboard) -> [PastedChatImage] {
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self],
                                             options: [.urlReadingFileURLsOnly: true]) as? [URL] {
            let images = urls.compactMap { image(from: $0) }
            if !images.isEmpty { return images }
        }
        let items = pasteboard.pasteboardItems ?? []
        let images = items.compactMap { item -> PastedChatImage? in
            for (type, mime, ext) in [(NSPasteboard.PasteboardType.png, "image/png", "png"),
                                      (NSPasteboard.PasteboardType("public.jpeg"), "image/jpeg", "jpg")] {
                if let data = item.data(forType: type), !data.isEmpty {
                    return PastedChatImage(data: data, mimeType: mime, filename: "pasted-\(UUID().uuidString).\(ext)")
                }
            }
            if let data = item.data(forType: .tiff) {
                return makeImage(data: data, type: .tiff)
            }
            return nil
        }
        if !images.isEmpty { return images }

        // Some apps advertise image data on the pasteboard itself, or use
        // representations such as HEIC, WebP and bitmap instead of PNG/TIFF.
        for type in pasteboard.types ?? [] {
            guard let uniformType = UTType(type.rawValue),
                  uniformType.conforms(to: .image),
                  let data = pasteboard.data(forType: type), !data.isEmpty else { continue }
            if let image = makeImage(data: data, type: uniformType) { return [image] }
        }
        if pasteboard.canReadObject(forClasses: [NSImage.self], options: nil),
           let image = NSImage(pasteboard: pasteboard),
           let tiff = image.tiffRepresentation,
           let converted = makeImage(data: tiff, type: .tiff) {
            return [converted]
        }
        return []
    }

    private static func makeImage(data: Data, type: UTType) -> PastedChatImage? {
        if type == .png || type == .jpeg {
            let ext = type == .png ? "png" : "jpg"
            return PastedChatImage(data: data, mimeType: type == .png ? "image/png" : "image/jpeg",
                                   filename: "pasted-\(UUID().uuidString).\(ext)")
        }
        guard let png = NSBitmapImageRep(data: data)?.representation(using: .png, properties: [:]) else { return nil }
        return PastedChatImage(data: png, mimeType: "image/png", filename: "pasted-\(UUID().uuidString).png")
    }
}

extension Notification.Name {
    static let composerInsertEmoji = Notification.Name("MessengerNative.ComposerInsertEmoji")
}
