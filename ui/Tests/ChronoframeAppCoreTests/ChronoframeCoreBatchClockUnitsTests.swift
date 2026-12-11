import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import ChronoframeCore

/// WP-03 of the batch-clock plan: which files travel with which.
final class ChronoframeCoreBatchClockUnitsTests: XCTestCase {
    private var temporaryDirectoryURL: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        temporaryDirectoryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("ChronoframeCoreBatchClockUnitsTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporaryDirectoryURL, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let temporaryDirectoryURL {
            try? FileManager.default.removeItem(at: temporaryDirectoryURL)
        }
        temporaryDirectoryURL = nil
        try super.tearDownWithError()
    }

    func testRawJpegPartnersFoundByBaseNameInOneFolder() async {
        let paths = [
            "/src/a/IMG_1.CR2",
            "/src/a/IMG_1.JPG",
            "/src/a/IMG_2.JPG",
            "/src/b/IMG_3.JPG",
            "/src/b/IMG_3.NEF",
            "/src/b/IMG_3.xmp",
        ]

        let partners = await BatchClockUnits.partners(for: paths, includeLivePhotos: false)

        XCTAssertEqual(partners["/src/a/IMG_1.CR2"], ["/src/a/IMG_1.JPG"])
        XCTAssertEqual(partners["/src/a/IMG_1.JPG"], ["/src/a/IMG_1.CR2"])
        XCTAssertEqual(partners["/src/b/IMG_3.JPG"], ["/src/b/IMG_3.NEF"])
        XCTAssertEqual(partners["/src/b/IMG_3.NEF"], ["/src/b/IMG_3.JPG"])
        XCTAssertNil(partners["/src/a/IMG_2.JPG"])
        XCTAssertNil(partners["/src/b/IMG_3.xmp"])
        XCTAssertEqual(partners.count, 4)

        // Live Photo detection on (the default) does not disturb RAW pairs.
        let withLive = await BatchClockUnits.partners(for: paths, movieMetadataLoader: FixedMovieLoader(identifiers: [:]))
        XCTAssertEqual(withLive, partners)
    }

    func testLivePhotoPartnersFoundByContentIdentifier() async throws {
        let folder = temporaryDirectoryURL.appendingPathComponent("live", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let paired = folder.appendingPathComponent("IMG_1.HEIC")
        let pairedMovie = folder.appendingPathComponent("IMG_1.MOV")
        let lonelyStill = folder.appendingPathComponent("IMG_2.HEIC")
        let strangerMovie = folder.appendingPathComponent("IMG_3.MOV")
        try writeOnePixelHEIC(at: paired, contentIdentifier: "11111111-2222-3333-4444-555555555555")
        try writeOnePixelHEIC(at: lonelyStill, contentIdentifier: "66666666-7777-8888-9999-000000000000")
        try Data("movie-1".utf8).write(to: pairedMovie)
        try Data("movie-3".utf8).write(to: strangerMovie)

        // ImageIO may pad the identifier it wrote; use exactly what the reader returns.
        let stillIdentifier = try XCTUnwrap(DeduplicatePairDetector.livePhotoIdentifier(forImageAt: paired))
        let loader = FixedMovieLoader(identifiers: [
            pairedMovie.path: stillIdentifier,
            strangerMovie.path: "ffffffff-ffff-ffff-ffff-ffffffffffff",
        ])

        let paths = [paired, pairedMovie, lonelyStill, strangerMovie].map(\.path)
        let partners = await BatchClockUnits.partners(for: paths, includeLivePhotos: true, movieMetadataLoader: loader)

        XCTAssertEqual(partners[paired.path], [pairedMovie.path])
        XCTAssertEqual(partners[pairedMovie.path], [paired.path])
        XCTAssertNil(partners[lonelyStill.path])
        XCTAssertNil(partners[strangerMovie.path])
        XCTAssertEqual(partners.count, 2)

        // With Live Photos switched off nothing is read and nothing pairs.
        let off = await BatchClockUnits.partners(for: paths, includeLivePhotos: false, movieMetadataLoader: loader)
        XCTAssertTrue(off.isEmpty)
    }

    func testPartnersNeverCrossFolders() async throws {
        // RAW and JPEG with the same base name in two different folders are not a pair.
        let rawJpeg = await BatchClockUnits.partners(
            for: ["/src/a/IMG_1.CR2", "/src/b/IMG_1.JPG"],
            includeLivePhotos: false
        )
        XCTAssertTrue(rawJpeg.isEmpty)

        // A Live Photo still and a movie with the same identifier in two folders are not a pair either.
        let folderA = temporaryDirectoryURL.appendingPathComponent("a", isDirectory: true)
        let folderB = temporaryDirectoryURL.appendingPathComponent("b", isDirectory: true)
        try FileManager.default.createDirectory(at: folderA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folderB, withIntermediateDirectories: true)
        let still = folderA.appendingPathComponent("IMG_1.HEIC")
        let movie = folderB.appendingPathComponent("IMG_1.MOV")
        try writeOnePixelHEIC(at: still, contentIdentifier: "11111111-2222-3333-4444-555555555555")
        try Data("movie".utf8).write(to: movie)
        let identifier = try XCTUnwrap(DeduplicatePairDetector.livePhotoIdentifier(forImageAt: still))

        let live = await BatchClockUnits.partners(
            for: [still.path, movie.path],
            movieMetadataLoader: FixedMovieLoader(identifiers: [movie.path: identifier])
        )
        XCTAssertTrue(live.isEmpty)
    }

    func testNoPartnersForUnpairedFiles() async {
        let none = await BatchClockUnits.partners(for: [], movieMetadataLoader: FixedMovieLoader(identifiers: [:]))
        XCTAssertTrue(none.isEmpty)

        let unpaired = await BatchClockUnits.partners(
            for: ["/src/a/IMG_1.JPG", "/src/a/IMG_2.CR2", "/src/a/IMG_3.HEIC", "/src/a/clip.MOV", "/src/a/IMG_4.PNG"],
            movieMetadataLoader: FixedMovieLoader(identifiers: [:])
        )
        XCTAssertTrue(unpaired.isEmpty)
    }

    // MARK: - Fixtures

    private func writeOnePixelHEIC(at url: URL, contentIdentifier: String) throws {
        let bytes = [UInt8](repeating: 0xFF, count: 4)
        let provider = try XCTUnwrap(CGDataProvider(data: Data(bytes) as CFData))
        let image = try XCTUnwrap(CGImage(
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        ))
        guard let destination = CGImageDestinationCreateWithURL(
            url as CFURL,
            UTType.heic.identifier as CFString,
            1,
            nil
        ) else {
            throw XCTSkip("HEIC encoding is not available on this machine")
        }
        let properties: [CFString: Any] = [kCGImagePropertyMakerAppleDictionary: ["17": contentIdentifier]]
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw XCTSkip("HEIC encoding failed on this machine")
        }
    }
}

/// Answers a fixed content identifier per movie path; no movie is opened.
private struct FixedMovieLoader: LivePhotoMetadataLoading {
    let identifiers: [String: String]

    func loadIdentifiers(for movieURLs: [URL]) async -> LivePhotoMetadataBatchResult {
        var found: [String: String] = [:]
        for url in movieURLs {
            if let identifier = identifiers[url.path] { found[url.path] = identifier }
        }
        return LivePhotoMetadataBatchResult(identifiersByPath: found)
    }

    func cancelAll() {}
}
