import Foundation
import XCTest
@testable import ChronoframeCore

final class ChronoframeCoreRunOutcomeRecordTests: XCTestCase {
    private var temporaryDirectoryURL: URL!
    private let runID = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
    private let started = Date(timeIntervalSince1970: 1_700_000_000)
    private let finished = Date(timeIntervalSince1970: 1_700_000_060)

    override func setUpWithError() throws {
        try super.setUpWithError()
        temporaryDirectoryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("ChronoframeCoreRunOutcomeRecordTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporaryDirectoryURL, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let temporaryDirectoryURL {
            try? FileManager.default.removeItem(at: temporaryDirectoryURL)
        }
        temporaryDirectoryURL = nil
        try super.tearDownWithError()
    }

    // MARK: - Builder

    func testBuilderGivesEveryPreviewItemExactlyOneOutcome() {
        let input = makeInput(
            previewItems: [
                preview("/src/a.jpg"),
                preview("/src/b.jpg", status: .alreadyInDestination, destination: "/dst/b.jpg"),
                preview("/src/c.jpg", status: .hashError),
                preview("/src/d.jpg"),
                preview("/src/a.jpg"),
            ],
            receiptTransfers: [RevertReceiptTransfer(source: "/src/a.jpg", dest: "/dst/a.jpg", hash: "10_aaa")]
        )

        let record = RunOutcomeRecordBuilder.build(input)

        XCTAssertEqual(record.items.map(\.sourcePath), ["/src/a.jpg", "/src/b.jpg", "/src/c.jpg", "/src/d.jpg"])
        XCTAssertEqual(Set(record.items.map(\.sourcePath)).count, record.items.count)
        XCTAssertEqual(
            record.items.map(\.outcome),
            [.copiedVerified, .alreadyPresent, .unreadable, .unresolved]
        )
        XCTAssertEqual(record.items.map(\.sourceName), ["a.jpg", "b.jpg", "c.jpg", "d.jpg"])
        XCTAssertEqual(record.version, 1)
        XCTAssertEqual(record.scope, .full)
        XCTAssertEqual(record.sourceKind, .folder)
        XCTAssertEqual(record.runID, runID)
    }

    // AGENTS-INVARIANT: 30
    func testReceiptEntryWinsOverJobRow() {
        let input = makeInput(
            previewItems: [preview("/src/a.jpg", identity: "10_preview")],
            jobs: [job("/src/a.jpg", .failed, identity: "10_job")],
            receiptTransfers: [RevertReceiptTransfer(source: "/src/a.jpg", dest: "/dst/2024/a.jpg", hash: "10_receipt")]
        )

        let item = RunOutcomeRecordBuilder.build(input).items[0]

        XCTAssertEqual(item.outcome, .copiedVerified)
        XCTAssertEqual(item.destinationPath, "/dst/2024/a.jpg")
        XCTAssertEqual(item.identityRawValue, "10_receipt")
        XCTAssertNil(item.detail)
    }

    // AGENTS-INVARIANT: 30
    func testCopiedJobWithoutReceiptIsUnresolved() {
        let input = makeInput(
            previewItems: [preview("/src/a.jpg")],
            jobs: [job("/src/a.jpg", .copied)]
        )

        let record = RunOutcomeRecordBuilder.build(input)

        XCTAssertEqual(record.items[0].outcome, .unresolved)
        XCTAssertEqual(record.items[0].detail, "copiedNotInReceipt")
        XCTAssertNil(record.items[0].destinationPath)
        XCTAssertEqual(record.count(.copiedVerified, includingCompanions: true), 0)
    }

    func testPendingJobIsUnresolved() {
        let input = makeInput(
            previewItems: [preview("/src/a.jpg")],
            jobs: [job("/src/a.jpg", .pending)]
        )

        let item = RunOutcomeRecordBuilder.build(input).items[0]

        XCTAssertEqual(item.outcome, .unresolved)
        XCTAssertEqual(item.detail, "pending")
    }

    func testAlreadyPresentCarriesExistingDestination() {
        let input = makeInput(
            previewItems: [preview("/src/a.jpg", status: .alreadyInDestination, destination: "/dst/2023/a.jpg")]
        )

        let item = RunOutcomeRecordBuilder.build(input).items[0]

        XCTAssertEqual(item.outcome, .alreadyPresent)
        XCTAssertEqual(item.destinationPath, "/dst/2023/a.jpg")
        XCTAssertEqual(item.previewStatus, "alreadyInDestination")
    }

    func testFailedSkippedUnreadableMapping() {
        let input = makeInput(
            previewItems: [
                preview("/src/failed.jpg"),
                preview("/src/skipped-actual.jpg"),
                preview("/src/skipped-plain.jpg"),
                preview("/src/unreadable.jpg", status: .hashError),
            ],
            jobs: [
                job("/src/failed.jpg", .failed),
                job("/src/skipped-actual.jpg", .skipped, destination: "/dst/planned.jpg", actualDestination: "/dst/actual.jpg"),
                job("/src/skipped-plain.jpg", .skipped, destination: "/dst/planned2.jpg"),
            ]
        )

        let items = RunOutcomeRecordBuilder.build(input).items

        XCTAssertEqual(items.map(\.outcome), [.failed, .skipped, .skipped, .unreadable])
        XCTAssertNil(items[0].destinationPath)
        XCTAssertEqual(items[1].destinationPath, "/dst/actual.jpg")
        XCTAssertEqual(items[2].destinationPath, "/dst/planned2.jpg")
        XCTAssertNil(items[3].destinationPath)
    }

    func testFreeBatchLeavesOthersWaiting() {
        let input = makeInput(
            previewItems: [
                preview("/src/in-batch.jpg"),
                preview("/src/outside.jpg"),
                preview("/src/there.jpg", status: .alreadyInDestination, destination: "/dst/there.jpg"),
            ],
            batchSourcePaths: ["/src/in-batch.jpg"],
            receiptTransfers: [RevertReceiptTransfer(source: "/src/in-batch.jpg", dest: "/dst/in-batch.jpg", hash: "1_x")]
        )

        let record = RunOutcomeRecordBuilder.build(input)

        XCTAssertEqual(record.scope, .freeBatch)
        XCTAssertEqual(record.items.map(\.outcome), [.copiedVerified, .waiting, .alreadyPresent])
    }

    func testCompanionIsItsOwnItemWithOwner() {
        let input = makeInput(
            previewItems: [preview("/src/IMG_1.jpg"), preview("/src/IMG_2.jpg")],
            companionOwners: ["/src/IMG_1.xmp": "/src/IMG_1.jpg"],
            receiptTransfers: [
                RevertReceiptTransfer(source: "/src/IMG_1.jpg", dest: "/dst/1.jpg", hash: "1_a"),
                RevertReceiptTransfer(source: "/src/IMG_1.xmp", dest: "/dst/1.xmp", hash: "2_b"),
            ]
        )

        let record = RunOutcomeRecordBuilder.build(input)

        XCTAssertEqual(record.items.map(\.sourcePath), ["/src/IMG_1.jpg", "/src/IMG_1.xmp", "/src/IMG_2.jpg"])
        let companion = record.items[1]
        XCTAssertEqual(companion.role, .companion)
        XCTAssertEqual(companion.ownerSourcePath, "/src/IMG_1.jpg")
        XCTAssertEqual(companion.outcome, .copiedVerified)
        XCTAssertNil(companion.previewStatus)
        XCTAssertEqual(record.mediaItemCount, 2)
        XCTAssertEqual(record.count(.copiedVerified, includingCompanions: false), 1)
        XCTAssertEqual(record.count(.copiedVerified, includingCompanions: true), 2)
    }

    func testCopiedTakeoutSidecarIsACompanionUnderItsPhoto() {
        // Full scope: the planner's owner map decides, and the receipt entry
        // keeps the sidecar a companion.
        let full = RunOutcomeRecordBuilder.build(makeInput(
            previewItems: [preview("/src/IMG_1.jpg")],
            companionOwners: ["/src/IMG_1.jpg.json": "/src/IMG_1.jpg"],
            receiptTransfers: [
                RevertReceiptTransfer(source: "/src/IMG_1.jpg", dest: "/dst/2019-06-03_001.jpg", hash: "1_a"),
                RevertReceiptTransfer(source: "/src/IMG_1.jpg.json", dest: "/dst/2019-06-03_001.jpg.json", hash: "2_b"),
            ]
        ))
        let sidecar = full.items[1]
        XCTAssertEqual(sidecar.sourcePath, "/src/IMG_1.jpg.json")
        XCTAssertEqual(sidecar.role, .companion)
        XCTAssertEqual(sidecar.ownerSourcePath, "/src/IMG_1.jpg")
        XCTAssertEqual(sidecar.outcome, .copiedVerified)
        XCTAssertEqual(full.mediaItemCount, 1)

        // A receipt entry no preview row claims is still a companion by name.
        let stray = RunOutcomeRecordBuilder.build(makeInput(
            previewItems: [preview("/src/a.jpg")],
            receiptTransfers: [
                RevertReceiptTransfer(source: "/src/a.jpg", dest: "/dst/a.jpg", hash: "1_a"),
                RevertReceiptTransfer(source: "/src/a.jpg.json", dest: "/dst/a.jpg.json", hash: "2_a"),
            ]
        ))
        XCTAssertEqual(stray.items.map(\.role), [.media, .companion])

        // A resumed run labels a queued sidecar job a companion too.
        let resumed = RunOutcomeRecordBuilder.build(makeInput(
            scope: .resumed,
            jobs: [
                job("/src/a.jpg", .copied),
                job("/src/a.jpg.json", .failed),
            ],
            receiptTransfers: [RevertReceiptTransfer(source: "/src/a.jpg", dest: "/dst/a.jpg", hash: "1_a")]
        ))
        XCTAssertEqual(resumed.items.map(\.role), [.media, .companion])
    }

    func testUnresolvedCompanionIsListedWithReason() {
        let input = makeInput(
            previewItems: [preview("/src/IMG_1.jpg")],
            unresolvedCompanions: [UnresolvedCompanion(sourcePath: "/src/lonely.xmp", reason: .noOwner)]
        )

        let record = RunOutcomeRecordBuilder.build(input)

        let item = record.items.first { $0.sourcePath == "/src/lonely.xmp" }
        XCTAssertEqual(item?.outcome, .companionNotCopied)
        XCTAssertEqual(item?.detail, "noOwner")
        XCTAssertEqual(item?.role, .companion)
        XCTAssertNil(item?.ownerSourcePath)
    }

    func testEditedVersionPointsAtItsOriginal() {
        let input = makeInput(
            previewItems: [
                preview("/src/IMG_1.jpg"),
                preview("/src/IMG_2.jpg"),
                preview("/src/IMG_1-edited.jpg"),
            ],
            companionOwners: ["/src/IMG_1-edited.xmp": "/src/IMG_1-edited.jpg"]
        )

        let record = RunOutcomeRecordBuilder.build(input)

        XCTAssertEqual(
            record.items.map(\.sourcePath),
            ["/src/IMG_1.jpg", "/src/IMG_1-edited.jpg", "/src/IMG_1-edited.xmp", "/src/IMG_2.jpg"]
        )
        XCTAssertEqual(record.items[1].role, .editedVersion)
        XCTAssertEqual(record.items[1].ownerSourcePath, "/src/IMG_1.jpg")
        XCTAssertEqual(record.items[0].role, .media)

        // Two possible originals for one edited file: it stays an ordinary file.
        let ambiguous = RunOutcomeRecordBuilder.build(makeInput(previewItems: [
            preview("/src/IMG_9.jpg"),
            preview("/src/IMG_9.heic"),
            preview("/src/IMG_9-edited.jpg"),
        ]))
        XCTAssertEqual(ambiguous.items.first { $0.sourcePath == "/src/IMG_9-edited.jpg" }?.role, .media)
        XCTAssertNil(ambiguous.items.first { $0.sourcePath == "/src/IMG_9-edited.jpg" }?.ownerSourcePath)
    }

    func testResumedScopeBuildsFromJobRows() {
        let input = makeInput(
            scope: .resumed,
            jobs: [
                job("/src/b.jpg", .pending),
                job("/src/a.jpg", .copied),
                job("/src/a.xmp", .failed),
                job("/src/c.jpg", .skipped, destination: "/dst/c.jpg"),
            ],
            receiptTransfers: [RevertReceiptTransfer(source: "/src/a.jpg", dest: "/dst/a.jpg", hash: "1_a")]
        )

        let record = RunOutcomeRecordBuilder.build(input)

        XCTAssertEqual(record.scope, .resumed)
        XCTAssertEqual(record.items.map(\.sourcePath), ["/src/a.jpg", "/src/a.xmp", "/src/b.jpg", "/src/c.jpg"])
        XCTAssertEqual(record.items.map(\.outcome), [.copiedVerified, .failed, .unresolved, .skipped])
        XCTAssertEqual(record.items.map(\.role), [.media, .companion, .media, .media])
        XCTAssertFalse(record.isComplete)
    }

    func testReceiptEntryOutsidePreviewStillCounted() {
        let input = makeInput(
            previewItems: [preview("/src/a.jpg")],
            receiptTransfers: [
                RevertReceiptTransfer(source: "/src/a.jpg", dest: "/dst/a.jpg", hash: "1_a"),
                RevertReceiptTransfer(source: "/src/stray.jpg", dest: "/dst/stray.jpg", hash: "2_s"),
                RevertReceiptTransfer(source: "/src/stray.xmp", dest: "/dst/stray.xmp", hash: "3_s"),
            ]
        )

        let record = RunOutcomeRecordBuilder.build(input)

        XCTAssertEqual(record.items.map(\.sourcePath), ["/src/a.jpg", "/src/stray.jpg", "/src/stray.xmp"])
        XCTAssertEqual(record.items.map(\.outcome), [.copiedVerified, .copiedVerified, .copiedVerified])
        XCTAssertEqual(record.items.map(\.role), [.media, .media, .companion])
        XCTAssertEqual(record.items[1].destinationPath, "/dst/stray.jpg")
    }

    func testPhotosAssetIdentifierMatchedAcrossPathForms() throws {
        let realDirectory = temporaryDirectoryURL.appendingPathComponent("real", isDirectory: true)
        try FileManager.default.createDirectory(at: realDirectory, withIntermediateDirectories: true)
        let linkDirectory = temporaryDirectoryURL.appendingPathComponent("link", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: linkDirectory, withDestinationURL: realDirectory)

        let exactPath = "/staging/exact.jpg"
        let dottedPath = "/staging/sub/../dotted.jpg"
        try Data("staged".utf8).write(to: realDirectory.appendingPathComponent("linked.jpg"))
        let viaLink = linkDirectory.appendingPathComponent("linked.jpg").path
        let realForLink = realDirectory.appendingPathComponent("linked.jpg").resolvingSymlinksInPath().path
        let unmatched = "/staging/none.jpg"

        let input = makeInput(
            previewItems: [preview(exactPath), preview(dottedPath), preview(viaLink), preview(unmatched)],
            photosAssetIdentifiers: [
                exactPath: "asset-exact",
                "/staging/dotted.jpg": "asset-dotted",
                realForLink: "asset-linked",
            ]
        )

        let record = RunOutcomeRecordBuilder.build(input)

        XCTAssertEqual(record.sourceKind, .applePhotos)
        XCTAssertEqual(record.items.map(\.photosAssetIdentifier), ["asset-exact", "asset-dotted", "asset-linked", nil])
        XCTAssertEqual(RunOutcomeRecordBuilder.build(makeInput(previewItems: [preview("/src/a.jpg")])).sourceKind, .folder)
    }

    // MARK: - Exclusions and completeness

    func testExclusionCountsCompleteWhenListTruncated() {
        var exclusions = RunDiscoveryExclusions()
        for index in 0..<6_000 {
            exclusions.record(RunExcludedItem(path: "/src/.hidden\(index)", reason: index.isMultiple(of: 2) ? .hidden : .unsupportedType))
        }

        XCTAssertEqual(exclusions.listed.count, 5_000)
        XCTAssertEqual(exclusions.listed.first?.path, "/src/.hidden0")
        XCTAssertEqual(exclusions.listed.last?.path, "/src/.hidden4999")
        XCTAssertEqual(exclusions.total, 6_000)
        XCTAssertEqual(exclusions.counts[RunExclusionReason.hidden.rawValue], 3_000)
        XCTAssertEqual(exclusions.counts[RunExclusionReason.unsupportedType.rawValue], 3_000)
        XCTAssertEqual(RunDiscoveryExclusions.maxListed, 5_000)
    }

    func testIsCompleteFalseWithUnassessedDirectoryOrUnresolvedOrResumed() {
        let clean = RunOutcomeRecordBuilder.build(makeInput(
            previewItems: [preview("/src/a.jpg")],
            receiptTransfers: [RevertReceiptTransfer(source: "/src/a.jpg", dest: "/dst/a.jpg", hash: "1_a")]
        ))
        XCTAssertTrue(clean.isComplete)

        var unassessed = RunDiscoveryExclusions()
        unassessed.recordUnassessed("/src/locked")
        let withUnassessed = RunOutcomeRecordBuilder.build(makeInput(
            previewItems: [preview("/src/a.jpg")],
            receiptTransfers: [RevertReceiptTransfer(source: "/src/a.jpg", dest: "/dst/a.jpg", hash: "1_a")],
            exclusions: unassessed
        ))
        XCTAssertEqual(withUnassessed.exclusions.unassessedDirectories, ["/src/locked"])
        XCTAssertFalse(withUnassessed.isComplete)

        let withUnresolved = RunOutcomeRecordBuilder.build(makeInput(previewItems: [preview("/src/a.jpg")]))
        XCTAssertFalse(withUnresolved.isComplete)

        let freeBatch = RunOutcomeRecordBuilder.build(makeInput(
            previewItems: [preview("/src/a.jpg", status: .alreadyInDestination, destination: "/dst/a.jpg")],
            batchSourcePaths: []
        ))
        XCTAssertFalse(freeBatch.isComplete)

        let resumed = RunOutcomeRecordBuilder.build(makeInput(
            scope: .resumed,
            receiptTransfers: [RevertReceiptTransfer(source: "/src/a.jpg", dest: "/dst/a.jpg", hash: "1_a")]
        ))
        XCTAssertFalse(resumed.isComplete)
    }

    // MARK: - Reconciliation

    func testReconciliationAgreesWithRunAccounting() {
        let input = makeInput(
            previewItems: [
                preview("/src/new.jpg"),
                preview("/src/there.jpg", status: .alreadyInDestination, destination: "/dst/there.jpg"),
                preview("/src/bad.jpg", status: .hashError),
            ],
            companionOwners: ["/src/new.xmp": "/src/new.jpg"],
            receiptTransfers: [
                RevertReceiptTransfer(source: "/src/new.jpg", dest: "/dst/new.jpg", hash: "1_a"),
                RevertReceiptTransfer(source: "/src/new.xmp", dest: "/dst/new.xmp", hash: "2_a"),
            ]
        )
        let record = RunOutcomeRecordBuilder.build(input)
        let metrics = RunMetrics(
            discoveredCount: 3,
            plannedCount: 2,
            alreadyInDestinationCount: 1,
            hashErrorCount: 1,
            copiedCount: 2,
            plannedCompanionCount: 1,
            copiedCompanionCount: 1
        )

        let result = RunOutcomeReconciliation.check(record, against: RunAccounting.finished(metrics))

        XCTAssertTrue(result.agrees)
        XCTAssertEqual(result.difference, 0)

        let resumed = RunOutcomeRecordBuilder.build(makeInput(scope: .resumed))
        let resumedResult = RunOutcomeReconciliation.check(resumed, against: RunAccounting.finished(RunMetrics(discoveredCount: 99)))
        XCTAssertTrue(resumedResult.agrees)
    }

    func testReconciliationReportsDifference() {
        let record = RunOutcomeRecordBuilder.build(makeInput(
            previewItems: [preview("/src/a.jpg"), preview("/src/b.jpg")],
            receiptTransfers: [RevertReceiptTransfer(source: "/src/a.jpg", dest: "/dst/a.jpg", hash: "1_a")]
        ))
        // Accounting says 5 found and 3 copied; the record has 2 items and 1 copy.
        let metrics = RunMetrics(discoveredCount: 5, plannedCount: 5, copiedCount: 3)

        let result = RunOutcomeReconciliation.check(record, against: RunAccounting.finished(metrics))

        XCTAssertFalse(result.agrees)
        XCTAssertEqual(result.difference, 3)
    }

    // MARK: - IO

    func testWriteUsesReplaceFileAndReadRoundTrips() throws {
        let record = RunOutcomeRecordBuilder.build(makeInput(
            previewItems: [preview("/src/a.jpg"), preview("/src/b.jpg", status: .hashError)],
            companionOwners: ["/src/a.xmp": "/src/a.jpg"],
            receiptRelativePaths: [".organize_logs/audit_receipt_20231114_221320_X.json"],
            receiptTransfers: [RevertReceiptTransfer(source: "/src/a.jpg", dest: "/dst/a.jpg", hash: "1_a")],
            exclusions: {
                var value = RunDiscoveryExclusions()
                value.record(RunExcludedItem(path: "/src/notes.txt", reason: .unsupportedType))
                value.recordUnassessed("/src/locked")
                return value
            }()
        ))
        let destination = temporaryDirectoryURL.appendingPathComponent("dest", isDirectory: true)
        let logs = destination.appendingPathComponent(".organize_logs", isDirectory: true)
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)

        // INV-26: a link planted at the record's name is replaced, never written through.
        let outside = temporaryDirectoryURL.appendingPathComponent("outside.txt")
        try Data("untouched".utf8).write(to: outside)
        let target = logs.appendingPathComponent("run_outcome_STEM.json")
        try FileManager.default.createSymbolicLink(at: target, withDestinationURL: outside)

        let url = try RunOutcomeRecordIO.write(record, destinationRoot: destination, stem: "STEM")

        XCTAssertEqual(url.lastPathComponent, "run_outcome_STEM.json")
        XCTAssertEqual(url.deletingLastPathComponent().lastPathComponent, ".organize_logs")
        XCTAssertEqual(try String(contentsOf: outside, encoding: .utf8), "untouched")
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        XCTAssertEqual(attributes[.type] as? FileAttributeType, .typeRegular)
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: url))
        XCTAssertNotNil(json as? [String: Any])
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: logs.path).filter { $0.hasSuffix(".tmp") }
        XCTAssertEqual(leftovers, [])

        XCTAssertEqual(try RunOutcomeRecordIO.read(at: url), record)
    }

    func testResumedStemNeverReplacesFirstRecord() throws {
        let destination = temporaryDirectoryURL.appendingPathComponent("dest", isDirectory: true)
        let full = RunOutcomeRecordBuilder.build(makeInput(previewItems: [preview("/src/a.jpg")]))
        let resumed = RunOutcomeRecordBuilder.build(makeInput(scope: .resumed, jobs: [job("/src/a.jpg", .pending)]))

        let first = try RunOutcomeRecordIO.write(full, destinationRoot: destination, stem: "20231114_221320_RUN")
        let firstBytes = try Data(contentsOf: first)
        let second = try RunOutcomeRecordIO.write(resumed, destinationRoot: destination, stem: "20231114_221320_RUN")
        let third = try RunOutcomeRecordIO.write(resumed, destinationRoot: destination, stem: "20231114_221320_RUN")

        XCTAssertEqual(first.lastPathComponent, "run_outcome_20231114_221320_RUN.json")
        XCTAssertEqual(second.lastPathComponent, "run_outcome_20231114_221320_RUN_resumed.json")
        XCTAssertEqual(third.lastPathComponent, "run_outcome_20231114_221320_RUN_resumed_2.json")
        XCTAssertEqual(try Data(contentsOf: first), firstBytes)
        XCTAssertEqual(try RunOutcomeRecordIO.read(at: second).scope, .resumed)
    }

    func testReadRejectsNewerVersion() throws {
        let url = try writeEditedJSON { object in
            object["version"] = RunOutcomeRecord.version + 1
        }

        XCTAssertThrowsError(try RunOutcomeRecordIO.read(at: url)) { error in
            XCTAssertEqual(error as? RunOutcomeRecordIOError, .unsupportedVersion(RunOutcomeRecord.version + 1))
        }
    }

    func testReadToleratesUnknownKeys() throws {
        let record = RunOutcomeRecordBuilder.build(makeInput(previewItems: [preview("/src/a.jpg")]))
        let url = try writeEditedJSON(record: record) { object in
            object["addedLater"] = ["nested": true]
            if var items = object["items"] as? [[String: Any]], !items.isEmpty {
                items[0]["futureField"] = 7
                object["items"] = items
            }
            if var exclusions = object["exclusions"] as? [String: Any] {
                exclusions["futureField"] = "x"
                object["exclusions"] = exclusions
            }
        }

        XCTAssertEqual(try RunOutcomeRecordIO.read(at: url), record)
    }

    // MARK: - Superseded no-copy records (C-16)

    func testSupersededNoCopyRecordForSameSourceIsRemoved() throws {
        let destination = temporaryDirectoryURL.appendingPathComponent("dest", isDirectory: true)
        let older = try writeNoCopyRecord(destination, finishedOffset: -120)
        let oldest = try writeNoCopyRecord(destination, finishedOffset: -240)
        let newest = try writeNoCopyRecord(destination, finishedOffset: 0)
        let record = try RunOutcomeRecordIO.read(at: newest)

        let removed = RunOutcomeRecordIO.removeSupersededNoCopyRecords(
            keeping: newest, record: record, destinationRoot: destination
        )

        XCTAssertEqual(Set(removed.map(\.lastPathComponent)), [older.lastPathComponent, oldest.lastPathComponent])
        XCTAssertEqual(removed.count, 2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: older.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: oldest.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: newest.path))
    }

    // AGENTS-INVARIANT: 30
    func testRecordOfACopyWithAReceiptFileIsNeverRemoved() throws {
        let destination = temporaryDirectoryURL.appendingPathComponent("dest", isDirectory: true)
        let copyRunID = UUID()
        // A copy whose receipt could not be read lists no receipt in its record.
        let unreadableReceiptCopy = try writeNoCopyRecord(destination, runID: copyRunID, finishedOffset: -120)
        let logs = destination.appendingPathComponent(".organize_logs", isDirectory: true)
        // The receipt is never read: any receipt file name carrying the run ID is enough.
        let receipt = logs.appendingPathComponent("audit_receipt_20231114_221320_\(copyRunID.uuidString)_2.json")
        try Data("not json".utf8).write(to: receipt)
        let newest = try writeNoCopyRecord(destination, finishedOffset: 0)
        let record = try RunOutcomeRecordIO.read(at: newest)

        let removed = RunOutcomeRecordIO.removeSupersededNoCopyRecords(
            keeping: newest, record: record, destinationRoot: destination
        )

        XCTAssertEqual(removed, [])
        XCTAssertTrue(FileManager.default.fileExists(atPath: unreadableReceiptCopy.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: receipt.path))
    }

    // AGENTS-INVARIANT: 30
    func testRecordWithACopiedItemIsNeverRemoved() throws {
        let destination = temporaryDirectoryURL.appendingPathComponent("dest", isDirectory: true)
        let copied = try writeNoCopyRecord(
            destination,
            finishedOffset: -120,
            receiptTransfers: [RevertReceiptTransfer(source: "/src/a.jpg", dest: "/dst/a.jpg", hash: "1_a")]
        )
        let onDisk = try RunOutcomeRecordIO.read(at: copied)
        XCTAssertEqual(onDisk.count(.copiedVerified, includingCompanions: true), 1)
        XCTAssertEqual(onDisk.receiptRelativePaths, [])
        let newest = try writeNoCopyRecord(destination, finishedOffset: 0)
        let record = try RunOutcomeRecordIO.read(at: newest)

        let removed = RunOutcomeRecordIO.removeSupersededNoCopyRecords(
            keeping: newest, record: record, destinationRoot: destination
        )

        XCTAssertEqual(removed, [])
        XCTAssertTrue(FileManager.default.fileExists(atPath: copied.path))
    }

    // AGENTS-INVARIANT: 30
    func testRecordWithAnUnresolvedItemIsNeverRemoved() throws {
        let destination = temporaryDirectoryURL.appendingPathComponent("dest", isDirectory: true)
        // A copy whose receipt could not be read and was later deleted by hand
        // leaves a record with a file that could not be confirmed.
        let unconfirmed = try writeNoCopyRecord(destination, unresolvedItem: true, finishedOffset: -120)
        let onDisk = try RunOutcomeRecordIO.read(at: unconfirmed)
        XCTAssertEqual(onDisk.count(.unresolved, includingCompanions: true), 1)
        XCTAssertEqual(onDisk.receiptRelativePaths, [])
        XCTAssertEqual(onDisk.count(.copiedVerified, includingCompanions: true), 0)
        let newest = try writeNoCopyRecord(destination, finishedOffset: 0)
        let record = try RunOutcomeRecordIO.read(at: newest)

        let removed = RunOutcomeRecordIO.removeSupersededNoCopyRecords(
            keeping: newest, record: record, destinationRoot: destination
        )

        XCTAssertEqual(removed, [])
        XCTAssertTrue(FileManager.default.fileExists(atPath: unconfirmed.path))
    }

    func testRecordForAnotherSourceScopeOrKindIsKept() throws {
        let destination = temporaryDirectoryURL.appendingPathComponent("dest", isDirectory: true)
        let otherSource = try writeNoCopyRecord(destination, sourceRoot: "/elsewhere", finishedOffset: -120)
        let freeBatch = try writeNoCopyRecord(destination, scope: .freeBatch, finishedOffset: -120)
        let photos = try writeNoCopyRecord(destination, applePhotos: true, finishedOffset: -120)
        let resumed = try writeNoCopyRecord(destination, scope: .resumed, finishedOffset: -120)
        let newest = try writeNoCopyRecord(destination, finishedOffset: 0)
        let record = try RunOutcomeRecordIO.read(at: newest)

        let removed = RunOutcomeRecordIO.removeSupersededNoCopyRecords(
            keeping: newest, record: record, destinationRoot: destination
        )

        XCTAssertEqual(removed, [])
        for url in [otherSource, freeBatch, photos, resumed, newest] {
            XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), url.lastPathComponent)
        }
    }

    func testUnreadableNewerVersionAndLinkedRecordsAreKept() throws {
        let destination = temporaryDirectoryURL.appendingPathComponent("dest", isDirectory: true)
        let logs = destination.appendingPathComponent(".organize_logs", isDirectory: true)
        let matching = try writeNoCopyRecord(destination, finishedOffset: -120)
        let matchingData = try Data(contentsOf: matching)
        try FileManager.default.removeItem(at: matching)

        func name(_ id: UUID = UUID()) -> String { "run_outcome_20231114_221320_\(id.uuidString).json" }

        // Garbage JSON.
        let garbage = logs.appendingPathComponent(name())
        try Data("{ not json".utf8).write(to: garbage)

        // A file written by a newer version.
        let newer = logs.appendingPathComponent(name())
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: matchingData) as? [String: Any])
        object["version"] = RunOutcomeRecord.version + 1
        try JSONSerialization.data(withJSONObject: object).write(to: newer)

        // A symlink to a matching record: neither the link nor its target may go.
        let linkTarget = destination.appendingPathComponent("linked-target.json")
        try matchingData.write(to: linkTarget)
        let symlink = logs.appendingPathComponent(name())
        try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: linkTarget)

        // A hard-linked matching record: both names share one inode.
        let hardOne = logs.appendingPathComponent(name())
        let hardTwo = logs.appendingPathComponent(name())
        try matchingData.write(to: hardOne)
        try FileManager.default.linkItem(at: hardOne, to: hardTwo)

        let newest = try writeNoCopyRecord(destination, finishedOffset: 0)
        let record = try RunOutcomeRecordIO.read(at: newest)

        let removed = RunOutcomeRecordIO.removeSupersededNoCopyRecords(
            keeping: newest, record: record, destinationRoot: destination
        )

        XCTAssertEqual(removed, [])
        for url in [garbage, newer, hardOne, hardTwo, linkTarget, newest] {
            XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), url.lastPathComponent)
        }
        XCTAssertNotNil(try? FileManager.default.destinationOfSymbolicLink(atPath: symlink.path))
        XCTAssertEqual(try Data(contentsOf: linkTarget), matchingData)
    }

    func testNewerRecordIsKept() throws {
        let destination = temporaryDirectoryURL.appendingPathComponent("dest", isDirectory: true)
        let later = try writeNoCopyRecord(destination, finishedOffset: 300)
        let written = try writeNoCopyRecord(destination, finishedOffset: 0)
        let record = try RunOutcomeRecordIO.read(at: written)

        let removed = RunOutcomeRecordIO.removeSupersededNoCopyRecords(
            keeping: written, record: record, destinationRoot: destination
        )

        XCTAssertEqual(removed, [])
        XCTAssertTrue(FileManager.default.fileExists(atPath: later.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: written.path))
    }

    func testRecordThatListsAReceiptRemovesNothing() throws {
        let destination = temporaryDirectoryURL.appendingPathComponent("dest", isDirectory: true)
        let older = try writeNoCopyRecord(destination, finishedOffset: -120)

        let withReceipt = try writeNoCopyRecord(
            destination,
            finishedOffset: 0,
            receiptRelativePaths: [".organize_logs/audit_receipt_20231114_221320_X.json"],
            receiptTransfers: [RevertReceiptTransfer(source: "/src/a.jpg", dest: "/dst/a.jpg", hash: "1_a")]
        )
        let receiptRecord = try RunOutcomeRecordIO.read(at: withReceipt)
        XCTAssertEqual(
            RunOutcomeRecordIO.removeSupersededNoCopyRecords(keeping: withReceipt, record: receiptRecord, destinationRoot: destination),
            []
        )

        let resumed = try writeNoCopyRecord(destination, scope: .resumed, finishedOffset: 0)
        let resumedRecord = try RunOutcomeRecordIO.read(at: resumed)
        XCTAssertEqual(
            RunOutcomeRecordIO.removeSupersededNoCopyRecords(keeping: resumed, record: resumedRecord, destinationRoot: destination),
            []
        )

        XCTAssertTrue(FileManager.default.fileExists(atPath: older.path))
    }

    // MARK: - Helpers

    private func makeInput(
        scope: RunOutcomeScope = .full,
        previewItems: [PreviewReviewItem] = [],
        companionOwners: [String: String] = [:],
        unresolvedCompanions: [UnresolvedCompanion] = [],
        batchSourcePaths: Set<String>? = nil,
        jobs: [CopyJobRecord] = [],
        receiptRelativePaths: [String] = [],
        receiptTransfers: [RevertReceiptTransfer] = [],
        exclusions: RunDiscoveryExclusions = RunDiscoveryExclusions(),
        photosAssetIdentifiers: [String: String] = [:]
    ) -> RunOutcomeRecordBuilder.Input {
        RunOutcomeRecordBuilder.Input(
            runID: runID,
            scope: scope,
            sourceRoot: "/src",
            destinationRoot: "/dst",
            startedAt: started,
            finishedAt: finished,
            runStatus: RunStatus.finished.rawValue,
            previewItems: previewItems,
            companionOwners: companionOwners,
            unresolvedCompanions: unresolvedCompanions,
            batchSourcePaths: batchSourcePaths,
            jobs: jobs,
            receiptRelativePaths: receiptRelativePaths,
            receiptTransfers: receiptTransfers,
            exclusions: exclusions,
            photosAssetIdentifiers: photosAssetIdentifiers
        )
    }

    private func preview(
        _ path: String,
        status: PreviewReviewStatus = .ready,
        destination: String? = nil,
        identity: String? = nil
    ) -> PreviewReviewItem {
        PreviewReviewItem(
            sourcePath: path,
            identityRawValue: identity,
            resolvedDate: nil,
            dateSource: .unknown,
            dateConfidence: .unknown,
            plannedDestinationPath: destination,
            status: status,
            issues: []
        )
    }

    private func job(
        _ source: String,
        _ status: CopyJobStatus,
        destination: String = "/dst/planned.jpg",
        identity: String = "10_job",
        actualDestination: String? = nil
    ) -> CopyJobRecord {
        CopyJobRecord(
            sourcePath: source,
            destinationPath: destination,
            identity: FileIdentity(rawValue: identity) ?? FileIdentity(size: 10, digest: "job"),
            status: status,
            runID: runID,
            actualDestinationPath: actualDestination
        )
    }

    /// Writes a record shaped like a "nothing was copied" ending (or, with
    /// `receiptTransfers`, a copy whose receipt was not listed) under
    /// `<destination>/.organize_logs`, named like the engine names it.
    private func writeNoCopyRecord(
        _ destination: URL,
        runID id: UUID = UUID(),
        sourceRoot: String = "/src",
        scope: RunOutcomeScope = .full,
        applePhotos: Bool = false,
        unresolvedItem: Bool = false,
        finishedOffset: TimeInterval,
        receiptRelativePaths: [String] = [],
        receiptTransfers: [RevertReceiptTransfer] = []
    ) throws -> URL {
        var input = makeInput(
            scope: scope == .resumed ? .resumed : .full,
            previewItems: scope == .resumed ? [] : [
                unresolvedItem
                    ? preview("/src/a.jpg")
                    : preview("/src/a.jpg", status: .alreadyInDestination, destination: "/dst/a.jpg"),
            ],
            batchSourcePaths: scope == .freeBatch ? [] : nil,
            jobs: scope == .resumed ? [job("/src/a.jpg", .pending)] : [],
            receiptRelativePaths: receiptRelativePaths,
            receiptTransfers: receiptTransfers,
            photosAssetIdentifiers: applePhotos ? ["/src/a.jpg": "ASSET"] : [:]
        )
        input.runID = id
        input.sourceRoot = sourceRoot
        input.finishedAt = finished.addingTimeInterval(finishedOffset)
        let record = RunOutcomeRecordBuilder.build(input)
        XCTAssertEqual(record.scope, scope)
        return try RunOutcomeRecordIO.write(record, destinationRoot: destination, stem: "20231114_221320_\(id.uuidString)")
    }

    /// Writes a record (or a minimal valid one) through the real writer, then
    /// rewrites its JSON after `edit` changed it. Returns the edited file.
    private func writeEditedJSON(
        record: RunOutcomeRecord? = nil,
        edit: (inout [String: Any]) -> Void
    ) throws -> URL {
        let destination = temporaryDirectoryURL.appendingPathComponent("edited-\(UUID().uuidString)", isDirectory: true)
        let source = record ?? RunOutcomeRecordBuilder.build(makeInput())
        let url = try RunOutcomeRecordIO.write(source, destinationRoot: destination, stem: "EDIT")
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        edit(&object)
        try JSONSerialization.data(withJSONObject: object).write(to: url)
        return url
    }
}
