import Foundation
import XCTest
@testable import ChronoframeCore

/// INV-37: a RAW file and its JPEG/HEIC partner (same source folder, same base name)
/// keep one shared base name in the organized library, so Deduplicate still sees
/// them as a pair (INV-14) after Organize.
class ChronoframeCorePairedSequenceTests: XCTestCase {
    private var temporaryDirectoryURL: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        temporaryDirectoryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("ChronoframeCorePairedSequenceTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporaryDirectoryURL, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let temporaryDirectoryURL {
            try? FileManager.default.removeItem(at: temporaryDirectoryURL)
        }
        temporaryDirectoryURL = nil
        try super.tearDownWithError()
    }

    // MARK: - CopyPlanBuilder

    // AGENTS-INVARIANT: 37
    func testRawAndJpegPartnersShareOneSequenceInEitherOrder() {
        let result = CopyPlanBuilder.build(
            sourceFiles: [
                candidate("/source/trip/IMG_0001.JPG", identity: "1_a"),
                candidate("/source/trip/IMG_0002.JPG", identity: "1_b"),
                candidate("/source/trip/IMG_0001.CR3", identity: "1_c"),
                candidate("/source/trip/IMG_0003.DNG", identity: "1_d"),
                candidate("/source/trip/IMG_0003.HEIC", identity: "1_e"),
            ],
            destinationSnapshot: emptySnapshot(),
            destinationRoot: "/dest"
        )

        XCTAssertEqual(
            result.copyJobs.map(\.destinationPath),
            [
                "/dest/2024/06/15/2024-06-15_001.JPG",
                "/dest/2024/06/15/2024-06-15_002.JPG",
                "/dest/2024/06/15/2024-06-15_001.CR3",
                "/dest/2024/06/15/2024-06-15_003.DNG",
                "/dest/2024/06/15/2024-06-15_003.HEIC",
            ]
        )
        XCTAssertEqual(result.sequenceState.primaryByDate["2024-06-15"], 3)
        XCTAssertEqual(result.counts.newCount, 5, "sharing a number never drops a file")
    }

    // AGENTS-INVARIANT: 37
    func testFilesThatAreNotARawPairKeepTheirOwnNumbers() {
        let result = CopyPlanBuilder.build(
            sourceFiles: [
                // Same base name, no RAW: not a pair.
                candidate("/source/a/IMG_1.JPG", identity: "2_a"),
                candidate("/source/a/IMG_1.HEIC", identity: "2_b"),
                // Same base name in another folder: not a pair.
                candidate("/source/b/IMG_2.CR2", identity: "2_c"),
                candidate("/source/c/IMG_2.JPG", identity: "2_d"),
                // A RAW and a video with the same name: not a pair.
                candidate("/source/a/IMG_3.NEF", identity: "2_e"),
                candidate("/source/a/IMG_3.MOV", identity: "2_f"),
            ],
            destinationSnapshot: emptySnapshot(),
            destinationRoot: "/dest"
        )

        XCTAssertEqual(
            result.copyJobs.map { URL(fileURLWithPath: $0.destinationPath).deletingPathExtension().lastPathComponent },
            ["2024-06-15_001", "2024-06-15_002", "2024-06-15_003", "2024-06-15_004", "2024-06-15_005", "2024-06-15_006"]
        )
    }

    // AGENTS-INVARIANT: 37
    // AGENTS-INVARIANT: 1
    func testTwoPartnersWithTheSameExtensionNeverShareAName() {
        // Possible on a case-sensitive volume: IMG_1.JPG and IMG_1.jpg beside IMG_1.CR3.
        let result = CopyPlanBuilder.build(
            sourceFiles: [
                candidate("/source/a/IMG_1.CR3", identity: "3_a"),
                candidate("/source/a/IMG_1.JPG", identity: "3_b"),
                candidate("/source/a/IMG_1.jpg", identity: "3_c"),
            ],
            destinationSnapshot: emptySnapshot(),
            destinationRoot: "/dest"
        )

        let names = result.copyJobs.map { URL(fileURLWithPath: $0.destinationPath).lastPathComponent }
        XCTAssertEqual(names, ["2024-06-15_001.CR3", "2024-06-15_001.JPG", "2024-06-15_002.jpg"])
        XCTAssertEqual(Set(names.map { $0.lowercased() }).count, names.count, "no two destinations may differ only by case")
    }

    // AGENTS-INVARIANT: 37
    func testPartnersOnDifferentDaysAreNumberedPerDay() {
        let result = CopyPlanBuilder.build(
            sourceFiles: [
                candidate("/source/a/IMG_1.CR3", identity: "4_a", date: "2024-06-15"),
                candidate("/source/a/IMG_1.JPG", identity: "4_b", date: "2024-06-16"),
            ],
            destinationSnapshot: emptySnapshot(),
            destinationRoot: "/dest"
        )

        XCTAssertEqual(
            result.copyJobs.map(\.destinationPath),
            ["/dest/2024/06/15/2024-06-15_001.CR3", "/dest/2024/06/16/2024-06-16_001.JPG"]
        )
    }

    // AGENTS-INVARIANT: 37
    // AGENTS-INVARIANT: 1
    func testASameExtensionPartnerDoesNotMakeALaterPartnerJoinIt() {
        // IMG_1.jpg (case-sensitive volume) must not steal the shared entry: the HEIC pairs with the RAW.
        let result = CopyPlanBuilder.build(
            sourceFiles: [
                candidate("/source/a/IMG_1.CR3", identity: "5_a"),
                candidate("/source/a/IMG_1.JPG", identity: "5_b"),
                candidate("/source/a/IMG_1.jpg", identity: "5_c"),
                candidate("/source/a/IMG_1.HEIC", identity: "5_d"),
            ],
            destinationSnapshot: emptySnapshot(),
            destinationRoot: "/dest"
        )

        XCTAssertEqual(
            result.copyJobs.map { URL(fileURLWithPath: $0.destinationPath).lastPathComponent },
            ["2024-06-15_001.CR3", "2024-06-15_001.JPG", "2024-06-15_002.jpg", "2024-06-15_001.HEIC"]
        )
        XCTAssertEqual(result.sequenceState.primaryByDate["2024-06-15"], 2)
    }

    // AGENTS-INVARIANT: 37
    func testPartnersStayApartWhenTheirRawIsFiledOnAnotherDay() {
        let result = CopyPlanBuilder.build(
            sourceFiles: [
                candidate("/source/a/IMG_1.CR3", identity: "6_a", date: "2024-06-15"),
                candidate("/source/a/IMG_1.JPG", identity: "6_b", date: "2024-06-16"),
                candidate("/source/a/IMG_1.HEIC", identity: "6_c", date: "2024-06-16"),
            ],
            destinationSnapshot: emptySnapshot(),
            destinationRoot: "/dest"
        )

        XCTAssertEqual(
            result.copyJobs.map(\.destinationPath),
            [
                "/dest/2024/06/15/2024-06-15_001.CR3",
                "/dest/2024/06/16/2024-06-16_001.JPG",
                "/dest/2024/06/16/2024-06-16_002.HEIC",
            ]
        )
    }

    // AGENTS-INVARIANT: 37
    func testSharedPairsSizeTheSequenceWidthByDistinctNumbers() {
        // Existing _995 plus three RAW+JPEG pairs use 996...998: still 3 digits, no overflow.
        let result = CopyPlanBuilder.build(
            sourceFiles: (1...3).flatMap { index in
                [
                    candidate("/source/a/IMG_\(index).CR3", identity: "7_r\(index)"),
                    candidate("/source/a/IMG_\(index).JPG", identity: "7_j\(index)"),
                ]
            },
            destinationSnapshot: DestinationIndexSnapshot(
                pathsByIdentity: [:],
                sequenceState: SequenceCounterState(primaryByDate: ["2024-06-15": 995], duplicatesByDate: [:])
            ),
            destinationRoot: "/dest"
        )

        XCTAssertEqual(
            result.copyJobs.map { URL(fileURLWithPath: $0.destinationPath).lastPathComponent },
            [
                "2024-06-15_996.CR3", "2024-06-15_996.JPG",
                "2024-06-15_997.CR3", "2024-06-15_997.JPG",
                "2024-06-15_998.CR3", "2024-06-15_998.JPG",
            ]
        )
        XCTAssertEqual(result.warningMessages, [])
        XCTAssertEqual(result.infoMessages, [])
    }

    // MARK: - DryRunPlanner (both paths), then Deduplicate's pair detector

    // AGENTS-INVARIANT: 37
    // AGENTS-INVARIANT: 14
    func testPlannerKeepsARawPairTogetherSoDeduplicateStillPairsIt() async throws {
        let (sourceRoot, destinationRoot) = try writePairSource()

        let serial = try planOnSelectedPath(DryRunPlanner(), sourceRoot: sourceRoot, destinationRoot: destinationRoot)
        let async = try await DryRunPlanner().planAsync(sourceRoot: sourceRoot, destinationRoot: destinationRoot)

        for result in [serial, async] {
            let destinations = result.copyJobs.map(\.destinationPath)
            func stem(ofSourceNamed name: String) throws -> String {
                let job = try XCTUnwrap(result.copyJobs.first { $0.sourcePath.hasSuffix(name) })
                return URL(fileURLWithPath: job.destinationPath).deletingPathExtension().lastPathComponent
            }
            XCTAssertEqual(destinations.count, 3)
            XCTAssertEqual(try stem(ofSourceNamed: "103000.CR3"), try stem(ofSourceNamed: "103000.JPG"))
            XCTAssertNotEqual(try stem(ofSourceNamed: "103001.JPG"), try stem(ofSourceNamed: "103000.JPG"))

            let pairs = await DeduplicatePairDetector.detectPairs(in: destinations, includeLivePhotos: false)
            let rawDestination = try XCTUnwrap(destinations.first { $0.hasSuffix(".CR3") })
            XCTAssertEqual(pairs[rawDestination]?.kind, .rawJpeg, "the organized RAW and JPEG must still be a pair")
            XCTAssertEqual(Set(pairs.keys).count, 2)
        }
    }

    // AGENTS-INVARIANT: 37
    func testPlannerSizesWidthByDistinctNumbersOnBothPaths() async throws {
        let sourceRoot = temporaryDirectoryURL.appendingPathComponent("width-source", isDirectory: true)
        let destinationRoot = temporaryDirectoryURL.appendingPathComponent("width-dest", isDirectory: true)
        try FileManager.default.createDirectory(at: destinationRoot, withIntermediateDirectories: true)
        let existing = destinationRoot.appendingPathComponent("2024/06/15/2024-06-15_995.jpg")
        try FileManager.default.createDirectory(at: existing.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("existing".utf8).write(to: existing)
        for index in 0..<3 {
            for ext in ["JPG", "CR3"] {
                let url = sourceRoot.appendingPathComponent("trip/IMG_20240615_10300\(index).\(ext)")
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data("\(index)-\(ext)".utf8).write(to: url)
            }
        }

        let serial = try planOnSelectedPath(DryRunPlanner(), sourceRoot: sourceRoot, destinationRoot: destinationRoot)
        let async = try await DryRunPlanner().planAsync(sourceRoot: sourceRoot, destinationRoot: destinationRoot)

        for result in [serial, async] {
            let stems = Set(result.copyJobs.map {
                URL(fileURLWithPath: $0.destinationPath).deletingPathExtension().lastPathComponent
            })
            XCTAssertEqual(stems, ["2024-06-15_996", "2024-06-15_997", "2024-06-15_998"])
            XCTAssertEqual(result.warningMessages, [])
            XCTAssertEqual(result.infoMessages, [])
        }
    }

    // MARK: - Helpers

    private func writePairSource() throws -> (URL, URL) {
        let sourceRoot = temporaryDirectoryURL.appendingPathComponent("source", isDirectory: true)
        let destinationRoot = temporaryDirectoryURL.appendingPathComponent("dest", isDirectory: true)
        try FileManager.default.createDirectory(at: destinationRoot, withIntermediateDirectories: true)
        // Filename dates put all three on 2024-06-15; the lone JPEG sorts between the pair.
        for (name, contents) in [
            ("IMG_20240615_103000.JPG", "pair-jpeg"),
            ("IMG_20240615_103001.JPG", "lone-jpeg"),
            ("IMG_20240615_103000.CR3", "pair-raw"),
        ] {
            let url = sourceRoot.appendingPathComponent("trip/\(name)")
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(contents.utf8).write(to: url)
        }
        return (sourceRoot, destinationRoot)
    }

    private func emptySnapshot() -> DestinationIndexSnapshot {
        DestinationIndexSnapshot(
            pathsByIdentity: [:],
            sequenceState: SequenceCounterState(primaryByDate: [:], duplicatesByDate: [:])
        )
    }

    private func candidate(_ path: String, identity: String, date: String = "2024-06-15") -> PlanningFileCandidate {
        PlanningFileCandidate(
            sourcePath: path,
            identity: FileIdentity(rawValue: identity),
            capturedAt: Self.dayFormatter.date(from: date)
        )
    }

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()
}

extension ChronoframeCorePairedSequenceTests {
    // AGENTS-INVARIANT: 37
    func testReview21PartialMonthPair() throws {
        let (source, destination) = try writePairSource()
        let planner = DryRunPlanner()
        let initial = try planOnSelectedPath(planner, sourceRoot: source, destinationRoot: destination)
        let chosen = FreeMonthBatchPlanner.select(from: initial, monthKey: "2024-06", limit: 1)
        XCTAssertTrue(chosen.isEmpty, "One place cannot fit the first pair")
        let pair = FreeMonthBatchPlanner.select(from: initial, monthKey: "2024-06", limit: 2)
        XCTAssertEqual(pair.count, 2)
        XCTAssertTrue(pair.allSatisfy { $0.sourcePath.contains("103000") })
        XCTAssertEqual(Set(pair.map { URL(fileURLWithPath: $0.destinationPath).deletingPathExtension() }).count, 1)
    }
}

/// The same tests through the entry points the app uses (LivePathSupport.swift).
final class ChronoframeCorePairedSequenceLivePathTests: ChronoframeCorePairedSequenceTests {}
