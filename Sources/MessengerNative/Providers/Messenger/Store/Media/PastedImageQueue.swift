import Foundation

extension MediaService {
    func appendPastedImages(_ images: [PastedChatImage], key: String) -> Bool {
        let accepted = images.filter { $0.data.count <= 50 * 1024 * 1024 }
        pastedImagesByDraft[key, default: []].append(contentsOf: accepted)
        return accepted.count == images.count
    }

    func removePastedImage(_ id: UUID, key: String) {
        pastedImagesByDraft[key]?.removeAll { $0.id == id }
    }
}
