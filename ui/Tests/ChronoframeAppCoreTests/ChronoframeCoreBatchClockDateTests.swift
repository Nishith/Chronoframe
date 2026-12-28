import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import ChronoframeCore

/// WP-02 of the batch-clock plan: the camera model on a resolved date and a
/// preview row, and the time-zone offset that a batch override carries.
final class ChronoframeCoreBatchClockDateTests: XCTestCase {
    private var temporaryDirectoryURL: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        temporaryDirectoryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("ChronoframeCoreBatchClockDateTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporaryDirectoryURL, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let temporaryDirectoryURL {
            try? FileManager.default.removeItem(at: temporaryDirectoryURL)
        }
        temporaryDirectoryURL = nil
        try super.tearDownWithError()
    }

    // MARK: - Camera model from the photo reader

    func testPhotoReaderReportsCameraModelFromTIFF() throws {
        let url = temporaryDirectoryURL.appendingPathComponent("with-model.jpg")
        try writeOnePixelJPEG(
            at: url,
            exifDateTimeOriginal: "2024:06:14 21:00:00",
            tiffMake: "Canon",
            tiffModel: "EOS R5"
        )

        let metadata = try XCTUnwrap(NativeMediaMetadataDateReader().photoMetadataResolvedDate(at: url))
        XCTAssertEqual(metadata.cameraModel, "Canon EOS R5")
        XCTAssertNotNil(metadata.date)

        // A model that already starts with the make is not prefixed twice.
        let repeated = temporaryDirectoryURL.appendingPathComponent("repeated-make.jpg")
        try writeOnePixelJPEG(
            at: repeated,
            exifDateTimeOriginal: "2024:06:14 21:00:00",
            tiffMake: "Canon",
            tiffModel: "Canon EOS R5"
        )
        XCTAssertEqual(
            NativeMediaMetadataDateReader().photoMetadataResolvedDate(at: repeated)?.cameraModel,
            "Canon EOS R5"
        )

        // The existing date result is unchanged by the new field.
        let noModel = temporaryDirectoryURL.appendingPathComponent("no-model.jpg")
        try writeOnePixelJPEG(at: noModel, exifDateTimeOriginal: "2024:06:14 21:00:00")
        let withoutModel = try XCTUnwrap(NativeMediaMetadataDateReader().photoMetadataResolvedDate(at: noModel))
        XCTAssertNil(withoutModel.cameraModel)
        XCTAssertEqual(withoutModel.date, metadata.date)
    }

    /// Nikon writes a longer make than the word its models start with
    /// (chronoframe-planning#115).
    func testCameraModelNameDropsAMakeTheModelAlreadyNames() {
        XCTAssertEqual(CameraModelName.normalize(make: "NIKON CORPORATION", model: "NIKON Z 6"), "NIKON Z 6")
        XCTAssertEqual(CameraModelName.normalize(make: "Canon", model: "Canon EOS R6"), "Canon EOS R6")
        XCTAssertEqual(CameraModelName.normalize(make: "Apple", model: "iPhone 15"), "Apple iPhone 15")
        XCTAssertEqual(CameraModelName.normalize(make: "SONY", model: "ILCE-7M4"), "SONY ILCE-7M4")
        XCTAssertEqual(CameraModelName.normalize(make: "", model: "NIKON Z 6"), "NIKON Z 6")
        XCTAssertEqual(CameraModelName.normalize(make: "GoPro", model: "GoPro"), "GoPro")
        XCTAssertEqual(CameraModelName.normalize(make: "LG Electronics", model: "LGM-V300"), "LG Electronics LGM-V300")
    }

    func testCameraModelNormalisationTrimsAndDoesNotRepeatTheMake() {
        XCTAssertEqual(CameraModelName.normalize(make: "  Canon ", model: "  EOS \t  R5\n"), "Canon EOS R5")
        XCTAssertEqual(CameraModelName.normalize(make: "Canon", model: "Canon EOS R5"), "Canon EOS R5")
        XCTAssertEqual(CameraModelName.normalize(make: "CANON", model: "canon eos r5"), "canon eos r5")
        XCTAssertEqual(CameraModelName.normalize(make: "Apple", model: "iPhone 15 Pro"), "Apple iPhone 15 Pro")
        // A missing or empty make leaves the model alone.
        XCTAssertEqual(CameraModelName.normalize(make: nil, model: "EOS R5"), "EOS R5")
        XCTAssertEqual(CameraModelName.normalize(make: "   ", model: "EOS R5"), "EOS R5")
    }

    func testMakeWithoutModelIsNil() throws {
        XCTAssertNil(CameraModelName.normalize(make: "Canon", model: nil))
        XCTAssertNil(CameraModelName.normalize(make: "Canon", model: ""))
        XCTAssertNil(CameraModelName.normalize(make: "Canon", model: " \n\t "))
        XCTAssertNil(CameraModelName.normalize(make: nil, model: nil))

        let url = temporaryDirectoryURL.appendingPathComponent("make-only.jpg")
        try writeOnePixelJPEG(at: url, exifDateTimeOriginal: "2024:06:14 21:00:00", tiffMake: "Canon")
        let metadata = try XCTUnwrap(NativeMediaMetadataDateReader().photoMetadataResolvedDate(at: url))
        XCTAssertNil(metadata.cameraModel)
        XCTAssertNotNil(metadata.date)
    }

    func testVideoAndFilenameDatesHaveNoCameraModel() {
        let instant = Date(timeIntervalSince1970: 1_718_398_800)
        let reader = ModelReportingReader(
            photoDates: [:],
            videoDate: PhotoMetadataDate(date: instant, bucketTimeZoneOffsetSeconds: nil, cameraModel: "Should Not Carry")
        )
        let resolver = FileDateResolver(metadataReader: reader, scanDateProvider: { Date(timeIntervalSince1970: 1_800_000_000) })

        let video = resolver.resolveResolvedDate(for: "/source/clip.mov")
        XCTAssertEqual(video.source, .videoMetadata)
        XCTAssertNil(video.cameraModel)

        let named = resolver.resolveResolvedDate(for: "/source/IMG_20190714_120000.jpg")
        XCTAssertEqual(named.source, .filename)
        XCTAssertNil(named.cameraModel)

        // The default wrapper for a reader that only knows `photoMetadataDate`.
        let legacy = LegacyDateOnlyReader(date: instant)
        XCTAssertNil(legacy.photoMetadataResolvedDate(at: URL(fileURLWithPath: "/source/a.jpg"))?.cameraModel)
        XCTAssertNil(
            FileDateResolver(metadataReader: legacy).resolveResolvedDate(for: "/source/a.jpg").cameraModel
        )

        // The photo branch is the one that copies the model.
        let photoReader = ModelReportingReader(
            photoDates: ["a.jpg": PhotoMetadataDate(date: instant, cameraModel: "Canon EOS R5")],
            videoDate: nil
        )
        XCTAssertEqual(
            FileDateResolver(metadataReader: photoReader).resolveResolvedDate(for: "/source/a.jpg").cameraModel,
            "Canon EOS R5"
        )
    }

    // MARK: - Planner

    func testPlannerCopiesCameraModelIntoEveryItemStatus() async throws {
        let syncRoots = try makeStatusScenario(named: "sync")
        defer { restoreReadable(syncRoots.unreadable) }
        let planner = DryRunPlanner(dateResolver: FileDateResolver(metadataReader: statusReader))

        let syncResult = try planner.plan(sourceRoot: syncRoots.source, destinationRoot: syncRoots.destination)
        try assertEveryStatusCarriesItsModel(syncResult.previewReviewItems)

        let asyncRoots = try makeStatusScenario(named: "async")
        defer { restoreReadable(asyncRoots.unreadable) }
        let asyncResult = try await planner.planAsync(sourceRoot: asyncRoots.source, destinationRoot: asyncRoots.destination)
        try assertEveryStatusCarriesItsModel(asyncResult.previewReviewItems)
    }

    private var statusReader: ModelReportingReader {
        let instant = Date(timeIntervalSince1970: 1_718_398_800)
        var dates: [String: PhotoMetadataDate] = [:]
        for name in ["ready.jpg", "dupe-a.jpg", "dupe-b.jpg", "there.jpg", "unreadable.jpg"] {
            dates[name] = PhotoMetadataDate(date: instant, cameraModel: "Model of \(name)")
        }
        return ModelReportingReader(photoDates: dates, videoDate: nil)
    }

    private func assertEveryStatusCarriesItsModel(
        _ items: [PreviewReviewItem],
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        XCTAssertEqual(Set(items.map(\.status)), [.ready, .duplicate, .alreadyInDestination, .hashError], file: file, line: line)
        XCTAssertEqual(items.count, 5, file: file, line: line)
        for item in items {
            let name = URL(fileURLWithPath: item.sourcePath).lastPathComponent
            XCTAssertEqual(item.cameraModel, "Model of \(name)", "\(item.status) \(name)", file: file, line: line)
        }
    }

    private func makeStatusScenario(named name: String) throws -> (source: URL, destination: URL, unreadable: URL) {
        let source = temporaryDirectoryURL.appendingPathComponent("\(name)-source", isDirectory: true)
        let destination = temporaryDirectoryURL.appendingPathComponent("\(name)-dest", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destination.appendingPathComponent("2020/01/01", isDirectory: true), withIntermediateDirectories: true)

        try Data("ready".utf8).write(to: source.appendingPathComponent("ready.jpg"))
        try Data("dupe".utf8).write(to: source.appendingPathComponent("dupe-a.jpg"))
        try Data("dupe".utf8).write(to: source.appendingPathComponent("dupe-b.jpg"))
        try Data("there".utf8).write(to: source.appendingPathComponent("there.jpg"))
        try Data("there".utf8).write(to: destination.appendingPathComponent("2020/01/01/2020-01-01_001.jpg"))
        let unreadable = source.appendingPathComponent("unreadable.jpg")
        try Data("unreadable".utf8).write(to: unreadable)
        _ = unreadable.path.withCString { Darwin.chmod($0, 0) }
        return (source, destination, unreadable)
    }

    private func restoreReadable(_ url: URL) {
        _ = url.path.withCString { Darwin.chmod($0, 0o644) }
    }

    // MARK: - Old files

    func testPreviewItemWithoutCameraModelDecodesFromOlderJSONL() throws {
        let legacyRow = #"{"sourcePath":"/source/IMG_1.jpg","dateSource":"photoMetadata","dateConfidence":"high","status":"ready","issues":[]}"#
        let decoded = try JSONDecoder().decode(PreviewReviewItem.self, from: Data(legacyRow.utf8))
        XCTAssertNil(decoded.cameraModel)

        // A persisted source-date hint value (a `ResolvedMediaDate`) decodes the same way.
        let legacyDate = #"{"date":1000,"source":"photoMetadata","confidence":"high"}"#
        let resolved = try JSONDecoder().decode(ResolvedMediaDate.self, from: Data(legacyDate.utf8))
        XCTAssertNil(resolved.cameraModel)

        // A new row round-trips.
        var item = decoded
        item.cameraModel = "Canon EOS R5"
        let roundTripped = try JSONDecoder().decode(PreviewReviewItem.self, from: JSONEncoder().encode(item))
        XCTAssertEqual(roundTripped.cameraModel, "Canon EOS R5")
        XCTAssertEqual(roundTripped, item)
    }

    // MARK: - Offset carriage

    func testOverrideWithOffsetKeepsTheOffsetOnTheResolvedDate() {
        let identity = FileIdentity(size: 3, digest: "abc")
        let original = ResolvedMediaDate(
            date: Date(timeIntervalSince1970: 100),
            source: .photoMetadata,
            confidence: .high,
            bucketTimeZoneOffsetSeconds: 3_600,
            cameraModel: "Canon EOS R5"
        )
        let newDate = Date(timeIntervalSince1970: 1_718_398_800)

        let applied = original.applying(
            ReviewOverride(
                identity: identity,
                sourcePath: "/source/a.jpg",
                captureDate: newDate,
                bucketTimeZoneOffsetSeconds: 18_000
            )
        )

        XCTAssertEqual(applied.date, newDate)
        XCTAssertEqual(applied.source, .userOverride)
        XCTAssertEqual(applied.confidence, .high)
        XCTAssertEqual(applied.bucketTimeZoneOffsetSeconds, 18_000)
        XCTAssertEqual(applied.cameraModel, "Canon EOS R5")
    }

    func testOverrideWithoutOffsetStillBucketsByTheUTCDay() {
        let identity = FileIdentity(size: 3, digest: "abc")
        let original = ResolvedMediaDate(
            date: Date(timeIntervalSince1970: 100),
            source: .photoMetadata,
            confidence: .high,
            bucketTimeZoneOffsetSeconds: 18_000,
            cameraModel: "Canon EOS R5"
        )
        // 2024-06-14 21:00:00 UTC.
        let newDate = Date(timeIntervalSince1970: 1_718_398_800)

        let applied = original.applying(
            ReviewOverride(identity: identity, sourcePath: "/source/a.jpg", captureDate: newDate)
        )

        XCTAssertNil(applied.bucketTimeZoneOffsetSeconds)
        XCTAssertEqual(applied.source, .userOverride)
        XCTAssertEqual(applied.cameraModel, "Canon EOS R5")
        XCTAssertEqual(
            DateClassification.bucket(for: applied.date, timeZoneOffsetSeconds: applied.bucketTimeZoneOffsetSeconds),
            "2024-06-14"
        )
    }

    func testPlannerBucketsAnOverrideByItsOffset() throws {
        let roots = try makeOverrideScenario(named: "offset", override: { identity, path in
            ReviewOverride(
                identity: identity,
                sourcePath: path,
                // 2024-06-14 21:00:00 UTC is 02:00 on 15 June at +05:00.
                captureDate: Date(timeIntervalSince1970: 1_718_398_800),
                bucketTimeZoneOffsetSeconds: 5 * 3_600
            )
        })

        let result = try DryRunPlanner(
            dateResolver: FileDateResolver(metadataReader: ModelReportingReader(photoDates: [:], videoDate: nil))
        ).plan(sourceRoot: roots.source, destinationRoot: roots.destination)

        XCTAssertEqual(
            result.copyJobs.map(\.destinationPath),
            [roots.destination.appendingPathComponent("2024/06/15/2024-06-15_001.jpg").path]
        )
        let item = try XCTUnwrap(result.previewReviewItems.first)
        XCTAssertEqual(item.dateSource, .userOverride)
        XCTAssertEqual(item.bucketTimeZoneOffsetSeconds, 5 * 3_600)
    }

    func testExistingOverrideRowsStillPlanExactlyAsBefore() throws {
        // A row with no offset (every row written before schema v5) buckets by its UTC day.
        let roots = try makeOverrideScenario(named: "legacy", override: { identity, path in
            ReviewOverride(
                identity: identity,
                sourcePath: path,
                captureDate: Date(timeIntervalSince1970: 1_718_398_800),
                eventName: "June Trip"
            )
        })

        let result = try DryRunPlanner(
            dateResolver: FileDateResolver(metadataReader: ModelReportingReader(photoDates: [:], videoDate: nil))
        ).plan(sourceRoot: roots.source, destinationRoot: roots.destination, folderStructure: .yyyyMonEvent)

        XCTAssertEqual(
            result.copyJobs.map(\.destinationPath),
            [roots.destination.appendingPathComponent("2024/Jun/June Trip/2024-06-14_001.jpg").path]
        )
        let item = try XCTUnwrap(result.previewReviewItems.first)
        XCTAssertEqual(item.dateSource, .userOverride)
        XCTAssertEqual(item.dateConfidence, .high)
        XCTAssertNil(item.bucketTimeZoneOffsetSeconds)
        XCTAssertEqual(item.acceptedEventName, "June Trip")

        // And the same row with the default structure files under the UTC day too.
        let plain = try DryRunPlanner(
            dateResolver: FileDateResolver(metadataReader: ModelReportingReader(photoDates: [:], videoDate: nil))
        ).plan(sourceRoot: roots.source, destinationRoot: roots.destination)
        XCTAssertEqual(
            plain.copyJobs.map(\.destinationPath),
            [roots.destination.appendingPathComponent("2024/06/14/2024-06-14_001.jpg").path]
        )
    }

    private func makeOverrideScenario(
        named name: String,
        override makeOverride: (FileIdentity, String) -> ReviewOverride
    ) throws -> (source: URL, destination: URL) {
        let source = temporaryDirectoryURL.appendingPathComponent("\(name)-source", isDirectory: true)
        let destination = temporaryDirectoryURL.appendingPathComponent("\(name)-dest", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let file = source.appendingPathComponent("plain.jpg")
        try Data("override-me-\(name)".utf8).write(to: file)

        let identity = try FileIdentityHasher().hashIdentity(at: file)
        let database = try OrganizerDatabase(
            url: destination.appendingPathComponent(EngineArtifactLayout.chronoframeDefault.queueDatabaseFilename)
        )
        defer { database.close() }
        try database.saveReviewOverride(makeOverride(identity, file.path))
        return (source, destination)
    }

    // MARK: - Fixtures

    private func writeOnePixelJPEG(
        at url: URL,
        exifDateTimeOriginal: String? = nil,
        tiffMake: String? = nil,
        tiffModel: String? = nil
    ) throws {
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
        let destination = try XCTUnwrap(
            CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
        )

        var properties: [CFString: Any] = [:]
        if let exifDateTimeOriginal {
            properties[kCGImagePropertyExifDictionary] = [kCGImagePropertyExifDateTimeOriginal: exifDateTimeOriginal]
        }
        var tiff: [CFString: Any] = [:]
        if let tiffMake { tiff[kCGImagePropertyTIFFMake] = tiffMake }
        if let tiffModel { tiff[kCGImagePropertyTIFFModel] = tiffModel }
        if !tiff.isEmpty { properties[kCGImagePropertyTIFFDictionary] = tiff }

        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
    }
}

/// Answers photo dates by file name and a fixed video date; no file is read.
private struct ModelReportingReader: MediaMetadataDateReading {
    let photoDates: [String: PhotoMetadataDate]
    let videoDate: PhotoMetadataDate?

    func photoMetadataDate(at url: URL) -> Date? { photoDates[url.lastPathComponent]?.date }
    func photoMetadataResolvedDate(at url: URL) -> PhotoMetadataDate? { photoDates[url.lastPathComponent] }
    func videoMetadataResolvedDate(at url: URL, isCancelled: @escaping @Sendable () -> Bool) -> PhotoMetadataDate? { videoDate }
    func fileSystemCreationDate(at url: URL) -> Date? { nil }
    func fileSystemModificationDate(at url: URL) -> Date? { nil }
}

/// Implements only the original single-date reading, so the protocol default applies.
private struct LegacyDateOnlyReader: MediaMetadataDateReading {
    let date: Date

    func photoMetadataDate(at url: URL) -> Date? { date }
    func fileSystemCreationDate(at url: URL) -> Date? { nil }
    func fileSystemModificationDate(at url: URL) -> Date? { nil }
}
