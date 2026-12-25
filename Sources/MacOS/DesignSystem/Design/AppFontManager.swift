import AppKit
import CoreText
import Foundation
import Observation
import SwiftUI

public struct CustomFontRecord: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public var displayName: String
    public var familyName: String
    public var regularPostScriptName: String
    public var mediumPostScriptName: String?
    public var boldPostScriptName: String?
    public var fileNames: [String]
    public var hasVietnameseSupport: Bool
    public var importedAt: Date

    public init(
        id: String,
        displayName: String,
        familyName: String,
        regularPostScriptName: String,
        mediumPostScriptName: String? = nil,
        boldPostScriptName: String? = nil,
        fileNames: [String],
        hasVietnameseSupport: Bool,
        importedAt: Date = Date()
    ) {
        self.id = id
        self.displayName = displayName
        self.familyName = familyName
        self.regularPostScriptName = regularPostScriptName
        self.mediumPostScriptName = mediumPostScriptName
        self.boldPostScriptName = boldPostScriptName
        self.fileNames = fileNames
        self.hasVietnameseSupport = hasVietnameseSupport
        self.importedAt = importedAt
    }

    public func postScriptName(for weight: Font.Weight) -> String {
        switch weight {
        case .medium, .semibold:
            return mediumPostScriptName ?? regularPostScriptName
        case .bold, .heavy, .black:
            return boldPostScriptName ?? mediumPostScriptName ?? regularPostScriptName
        default:
            return regularPostScriptName
        }
    }
}

public enum FontImportError: LocalizedError, Equatable {
    case invalidFontFile(String)
    case registrationFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidFontFile(let name):
            return "Cannot read font file: \(name)"
        case .registrationFailed(let name):
            return "Failed to register font: \(name)"
        }
    }
}

@MainActor
@Observable
public final class AppFontManager {
    public static let shared = AppFontManager()
    public static let defaultFontID = "default.google-sans"

    /// Representative Vietnamese characters (distinct base letters + stacked diacritics)
    /// used to detect whether a font provides full Vietnamese glyph coverage.
    static let vietnameseSampleCharacters =
        "ăâđêôơưĂÂĐÊÔƠƯ" +
        "áàảãạấầẩẫậắằẳẵặ" +
        "éèẻẽẹếềểễệ" +
        "íìỉĩị" +
        "óòỏõọốồổỗộớờởỡợ" +
        "úùủũụứừửữự" +
        "ýỳỷỹỵ" +
        "ÁÀẢÃẠẤẦẨẪẬẮẰẲẴẶ" +
        "ÉÈẺẼẸẾỀỂỄỆ" +
        "ÍÌỈĨỊ" +
        "ÓÒỎÕỌỐỒỔỖỘỚỜỞỠỢ" +
        "ÚÙỦŨỤỨỪỬỮỰ" +
        "ÝỲỶỸỴ"

    public private(set) var importedFonts: [CustomFontRecord] = []
    public var activeFontID: String {
        didSet {
            userDefaults.set(activeFontID, forKey: activeFontKey)
        }
    }

    private let storageDirectory: URL
    private let userDefaults: UserDefaults
    private let activeFontKey: String
    private let recordsKey: String
    @ObservationIgnored private var didRegisterStoredFonts = false

    public init(
        storageDirectory: URL? = nil,
        userDefaults: UserDefaults = .standard,
        keyPrefix: String = "messenger.pref.fonts"
    ) {
        let resolvedDir: URL
        if let storageDirectory {
            resolvedDir = storageDirectory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            resolvedDir = appSupport
                .appendingPathComponent("MessengerNative", isDirectory: true)
                .appendingPathComponent("Fonts", isDirectory: true)
        }

        self.storageDirectory = resolvedDir
        self.userDefaults = userDefaults
        self.activeFontKey = "\(keyPrefix).activeID"
        self.recordsKey = "\(keyPrefix).records"

        let decodedRecords: [CustomFontRecord]
        if let data = userDefaults.data(forKey: recordsKey),
           let decoded = try? JSONDecoder().decode([CustomFontRecord].self, from: data) {
            decodedRecords = decoded
        } else {
            decodedRecords = []
        }
        self.importedFonts = decodedRecords

        let savedID = userDefaults.string(forKey: activeFontKey) ?? Self.defaultFontID
        if savedID == Self.defaultFontID || decodedRecords.contains(where: { $0.id == savedID }) {
            self.activeFontID = savedID
        } else {
            self.activeFontID = Self.defaultFontID
        }
    }

    public var activeRecord: CustomFontRecord? {
        guard activeFontID != Self.defaultFontID else { return nil }
        return importedFonts.first(where: { $0.id == activeFontID })
    }

    public func registerAllStoredFonts() {
        guard !didRegisterStoredFonts else { return }
        didRegisterStoredFonts = true

        for record in importedFonts {
            for fileName in record.fileNames {
                let url = storageDirectory.appendingPathComponent(fileName)
                guard FileManager.default.fileExists(atPath: url.path) else { continue }
                CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
            }
        }
    }

    @discardableResult
    public func importFonts(from urls: [URL]) throws -> [CustomFontRecord] {
        try FileManager.default.createDirectory(at: storageDirectory, withIntermediateDirectories: true)

        var updatedRecords: [CustomFontRecord] = []

        for sourceURL in urls {
            let didAccess = sourceURL.startAccessingSecurityScopedResource()
            defer {
                if didAccess {
                    sourceURL.stopAccessingSecurityScopedResource()
                }
            }

            guard let descriptors = CTFontManagerCreateFontDescriptorsFromURL(sourceURL as CFURL) as? [CTFontDescriptor],
                  !descriptors.isEmpty else {
                throw FontImportError.invalidFontFile(sourceURL.lastPathComponent)
            }

            let storedFileName = uniqueFileName(for: sourceURL.lastPathComponent)
            let destinationURL = storageDirectory.appendingPathComponent(storedFileName)
            if FileManager.default.fileExists(atPath: destinationURL.path) {
                try FileManager.default.removeItem(at: destinationURL)
            }
            try FileManager.default.copyItem(at: sourceURL, to: destinationURL)

            var registerError: Unmanaged<CFError>?
            let registered = CTFontManagerRegisterFontsForURL(destinationURL as CFURL, .process, &registerError)
            if !registered {
                // If already registered in-process, ignore duplicate-registration error; otherwise clean up and throw.
                let errorCode = (registerError?.takeRetainedValue() as Error?)
                    .map { ($0 as NSError).code }
                if errorCode != CTFontManagerError.alreadyRegistered.rawValue {
                    try? FileManager.default.removeItem(at: destinationURL)
                    throw FontImportError.registrationFailed(sourceURL.lastPathComponent)
                }
            }

            let faces = descriptors.compactMap { descriptor -> (psName: String, family: String, weight: Double)? in
                guard let psName = CTFontDescriptorCopyAttribute(descriptor, kCTFontNameAttribute) as? String else {
                    return nil
                }
                let family = (CTFontDescriptorCopyAttribute(descriptor, kCTFontFamilyNameAttribute) as? String) ?? psName
                let traits = CTFontDescriptorCopyAttribute(descriptor, kCTFontTraitsAttribute) as? [CFString: Any]
                let weight = (traits?[kCTFontWeightTrait] as? NSNumber)?.doubleValue ?? 0.0
                return (psName, family, weight)
            }

            guard let primaryFace = faces.first else {
                try? FileManager.default.removeItem(at: destinationURL)
                throw FontImportError.invalidFontFile(sourceURL.lastPathComponent)
            }

            let family = primaryFace.family
            let recordID = Self.normalizedID(forFamily: family)

            var regularPS = primaryFace.psName
            var mediumPS: String?
            var boldPS: String?

            for face in faces {
                if face.weight >= 0.35 {
                    boldPS = boldPS ?? face.psName
                } else if face.weight >= 0.12 {
                    mediumPS = mediumPS ?? face.psName
                } else if abs(face.weight) < 0.12 {
                    regularPS = face.psName
                }
            }

            if let existingIndex = importedFonts.firstIndex(where: { $0.id == recordID }) {
                var existing = importedFonts[existingIndex]
                if !existing.fileNames.contains(storedFileName) {
                    existing.fileNames.append(storedFileName)
                }
                if primaryFace.weight >= 0.35 {
                    existing.boldPostScriptName = boldPS ?? primaryFace.psName
                } else if primaryFace.weight >= 0.12 {
                    existing.mediumPostScriptName = mediumPS ?? primaryFace.psName
                } else {
                    existing.regularPostScriptName = regularPS
                    if let mediumPS { existing.mediumPostScriptName = existing.mediumPostScriptName ?? mediumPS }
                    if let boldPS { existing.boldPostScriptName = existing.boldPostScriptName ?? boldPS }
                }
                existing.hasVietnameseSupport = Self.supportsVietnamese(postScriptName: existing.regularPostScriptName)
                importedFonts[existingIndex] = existing
                updatedRecords.append(existing)
            } else {
                let record = CustomFontRecord(
                    id: recordID,
                    displayName: family,
                    familyName: family,
                    regularPostScriptName: regularPS,
                    mediumPostScriptName: mediumPS,
                    boldPostScriptName: boldPS,
                    fileNames: [storedFileName],
                    hasVietnameseSupport: Self.supportsVietnamese(postScriptName: regularPS)
                )
                importedFonts.append(record)
                updatedRecords.append(record)
            }
        }

        persistRecords()
        if let first = updatedRecords.first {
            activeFontID = first.id
        }
        return updatedRecords
    }

    public func selectFont(id: String) {
        if id == Self.defaultFontID || importedFonts.contains(where: { $0.id == id }) {
            activeFontID = id
        }
    }

    public func removeFont(id: String) {
        guard let index = importedFonts.firstIndex(where: { $0.id == id }) else { return }
        let removed = importedFonts.remove(at: index)

        for fileName in removed.fileNames {
            let url = storageDirectory.appendingPathComponent(fileName)
            if FileManager.default.fileExists(atPath: url.path) {
                CTFontManagerUnregisterFontsForURL(url as CFURL, .process, nil)
                try? FileManager.default.removeItem(at: url)
            }
        }

        persistRecords()
        if activeFontID == id {
            activeFontID = Self.defaultFontID
        }
    }

    // MARK: - Font Resolution & Google Sans Fallback Cascade

    public func resolveCTFont(size: CGFloat, weight: Font.Weight = .regular) -> CTFont {
        guard let record = activeRecord else {
            return Self.googleSansCTFont(size: size, weight: weight)
        }
        return Self.ctFontWithGoogleSansFallback(
            primaryPostScriptName: record.postScriptName(for: weight),
            size: size,
            weight: weight
        )
    }

    public func previewCTFont(for record: CustomFontRecord, size: CGFloat, weight: Font.Weight = .regular) -> CTFont {
        Self.ctFontWithGoogleSansFallback(
            primaryPostScriptName: record.postScriptName(for: weight),
            size: size,
            weight: weight
        )
    }

    public static func ctFontWithGoogleSansFallback(
        primaryPostScriptName: String,
        size: CGFloat,
        weight: Font.Weight = .regular
    ) -> CTFont {
        let fallbackDescriptor = googleSansDescriptor(size: size, weight: weight)
        let cascadeAttributes: [CFString: Any] = [
            kCTFontCascadeListAttribute: [fallbackDescriptor]
        ]

        let primaryDescriptor = CTFontDescriptorCreateWithNameAndSize(primaryPostScriptName as CFString, size)
        let descriptorWithCascade = CTFontDescriptorCreateCopyWithAttributes(
            primaryDescriptor,
            cascadeAttributes as CFDictionary
        )
        return CTFontCreateWithFontDescriptor(descriptorWithCascade, size, nil)
    }

    /// Official Google Fonts variable PostScript name (`GoogleSans[GRAD,opsz,wght].ttf`).
    public static let googleSansPostScriptName = "GoogleSans-Regular"

    /// Default optical size axis override matching Google Fonts (`METADATA.pb`: opsz = 18).
    private static let googleSansOpticalSize: Double = 18.0
    private static let wghtAxisTag: NSNumber = NSNumber(value: 0x77676874) // 'wght'
    private static let opszAxisTag: NSNumber = NSNumber(value: 0x6F70737A) // 'opsz'

    public static func googleSansNumericWeight(for weight: Font.Weight) -> Double {
        switch weight {
        case .medium:
            return 500.0
        case .semibold:
            return 600.0
        case .bold, .heavy, .black:
            return 700.0
        default:
            return 400.0
        }
    }

    public static func googleSansDescriptor(size: CGFloat, weight: Font.Weight = .regular) -> CTFontDescriptor {
        let variation: [NSNumber: NSNumber] = [
            wghtAxisTag: NSNumber(value: googleSansNumericWeight(for: weight)),
            opszAxisTag: NSNumber(value: googleSansOpticalSize)
        ]
        let attributes: [CFString: Any] = [
            kCTFontNameAttribute: googleSansPostScriptName,
            kCTFontSizeAttribute: size,
            kCTFontVariationAttribute: variation
        ]
        return CTFontDescriptorCreateWithAttributes(attributes as CFDictionary)
    }

    public static func googleSansCTFont(size: CGFloat, weight: Font.Weight = .regular) -> CTFont {
        CTFontCreateWithFontDescriptor(googleSansDescriptor(size: size, weight: weight), size, nil)
    }

    public static func googleSansFaceName(for weight: Font.Weight) -> String {
        _ = weight
        return googleSansPostScriptName
    }

    public static func supportsVietnamese(ctFont: CTFont) -> Bool {
        let utf16 = Array(vietnameseSampleCharacters.utf16)
        var glyphs = [CGGlyph](repeating: 0, count: utf16.count)
        let allMapped = CTFontGetGlyphsForCharacters(ctFont, utf16, &glyphs, utf16.count)
        return allMapped && glyphs.allSatisfy { $0 != 0 }
    }

    public static func supportsVietnamese(postScriptName: String) -> Bool {
        let ctFont = CTFontCreateWithName(postScriptName as CFString, 14, nil)
        return supportsVietnamese(ctFont: ctFont)
    }

    // MARK: - Helpers

    private func persistRecords() {
        if let data = try? JSONEncoder().encode(importedFonts) {
            userDefaults.set(data, forKey: recordsKey)
        }
    }

    private func uniqueFileName(for originalName: String) -> String {
        let sanitized = originalName.replacingOccurrences(of: "/", with: "_")
        let candidate = storageDirectory.appendingPathComponent(sanitized)
        if !FileManager.default.fileExists(atPath: candidate.path) {
            return sanitized
        }
        return "\(UUID().uuidString.prefix(8))-\(sanitized)"
    }

    private static func normalizedID(forFamily family: String) -> String {
        let trimmed = family.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return trimmed.isEmpty ? UUID().uuidString : "custom.\(trimmed)"
    }
}
