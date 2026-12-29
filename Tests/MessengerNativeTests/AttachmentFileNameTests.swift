import Foundation
import UniformTypeIdentifiers
import XCTest
@testable import MessengerNative

final class AttachmentFileNameTests: XCTestCase {
    private let id = UUID(uuidString: "90BA433D-2D41-4102-A807-01D91D31BA44")!

    func testLongCaptionAndSeparatorsNeverEnterFileName() throws {
        let caption = "Grandpa Cow explains placebo buttons/ the crosswalk button, "
            + String(repeating: "Which fake button do you smash the hardest? 👇 ", count: 20)
        let name = AttachmentFileName.make(mimeType: "image/jpeg", originalName: caption, id: id)
        let ext = try XCTUnwrap(UTType.jpeg.preferredFilenameExtension)
        XCTAssertEqual(name, "\(id.uuidString).\(ext)")
        XCTAssertLessThan(name.utf8.count, 255)

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent(name)
        let data = Data([1, 2, 3])
        try data.write(to: url, options: .atomic)
        XCTAssertEqual(try Data(contentsOf: url), data)
    }

    func testMIMEIsNormalizedAndTakesPriorityOverOriginalExtension() throws {
        let ext = try XCTUnwrap(UTType.png.preferredFilenameExtension)
        XCTAssertEqual(
            AttachmentFileName.make(mimeType: " IMAGE/PNG; charset=binary ", originalName: "photo.exe", id: id),
            "\(id.uuidString).\(ext)"
        )
    }

    func testMissingMIMEUsesOnlyValidOriginalExtension() {
        XCTAssertEqual(AttachmentFileName.make(mimeType: nil, originalName: "文書.PDF", id: id), "\(id.uuidString).pdf")
        for original in [nil, "", "no extension", "parent.withdot/file", "file.bad\\nname", "file.abcdefghijklmnopq", "file.💥"] as [String?] {
            XCTAssertEqual(AttachmentFileName.make(mimeType: nil, originalName: original, id: id), id.uuidString)
        }
    }

    func testGeneratedNamesAreUnique() {
        let first = AttachmentFileName.make(mimeType: "image/png", originalName: nil)
        let second = AttachmentFileName.make(mimeType: "image/png", originalName: nil)
        XCTAssertNotEqual(first, second)
    }

    func testImageDataSuppliesExtensionWhenMIMEIsMissingOrGeneric() throws {
        let png = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aX1cAAAAASUVORK5CYII="))
        let ext = try XCTUnwrap(UTType.png.preferredFilenameExtension)
        for mime in [nil, "application/octet-stream"] as [String?] {
            XCTAssertEqual(
                AttachmentFileName.make(mimeType: mime, originalName: "A long caption/with a misleading.pdf", data: png, id: id),
                "\(id.uuidString).\(ext)"
            )
        }
    }
}
