import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// SplitMix64: a small, seedable generator whose sequence is fixed by its
/// arithmetic. Ranges and coin flips below are drawn from `next()` with
/// explicit arithmetic too, because the standard library does not promise
/// which algorithm `Int.random(in:using:)` uses. A seed therefore picks the
/// same shapes and colours everywhere; the encoded bytes are only promised
/// to repeat on one Mac and toolchain (see `SampleImageRenderer`).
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

    /// A value in `range`, by plain modulo (the bias is far below anything a
    /// 480-pixel picture can show).
    mutating func nextInt(in range: Range<Int>) -> Int {
        range.lowerBound + Int(next() % UInt64(range.count))
    }

    mutating func nextBool() -> Bool {
        next() >> 63 == 1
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
///
/// The shapes and colours are fixed by the seed. The files are byte-identical
/// from run to run on one Mac and toolchain; another macOS version may encode
/// the same pixels differently (ImageIO's encoder is not versioned), so
/// compare files only on the machine that wrote them.
enum SampleImageRenderer {
    /// A named font, not the system UI font, whose glyphs change with macOS.
    static let captionFontName = "Helvetica"

    static func captionFont() -> CTFont {
        CTFontCreateWithName(captionFontName as CFString, 17, nil)
    }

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
            let value = rng.nextInt(in: low..<high) + picture.brightness
            return CGFloat(min(255, max(0, value))) / 255
        }

        context.setFillColor(red: channel(40, 220), green: channel(40, 220), blue: channel(40, 220), alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))

        let shapeCount = rng.nextInt(in: 6..<11)
        for _ in 0..<shapeCount {
            let x = CGFloat(rng.nextInt(in: 0..<width) + picture.jitter)
            let y = CGFloat(rng.nextInt(in: 0..<height))
            let w = CGFloat(rng.nextInt(in: 30..<(width / 2)))
            let h = CGFloat(rng.nextInt(in: 30..<(height / 2)))
            context.setFillColor(red: channel(0, 256), green: channel(0, 256), blue: channel(0, 256), alpha: 1)
            let rect = CGRect(x: x, y: y, width: w, height: h)
            if rng.nextBool() {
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
        let font = captionFont()
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 1),
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
        context.textPosition = CGPoint(x: 12, y: 11)
        CTLineDraw(line, context)
    }

    /// The EXIF and TIFF properties for `picture`. The marker is requested
    /// for every picture, but ImageIO writes no EXIF/TIFF block into a JPEG
    /// that has no capture date or camera, so such a picture (`market.jpg`)
    /// ends up without it. `damage` only needs the marker on the files it may
    /// pick, and the ones with a date or camera carry it; adding a date to
    /// `market.jpg` would defeat what that file is for.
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
