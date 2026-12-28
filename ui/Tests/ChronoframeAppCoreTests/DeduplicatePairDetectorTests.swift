import Foundation
import XCTest
@testable import ChronoframeCore

final class DeduplicatePairDetectorTests: XCTestCase {

    private actor RecordingMetadataLoader: LivePhotoMetadataLoading {
        private(set) var callCount = 0
        func loadIdentifiers(for movieURLs: [URL]) async -> LivePhotoMetadataBatchResult {
            callCount += 1
            return LivePhotoMetadataBatchResult()
        }

        nonisolated func cancelAll() {}
    }

    func testDetectRawJpegPairs() async {
        let paths = [
            "/dest/IMG_0001.JPG",
            "/dest/IMG_0001.CR2",
            "/dest/IMG_0002.JPG",
        ]

        let pairs = await DeduplicatePairDetector.detectPairResult(in: paths, includeLivePhotos: false).pairs

        XCTAssertEqual(pairs.count, 2)
        XCTAssertEqual(pairs["/dest/IMG_0001.JPG"]?.primaryPath, "/dest/IMG_0001.CR2")
        XCTAssertEqual(pairs["/dest/IMG_0001.JPG"]?.secondaryPath, "/dest/IMG_0001.JPG")
        XCTAssertEqual(pairs["/dest/IMG_0001.JPG"]?.kind, .rawJpeg)
        XCTAssertEqual(pairs["/dest/IMG_0001.CR2"]?.primaryPath, "/dest/IMG_0001.CR2")
        XCTAssertEqual(pairs["/dest/IMG_0001.CR2"]?.secondaryPath, "/dest/IMG_0001.JPG")
        XCTAssertEqual(pairs["/dest/IMG_0001.CR2"]?.kind, .rawJpeg)
    }

    func testDetectsAdvertisedCr3AndRw2RawPairs() async {
        let paths = [
            "/dest/canon/IMG_1001.CR3",
            "/dest/canon/IMG_1001.JPG",
            "/dest/panasonic/P1000420.RW2",
            "/dest/panasonic/P1000420.jpeg",
        ]

        let pairs = await DeduplicatePairDetector.detectPairResult(in: paths, includeLivePhotos: false).pairs

        XCTAssertEqual(pairs["/dest/canon/IMG_1001.CR3"]?.secondaryPath, "/dest/canon/IMG_1001.JPG")
        XCTAssertEqual(pairs["/dest/canon/IMG_1001.JPG"]?.primaryPath, "/dest/canon/IMG_1001.CR3")
        XCTAssertEqual(pairs["/dest/panasonic/P1000420.RW2"]?.secondaryPath, "/dest/panasonic/P1000420.jpeg")
        XCTAssertEqual(pairs["/dest/panasonic/P1000420.jpeg"]?.primaryPath, "/dest/panasonic/P1000420.RW2")
    }

    func testLivePhotoPairingDisabledDoesNotLoadMovieMetadata() async {
        let loader = RecordingMetadataLoader()
        _ = await DeduplicatePairDetector.detectPairResult(
            in: ["/dest/IMG.HEIC", "/dest/IMG.MOV"],
            includeLivePhotos: false,
            movieMetadataLoader: loader
        )
        let callCount = await loader.callCount
        XCTAssertEqual(callCount, 0)
    }

    // MARK: - Sidecar detection (PR D)

    /// Runs `body` with `sidecarFileExists` reporting exactly `existing` as
    /// present, then restores the production probe.
    private func withSidecars(_ existing: Set<String>, _ body: () -> Void) {
        let original = DeduplicatePairDetector.sidecarFileExists
        defer { DeduplicatePairDetector.sidecarFileExists = original }
        DeduplicatePairDetector.sidecarFileExists = { existing.contains($0) }
        body()
    }

    func testDetectSidecarsMatchesReplacedAndAppendedExtensionForms() {
        // photo.xmp (replaced) for the RAW, IMG_0002.JPG.xmp (appended) for the JPEG.
        withSidecars(["/dest/IMG_0001.xmp", "/dest/IMG_0002.JPG.xmp"]) {
            let sidecars = DeduplicatePairDetector.detectSidecars(for: [
                "/dest/IMG_0001.CR2",
                "/dest/IMG_0002.JPG",
                "/dest/IMG_0003.JPG", // no sidecar on disk
            ])
            XCTAssertEqual(sidecars["/dest/IMG_0001.CR2"], ["/dest/IMG_0001.xmp"])
            XCTAssertEqual(sidecars["/dest/IMG_0002.JPG"], ["/dest/IMG_0002.JPG.xmp"])
            XCTAssertNil(sidecars["/dest/IMG_0003.JPG"])
        }
    }

    func testDetectSidecarsSharesABasenameSidecarAcrossRawAndJpeg() {
        // A single IMG_0001.xmp is the sidecar for both halves of the pair.
        withSidecars(["/dest/IMG_0001.xmp"]) {
            let sidecars = DeduplicatePairDetector.detectSidecars(for: [
                "/dest/IMG_0001.CR2",
                "/dest/IMG_0001.JPG",
            ])
            XCTAssertEqual(sidecars["/dest/IMG_0001.CR2"], ["/dest/IMG_0001.xmp"])
            XCTAssertEqual(sidecars["/dest/IMG_0001.JPG"], ["/dest/IMG_0001.xmp"])
        }
    }

    func testDetectSidecarsReturnsEmptyWhenNoneOnDisk() {
        withSidecars([]) {
            let sidecars = DeduplicatePairDetector.detectSidecars(for: ["/dest/IMG_0001.JPG"])
            XCTAssertTrue(sidecars.isEmpty)
        }
    }

    // MARK: - .aae sidecars (edit preservation WP-02)

    private func makeTemporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("DeduplicatePairDetectorTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory
    }

    private func touch(_ names: [String], in directory: URL) throws {
        for name in names {
            XCTAssertTrue(
                FileManager.default.createFile(atPath: directory.appendingPathComponent(name).path, contents: Data("x".utf8))
            )
        }
    }

    // AGENTS-INVARIANT: 14
    func testAAEReplacedExtensionFormIsDetected() throws {
        let directory = try makeTemporaryDirectory()
        try touch(["IMG_0001.HEIC", "IMG_0001.AAE"], in: directory)

        let media = directory.appendingPathComponent("IMG_0001.HEIC").path
        let sidecars = DeduplicatePairDetector.detectSidecars(for: [media])

        // Returned with the on-disk spelling (iPhone writes `.AAE`).
        XCTAssertEqual(sidecars[media], [directory.appendingPathComponent("IMG_0001.AAE").path])
    }

    // AGENTS-INVARIANT: 14
    func testAAEAppendedExtensionFormIsDetected() throws {
        let directory = try makeTemporaryDirectory()
        try touch(["IMG_0002.HEIC", "IMG_0002.HEIC.AAE"], in: directory)

        let media = directory.appendingPathComponent("IMG_0002.HEIC").path
        let sidecars = DeduplicatePairDetector.detectSidecars(for: [media])

        XCTAssertEqual(sidecars[media], [directory.appendingPathComponent("IMG_0002.HEIC.AAE").path])
    }

    // AGENTS-INVARIANT: 14
    func testIMGEDigitsMapToEditedAAEExactly() throws {
        let directory = try makeTemporaryDirectory()
        try touch(["IMG_1234.HEIC", "IMG_E1234.AAE", "IMG_1234.JPG"], in: directory)

        let heic = directory.appendingPathComponent("IMG_1234.HEIC").path
        let jpg = directory.appendingPathComponent("IMG_1234.JPG").path
        let edited = directory.appendingPathComponent("IMG_E1234.AAE").path
        let sidecars = DeduplicatePairDetector.detectSidecars(for: [heic, jpg])

        XCTAssertEqual(sidecars[heic], [edited])
        // The edited sidecar is shared by every owner with the same digits.
        XCTAssertEqual(sidecars[jpg], [edited])
    }

    // AGENTS-INVARIANT: 14
    func testIMGEDoesNotMatchDifferentDigits() throws {
        let directory = try makeTemporaryDirectory()
        try touch(
            ["IMG_123.HEIC", "IMG_1234.HEIC", "IMG_E1234.AAE"],
            in: directory
        )

        let shorter = directory.appendingPathComponent("IMG_123.HEIC").path
        let exact = directory.appendingPathComponent("IMG_1234.HEIC").path
        let sidecars = DeduplicatePairDetector.detectSidecars(for: [shorter, exact])

        XCTAssertNil(sidecars[shorter], "IMG_123 must not own IMG_E1234.AAE (prefix)")
        XCTAssertEqual(sidecars[exact], [directory.appendingPathComponent("IMG_E1234.AAE").path])

        // A longer digit string must not claim the shorter edit sidecar either.
        let otherDirectory = try makeTemporaryDirectory()
        try touch(["IMG_12345.HEIC", "IMG_E1234.AAE"], in: otherDirectory)
        let longer = otherDirectory.appendingPathComponent("IMG_12345.HEIC").path
        XCTAssertNil(
            DeduplicatePairDetector.detectSidecars(for: [longer])[longer],
            "IMG_12345 must not own IMG_E1234.AAE (substring)"
        )

        // An edit sidecar in a different directory is never matched.
        let elsewhere = try makeTemporaryDirectory()
        try touch(["IMG_1234.HEIC"], in: elsewhere)
        let lonely = elsewhere.appendingPathComponent("IMG_1234.HEIC").path
        XCTAssertNil(DeduplicatePairDetector.detectSidecars(for: [lonely])[lonely])
    }

    // AGENTS-INVARIANT: 14
    func testCopiedTakeoutJSONIsASidecarOfItsPhotoInTheAppendedFormOnly() throws {
        let directory = try makeTemporaryDirectory()
        try touch(
            [
                "2019-06-03_001.jpg", "2019-06-03_001.jpg.json",
                "2019-06-03_002.HEIC", "2019-06-03_002.HEIC.supplemental-metadata.json",
                "2019-06-03_003.jpg", "2019-06-03_003.json",              // replaced form: not a sidecar
                "2019-06-03_004.jpg", "2019-06-03_004.jpg.other.json",    // not Chronoframe's names
                "2019-06-03_005.jpg", "2019-06-03_005.jpg.xmp", "2019-06-03_005.jpg.json",
            ],
            in: directory
        )
        func path(_ name: String) -> String { directory.appendingPathComponent(name).path }
        let media = ["2019-06-03_001.jpg", "2019-06-03_002.HEIC", "2019-06-03_003.jpg", "2019-06-03_004.jpg", "2019-06-03_005.jpg"].map(path)

        let sidecars = DeduplicatePairDetector.detectSidecars(for: media)

        XCTAssertEqual(sidecars[path("2019-06-03_001.jpg")], [path("2019-06-03_001.jpg.json")])
        XCTAssertEqual(sidecars[path("2019-06-03_002.HEIC")], [path("2019-06-03_002.HEIC.supplemental-metadata.json")])
        XCTAssertNil(sidecars[path("2019-06-03_003.jpg")], "photo.json is never a sidecar")
        XCTAssertNil(sidecars[path("2019-06-03_004.jpg")])
        XCTAssertEqual(
            sidecars[path("2019-06-03_005.jpg")],
            [path("2019-06-03_005.jpg.xmp"), path("2019-06-03_005.jpg.json")],
            "the xmp keeps its place; the json follows"
        )
    }

    // AGENTS-INVARIANT: 14
    func testXMPBehaviorUnchanged() {
        // Fake directory: `.xmp` is probed through `sidecarFileExists` exactly
        // as before (replaced form, then appended form) and `.aae` adds no probes.
        let existing: Set<String> = ["/dest/A.xmp", "/dest/A.JPG.xmp", "/dest/B.JPG.xmp"]
        let probed = LockedProbeLog()
        let original = DeduplicatePairDetector.sidecarFileExists
        defer { DeduplicatePairDetector.sidecarFileExists = original }
        DeduplicatePairDetector.sidecarFileExists = { path in
            probed.append(path)
            return existing.contains(path)
        }

        let sidecars = DeduplicatePairDetector.detectSidecars(for: ["/dest/A.JPG", "/dest/B.JPG"])

        XCTAssertEqual(sidecars["/dest/A.JPG"], ["/dest/A.xmp", "/dest/A.JPG.xmp"])
        XCTAssertEqual(sidecars["/dest/B.JPG"], ["/dest/B.JPG.xmp"])
        XCTAssertEqual(
            probed.values,
            ["/dest/A.xmp", "/dest/A.JPG.xmp", "/dest/B.xmp", "/dest/B.JPG.xmp"]
        )
    }

    // AGENTS-INVARIANT: 14
    func testXMPSidecarUsesOnDiskSpellingAcrossMixedCaseOwners() throws {
        let directory = try makeTemporaryDirectory()
        try touch(["Photo.jpg", "photo.dng", "photo.xmp"], in: directory)

        let jpg = directory.appendingPathComponent("Photo.jpg").path
        let dng = directory.appendingPathComponent("photo.dng").path
        let onDiskXMP = directory.appendingPathComponent("photo.xmp").path
        let sidecars = DeduplicatePairDetector.detectSidecars(for: [jpg, dng])

        XCTAssertEqual(sidecars[jpg], [onDiskXMP], "Photo.jpg must resolve to on-disk photo.xmp spelling")
        XCTAssertEqual(sidecars[dng], [onDiskXMP], "photo.dng must resolve to on-disk photo.xmp spelling")
    }

    // MARK: - Edited variants (edit preservation WP-08, INV-31)

    // AGENTS-INVARIANT: 31
    func testEditedVariantDetectedByStemSameDirectoryCaseInsensitive() async {
        let paths = [
            "/dest/IMG_0001.HEIC",
            "/dest/img_0001-EDITED.jpeg",
            "/dest/IMG_0002-edited.jpg",   // no original beside it
            "/dest/IMG_0003.dng",
            "/dest/IMG_0003.jpg",
            "/dest/IMG_0003-edited.jpg",   // two originals: lexicographically first is recorded
        ]

        let result = await DeduplicatePairDetector.detectPairResult(in: paths, includeLivePhotos: false)

        XCTAssertEqual(result.editedVariantOriginals, [
            "/dest/img_0001-EDITED.jpeg": "/dest/IMG_0001.HEIC",
            "/dest/IMG_0003-edited.jpg": "/dest/IMG_0003.dng",
        ])
        XCTAssertNil(result.editedVariantOriginals["/dest/IMG_0002-edited.jpg"])
    }

    // AGENTS-INVARIANT: 31
    func testDifferentDirectoryIsNotAVariant() async {
        let paths = [
            "/dest/a/IMG_0001.HEIC",
            "/dest/b/IMG_0001-edited.jpeg",
        ]

        let result = await DeduplicatePairDetector.detectPairResult(in: paths, includeLivePhotos: false)

        XCTAssertTrue(result.editedVariantOriginals.isEmpty)
    }

    // AGENTS-INVARIANT: 14
    // AGENTS-INVARIANT: 31
    func testEditedVariantNeverOverwritesRawJpegOrLivePhotoPair() async {
        let paths = [
            "/dest/x.dng",
            "/dest/x.jpg",
            "/dest/x-edited.jpg",
        ]

        let result = await DeduplicatePairDetector.detectPairResult(in: paths, includeLivePhotos: false)

        // The RAW+JPEG pair is exactly what it was without the variant.
        XCTAssertEqual(result.pairs.count, 2)
        XCTAssertEqual(result.pairs["/dest/x.dng"]?.kind, .rawJpeg)
        XCTAssertEqual(result.pairs["/dest/x.dng"]?.primaryPath, "/dest/x.dng")
        XCTAssertEqual(result.pairs["/dest/x.dng"]?.secondaryPath, "/dest/x.jpg")
        XCTAssertEqual(result.pairs["/dest/x.jpg"]?.primaryPath, "/dest/x.dng")
        XCTAssertNil(result.pairs["/dest/x-edited.jpg"])
        // The variant is still recorded, apart from the pairs.
        XCTAssertEqual(result.editedVariantOriginals, ["/dest/x-edited.jpg": "/dest/x.dng"])
    }

    private final class LockedProbeLog: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [String] = []
        func append(_ value: String) { lock.lock(); storage.append(value); lock.unlock() }
        var values: [String] { lock.lock(); defer { lock.unlock() }; return storage }
    }
}
