import Foundation
import XCTest
@testable import ChronoframeCore

final class ChronoframeCoreCopyPlanTests: XCTestCase {
    func testBuildMatchesSequenceReuseAndDuplicateRouting() {
        let destinationSnapshot = DestinationIndexSnapshot(
            pathsByIdentity: [:],
            sequenceState: SequenceCounterState(
                primaryByDate: ["2024-02-14": 2],
                duplicatesByDate: ["2024-02-14": 3]
            )
        )

        let result = CopyPlanBuilder.build(
            sourceFiles: [
                candidate("/source/batch/IMG_20240214_080000.jpg", identity: "7_hash_a", date: "2024-02-14"),
                candidate("/source/batch/IMG_20240214_080100.jpg", identity: "7_hash_b", date: "2024-02-14"),
                candidate("/source/batch/VID_20240214_080200.mov", identity: "7_hash_a", date: "2024-02-14"),
            ],
            destinationSnapshot: destinationSnapshot,
            destinationRoot: "/dest"
        )

        XCTAssertEqual(
            result.transfers.map(\.destinationPath),
            [
                "/dest/2024/02/14/2024-02-14_003.jpg",
                "/dest/2024/02/14/2024-02-14_004.jpg",
                "/dest/Duplicate/2024/02/14/2024-02-14_004.mov",
            ]
        )
        XCTAssertEqual(result.counts.newCount, 2)
        XCTAssertEqual(result.counts.duplicateCount, 1)
        XCTAssertEqual(result.warningMessages, [])
        XCTAssertEqual(result.sequenceState.primaryByDate["2024-02-14"], 4)
        XCTAssertEqual(result.sequenceState.duplicatesByDate["2024-02-14"], 4)
    }

    func testBuildSkipsExistingDestinationAndRoutesUnknownDateDuplicates() {
        let existingIdentity = FileIdentity(rawValue: "5_hash_existing")!
        let destinationSnapshot = DestinationIndexSnapshot(
            pathsByIdentity: [existingIdentity: "/dest/2024/01/03/2024-01-03_001.jpg"],
            sequenceState: SequenceCounterState(
                primaryByDate: ["Unknown_Date": 0],
                duplicatesByDate: [:]
            )
        )

        let result = CopyPlanBuilder.build(
            sourceFiles: [
                candidate("/source/camera/IMG_20240103_010101.jpg", identity: "5_hash_existing", date: "2024-01-03"),
                candidate("/source/camera/IMG_20240102_101010.jpg", identity: "5_hash_alpha", date: "2024-01-02"),
                candidate("/source/misc/orphan.mov", identity: "13_hash_unknown", date: nil),
                candidate("/source/camera/VID_20240102_121212.mov", identity: "5_hash_alpha", date: "2024-01-02"),
            ],
            destinationSnapshot: destinationSnapshot,
            destinationRoot: "/dest"
        )

        XCTAssertEqual(result.counts.alreadyInDestinationCount, 1)
        XCTAssertEqual(result.counts.newCount, 2)
        XCTAssertEqual(result.counts.duplicateCount, 1)
        XCTAssertEqual(result.transfers.map(\.destinationPath), [
            "/dest/2024/01/02/2024-01-02_001.jpg",
            "/dest/Unknown_Date/Unknown_001.mov",
            "/dest/Duplicate/2024/01/02/2024-01-02_001.mov",
        ])
    }

    func testBuildEmitsOverflowWarningAndWidensSequence() {
        let destinationSnapshot = DestinationIndexSnapshot(
            pathsByIdentity: [:],
            sequenceState: SequenceCounterState(primaryByDate: ["2024-02-14": 999], duplicatesByDate: [:])
        )

        let result = CopyPlanBuilder.build(
            sourceFiles: [
                candidate("/source/batch/IMG_20240214_230000.jpg", identity: "12_hash_overflow", date: "2024-02-14"),
            ],
            destinationSnapshot: destinationSnapshot,
            destinationRoot: "/dest"
        )

        XCTAssertEqual(result.transfers.map(\.destinationPath), ["/dest/2024/02/14/2024-02-14_1000.jpg"])
        XCTAssertEqual(result.infoMessages, [])
        XCTAssertEqual(
            result.warningMessages,
            ["Sequence overflow on dates (>999 files/day): 2024-02-14"]
        )
    }

    func testBuildUsesWideSequenceForGreenfieldCrowdedDayWithInfo() {
        let result = CopyPlanBuilder.build(
            sourceFiles: (1...1_001).map { index in
                candidate(
                    String(format: "/source/batch/IMG_20260419_%06d.jpg", index),
                    identity: "\(index)_hash_\(index)",
                    date: "2026-04-19"
                )
            },
            destinationSnapshot: DestinationIndexSnapshot(),
            destinationRoot: "/dest"
        )

        let destinations = result.transfers.map(\.destinationPath)
        XCTAssertEqual(destinations.first, "/dest/2026/04/19/2026-04-19_0001.jpg")
        XCTAssertEqual(destinations[998], "/dest/2026/04/19/2026-04-19_0999.jpg")
        XCTAssertEqual(destinations[999], "/dest/2026/04/19/2026-04-19_1000.jpg")
        XCTAssertEqual(destinations.last, "/dest/2026/04/19/2026-04-19_1001.jpg")
        XCTAssertEqual(result.warningMessages, [])
        XCTAssertEqual(
            result.infoMessages,
            ["Day 2026-04-19: 1,001 files — using 4-digit sequence numbers."]
        )
        XCTAssertEqual(result.dateHistogram.map(\.key), ["2026-04"])
        XCTAssertEqual(result.dateHistogram.map(\.plannedCount), [1_001])
    }

    func testBuildDoesNotWarnWhenExistingDateAlreadyUsesWideSequence() {
        let destinationSnapshot = DestinationIndexSnapshot(
            pathsByIdentity: [:],
            sequenceState: SequenceCounterState(primaryByDate: ["2024-02-14": 1_000], duplicatesByDate: [:])
        )

        let result = CopyPlanBuilder.build(
            sourceFiles: [
                candidate("/source/batch/IMG_20240214_230000.jpg", identity: "12_hash_next", date: "2024-02-14"),
            ],
            destinationSnapshot: destinationSnapshot,
            destinationRoot: "/dest"
        )

        XCTAssertEqual(result.transfers.map(\.destinationPath), ["/dest/2024/02/14/2024-02-14_1001.jpg"])
        XCTAssertEqual(result.warningMessages, [])
        XCTAssertEqual(result.infoMessages, [])
    }

    func testBuildUsesWideSequenceForCrowdedDuplicateBucket() {
        let result = CopyPlanBuilder.build(
            sourceFiles: (0...1_000).map { index in
                candidate(
                    String(format: "/source/dup/IMG_20260419_%06d.jpg", index),
                    identity: "5_same_hash",
                    date: "2026-04-19"
                )
            },
            destinationSnapshot: DestinationIndexSnapshot(),
            destinationRoot: "/dest"
        )

        let duplicateDestinations = result.transfers
            .filter(\.isDuplicate)
            .map(\.destinationPath)
        XCTAssertEqual(result.counts.newCount, 1)
        XCTAssertEqual(result.counts.duplicateCount, 1_000)
        XCTAssertEqual(duplicateDestinations.first, "/dest/Duplicate/2026/04/19/2026-04-19_0001.jpg")
        XCTAssertEqual(duplicateDestinations[998], "/dest/Duplicate/2026/04/19/2026-04-19_0999.jpg")
        XCTAssertEqual(duplicateDestinations[999], "/dest/Duplicate/2026/04/19/2026-04-19_1000.jpg")
        XCTAssertEqual(result.warningMessages, [])
        XCTAssertEqual(result.dateHistogram.map(\.key), ["2026-04"])
        XCTAssertEqual(result.dateHistogram.map(\.plannedCount), [1_001])
    }

    func testBuildDateHistogramIncludesTransfersAndSortsUnknownLast() {
        let result = CopyPlanBuilder.build(
            sourceFiles: [
                candidate("/source/feb/IMG_20260201_010101.jpg", identity: "1_hash_feb", date: "2026-02-01"),
                candidate("/source/unknown/orphan.jpg", identity: "1_hash_unknown", date: nil),
                candidate("/source/jan/IMG_20260131_010101.jpg", identity: "1_hash_jan", date: "2026-01-31"),
            ],
            destinationSnapshot: DestinationIndexSnapshot(),
            destinationRoot: "/dest"
        )

        XCTAssertEqual(result.dateHistogram.map(\.key), ["2026-01", "2026-02", "Unknown"])
        XCTAssertEqual(result.dateHistogram.map(\.plannedCount), [1, 1, 1])
        XCTAssertEqual(
            result.dateHistogram.map(\.samplePaths),
            [
                ["/source/jan/IMG_20260131_010101.jpg"],
                ["/source/feb/IMG_20260201_010101.jpg"],
                ["/source/unknown/orphan.jpg"],
            ]
        )
    }

    func testDateHistogramFromDestinationPathsAggregatesByYearMonth() {
        let buckets = CopyPlanBuilder.dateHistogram(
            fromDestinationPaths: [
                "/dest/2026/02/01/2026-02-01_001.jpg",
                "/dest/2026/02/14/2026-02-14_001.mov",
                "/dest/2026/01/31/2026-01-31_001.jpg",
                "/dest/Unknown_Date/Unknown_001.jpg",
                "/dest/Duplicate/2026/02/14/2026-02-14_001.mov",
            ],
            namingRules: .chronoframeDefault
        )

        XCTAssertEqual(
            buckets,
            [
                DateHistogramBucket(key: "2026-01", plannedCount: 1),
                DateHistogramBucket(key: "2026-02", plannedCount: 3),
                DateHistogramBucket(key: "Unknown", plannedCount: 1),
            ]
        )
    }

    func testDateHistogramFromDestinationPathsIgnoresUnrecognizedFilenames() {
        let buckets = CopyPlanBuilder.dateHistogram(
            fromDestinationPaths: [
                "/dest/legacy/random_name.jpg",
                "/dest/2024-bad/notadate_001.jpg",
                "/dest/2024/03/15/2024-03-15_001.jpg",
            ],
            namingRules: .chronoframeDefault
        )

        XCTAssertEqual(
            buckets,
            [DateHistogramBucket(key: "2024-03", plannedCount: 1)]
        )
    }

    func testDateHistogramFromDestinationPathsReturnsEmptyForEmptyInput() {
        let buckets = CopyPlanBuilder.dateHistogram(
            fromDestinationPaths: [String](),
            namingRules: .chronoframeDefault
        )
        XCTAssertEqual(buckets, [])
    }

    func testBuildCountsHashErrorsWithoutPlanningThem() {
        let result = CopyPlanBuilder.build(
            sourceFiles: [
                PlanningFileCandidate(sourcePath: "/source/missing.jpg", identity: nil, capturedAt: nil),
                candidate("/source/good.jpg", identity: "4_hash_ok", date: "2024-03-01"),
            ],
            destinationSnapshot: DestinationIndexSnapshot(),
            destinationRoot: "/dest"
        )

        XCTAssertEqual(result.counts.hashErrorCount, 1)
        XCTAssertEqual(result.transfers.count, 1)
        XCTAssertEqual(result.transfers.first?.destinationPath, "/dest/2024/03/01/2024-03-01_001.jpg")
    }

    func testCopyPlanResultDecodesLegacyPayloadWithMissingOptionalArrays() throws {
        let json = """
        {
          "transfers": [],
          "counts": {
            "alreadyInDestinationCount": 1,
            "newCount": 2,
            "duplicateCount": 3,
            "hashErrorCount": 4
          },
          "sequenceState": {
            "primaryByDate": { "2024-03-01": 2 },
            "duplicatesByDate": { "2024-03-01": 1 }
          }
        }
        """

        let result = try JSONDecoder().decode(CopyPlanResult.self, from: Data(json.utf8))

        XCTAssertEqual(result.transfers, [])
        XCTAssertEqual(result.counts.alreadyInDestinationCount, 1)
        XCTAssertEqual(result.counts.newCount, 2)
        XCTAssertEqual(result.counts.duplicateCount, 3)
        XCTAssertEqual(result.counts.hashErrorCount, 4)
        XCTAssertEqual(result.warningMessages, [])
        XCTAssertEqual(result.infoMessages, [])
        XCTAssertEqual(result.dateHistogram, [])
        XCTAssertEqual(result.sequenceState.primaryByDate, ["2024-03-01": 2])
        XCTAssertEqual(result.sequenceState.duplicatesByDate, ["2024-03-01": 1])
    }

    func testHistogramSamplesPreferNewFilesUpToTwelve() {
        // Exact copies come first in plan order, but a bucket's samples must be
        // new files first; exact copies only top up when fewer than 12 new files exist.
        var transfers: [PlannedTransfer] = []
        for index in 0..<10 {
            transfers.append(transfer("/source/dup\(index).jpg", bucket: "2026-03-05", isDuplicate: true))
        }
        for index in 0..<5 {
            transfers.append(transfer("/source/few\(index).jpg", bucket: "2026-03-05", isDuplicate: false))
        }
        for index in 0..<20 {
            transfers.append(transfer("/source/dup-april\(index).jpg", bucket: "2026-04-01", isDuplicate: true))
        }
        for index in 0..<15 {
            transfers.append(transfer("/source/new-april\(index).jpg", bucket: "2026-04-01", isDuplicate: false))
        }
        for index in 0..<3 {
            transfers.append(transfer("/source/only-dup\(index).jpg", bucket: "2026-05-01", isDuplicate: true))
        }

        let buckets = CopyPlanBuilder.dateHistogram(from: transfers, namingRules: .chronoframeDefault)
        let byKey = Dictionary(uniqueKeysWithValues: buckets.map { ($0.key, $0) })

        // Fewer than 12 new files: all of them, then exact copies to fill up to 12.
        XCTAssertEqual(
            byKey["2026-03"]?.samplePaths,
            (0..<5).map { "/source/few\($0).jpg" } + (0..<7).map { "/source/dup\($0).jpg" }
        )
        // 12 or more new files: only new files, first 12 in plan order.
        XCTAssertEqual(byKey["2026-04"]?.samplePaths, (0..<12).map { "/source/new-april\($0).jpg" })
        // Only exact copies: they are used.
        XCTAssertEqual(byKey["2026-05"]?.samplePaths, (0..<3).map { "/source/only-dup\($0).jpg" })
    }

    func testHistogramCountsUnchangedBySampleRule() {
        var transfers: [PlannedTransfer] = []
        for index in 0..<30 {
            transfers.append(transfer("/source/a\(index).jpg", bucket: "2026-03-05", isDuplicate: index % 3 == 0))
        }
        for index in 0..<2 {
            transfers.append(transfer("/source/u\(index).jpg", bucket: "Unknown_Date", isDuplicate: false))
        }

        let buckets = CopyPlanBuilder.dateHistogram(from: transfers, namingRules: .chronoframeDefault)

        XCTAssertEqual(buckets.map(\.key), ["2026-03", "Unknown"])
        XCTAssertEqual(buckets.map(\.plannedCount), [30, 2])
        XCTAssertEqual(buckets.map { $0.samplePaths.count }, [12, 2])
    }

    func testBuildHandlesTimestampSequenceAboveInt32Max() {
        let destinationSnapshot = DestinationIndexSnapshot(
            pathsByIdentity: [:],
            sequenceState: SequenceCounterState(
                primaryByDate: ["2024-05-01": 20_240_501_123_456],
                duplicatesByDate: [:]
            )
        )
        let result = CopyPlanBuilder.build(
            sourceFiles: [
                candidate("/source/IMG_1.jpg", identity: "10_hash_ts", date: "2024-05-01"),
            ],
            destinationSnapshot: destinationSnapshot,
            destinationRoot: "/dest"
        )
        XCTAssertEqual(
            result.transfers.map(\.destinationPath),
            ["/dest/2024/05/01/2024-05-01_20240501123457.jpg"]
        )
        XCTAssertEqual(result.sequenceState.primaryByDate["2024-05-01"], 20_240_501_123_457)
    }

    func testBuildDoesNotOverflowWhenExistingSequenceIsIntMax() {
        let destinationSnapshot = DestinationIndexSnapshot(
            pathsByIdentity: [:],
            sequenceState: SequenceCounterState(
                primaryByDate: ["2024-05-01": Int.max],
                duplicatesByDate: ["2024-05-01": Int.max]
            )
        )
        let result = CopyPlanBuilder.build(
            sourceFiles: [
                candidate("/source/IMG_1.jpg", identity: "10_hash_a", date: "2024-05-01"),
                candidate("/source/IMG_2.jpg", identity: "10_hash_b", date: "2024-05-01"),
                candidate("/source/IMG_1_dup.jpg", identity: "10_hash_a", date: "2024-05-01"),
            ],
            destinationSnapshot: destinationSnapshot,
            destinationRoot: "/dest"
        )
        XCTAssertEqual(result.transfers.count, 3)
        XCTAssertEqual(Set(result.transfers.map(\.destinationPath)).count, 3)
        XCTAssertFalse(result.transfers.contains { $0.destinationPath.contains("_-") })
    }

    func testBuildDoesNotOverflowMidBatchOrOnNegativeExistingSequence() {
        // existingMaxSequence = Int.max - 1 would not overflow +1, but overflows +3 mid-batch.
        let nearMaxSnapshot = DestinationIndexSnapshot(
            pathsByIdentity: [:],
            sequenceState: SequenceCounterState(
                primaryByDate: ["2024-05-01": Int.max - 1, "2024-05-02": -5],
                duplicatesByDate: [:]
            )
        )
        let result = CopyPlanBuilder.build(
            sourceFiles: [
                candidate("/source/a.jpg", identity: "10_hash_a", date: "2024-05-01"),
                candidate("/source/b.jpg", identity: "10_hash_b", date: "2024-05-01"),
                candidate("/source/c.jpg", identity: "10_hash_c", date: "2024-05-01"),
                candidate("/source/d.jpg", identity: "10_hash_d", date: "2024-05-02"),
            ],
            destinationSnapshot: nearMaxSnapshot,
            destinationRoot: "/dest"
        )
        XCTAssertEqual(result.transfers.count, 4)
        XCTAssertEqual(Set(result.transfers.map(\.destinationPath)).count, 4)
        XCTAssertFalse(result.transfers.contains { $0.destinationPath.contains("_-") })
        XCTAssertTrue(result.transfers.contains { $0.destinationPath == "/dest/2024/05/02/2024-05-02_001.jpg" })

        // Boundary check: maxTrackableSequence is tracked; maxTrackableSequence + 1 is ignored.
        let maxTrackable = DestinationIndexSnapshot.maxTrackableSequence
        let tracked = DestinationIndexSnapshot.fromCacheRecords([
            FileCacheRecord(namespace: .destination, path: "/dest/2024/05/01/2024-05-01_\(maxTrackable).jpg", identity: FileIdentity(size: 1, digest: "a"), size: 1, modificationTime: 0),
            FileCacheRecord(namespace: .destination, path: "/dest/2024/05/02/2024-05-02_\(maxTrackable + 1).jpg", identity: FileIdentity(size: 2, digest: "b"), size: 2, modificationTime: 0),
        ])
        XCTAssertEqual(tracked.sequenceState.primaryByDate["2024-05-01"], maxTrackable)
        XCTAssertNil(tracked.sequenceState.primaryByDate["2024-05-02"])
    }

    private func transfer(_ path: String, bucket: String, isDuplicate: Bool) -> PlannedTransfer {
        PlannedTransfer(
            sourcePath: path,
            destinationPath: "/dest/" + (path as NSString).lastPathComponent,
            identity: FileIdentity(size: 1, digest: path),
            dateBucket: bucket,
            isDuplicate: isDuplicate
        )
    }

    private func candidate(_ path: String, identity: String, date: String?) -> PlanningFileCandidate {
        PlanningFileCandidate(
            sourcePath: path,
            identity: FileIdentity(rawValue: identity),
            capturedAt: date.flatMap(Self.dayFormatter.date(from:))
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
