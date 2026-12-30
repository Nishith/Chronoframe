import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import ChronoframeCore
@testable import ChronoframeSampleLibraryTool

/// The reviewer sample library (B13) must produce, as Chronoframe itself reads
/// them, every shape the walkthrough promises. These tests check the files
/// against Core's own rules rather than against the spec, so a change in
/// either side that breaks the walkthrough fails here.
final class SampleLibraryToolTests: XCTestCase {
    private var container: URL!
    private var root: URL!

    override func setUpWithError() throws {
        container = FileManager.default.temporaryDirectory
            .appendingPathComponent("SampleLibraryToolTests-\(UUID().uuidString)", isDirectory: true)
        root = container.appendingPathComponent("Sample Library", isDirectory: true)
    }

    override func tearDownWithError() throws {
        if let container, container.lastPathComponent.hasPrefix("SampleLibraryToolTests-") {
            try? FileManager.default.removeItem(at: container)
        }
    }

    private func generate() throws {
        try SampleLibraryGenerator.generate(into: root)
    }

    /// What Organize leaves behind, so `damage` sees an organized folder.
    private func markOrganized() throws {
        try FileManager.default.createDirectory(
            at: url(".organize_logs"), withIntermediateDirectories: true
        )
    }

    private func url(_ relative: String) -> URL {
        root.appendingPathComponent(relative)
    }

    private func paths(with feature: SampleFeature) -> [String] {
        SampleLibrarySpec.entries.filter { $0.features.contains(feature) }.map(\.path)
    }

    // MARK: - Generation

    func testGenerateWritesEveryEntryAndEveryFeature() throws {
        try generate()
        for entry in SampleLibrarySpec.entries {
            XCTAssertTrue(FileManager.default.fileExists(atPath: url(entry.path).path), entry.path)
        }
        for feature in SampleFeature.allCases {
            XCTAssertFalse(paths(with: feature).isEmpty, "\(feature) has no file")
        }
        let written = try FileManager.default.subpathsOfDirectory(atPath: root.path)
            .filter { !url($0).hasDirectoryPath && !isDirectory(url($0)) }
        XCTAssertEqual(Set(written), Set(SampleLibrarySpec.entries.map(\.path)))
    }

    func testGenerateRefusesAFolderThatAlreadyHasFiles() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let keep = root.appendingPathComponent("mine.txt")
        try Data("keep".utf8).write(to: keep)

        XCTAssertThrowsError(try generate()) { error in
            XCTAssertEqual(error as? SampleLibraryError, .folderNotEmpty(root.path))
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), ["mine.txt"])
        XCTAssertEqual(try Data(contentsOf: keep), Data("keep".utf8))
    }

    func testAFailedGenerateLeavesNothingBehindAndARetrySucceeds() throws {
        let fileManager = FileManager.default
        let broken = SampleLibrarySpec.entries + [
            SampleEntry(path: "Zzz/copy.jpg", content: .copy(of: "no/such/original.jpg"), features: [])
        ]

        // The target does not exist yet: it still does not, and nothing else is left in its parent.
        XCTAssertThrowsError(try SampleLibraryGenerator.generate(into: root, entries: broken))
        XCTAssertFalse(fileManager.fileExists(atPath: root.path))
        XCTAssertEqual(try fileManager.contentsOfDirectory(atPath: container.path), [])
        try generate()
        XCTAssertTrue(fileManager.fileExists(atPath: url("iPhone/IMG_0101.JPG").path))

        // The target is an empty folder: it stays empty, and the retry is not refused.
        let empty = container.appendingPathComponent("Empty", isDirectory: true)
        try fileManager.createDirectory(at: empty, withIntermediateDirectories: false)
        XCTAssertThrowsError(try SampleLibraryGenerator.generate(into: empty, entries: broken))
        XCTAssertEqual(try fileManager.contentsOfDirectory(atPath: empty.path), [])
        XCTAssertEqual(
            try fileManager.contentsOfDirectory(atPath: container.path).sorted(), ["Empty", "Sample Library"]
        )
        try SampleLibraryGenerator.generate(into: empty)
        for entry in SampleLibrarySpec.entries {
            XCTAssertTrue(fileManager.fileExists(atPath: empty.appendingPathComponent(entry.path).path), entry.path)
        }
        XCTAssertEqual(
            try fileManager.contentsOfDirectory(atPath: container.path).sorted(), ["Empty", "Sample Library"],
            "no staging folder is left after a good run either"
        )
    }

    func testGenerateIsRepeatable() throws {
        try generate()
        let second = container.appendingPathComponent("Second", isDirectory: true)
        try SampleLibraryGenerator.generate(into: second)
        for entry in SampleLibrarySpec.entries {
            XCTAssertEqual(
                try Data(contentsOf: url(entry.path)),
                try Data(contentsOf: second.appendingPathComponent(entry.path)),
                entry.path
            )
        }
    }

    // MARK: - Drawing

    func testSeededGeneratorDrawsFixedValuesFromItsOwnArithmetic() {
        // SplitMix64 reference outputs for seed 0 (Vigna's published sequence).
        var rng = SeededGenerator(seed: 0)
        XCTAssertEqual(rng.next(), 0xE220_A839_7B1D_CDAF)
        XCTAssertEqual(rng.next(), 0x6E78_9E6A_A1B9_65F4)

        // Ranges and flips come from next() by explicit arithmetic: the
        // values below are what that arithmetic gives, not what a given
        // standard library happens to do with Int.random(in:using:).
        var ranged = SeededGenerator(seed: 42)
        let drawn = (0..<5).map { _ in ranged.nextInt(in: 10..<20) }
        var again = SeededGenerator(seed: 42)
        XCTAssertEqual(drawn, (0..<5).map { _ in 10 + Int(again.next() % 10) })
        XCTAssertEqual(drawn, [13, 11, 18, 14, 10])
        var flips = SeededGenerator(seed: 7)
        var reference = SeededGenerator(seed: 7)
        for _ in 0..<20 {
            XCTAssertEqual(flips.nextBool(), reference.next() >> 63 == 1)
        }
    }

    func testEveryPictureWithADateOrCameraCarriesTheSampleMarker() throws {
        try generate()
        for entry in SampleLibrarySpec.entries {
            guard case let .picture(picture) = entry.content, picture.format == .jpeg,
                  picture.captured != nil || picture.make != nil else { continue }
            XCTAssertTrue(SampleLibraryDamager.isSamplePicture(url(entry.path)), entry.path)
        }
    }

    func testCaptionUsesAFixedNamedFontNotTheSystemFont() {
        XCTAssertEqual(CTFontCopyPostScriptName(SampleImageRenderer.captionFont()) as String, "Helvetica")
    }

    // MARK: - Duplicates

    func testExactCopiesAreByteIdenticalAndNoOtherTwoFilesAre() throws {
        try generate()
        var copyPairs: Set<[String]> = []
        for entry in SampleLibrarySpec.entries {
            if case let .copy(of: original) = entry.content {
                XCTAssertEqual(try Data(contentsOf: url(entry.path)), try Data(contentsOf: url(original)), entry.path)
                copyPairs.insert([original, entry.path].sorted())
            }
        }
        XCTAssertEqual(copyPairs.count, 3)

        let media = SampleLibrarySpec.entries.map(\.path).filter { MediaLibraryRules.isSupportedMediaFile(path: $0) }
        var byIdentity: [String: [String]] = [:]
        let hasher = FileIdentityHasher()
        for path in media {
            let identity = try hasher.hashIdentity(at: url(path)).rawValue
            byIdentity[identity, default: []].append(path)
        }
        let identicalGroups = Set(byIdentity.values.filter { $0.count > 1 }.map { $0.sorted() })
        XCTAssertEqual(identicalGroups, copyPairs)
    }

    func testDeduplicateScannerFindsExactCopiesBurstAndLookAlikes() async throws {
        try generate()
        let configuration = DeduplicateConfiguration(destinationPath: root.path, workerCount: 2)
        var clusters: [DuplicateCluster] = []
        for try await event in DeduplicateScanner().scan(configuration: configuration) {
            if case let .clusterDiscovered(cluster) = event {
                clusters.append(cluster)
            }
        }

        func names(_ kind: ClusterKind) -> Set<Set<String>> {
            Set(clusters.filter { $0.kind == kind }.map { cluster in
                Set(cluster.members.map { relativePath($0.path) })
            })
        }

        XCTAssertEqual(names(.burst), [Set(paths(with: .burst))])
        XCTAssertEqual(names(.nearDuplicate), [Set(paths(with: .lookAlike))])
        let exact = names(.exactDuplicate)
        XCTAssertTrue(exact.contains(["iPhone/IMG_0101.JPG", "Old laptop backup/IMG_0101.JPG"]), "\(exact)")
        XCTAssertTrue(exact.contains(["iPhone/IMG_0104.JPG", "Old laptop backup/IMG_0104.JPG"]), "\(exact)")
        XCTAssertTrue(
            exact.contains { $0.contains("Old laptop backup/L1000042.JPG") && $0.contains("Leica/L1000042.JPG") },
            "\(exact)"
        )
        XCTAssertEqual(exact.count, 3, "\(exact)")
        // The RAW+JPEG pair's JPEG is the one kept, not the backup copy.
        let leica = try XCTUnwrap(clusters.first { cluster in
            cluster.kind == .exactDuplicate && cluster.members.contains { relativePath($0.path) == "Leica/L1000042.JPG" }
        })
        XCTAssertEqual(
            leica.suggestedKeeperIDs.map(relativePath), ["Leica/L1000042.JPG"],
            "members: \(leica.members.map { relativePath($0.path) })"
        )
        // Nothing else looks alike: no cluster holds a file the spec did not mean to group.
        let grouped = Set(clusters.flatMap(\.members).map { relativePath($0.path) })
        let expected = Set(paths(with: .burst) + paths(with: .lookAlike) + paths(with: .exactDuplicate))
            .union(["iPhone/IMG_0101.JPG", "iPhone/IMG_0104.JPG", "Leica/L1000042.JPG", "Leica/L1000042.DNG"])
        XCTAssertTrue(grouped.isSubset(of: expected), "unexpected: \(grouped.subtracting(expected))")
    }

    func testRawAndJpegArePairedAndBurstFramesAreCloseButDistinct() async throws {
        try generate()
        let pairs = await DeduplicatePairDetector.detectPairs(
            in: SampleLibrarySpec.entries.map { url($0.path).path },
            includeLivePhotos: false
        )
        let pair = try XCTUnwrap(pairs[url("Leica/L1000042.DNG").path])
        XCTAssertEqual(pair.kind, .rawJpeg)
        XCTAssertEqual(Set([pair.primaryPath, pair.secondaryPath]), [url("Leica/L1000042.DNG").path, url("Leica/L1000042.JPG").path])
        XCTAssertEqual(Set(pairs.keys).count, 2, "only the Leica files are a pair")

        let burst = try paths(with: .burst).map { try XCTUnwrap(PerceptualHash.dhash(at: url($0))) }
        XCTAssertEqual(Set(burst.indices.map { try! Data(contentsOf: url(paths(with: .burst)[$0])) }).count, 3)
        for hash in burst.dropFirst() {
            XCTAssertLessThanOrEqual((hash ^ burst[0]).nonzeroBitCount, 10)
        }
    }

    // MARK: - Companions

    func testXmpAndAaeEachResolveToExactlyOneOwner() throws {
        try generate()
        let all = SampleLibrarySpec.entries.map { url($0.path).path }
        let resolution = CompanionResolver.resolve(
            companionPaths: all.filter { MediaLibraryRules.isCompanionFile(path: $0) },
            mediaPaths: all.filter { MediaLibraryRules.isSupportedMediaFile(path: $0) }
        )
        XCTAssertEqual(resolution.unresolved, [])
        XCTAssertEqual(resolution.ownersByCompanion, [
            url("Leica/L1000042.DNG.xmp").path: url("Leica/L1000042.DNG").path,
            url("iPhone/IMG_0107.AAE").path: url("iPhone/IMG_0107.JPG").path,
        ])
    }

    // MARK: - Dates

    func testCanonBatchIsOneDayThreeHoursBehindAndEveryOtherCameraIsRight() throws {
        try generate()
        let reader = NativeMediaMetadataDateReader()
        let canon = paths(with: .wrongCameraClock)
        XCTAssertEqual(canon.count, SampleLibrarySpec.canonTrueTimes.count)
        for (path, trueTime) in zip(canon, SampleLibrarySpec.canonTrueTimes) {
            let read = try XCTUnwrap(reader.photoMetadataResolvedDate(at: url(path)), path)
            XCTAssertEqual(read.date.timeIntervalSince(trueTime.date), -(24 + 3) * 3600, path)
            XCTAssertNil(read.bucketTimeZoneOffsetSeconds, path)
            XCTAssertEqual(cameraModel(at: url(path)), "Canon EOS R6", path)
        }

        for path in paths(with: .ordinaryPhoto) + paths(with: .burst) + paths(with: .lookAlike) {
            let read = try XCTUnwrap(reader.photoMetadataResolvedDate(at: url(path)), path)
            XCTAssertEqual(read.bucketTimeZoneOffsetSeconds, 3600, path)
            XCTAssertEqual(cameraModel(at: url(path)), "iPhone 15", path)
            let day = Calendar(identifier: .gregorian).dateComponents(
                in: TimeZone(secondsFromGMT: 3600)!, from: read.date
            )
            XCTAssertEqual(day.year, 2024, path)
            XCTAssertEqual(day.month, 6, path)
            XCTAssertTrue((14...16).contains(day.day ?? 0), path)
        }
    }

    func testCompanionTakesTheDateOfItsExactOwnerNotWhicheverSameStemFileComesFirst() {
        let dng = utc(2024, 6, 15, 9)
        let jpg = utc(2024, 6, 15, 17)
        let heic = utc(2024, 6, 15, 12)
        // Fresh dictionaries each time, in both insertion orders: Swift seeds
        // hashing per instance, so a lookup that leans on dictionary order
        // disagrees with itself within a few tries.
        for attempt in 0..<200 {
            var dates: [String: Date] = [:]
            let pairs = [("Leica/L1000042.DNG", dng), ("Leica/L1000042.JPG", jpg), ("Other/L1000042.DNG", utc(2000, 1, 1))]
            for (path, date) in attempt.isMultiple(of: 2) ? pairs : pairs.reversed() {
                dates[path] = date
            }
            XCTAssertEqual(
                SampleLibraryGenerator.companionDate(for: "Leica/L1000042.DNG.xmp", in: dates), dng,
                "name.ext.xmp belongs to name.ext"
            )

            // No exact owner: the same-stem photo that sorts first by path.
            var aae: [String: Date] = ["iPhone/IMG_0107.JPG": jpg, "iPhone/IMG_0107.HEIC": heic]
            if attempt.isMultiple(of: 2) { aae["iPhone/IMG_0107.PNG"] = dng }
            XCTAssertEqual(SampleLibraryGenerator.companionDate(for: "iPhone/IMG_0107.AAE", in: aae), heic)
        }
        XCTAssertNil(SampleLibraryGenerator.companionDate(for: "iPhone/IMG_0999.AAE", in: ["iPhone/IMG_0107.JPG": jpg]))
    }

    func testConflictingDateFileIsFlaggedWithTheFilenameDateAsTheAlternative() throws {
        try generate()
        let resolved = FileDateResolver().resolveResolvedDate(for: url("From friends/IMG_20190814_103000.JPG").path)
        XCTAssertEqual(resolved.source, .photoMetadata)
        XCTAssertEqual(resolved.dateReviewIssue, .conflictingDates)
        XCTAssertEqual(resolved.alternativeDate?.source, .filename)
        XCTAssertEqual(resolved.alternativeDate?.date, utc(2019, 8, 14))
        XCTAssertEqual(resolved.date, utc(2021, 3, 2, 9))

        // Nothing else in the library asks for a date review.
        for entry in SampleLibrarySpec.entries
        where MediaLibraryRules.isSupportedMediaFile(path: entry.path) && !entry.features.contains(.conflictingDates) {
            XCTAssertNil(FileDateResolver().resolveResolvedDate(for: url(entry.path).path).dateReviewIssue, entry.path)
        }
    }

    func testTakeoutSidecarsAreGoogleShapedAndNamedForTheirPhotos() throws {
        try generate()
        let folder = "Takeout/Google Photos/Photos from 2019"
        let exportDay = SampleLibrarySpec.takeoutExportDay
        let reader = NativeMediaMetadataDateReader()

        // harbour.jpg: the photo's own date and the .json agree.
        let harbourTaken = try sidecarTakenTime(url("\(folder)/harbour.jpg.json"), title: "harbour.jpg")
        let harbourExif = try XCTUnwrap(reader.photoMetadataDate(at: url("\(folder)/harbour.jpg")))
        XCTAssertLessThan(abs(harbourExif.timeIntervalSince(harbourTaken)), 86_400)

        // market.jpg: no date inside the photo, only the export day on disk;
        // the .json (supplemental form) has a day more than a day away.
        let marketTaken = try sidecarTakenTime(
            url("\(folder)/market.jpg.supplemental-metadata.json"), title: "market.jpg"
        )
        XCTAssertNil(reader.photoMetadataDate(at: url("\(folder)/market.jpg")))
        XCTAssertEqual(reader.fileSystemModificationDate(at: url("\(folder)/market.jpg")), exportDay)
        XCTAssertEqual(marketTaken, utc(2019, 9, 21, 15, 4))
        XCTAssertGreaterThan(exportDay.timeIntervalSince(marketTaken), 86_400 * 2)

        // The album file is not a photo sidecar: it names no photo.
        let album = try JSONSerialization.jsonObject(with: Data(contentsOf: url("\(folder)/metadata.json"))) as? [String: Any]
        XCTAssertEqual(album?["title"] as? String, "Photos from 2019")
        XCTAssertNil(album?["photoTakenTime"])
    }

    // MARK: - Cameras and languages

    /// Each brand writes its make and model its own way; the camera list shows one tidy name.
    func testEveryCameraBrandIsReadUnderTheNameTheCameraListShows() throws {
        try generate()
        let reader = NativeMediaMetadataDateReader()
        var names: Set<String> = []
        for entry in SampleLibrarySpec.entries {
            guard case let .picture(picture) = entry.content, picture.make != nil, picture.format == .jpeg else { continue }
            names.insert(try XCTUnwrap(reader.photoMetadataResolvedDate(at: url(entry.path))?.cameraModel, entry.path))
        }
        XCTAssertEqual(names, [
            "Apple iPhone 15", "Apple iPhone 12", "Canon EOS R6", "FUJIFILM X-T5", "Google Pixel 3", "LEICA Q2",
            "NIKON Z 6", "SONY ILCE-7M4", "samsung SM-S918B",
        ])
    }

    /// Takeout names its year folders in the account's language. None is offered as an event name,
    /// and each sidecar still goes with its photo.
    func testGermanAndEnglishTakeoutYearFoldersAreNeverEventNames() throws {
        try generate()
        let destination = container.appendingPathComponent("Organized", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let result = try DryRunPlanner().plan(sourceRoot: root, destinationRoot: destination, eventSuggestionMode: .suggest)

        let suggested = Set(result.previewReviewItems.compactMap { $0.eventSuggestion?.suggestedName })
        XCTAssertTrue(suggested.contains("iPhone"), "no folder was offered at all: \(suggested)")
        XCTAssertEqual(suggested.filter { $0.hasSuffix(" 2019") }, [])
        for takeout in ["Takeout/Google Photos/Photos from 2019", "Takeout/Google Fotos/Fotos von 2019"] {
            let sidecars = paths(with: .takeoutPair).filter { $0.hasPrefix(takeout) && $0.hasSuffix(".json") }
            XCTAssertEqual(sidecars.count, 2, takeout)
            for sidecar in sidecars {
                XCTAssertTrue(
                    result.companionOwners.keys.contains { relativePath($0) == sidecar }, "\(sidecar) goes with no photo"
                )
            }
        }
    }

    /// The counts the walkthrough states (docs/REVIEWER_SAMPLE_LIBRARY.md, step 1).
    func testPreviewCountsMatchTheWalkthrough() throws {
        try generate()
        let destination = container.appendingPathComponent("Organized", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let result = try DryRunPlanner().plan(sourceRoot: root, destinationRoot: destination)

        XCTAssertEqual(SampleLibrarySpec.entries.count, 41)
        XCTAssertEqual(result.previewReviewItems.count, 34, "photos")
        XCTAssertEqual(result.companionOwners.count, 6, "sidecars")
        XCTAssertEqual(result.copyJobs.count, 40, "files ready")
        XCTAssertEqual(result.counts.duplicateCount, 3)
    }

    // MARK: - Damage (step two)

    func testDamageChangesOneByteKeepsDatesAndRecordsItOutsideThePhotoSet() throws {
        try generate()
        try markOrganized()
        let target = try XCTUnwrap(SampleLibraryDamager.firstSampleJPEG(in: root))
        let before = try Data(contentsOf: target)
        let datesBefore = try FileManager.default.attributesOfItem(atPath: target.path)

        let result = try SampleLibraryDamager.damage(in: root)
        XCTAssertEqual(result.file.resolvingSymlinksInPath(), target.resolvingSymlinksInPath())
        let after = try Data(contentsOf: target)
        XCTAssertEqual(after.count, before.count)
        let changed = zip(before, after).enumerated().filter { $0.element.0 != $0.element.1 }.map(\.offset)
        XCTAssertEqual(changed, [result.offset])
        XCTAssertEqual(result.newByte, result.oldByte ^ 0x01)
        let datesAfter = try FileManager.default.attributesOfItem(atPath: target.path)
        XCTAssertEqual(datesAfter[.modificationDate] as? Date, datesBefore[.modificationDate] as? Date)
        XCTAssertTrue(SampleLibraryDamager.isSamplePicture(target), "the file still opens as a sample picture")

        // The record names the file (relative), the offset and both bytes.
        let recordURL = url(".organize_logs/.chronoframe-sample-damage.json")
        XCTAssertEqual(SampleLibraryDamager.recordURL(in: root), recordURL)
        let record = try JSONDecoder().decode(SampleDamageRecord.self, from: Data(contentsOf: recordURL))
        XCTAssertEqual(record.file, relativePath(target.path))
        XCTAssertEqual(record.offset, result.offset)
        XCTAssertEqual(record.originalByte, result.oldByte)
        XCTAssertEqual(record.damagedByte, result.newByte)
        // It is hidden, inside the logs folder, and not a media or companion file:
        // Organize, Deduplicate and Verify skip hidden items.
        XCTAssertFalse(MediaLibraryRules.isSupportedMediaFile(path: recordURL.path))
        XCTAssertFalse(MediaLibraryRules.isCompanionFile(path: recordURL.path))
    }

    func testASecondDamageRefusesAndChangesNothing() throws {
        try generate()
        try markOrganized()
        let target = try XCTUnwrap(SampleLibraryDamager.firstSampleJPEG(in: root))
        let first = try SampleLibraryDamager.damage(in: root)
        let damaged = try Data(contentsOf: target)
        let recordBytes = try Data(contentsOf: SampleLibraryDamager.recordURL(in: root))

        XCTAssertThrowsError(try SampleLibraryDamager.damage(in: root)) { error in
            XCTAssertEqual(
                error as? SampleLibraryError,
                .alreadyDamaged(file: relativePath(target.path), offset: first.offset)
            )
        }
        XCTAssertEqual(try Data(contentsOf: target), damaged)
        XCTAssertEqual(try Data(contentsOf: SampleLibraryDamager.recordURL(in: root)), recordBytes)
    }

    func testRestorePutsTheRecordedByteBackKeepsDatesAndDeletesTheRecord() throws {
        try generate()
        try markOrganized()
        let target = try XCTUnwrap(SampleLibraryDamager.firstSampleJPEG(in: root))
        let before = try Data(contentsOf: target)
        let datesBefore = try FileManager.default.attributesOfItem(atPath: target.path)
        let damaged = try SampleLibraryDamager.damage(in: root)

        // A different sample photo now sorts first: restore still goes to the recorded file.
        let earlier = url("0000/earlier.jpg")
        try FileManager.default.createDirectory(at: earlier.deletingLastPathComponent(), withIntermediateDirectories: true)
        try SampleImageRenderer.write(SamplePicture(seed: 9, caption: "earlier", make: "Apple", model: "iPhone 15"), to: earlier)
        let earlierBytes = try Data(contentsOf: earlier)
        XCTAssertEqual(SampleLibraryDamager.firstSampleJPEG(in: root)?.resolvingSymlinksInPath(), earlier.resolvingSymlinksInPath())

        let restored = try SampleLibraryDamager.restore(in: root)
        XCTAssertEqual(restored.file.resolvingSymlinksInPath(), target.resolvingSymlinksInPath())
        XCTAssertEqual(restored.offset, damaged.offset)
        XCTAssertEqual(try Data(contentsOf: target), before)
        XCTAssertEqual(try Data(contentsOf: earlier), earlierBytes)
        let datesAfter = try FileManager.default.attributesOfItem(atPath: target.path)
        XCTAssertEqual(datesAfter[.modificationDate] as? Date, datesBefore[.modificationDate] as? Date)
        XCTAssertFalse(FileManager.default.fileExists(atPath: SampleLibraryDamager.recordURL(in: root).path))

        // Nothing left to restore; damage is allowed again (and now picks the earlier file).
        XCTAssertThrowsError(try SampleLibraryDamager.restore(in: root)) { error in
            XCTAssertEqual(error as? SampleLibraryError, .nothingToRestore(root.path))
        }
        XCTAssertEqual(try SampleLibraryDamager.damage(in: root).file.resolvingSymlinksInPath(), earlier.resolvingSymlinksInPath())
    }

    func testRestoreRefusesWhenTheByteIsNotTheOneDamageWrote() throws {
        try generate()
        try markOrganized()
        let target = try XCTUnwrap(SampleLibraryDamager.firstSampleJPEG(in: root))
        let damaged = try SampleLibraryDamager.damage(in: root)
        // The file changed again since (for example restored by hand from a backup).
        var bytes = try Data(contentsOf: target)
        bytes[damaged.offset] = damaged.oldByte ^ 0x80
        try bytes.write(to: target)

        XCTAssertThrowsError(try SampleLibraryDamager.restore(in: root)) { error in
            XCTAssertEqual(
                error as? SampleLibraryError,
                .restoreMismatch(file: relativePath(target.path), offset: damaged.offset)
            )
        }
        XCTAssertEqual(try Data(contentsOf: target), bytes, "nothing was written")
        XCTAssertTrue(FileManager.default.fileExists(atPath: SampleLibraryDamager.recordURL(in: root).path))
    }

    func testRestoreNeverFollowsARecordOutOfTheFolder() throws {
        try generate()
        try markOrganized()
        let outside = container.appendingPathComponent("outside.bin")
        try Data([0x01, 0x02, 0x03]).write(to: outside)
        let record = SampleDamageRecord(file: "../outside.bin", offset: 1, originalByte: 0x09, damagedByte: 0x02)
        try JSONEncoder().encode(record).write(to: SampleLibraryDamager.recordURL(in: root))

        XCTAssertThrowsError(try SampleLibraryDamager.restore(in: root)) { error in
            XCTAssertEqual(
                error as? SampleLibraryError,
                .damageRecordUnreadable(SampleLibraryDamager.recordURL(in: root).path)
            )
        }
        XCTAssertEqual(try Data(contentsOf: outside), Data([0x01, 0x02, 0x03]))
    }

    func testAFailureAfterTheByteChangesNamesTheFileAndOffsetAndRestoreStillWorks() throws {
        struct DatesRefused: Error {}
        try generate()
        try markOrganized()
        let target = try XCTUnwrap(SampleLibraryDamager.firstSampleJPEG(in: root))
        let before = try Data(contentsOf: target)

        var thrown: SampleLibraryError?
        do {
            _ = try SampleLibraryDamager.damage(in: root, setAttributes: { _, _ in throw DatesRefused() })
            XCTFail("damage should have reported the failure")
        } catch let error as SampleLibraryError {
            thrown = error
        }
        let file = relativePath(target.path)
        let offset = before.count / 2
        XCTAssertEqual(thrown, .damagedButUnfinished(file: file, offset: offset))
        let message = try XCTUnwrap(thrown?.description)
        XCTAssertTrue(message.contains(file) && message.contains("offset \(offset)") && message.contains("restore"), message)
        XCTAssertNotEqual(try Data(contentsOf: target), before, "the byte was changed")

        _ = try SampleLibraryDamager.restore(in: root)
        XCTAssertEqual(try Data(contentsOf: target), before)

        // The same on the way back: the byte is restored, the message says what failed.
        _ = try SampleLibraryDamager.damage(in: root)
        XCTAssertThrowsError(try SampleLibraryDamager.restore(in: root, setAttributes: { _, _ in throw DatesRefused() })) { error in
            guard case let .restoredButUnfinished(failedFile, failedOffset, _) = error as? SampleLibraryError else {
                return XCTFail("\(error)")
            }
            XCTAssertEqual(failedFile, file)
            XCTAssertEqual(failedOffset, offset)
        }
        XCTAssertEqual(try Data(contentsOf: target), before)
        XCTAssertFalse(FileManager.default.fileExists(atPath: SampleLibraryDamager.recordURL(in: root).path))
    }

    func testDamageRefusesAFolderWithoutSamplePhotos() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try markOrganized()
        let realPhoto = root.appendingPathComponent("IMG_0001.JPG")
        try writePlainJPEG(to: realPhoto)
        let hiddenSample = root.appendingPathComponent(".organize_logs/sample.jpg")
        try FileManager.default.createDirectory(at: hiddenSample.deletingLastPathComponent(), withIntermediateDirectories: true)
        try SampleImageRenderer.write(SamplePicture(seed: 1, caption: "hidden"), to: hiddenSample)
        let before = try Data(contentsOf: realPhoto)

        XCTAssertThrowsError(try SampleLibraryDamager.damage(in: root)) { error in
            XCTAssertEqual(error as? SampleLibraryError, .noSampleFiles(root.path))
        }
        XCTAssertEqual(try Data(contentsOf: realPhoto), before)
    }

    func testDamageRefusesAFolderOrganizeNeverWroteTo() throws {
        try generate()
        let target = try XCTUnwrap(SampleLibraryDamager.firstSampleJPEG(in: root))
        let before = try Data(contentsOf: target)

        XCTAssertThrowsError(try SampleLibraryDamager.damage(in: root)) { error in
            XCTAssertEqual(error as? SampleLibraryError, .notAnOrganizedLibrary(root.path))
        }
        XCTAssertEqual(try Data(contentsOf: target), before)
    }

    func testDamageGivesUpOnAHugeFolderOfOtherPhotosWithoutOpeningThemAll() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try markOrganized()
        for index in 0..<(SampleLibraryDamager.maxPicturesToOpen + 20) {
            try writePlainJPEG(to: url(String(format: "IMG_%04d.JPG", index)))
        }
        // Sorts after every plain photo, so it is past the cap.
        try SampleImageRenderer.write(SamplePicture(seed: 1, caption: "late"), to: url("zzz.jpg"))

        XCTAssertNil(SampleLibraryDamager.firstSampleJPEG(in: root))
        XCTAssertThrowsError(try SampleLibraryDamager.damage(in: root)) { error in
            XCTAssertEqual(error as? SampleLibraryError, .noSampleFiles(root.path))
        }
    }

    // MARK: - Command line

    func testCommandLineRejectsUnknownOrMissingArguments() {
        for arguments in [[], ["generate"], ["erase", "/tmp/x"], ["generate", "/tmp/a", "/tmp/b"]] {
            XCTAssertThrowsError(try SampleLibraryTool.run(arguments), "\(arguments)")
        }
    }

    func testCommandLineGenerateDamageRefusesAgainThenRestoreRoundTrips() throws {
        let generated = try SampleLibraryTool.run(["generate", root.path])
        XCTAssertTrue(generated.contains("\(SampleLibrarySpec.entries.count) files."))
        try markOrganized()
        let target = try XCTUnwrap(SampleLibraryDamager.firstSampleJPEG(in: root))
        let before = try Data(contentsOf: target)

        let damaged = try SampleLibraryTool.run(["damage", root.path])
        XCTAssertTrue(damaged.hasPrefix("Changed one byte in \(relativePath(target.path))\n"), damaged)
        XCTAssertNotEqual(try Data(contentsOf: target), before)
        XCTAssertThrowsError(try SampleLibraryTool.run(["damage", root.path]))

        let restored = try SampleLibraryTool.run(["restore", root.path])
        XCTAssertTrue(restored.hasPrefix("Put the byte back in \(relativePath(target.path))\n"), restored)
        XCTAssertEqual(try Data(contentsOf: target), before)
        XCTAssertThrowsError(try SampleLibraryTool.run(["restore", root.path]))
    }

    func testRelativePathAgreesAcrossASymlinkedParent() throws {
        // The folder is named through one spelling and the file through the
        // resolved one, as `/tmp` and `/private/tmp` (or `/var` and
        // `/private/var`) are on macOS.
        let realFolder = container.appendingPathComponent("real/lib", isDirectory: true)
        let file = realFolder.appendingPathComponent("2019/08/03/a.jpg")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([0]).write(to: file)
        let link = container.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: realFolder.deletingLastPathComponent())
        let folderThroughLink = link.appendingPathComponent("lib")

        XCTAssertEqual(SampleLibraryTool.relativePath(of: file, in: folderThroughLink), "2019/08/03/a.jpg")
        XCTAssertEqual(SampleLibraryTool.relativePath(of: file, in: URL(fileURLWithPath: "/elsewhere")), file.path)
    }

    // MARK: - Helpers

    private func relativePath(_ path: String) -> String {
        let resolvedRoot = root.resolvingSymlinksInPath().path + "/"
        let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        return resolved.hasPrefix(resolvedRoot) ? String(resolved.dropFirst(resolvedRoot.count)) : path
    }

    private func isDirectory(_ url: URL) -> Bool {
        var flag: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &flag) && flag.boolValue
    }

    private func cameraModel(at url: URL) -> String? {
        guard
            let source = CGImageSourceCreateWithURL(url as CFURL, nil),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        else {
            return nil
        }
        return tiff[kCGImagePropertyTIFFModel] as? String
    }

    private func sidecarTakenTime(_ url: URL, title: String) throws -> Date {
        let object = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any], url.path
        )
        XCTAssertEqual(object["title"] as? String, title)
        let taken = try XCTUnwrap(object["photoTakenTime"] as? [String: Any])
        let seconds = try XCTUnwrap(taken["timestamp"] as? String, "timestamp is a string, as Google writes it")
        return Date(timeIntervalSince1970: try XCTUnwrap(TimeInterval(seconds)))
    }

    private func utc(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
        WallClock(year: year, month: month, day: day, hour: hour, minute: minute, offsetSeconds: 0).date
    }

    private func writePlainJPEG(to url: URL) throws {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        context.setFillColor(red: 0.2, green: 0.4, blue: 0.6, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
        let image = try XCTUnwrap(context.makeImage())
        let destination = try XCTUnwrap(
            CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
        )
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
    }
}
