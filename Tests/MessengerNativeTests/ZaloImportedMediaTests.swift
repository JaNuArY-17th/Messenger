import CryptoKit
import Foundation
import Testing
@testable import MessengerNative

@Suite(.serialized) struct ZaloImportedMediaTests {
    @Test @MainActor func clearingOneAccountKeepsOtherAccountMedia() throws {
        let loader = ZaloMediaLoader.shared
        let first = BackendAPIClient(socketPath: "/tmp/zalo-media-first.sock", accountID: "a")
        let second = BackendAPIClient(socketPath: "/tmp/zalo-media-second.sock", accountID: "b")
        let firstURL = try #require(URL(string: "https://media.zadn.vn/\(UUID().uuidString)"))
        let secondURL = try #require(URL(string: "https://media.zadn.vn/\(UUID().uuidString)"))
        let sharedURL = try #require(URL(string: "https://media.zadn.vn/\(UUID().uuidString)"))
        loader.register(firstURL.absoluteString, client: first)
        loader.register(secondURL.absoluteString, client: second)
        loader.register(sharedURL.absoluteString, client: first)
        loader.register(sharedURL.absoluteString, client: second)
        loader.clear(client: first)
        #expect(!loader.contains(firstURL))
        #expect(loader.contains(secondURL))
        #expect(loader.contains(sharedURL))
        loader.clear(client: second)
    }
    @Test @MainActor func importedPhotoLoadsThroughNativeCache() async throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            .resolvingSymlinksInPath()
        let account = "photo-test"
        let digest = SHA256.hash(data: Data(account.utf8)).map { String(format: "%02x", $0) }.joined()
        let root = base.appendingPathComponent("ImportedMedia").appendingPathComponent(digest)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }
        let file = root.appendingPathComponent(String(repeating: "d", count: 64) + ".png")
        let png = try #require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+/a1EAAAAASUVORK5CYII="))
        try png.write(to: file)
        let client = BackendAPIClient(socketPath: "/tmp/short.sock", accountID: account, dataDirectory: base)
        ZaloMediaLoader.shared.registerImportedFile(file.absoluteString, client: client)
        let image = await NativeMediaCache.shared.loadImage(from: file.absoluteString, maxPixelSize: 32)
        #expect(image != nil)
        ZaloMediaLoader.shared.clear()
    }
    @Test @MainActor func registersOnlyAccountOwnedImportedFiles() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            .resolvingSymlinksInPath()
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }
        let account = "test-account"
        let digest = SHA256.hash(data: Data(account.utf8)).map { String(format: "%02x", $0) }.joined()
        let root = base.appendingPathComponent("ImportedMedia").appendingPathComponent(digest)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appendingPathComponent(String(repeating: "a", count: 64) + ".jpg")
        try Data([1, 2, 3]).write(to: file)
        let client = BackendAPIClient(socketPath: "/tmp/short-import-test.sock", accountID: account, dataDirectory: base)
        let wrong = BackendAPIClient(socketPath: client.socketPath, accountID: "other")
        let loader = ZaloMediaLoader.shared
        loader.registerImportedFile(file.absoluteString, client: wrong)
        #expect(!loader.isImportedFile(file))
        loader.registerImportedFile(file.absoluteString, client: client)
        #expect(loader.isImportedFile(file))
        #expect(try loader.importedImageData(file) == Data([1, 2, 3]))
        let outside = base.appendingPathComponent(String(repeating: "b", count: 64) + ".jpg")
        try Data([4]).write(to: outside)
        let link = root.appendingPathComponent(String(repeating: "c", count: 64) + ".jpg")
        try fm.createSymbolicLink(at: link, withDestinationURL: outside)
        loader.registerImportedFile(link.absoluteString, client: client)
        #expect(!loader.isImportedFile(link))
        loader.clear()
        #expect(!loader.isImportedFile(file))
    }
}
