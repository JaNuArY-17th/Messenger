import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision

struct RenderedSticker: Sendable {
    let pngData: Data
    let width: Int
    let height: Int
    let didCutout: Bool
}

/// On-device iOS-style subject cutout & die-cut sticker renderer using Apple Vision
/// (`VNGenerateForegroundInstanceMaskRequest`, macOS 14+) and CoreImage.
enum SubjectCutoutService {
    static let maxDimension = 512
    private static let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    static func renderSticker(from image: NSImage, style: CustomStickerStyle) async throws -> RenderedSticker {
        guard let cgImage = cgImage(from: image) else {
            throw CustomStickerStoreError.invalidImage
        }
        return try await Task.detached(priority: .userInitiated) {
            let (baseImage, didCutout): (CIImage, Bool)
            if style.cutout, let lifted = liftSubject(from: cgImage) {
                baseImage = lifted
                didCutout = true
            } else {
                baseImage = CIImage(cgImage: cgImage)
                didCutout = false
            }

            let styled = applyStickerStyle(to: baseImage, style: style)
            let normalized = fitIntoSquareCanvas(styled, maxDimension: maxDimension, padding: style.shadow ? 12 : 4)
            guard let outCG = ciContext.createCGImage(normalized, from: normalized.extent),
                  let pngData = encodePNG(outCG) else {
                throw CustomStickerStoreError.invalidImage
            }
            return RenderedSticker(
                pngData: pngData,
                width: outCG.width,
                height: outCG.height,
                didCutout: didCutout
            )
        }.value
    }

    static func liftSubject(from cgImage: CGImage) -> CIImage? {
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        let request = VNGenerateForegroundInstanceMaskRequest()
        do {
            try handler.perform([request])
            guard let result = request.results?.first,
                  !result.allInstances.isEmpty else {
                return nil
            }
            let maskedBuffer = try result.generateMaskedImage(
                ofInstances: result.allInstances,
                from: handler,
                croppedToInstancesExtent: true
            )
            return CIImage(cvPixelBuffer: maskedBuffer)
        } catch {
            return nil
        }
    }

    static func applyStickerStyle(to input: CIImage, style: CustomStickerStyle) -> CIImage {
        let outlineRadius = CGFloat(max(0, min(24, style.outlineWidth)))
        let shadowPadding: CGFloat = style.shadow ? 18 : 0
        let totalPad = outlineRadius + shadowPadding + 4

        var current = input

        if outlineRadius > 0 {
            let expandedExtent = input.extent.insetBy(dx: -totalPad, dy: -totalPad)
            // Extract alpha mask and dilate it for a smooth die-cut border.
            let alphaFilter = CIFilter.colorMatrix()
            alphaFilter.inputImage = input
            alphaFilter.rVector = CIVector(x: 0, y: 0, z: 0, w: 0)
            alphaFilter.gVector = CIVector(x: 0, y: 0, z: 0, w: 0)
            alphaFilter.bVector = CIVector(x: 0, y: 0, z: 0, w: 0)
            alphaFilter.aVector = CIVector(x: 0, y: 0, z: 0, w: 1)

            if let alphaImage = alphaFilter.outputImage {
                let morph = CIFilter.morphologyMaximum()
                morph.inputImage = alphaImage
                morph.radius = Float(outlineRadius)

                let borderColor = parseHexColor(style.outlineColor) ?? CIColor(red: 1, green: 1, blue: 1, alpha: 1)
                let solid = CIImage(color: borderColor).cropped(to: expandedExtent)
                if let dilated = morph.outputImage?.cropped(to: expandedExtent) {
                    let maskFilter = CIFilter.blendWithAlphaMask()
                    maskFilter.inputImage = solid
                    maskFilter.backgroundImage = CIImage(color: .clear).cropped(to: expandedExtent)
                    maskFilter.maskImage = dilated
                    if let borderLayer = maskFilter.outputImage {
                        let composite = CIFilter.sourceOverCompositing()
                        composite.inputImage = input
                        composite.backgroundImage = borderLayer
                        if let out = composite.outputImage {
                            current = out.cropped(to: expandedExtent)
                        }
                    }
                }
            }
        }

        if style.shadow {
            let shadowExtent = current.extent.insetBy(dx: -shadowPadding, dy: -shadowPadding)
            let darkMatrix = CIFilter.colorMatrix()
            darkMatrix.inputImage = current
            darkMatrix.rVector = CIVector(x: 0, y: 0, z: 0, w: 0)
            darkMatrix.gVector = CIVector(x: 0, y: 0, z: 0, w: 0)
            darkMatrix.bVector = CIVector(x: 0, y: 0, z: 0, w: 0)
            darkMatrix.aVector = CIVector(x: 0, y: 0, z: 0, w: 0.28)

            if let shadowBase = darkMatrix.outputImage {
                let blur = CIFilter.gaussianBlur()
                blur.inputImage = shadowBase.clampedToExtent()
                blur.radius = 8
                if let blurred = blur.outputImage?
                    .cropped(to: shadowExtent)
                    .transformed(by: CGAffineTransform(translationX: 0, y: -6)) {
                    let composite = CIFilter.sourceOverCompositing()
                    composite.inputImage = current
                    composite.backgroundImage = blurred
                    if let out = composite.outputImage {
                        current = out.cropped(to: out.extent.union(shadowExtent))
                    }
                }
            }
        }

        return current
    }

    private static func fitIntoSquareCanvas(_ image: CIImage, maxDimension: Int, padding: CGFloat) -> CIImage {
        let extent = image.extent
        guard extent.width > 0, extent.height > 0 else { return image }
        let usable = max(1, CGFloat(maxDimension) - padding * 2)
        let scale = min(usable / extent.width, usable / extent.height)
        let scaledW = extent.width * scale
        let scaledH = extent.height * scale
        let outW = min(CGFloat(maxDimension), ceil(scaledW + padding * 2))
        let outH = min(CGFloat(maxDimension), ceil(scaledH + padding * 2))

        let tx = -extent.origin.x * scale + (outW - scaledW) / 2
        let ty = -extent.origin.y * scale + (outH - scaledH) / 2
        let transform = CGAffineTransform(scaleX: scale, y: scale).concatenating(CGAffineTransform(translationX: tx, y: ty))
        return image.transformed(by: transform).cropped(to: CGRect(x: 0, y: 0, width: outW, height: outH))
    }

    private static func encodePNG(_ cgImage: CGImage) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(dest, cgImage, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    private static func cgImage(from image: NSImage) -> CGImage? {
        var rect = CGRect(origin: .zero, size: image.size)
        if let cg = image.cgImage(forProposedRect: &rect, context: nil, hints: nil) {
            return cg
        }
        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff) else {
            return nil
        }
        return rep.cgImage
    }

    private static func parseHexColor(_ hex: String) -> CIColor? {
        let cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "#", with: "")
        guard cleaned.count == 6, let value = UInt64(cleaned, radix: 16) else { return nil }
        let r = CGFloat((value >> 16) & 0xff) / 255.0
        let g = CGFloat((value >> 8) & 0xff) / 255.0
        let b = CGFloat(value & 0xff) / 255.0
        return CIColor(red: r, green: g, blue: b, alpha: 1.0)
    }
}
