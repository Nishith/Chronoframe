import Foundation
import XCTest
@testable import ChronoframeCore

/// Live-path twins of the tests of `CopyPlanBuilder.build` and of the `DestinationIndexSnapshot`
/// builders, which the app never runs (chronoframe-planning#100). The planner the app runs
/// numbers files and indexes the destination with its own code, so the same rules are checked
/// here on real folders through `planAsync`.
final class LivePathPlannerNamingTests: XCTestCase {
    private var root: URL!
    private var source: URL!
    private var destination: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("LivePathPlannerNaming-\(UUID().uuidString)", isDirectory: true)
        source = root.appendingPathComponent("source", isDirectory: true)
        destination = root.appendingPathComponent("dest", isDirectory: true)
        for folder in [source!, destination!] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
    }

    override func tearDownWithError() throws {
        if let root {
            try? FileManager.default.removeItem(at: root)
        }
        root = nil
        try super.tearDownWithError()
    }

    // MARK: - Pairs (INV-37)

    // AGENTS-INVARIANT: 37
    func testRawAndJpegPartnersShareOneSequenceAndKeepOtherNumbersApart() async throws {
        for name in ["IMG_0001.JPG", "IMG_0002.JPG", "IMG_0001.CR3", "IMG_0003.DNG", "IMG_0003.HEIC"] {
            try write(name, to: source, "trip/\(name)")
        }
        let day = ["IMG_0001.JPG", "IMG_0002.JPG", "IMG_0001.CR3", "IMG_0003.DNG", "IMG_0003.HEIC"]

        let result = try await plan(dates: Dictionary(uniqueKeysWithValues: day.map { ($0, "2024-06-15") }))

        XCTAssertEqual(names(in: result), [
            "IMG_0001.CR3": "2024-06-15_001.CR3",
            "IMG_0001.JPG": "2024-06-15_001.JPG",
            "IMG_0002.JPG": "2024-06-15_002.JPG",
            "IMG_0003.DNG": "2024-06-15_003.DNG",
            "IMG_0003.HEIC": "2024-06-15_003.HEIC",
        ])
        XCTAssertEqual(result.counts.newCount, 5, "sharing a number never drops a file")
    }

    // AGENTS-INVARIANT: 37
    func testFilesThatAreNotARawPairKeepTheirOwnNumbers() async throws {
        let paths = ["a/IMG_1.JPG", "a/IMG_1.HEIC", "b/IMG_2.CR2", "c/IMG_2.JPG", "a/IMG_3.NEF", "a/IMG_3.MOV"]
        for path in paths {
            try write(path, to: source, path)
        }
        let allNames = paths.map { ($0 as NSString).lastPathComponent }

        let result = try await plan(dates: Dictionary(uniqueKeysWithValues: allNames.map { ($0, "2024-06-15") }))

        let stems = result.copyJobs.map { URL(fileURLWithPath: $0.destinationPath).deletingPathExtension().lastPathComponent }
        XCTAssertEqual(stems.sorted(), (1...6).map { String(format: "2024-06-15_%03d", $0) })
    }

    /// Two names that differ only by case can't both exist on a case-insensitive volume, so
    /// these go to the allocator the planner numbers with rather than through a folder.
    // AGENTS-INVARIANT: 37
    // AGENTS-INVARIANT: 1
    func testPartnersWithTheSameExtensionNeverShareANumber() {
        var allocator = PairedSequenceAllocator()
        let paths = ["/source/a/IMG_1.CR3", "/source/a/IMG_1.JPG", "/source/a/IMG_1.jpg", "/source/a/IMG_1.HEIC"]
        paths.forEach { allocator.noteCandidate(sourcePath: $0, dateBucket: "2024-06-15") }
        allocator.startDay(dateBucket: "2024-06-15", firstSequence: 1)

        XCTAssertEqual(paths.map { allocator.sequence(for: $0) }, [1, 1, 2, 1])
        XCTAssertEqual(allocator.lastAssignedSequence, 2)
    }

    // AGENTS-INVARIANT: 37
    func testPartnersOnDifferentDaysAreNumberedPerDay() async throws {
        for name in ["IMG_1.CR3", "IMG_1.JPG", "IMG_1.HEIC"] {
            try write(name, to: source, "a/\(name)")
        }

        let result = try await plan(dates: [
            "IMG_1.CR3": "2024-06-15", "IMG_1.JPG": "2024-06-16", "IMG_1.HEIC": "2024-06-16",
        ])

        XCTAssertEqual(relativeDestinations(result), [
            "2024/06/15/2024-06-15_001.CR3",
            "2024/06/16/2024-06-16_001.HEIC",
            "2024/06/16/2024-06-16_002.JPG",
        ])
    }

    // MARK: - Sequences and duplicates

    func testSequenceContinuesAfterTheDestinationAndRoutesDuplicates() async throws {
        try write("old primary", to: destination, "2024/02/14/2024-02-14_002.jpg")
        try write("old duplicate", to: destination, "Duplicate/2024/02/14/2024-02-14_003.jpg")
        try write("first", to: source, "IMG_20240214_080000.jpg")
        try write("second", to: source, "IMG_20240214_080100.jpg")
        try write("first", to: source, "VID_20240214_080200.mov")

        let result = try await plan()

        XCTAssertEqual(relativeDestinations(result), [
            "2024/02/14/2024-02-14_003.jpg",
            "2024/02/14/2024-02-14_004.jpg",
            "Duplicate/2024/02/14/2024-02-14_004.mov",
        ])
        XCTAssertEqual(result.counts.newCount, 2)
        XCTAssertEqual(result.counts.duplicateCount, 1)
        XCTAssertEqual(result.warningMessages, [])
    }

    func testExistingFileIsSkippedAndUnknownDatesGoToTheirOwnFolder() async throws {
        try write("already there", to: destination, "2024/01/03/2024-01-03_001.jpg")
        try write("already there", to: source, "IMG_20240103_010101.jpg")
        try write("alpha", to: source, "IMG_20240102_101010.jpg")
        try write("alpha", to: source, "VID_20240102_121212.mov")
        try write("no date", to: source, "orphan.mov")

        let result = try await plan()

        XCTAssertEqual(result.counts.alreadyInDestinationCount, 1)
        XCTAssertEqual(result.counts.newCount, 2)
        XCTAssertEqual(result.counts.duplicateCount, 1)
        XCTAssertEqual(relativeDestinations(result), [
            "2024/01/02/2024-01-02_001.jpg",
            "Duplicate/2024/01/02/2024-01-02_001.mov",
            "Unknown_Date/Unknown_001.mov",
        ])
        XCTAssertEqual(result.dateHistogram.map(\.key), ["2024-01", "Unknown"])
    }

    func testDayPastItsWidthWarnsAndWidens() async throws {
        try write("old", to: destination, "2024/02/14/2024-02-14_999.jpg")
        try write("new", to: source, "IMG_20240214_230000.jpg")

        let result = try await plan()

        XCTAssertEqual(relativeDestinations(result), ["2024/02/14/2024-02-14_1000.jpg"])
        XCTAssertEqual(result.warningMessages, ["Sequence overflow on dates (>999 files/day): 2024-02-14"])
        XCTAssertEqual(result.infoMessages, [])
    }

    func testAnAlreadyWideDayDoesNotWarn() async throws {
        try write("old", to: destination, "2024/02/14/2024-02-14_1000.jpg")
        try write("new", to: source, "IMG_20240214_230000.jpg")

        let result = try await plan()

        XCTAssertEqual(relativeDestinations(result), ["2024/02/14/2024-02-14_1001.jpg"])
        XCTAssertEqual(result.warningMessages, [])
        XCTAssertEqual(result.infoMessages, [])
    }

    func testCrowdedNewDayUsesFourDigitsAndSaysSo() async throws {
        for index in 1...1_001 {
            try write("\(index)", to: source, String(format: "IMG_20260419_%06d.jpg", index))
        }

        let result = try await plan()

        let destinations = result.copyJobs.map(\.destinationPath).sorted()
        XCTAssertEqual(destinations.first.map(fileName), "2026-04-19_0001.jpg")
        XCTAssertEqual(destinations.last.map(fileName), "2026-04-19_1001.jpg")
        XCTAssertEqual(destinations.count, 1_001)
        XCTAssertEqual(result.warningMessages, [])
        XCTAssertEqual(result.infoMessages, ["Day 2026-04-19: 1,001 files — using 4-digit sequence numbers."])
        XCTAssertEqual(result.dateHistogram.map(\.plannedCount), [1_001])
    }

    func testCrowdedDuplicateFolderUsesFourDigits() async throws {
        for index in 0...1_000 {
            try write("same", to: source, String(format: "IMG_20260419_%06d.jpg", index))
        }

        let result = try await plan()

        let duplicates = result.transfers.filter(\.isDuplicate).map(\.destinationPath).sorted()
        XCTAssertEqual(result.counts.newCount, 1)
        XCTAssertEqual(result.counts.duplicateCount, 1_000)
        XCTAssertEqual(duplicates.first.map(fileName), "2026-04-19_0001.jpg")
        XCTAssertEqual(duplicates.last.map(fileName), "2026-04-19_1000.jpg")
        XCTAssertEqual(result.warningMessages, [])
    }

    func testUnreadableFileIsCountedAndNotPlanned() async throws {
        try write("good", to: source, "IMG_20240301_010101.jpg")
        let unreadable = source.appendingPathComponent("IMG_20240301_020202.jpg")
        try write("locked", to: source, "IMG_20240301_020202.jpg")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: unreadable.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: unreadable.path) }

        let result = try await plan()

        XCTAssertEqual(result.counts.hashErrorCount, 1)
        XCTAssertEqual(relativeDestinations(result), ["2024/03/01/2024-03-01_001.jpg"])
    }

    func testTimestampSizedSequenceContinues() async throws {
        try write("old", to: destination, "2024/05/01/2024-05-01_20240501123456.jpg")
        try write("new", to: source, "IMG_20240501_010101.jpg")

        let result = try await plan()

        XCTAssertEqual(relativeDestinations(result), ["2024/05/01/2024-05-01_20240501123457.jpg"])
    }

    func testAbsurdSequenceNumbersNeverOverflow() async throws {
        let limit = 999_999_999_999_999_999
        try write("max", to: destination, "2024/05/01/2024-05-01_\(Int.max).jpg")
        try write("max duplicate", to: destination, "Duplicate/2024/05/01/2024-05-01_\(Int.max).jpg")
        try write("tracked", to: destination, "2024/05/02/2024-05-02_\(limit).jpg")
        try write("ignored", to: destination, "2024/05/03/2024-05-03_\(limit + 1).jpg")
        try write("a", to: source, "IMG_20240501_010101.jpg")
        try write("b", to: source, "IMG_20240501_020202.jpg")
        try write("a", to: source, "IMG_20240501_030303.jpg")
        try write("c", to: source, "IMG_20240502_010101.jpg")
        try write("d", to: source, "IMG_20240503_010101.jpg")

        let result = try await plan()

        XCTAssertEqual(relativeDestinations(result), [
            "2024/05/01/2024-05-01_001.jpg",
            "2024/05/01/2024-05-01_002.jpg",
            "2024/05/02/2024-05-02_\(limit + 1).jpg",
            "2024/05/03/2024-05-03_001.jpg",
            "Duplicate/2024/05/01/2024-05-01_001.jpg",
        ])
    }

    // MARK: - What the destination index counts

    func testOnlyNamesWithASequenceCountTowardsIt() async throws {
        try write("plain", to: destination, "2024/01/01/photo_without_sequence.jpg")
        try write("suffixed", to: destination, "2024/01/01/2024-01-01_007_canon.jpg")
        try write("unknown duplicate", to: destination, "Duplicate/Unknown_Date/Unknown_042_canon.jpg")
        try write("new", to: source, "IMG_20240101_010101.jpg")
        try write("twin", to: source, "a.mov")
        try write("twin", to: source, "b.mov")

        let result = try await plan()

        XCTAssertEqual(relativeDestinations(result), [
            "2024/01/01/2024-01-01_008.jpg",
            "Duplicate/Unknown_Date/Unknown_043.mov",
            "Unknown_Date/Unknown_001.mov",
        ])
    }

    /// The destination itself sits in folders named "Duplicate"; only the folder directly
    /// inside it holds duplicates, and an existing primary copy wins over its duplicate.
    func testOnlyTheDestinationsOwnDuplicateFolderCountsAsDuplicates() async throws {
        destination = root.appendingPathComponent("Duplicate/Duplicate", isDirectory: true)
        // Named to be indexed before the primary copy of the same content.
        try write("both", to: destination, "Duplicate/2024/05/01/2024-05-01_002.jpg")
        try write("both", to: destination, "Events/2024-05-01_004.jpg")
        try write("event folder", to: destination, "2024/May/Duplicate/2024-05-03_007.jpg")
        try write("flat", to: destination, "Duplicate/2024-05-04_005.jpg")
        try write("both", to: source, "IMG_20240501_000000.jpg")
        try write("one", to: source, "IMG_20240501_010101.jpg")
        try write("one", to: source, "IMG_20240501_020202.jpg")
        try write("three", to: source, "IMG_20240503_010101.jpg")
        try write("four", to: source, "IMG_20240504_010101.jpg")
        try write("four", to: source, "IMG_20240504_020202.jpg")

        let result = try await plan()

        XCTAssertEqual(relativeDestinations(result), [
            "2024/05/01/2024-05-01_005.jpg",
            "2024/05/03/2024-05-03_008.jpg",
            "2024/05/04/2024-05-04_001.jpg",
            "Duplicate/2024/05/01/2024-05-01_003.jpg",
            "Duplicate/2024/05/04/2024-05-04_006.jpg",
        ])
        let existing = result.previewReviewItems.first { $0.status == .alreadyInDestination }?.plannedDestinationPath
        XCTAssertTrue(existing?.hasSuffix("/Events/2024-05-01_004.jpg") == true, "\(existing ?? "none")")
    }

    func testSourceCacheRowsNeverCountAsDestinationFiles() async throws {
        let database = try OrganizerDatabase(url: destination.appendingPathComponent(".organize_cache.db"))
        try database.saveCacheRecords([FileCacheRecord(
            namespace: .source, path: "/src/2024-01-01_007.jpg",
            identity: FileIdentity(size: 1, digest: "a"), size: 1, modificationTime: 0
        )])
        database.close()
        try write("new", to: source, "IMG_20240101_010101.jpg")

        let result = try await plan()

        XCTAssertEqual(relativeDestinations(result), ["2024/01/01/2024-01-01_001.jpg"])
    }

    // MARK: - Helpers

    private func write(_ contents: String, to folder: URL, _ relativePath: String) throws {
        let url = folder.appendingPathComponent(relativePath)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(contents.utf8).write(to: url)
    }

    /// Plans with dates read from file names, or from `dates` (file name to yyyy-MM-dd) for
    /// names that carry none. Nothing falls back to the file system's own dates.
    private func plan(dates: [String: String] = [:]) async throws -> DryRunPlanningResult {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        let resolved = dates.compactMapValues { formatter.date(from: "\($0) 12:00") }
        let planner = DryRunPlanner(dateResolver: FileDateResolver(metadataReader: NamedDateReader(dates: resolved)))
        return try await planner.planAsync(sourceRoot: source, destinationRoot: destination)
    }

    private func fileName(_ path: String) -> String {
        (path as NSString).lastPathComponent
    }

    private func names(in result: DryRunPlanningResult) -> [String: String] {
        Dictionary(uniqueKeysWithValues: result.copyJobs.map { (fileName($0.sourcePath), fileName($0.destinationPath)) })
    }

    private func relativeDestinations(_ result: DryRunPlanningResult) -> [String] {
        // From the unique temp folder's name, so /var against /private/var doesn't matter.
        let prefix = "/\(root.lastPathComponent)\(destination.path.dropFirst(root.path.count))/"
        return result.copyJobs.map { job in
            guard let range = job.destinationPath.range(of: prefix) else { return job.destinationPath }
            return String(job.destinationPath[range.upperBound...])
        }.sorted()
    }
}

private struct NamedDateReader: MediaMetadataDateReading {
    let dates: [String: Date]

    func photoMetadataDate(at url: URL) -> Date? { dates[url.lastPathComponent] }
    func videoMetadataResolvedDate(at url: URL, isCancelled: @escaping @Sendable () -> Bool) -> PhotoMetadataDate? {
        dates[url.lastPathComponent].map { PhotoMetadataDate(date: $0, bucketTimeZoneOffsetSeconds: nil) }
    }
    func fileSystemCreationDate(at url: URL) -> Date? { nil }
    func fileSystemModificationDate(at url: URL) -> Date? { nil }
}
