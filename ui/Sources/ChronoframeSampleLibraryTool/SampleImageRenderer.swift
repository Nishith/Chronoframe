import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// SplitMix64: a small, stable, seedable generator, so a seed draws the same
/// picture on every Mac and every run.
struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

enum SampleImageError: Error, CustomStringConvertible {
    case drawFailed
    case encodeFailed(String)

    var description: String {
        switch self {
        case .drawFailed: return "Could not draw a sample picture."
        case let .encodeFailed(path): return "Could not write \(path)."
        }
    }
}

/// Draws a sample picture (coloured shapes and a caption) and writes it as a
/// JPEG or a TIFF-bodied DNG with the EXIF and TIFF tags the spec names.
enum SampleImageRenderer {
    static let width = 480
    static let height = 360

    static func render(_ picture: SamplePicture) throws -> CGImage {
        var rng = SeededGenerator(seed: picture.seed)
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else {
            throw SampleImageError.drawFailed
        }

        func channel(_ low: Int, _ high: Int) -> CGFloat {
            let value = Int.random(in: low..<high, using: &rng) + picture.brightness
            return CGFloat(min(255, max(0, value))) / 255
        }

        context.setFillColor(red: channel(40, 220), green: channel(40, 220), blue: channel(40, 220), alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))

        let shapeCount = Int.random(in: 6..<11, using: &rng)
        for _ in 0..<shapeCount {
            let x = CGFloat(Int.random(in: 0..<width, using: &rng) + picture.jitter)
            let y = CGFloat(Int.random(in: 0..<height, using: &rng))
            let w = CGFloat(Int.random(in: 30..<(width / 2), using: &rng))
            let h = CGFloat(Int.random(in: 30..<(height / 2), using: &rng))
            context.setFillColor(red: channel(0, 256), green: channel(0, 256), blue: channel(0, 256), alpha: 1)
            let rect = CGRect(x: x, y: y, width: w, height: h)
            if Bool.random(using: &rng) {
                context.fillEllipse(in: rect)
            } else {
                context.fill(rect)
            }
        }

        drawCaption("Sample · \(picture.caption)", in: context)

        guard let image = context.makeImage() else {
            throw SampleImageError.drawFailed
        }
        return image
    }

    private static func drawCaption(_ text: String, in context: CGContext) {
        context.setFillColor(red: 0, green: 0, blue: 0, alpha: 0.55)
        context.fill(CGRect(x: 0, y: 0, width: width, height: 34))
        let font = CTFontCreateUIFontForLanguage(.system, 17, nil)
            ?? CTFontCreateWithName("Helvetica" as CFString, 17, nil)
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 1),
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
        context.textPosition = CGPoint(x: 12, y: 11)
        CTLineDraw(line, context)
    }

    /// The EXIF and TIFF properties for `picture`. The marker is always
    /// written; dates, make and model only when the spec gives them.
    static func properties(for picture: SamplePicture) -> [CFString: Any] {
        var tiff: [CFString: Any] = [kCGImagePropertyTIFFImageDescription: SampleLibrarySpec.marker]
        var exif: [CFString: Any] = [:]
        if let make = picture.make { tiff[kCGImagePropertyTIFFMake] = make }
        if let model = picture.model { tiff[kCGImagePropertyTIFFModel] = model }
        if let captured = picture.captured {
            tiff[kCGImagePropertyTIFFDateTime] = captured.exifString
            exif[kCGImagePropertyExifDateTimeOriginal] = captured.exifString
            exif[kCGImagePropertyExifDateTimeDigitized] = captured.exifString
            if let offset = captured.exifOffsetString {
                exif[kCGImagePropertyExifOffsetTimeOriginal] = offset
                exif[kCGImagePropertyExifOffsetTimeDigitized] = offset
            }
        }
        var properties: [CFString: Any] = [kCGImagePropertyTIFFDictionary: tiff]
        if !exif.isEmpty { properties[kCGImagePropertyExifDictionary] = exif }
        if picture.format == .jpeg { properties[kCGImageDestinationLossyCompressionQuality] = 0.85 }
        return properties
    }

    static func write(_ picture: SamplePicture, to url: URL) throws {
        let image = try render(picture)
        let type = picture.format == .jpeg ? UTType.jpeg : UTType.tiff
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else {
            throw SampleImageError.encodeFailed(url.path)
        }
        CGImageDestinationAddImage(destination, image, properties(for: picture) as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw SampleImageError.encodeFailed(url.path)
        }
    }
}
