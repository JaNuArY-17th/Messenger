import CoreText
import Foundation
import XCTest
@testable import MessengerNative

@MainActor
final class CustomFontTests: XCTestCase {
    func testBundledGoogleSansSupportsVietnamese() {
        GoogleSansFont.registerBundledFaces()
        XCTAssertTrue(AppFontManager.supportsVietnamese(ctFont: AppFontManager.googleSansCTFont(size: 14, weight: .regular)))
        XCTAssertTrue(AppFontManager.supportsVietnamese(ctFont: AppFontManager.googleSansCTFont(size: 14, weight: .medium)))
        XCTAssertTrue(AppFontManager.supportsVietnamese(ctFont: AppFontManager.googleSansCTFont(size: 14, weight: .semibold)))
        XCTAssertTrue(AppFontManager.supportsVietnamese(ctFont: AppFontManager.googleSansCTFont(size: 14, weight: .bold)))
        XCTAssertEqual(CTFontCopyFamilyName(AppFontManager.googleSansCTFont(size: 14, weight: .regular)) as String, "Google Sans")
    }

    func testCustomFontCascadeFallsBackToGoogleSansForMissingVietnameseGlyphs() {
        GoogleSansFont.registerBundledFaces()

        // Pick a built-in font on this macOS version that lacks 'ệ' so fallback is exercised.
        let sample: CFString = "ệ" as CFString
        let utf16 = Array("ệ".utf16)
        let primaryName = ["Papyrus", "Zapfino", "Copperplate", "Impact", "Courier"].first { name in
            let f = CTFontCreateWithName(name as CFString, 14, nil)
            var glyph: CGGlyph = 0
            return !CTFontGetGlyphsForCharacters(f, utf16, &glyph, utf16.count) || glyph == 0
        } ?? "Papyrus"

        let ctFont = AppFontManager.ctFontWithGoogleSansFallback(
            primaryPostScriptName: primaryName,
            size: 14,
            weight: .regular
        )

        let descriptor = CTFontCopyFontDescriptor(ctFont)
        let cascade = CTFontDescriptorCopyAttribute(descriptor, kCTFontCascadeListAttribute) as? [CTFontDescriptor]
        let firstFallbackName = cascade?.first.flatMap {
            CTFontDescriptorCopyAttribute($0, kCTFontNameAttribute) as? String
        }
        XCTAssertEqual(firstFallbackName, "GoogleSans-Regular")

        let resolvedFont = CTFontCreateForString(ctFont, sample, CFRange(location: 0, length: CFStringGetLength(sample)))
        let resolvedName = CTFontCopyPostScriptName(resolvedFont) as String
        XCTAssertEqual(resolvedName, "GoogleSans-Regular")
    }

    func testImportPersistSelectAndRemoveFontLifecycle() throws {
        GoogleSansFont.registerBundledFaces()

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MessengerCustomFontTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let suiteName = "CustomFontTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let storageDir = tempDir.appendingPathComponent("StoredFonts", isDirectory: true)
        let manager = AppFontManager(storageDirectory: storageDir, userDefaults: defaults, keyPrefix: "test.fonts")

        XCTAssertEqual(manager.activeFontID, AppFontManager.defaultFontID)
        XCTAssertTrue(manager.importedFonts.isEmpty)

        // Use a bundled font file copied to a temp input URL to verify file import & copying.
        let bundledURL = try XCTUnwrap(
            Bundle.module.url(forResource: "GoogleSans", withExtension: "ttf", subdirectory: "Fonts")
        )
        let inputURL = tempDir.appendingPathComponent("TestCustomFont.ttf")
        try FileManager.default.copyItem(at: bundledURL, to: inputURL)

        let imported = try manager.importFonts(from: [inputURL])
        XCTAssertEqual(imported.count, 1)
        let record = try XCTUnwrap(imported.first)
        XCTAssertEqual(manager.activeFontID, record.id)
        XCTAssertTrue(record.hasVietnameseSupport)
        XCTAssertTrue(FileManager.default.fileExists(atPath: storageDir.appendingPathComponent(record.fileNames[0]).path))

        // Verify persistence across reload.
        let reloadedManager = AppFontManager(storageDirectory: storageDir, userDefaults: defaults, keyPrefix: "test.fonts")
        XCTAssertEqual(reloadedManager.importedFonts.count, 1)
        XCTAssertEqual(reloadedManager.activeFontID, record.id)

        // Verify removal resets selection back to default Google Sans.
        reloadedManager.removeFont(id: record.id)
        XCTAssertTrue(reloadedManager.importedFonts.isEmpty)
        XCTAssertEqual(reloadedManager.activeFontID, AppFontManager.defaultFontID)
        XCTAssertFalse(FileManager.default.fileExists(atPath: storageDir.appendingPathComponent(record.fileNames[0]).path))
    }

    func testInvalidFontFileThrowsError() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MessengerInvalidFontTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let suiteName = "InvalidFontTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let badFile = tempDir.appendingPathComponent("not-a-font.ttf")
        try Data("not a valid font".utf8).write(to: badFile)

        let manager = AppFontManager(storageDirectory: tempDir.appendingPathComponent("Stored"), userDefaults: defaults)
        XCTAssertThrowsError(try manager.importFonts(from: [badFile])) { error in
            XCTAssertEqual(error as? FontImportError, .invalidFontFile("not-a-font.ttf"))
        }
    }
}
