import Foundation
import XCTest
@testable import ChronoframeCore

final class ChronoframeCoreReorganizeExecutorTests: XCTestCase {
    private var temporaryDirectoryURL: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        temporaryDirectoryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("ChronoframeCoreReorganizeExecutorTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporaryDirectoryURL, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let temporaryDirectoryURL {
            try? FileManager.default.removeItem(at: temporaryDirectoryURL)
        }
        temporaryDirectoryURL = nil
        try super.tearDownWithError()
    }

    // MARK: - Plan: error paths

    func testPlanThrowsForMissingDestination() {
        let missing = temporaryDirectoryURL.appendingPathComponent("does-not-exist")
        XCTAssertThrowsError(
            try ReorganizeExecutor().plan(destinationRoot: missing, targetStructure: .yyyyMMDD)
        ) { error in
            guard case ReorganizeExecutorError.destinationNotFound = error else {
                return XCTFail("Expected destinationNotFound, got \(error)")
            }
        }
    }

    func testPlanThrowsWhenDestinationIsAFile() throws {
        let fileURL = temporaryDirectoryURL.appendingPathComponent("not-a-dir.txt")
        try Data("x".utf8).write(to: fileURL)
        XCTAssertThrowsError(
            try ReorganizeExecutor().plan(destinationRoot: fileURL, targetStructure: .yyyyMMDD)
        ) { error in
            guard case ReorganizeExecutorError.destinationNotADirectory = error else {
                return XCTFail("Expected destinationNotADirectory, got \(error)")
            }
        }
    }

    func testErrorDescriptionsAreUserFacing() {
        XCTAssertTrue(
            ReorganizeExecutorError.destinationNotFound(path: "/missing").errorDescription?
                .contains("destination folder is no longer available") == true
        )
        XCTAssertTrue(
            ReorganizeExecutorError.destinationNotADirectory(path: "/file").errorDescription?
                .contains("selected destination is not a folder") == true
        )
    }

    // MARK: - Plan: layout transitions

    func testPlanFlatToYYYYMMDDProducesCorrectMoves() throws {
        try writeFile(at: ["2024-04-08_001.HEIC"])
        try writeFile(at: ["2024-04-08_002.HEIC"])
        try writeFile(at: ["2024-04-10_001.png"])

        let plan = try ReorganizeExecutor().plan(
            destinationRoot: temporaryDirectoryURL,
            targetStructure: .yyyyMMDD
        )

        XCTAssertEqual(plan.moves.count, 3)
        XCTAssertEqual(plan.unchangedCount, 0)
        XCTAssertEqual(plan.unrecognizedCount, 0)
        XCTAssertEqual(
            plan.moves[0].destinationPath,
            temporaryDirectoryURL.appendingPathComponent("2024/04/08/2024-04-08_001.HEIC").standardizedFileURL.path
        )
        XCTAssertEqual(
            plan.moves[2].destinationPath,
            temporaryDirectoryURL.appendingPathComponent("2024/04/10/2024-04-10_001.png").standardizedFileURL.path
        )
    }

    func testPlanYYYYMMDDToFlatCollapsesNesting() throws {
        try writeFile(at: ["2024", "05", "15", "2024-05-15_001.jpg"])
        try writeFile(at: ["2024", "05", "16", "2024-05-16_001.jpg"])

        let plan = try ReorganizeExecutor().plan(
            destinationRoot: temporaryDirectoryURL,
            targetStructure: .flat
        )

        XCTAssertEqual(plan.moves.count, 2)
        let destinationPaths = Set(plan.moves.map(\.destinationPath))
        XCTAssertEqual(
            destinationPaths,
            Set([
                temporaryDirectoryURL.appendingPathComponent("2024-05-15_001.jpg").standardizedFileURL.path,
                temporaryDirectoryURL.appendingPathComponent("2024-05-16_001.jpg").standardizedFileURL.path,
            ])
        )
    }

    func testPlanYYYYMMDDToYYYYCollapsesToYearOnly() throws {
        try writeFile(at: ["2023", "12", "31", "2023-12-31_001.jpg"])
        try writeFile(at: ["2024", "01", "01", "2024-01-01_001.jpg"])

        let plan = try ReorganizeExecutor().plan(
            destinationRoot: temporaryDirectoryURL,
            targetStructure: .yyyy
        )

        XCTAssertEqual(plan.moves.count, 2)
        let destinationPaths = Set(plan.moves.map(\.destinationPath))
        XCTAssertEqual(
            destinationPaths,
            Set([
                temporaryDirectoryURL.appendingPathComponent("2023/2023-12-31_001.jpg").standardizedFileURL.path,
                temporaryDirectoryURL.appendingPathComponent("2024/2024-01-01_001.jpg").standardizedFileURL.path,
            ])
        )
    }

    func testPlanYYYYMMToYYYYMMDD() throws {
        try writeFile(at: ["2024", "03", "2024-03-15_001.jpg"])

        let plan = try ReorganizeExecutor().plan(
            destinationRoot: temporaryDirectoryURL,
            targetStructure: .yyyyMMDD
        )

        XCTAssertEqual(plan.moves.count, 1)
        XCTAssertEqual(
            plan.moves[0].destinationPath,
            temporaryDirectoryURL.appendingPathComponent("2024/03/15/2024-03-15_001.jpg").standardizedFileURL.path
        )
    }

    func testPlanFlatToYYYYMMProducesMonthOnlyPath() throws {
        try writeFile(at: ["2024-03-15_001.jpg"])

        let plan = try ReorganizeExecutor().plan(
            destinationRoot: temporaryDirectoryURL,
            targetStructure: .yyyyMM
        )

        XCTAssertEqual(plan.moves.count, 1)
        XCTAssertEqual(
            plan.moves[0].destinationPath,
            temporaryDirectoryURL.appendingPathComponent("2024/03/2024-03-15_001.jpg").standardizedFileURL.path
        )
    }

    func testPlanPreservesDuplicateSubfolder() throws {
        try writeFile(at: ["Duplicate", "2024-04-10_001.png"])

        let plan = try ReorganizeExecutor().plan(
            destinationRoot: temporaryDirectoryURL,
            targetStructure: .yyyyMMDD
        )

        XCTAssertEqual(plan.moves.count, 1)
        XCTAssertEqual(
            plan.moves[0].destinationPath,
            temporaryDirectoryURL.appendingPathComponent("Duplicate/2024/04/10/2024-04-10_001.png").standardizedFileURL.path
        )
    }

    func testPlanDetectsFilesAlreadyInTargetLayoutAsUnchanged() throws {
        try writeFile(at: ["2024", "05", "01", "2024-05-01_001.jpg"])
        try writeFile(at: ["2024", "05", "01", "2024-05-01_002.jpg"])

        let plan = try ReorganizeExecutor().plan(
            destinationRoot: temporaryDirectoryURL,
            targetStructure: .yyyyMMDD
        )

        XCTAssertEqual(plan.moves.count, 0)
        XCTAssertEqual(plan.unchangedCount, 2)
    }

    func testPlanIgnoresArtifactDirectoriesAndFiles() throws {
        try writeFile(at: [".organize_logs", "audit_receipt_2024.json"])
        try writeFile(at: [".organize_cache.db"])
        try writeFile(at: [".organize_log.txt"])
        try writeFile(at: ["dry_run_report_2024_05.csv"])
        try writeFile(at: ["audit_receipt_2024_05.json"])
        try writeFile(at: ["2024-04-08_001.jpg"])

        let plan = try ReorganizeExecutor().plan(
            destinationRoot: temporaryDirectoryURL,
            targetStructure: .yyyyMMDD
        )

        // Only the real photo gets a move.
        XCTAssertEqual(plan.moves.count, 1)
        XCTAssertEqual(plan.moves[0].sourcePath, temporaryDirectoryURL.appendingPathComponent("2024-04-08_001.jpg").standardizedFileURL.path)
        XCTAssertEqual(plan.unrecognizedCount, 0)
    }

    func testPlanSkipsHiddenFilenames() throws {
        try writeFile(at: [".2024-04-08_001.jpg"])
        try writeFile(at: ["2024-04-08_001.jpg"])

        let plan = try ReorganizeExecutor().plan(
            destinationRoot: temporaryDirectoryURL,
            targetStructure: .yyyyMMDD
        )

        XCTAssertEqual(plan.moves.map(\.sourcePath), [
            temporaryDirectoryURL.appendingPathComponent("2024-04-08_001.jpg").standardizedFileURL.path
        ])
    }

    func testPlanCountsUnrecognizedFilesSeparately() throws {
        try writeFile(at: ["random_photo.jpg"])
        try writeFile(at: ["IMG_1234.HEIC"])
        try writeFile(at: ["2024-04-08_001.jpg"])

        let plan = try ReorganizeExecutor().plan(
            destinationRoot: temporaryDirectoryURL,
            targetStructure: .flat
        )

        // 1 already-flat dated file (unchanged) + 2 unrecognized.
        XCTAssertEqual(plan.moves.count, 0)
        XCTAssertEqual(plan.unchangedCount, 1)
        XCTAssertEqual(plan.unrecognizedCount, 2)
    }

    func testPlanRejectsManagedLookingFilenamesWithoutNumericSequenceSuffix() throws {
        try writeFile(at: ["2024-12-25_notes.jpg"])
        try writeFile(at: ["Unknown_backup.mov"])

        let plan = try ReorganizeExecutor().plan(
            destinationRoot: temporaryDirectoryURL,
            targetStructure: .yyyyMMDD
        )

        XCTAssertEqual(plan.moves.count, 0)
        XCTAssertEqual(plan.unchangedCount, 0)
        XCTAssertEqual(plan.unrecognizedCount, 2)
    }

    /// Appended-form companions (`2024-04-08_001.jpg.xmp`, `Unknown_002.heic.aae`)
    /// bucket with their photo instead of being counted as unrecognized.
    func testPlanBucketsAppendedFormCompanionWithItsPhoto() throws {
        try writeFile(at: ["2024-04-08_001.jpg"])
        try writeFile(at: ["2024-04-08_001.jpg.xmp"])
        try writeFile(at: ["Unknown_002.heic"])
        try writeFile(at: ["Unknown_002.heic.AAE"])

        let plan = try ReorganizeExecutor().plan(
            destinationRoot: temporaryDirectoryURL,
            targetStructure: .yyyyMMDD
        )

        XCTAssertEqual(plan.unrecognizedCount, 0)
        let destinations = Dictionary(
            uniqueKeysWithValues: plan.moves.map { (URL(fileURLWithPath: $0.sourcePath).lastPathComponent, $0.destinationPath) }
        )
        XCTAssertEqual(
            destinations["2024-04-08_001.jpg.xmp"],
            temporaryDirectoryURL.appendingPathComponent("2024/04/08/2024-04-08_001.jpg.xmp").standardizedFileURL.path
        )
        XCTAssertEqual(
            URL(fileURLWithPath: destinations["2024-04-08_001.jpg.xmp"] ?? "").deletingLastPathComponent().path,
            URL(fileURLWithPath: destinations["2024-04-08_001.jpg"] ?? "").deletingLastPathComponent().path
        )
        XCTAssertEqual(
            destinations["Unknown_002.heic.AAE"],
            temporaryDirectoryURL.appendingPathComponent("Unknown_Date/Unknown_002.heic.AAE").standardizedFileURL.path
        )
    }

    // AGENTS-INVARIANT: 4
    /// A Takeout `.json` copied beside its photo (`<managed name>.<media ext>.json`
    /// and the `.supplemental-metadata.json` form) moves with the photo, and an
    /// existing file at its new name is never overwritten.
    func testPlanAndExecuteMoveACopiedTakeoutJSONWithItsPhoto() throws {
        let photo = try writeFile(at: ["2024-04-08_001.jpg"])
        let plain = try writeFile(at: ["2024-04-08_001.jpg.json"])
        let supplemental = try writeFile(at: ["2024-04-08_001.jpg.supplemental-metadata.json"])
        let unknownPhoto = try writeFile(at: ["Unknown_002.heic"])
        let unknownSidecar = try writeFile(at: ["Unknown_002.heic.json"])
        let secondPhoto = try writeFile(at: ["2024-04-09_001.jpg"])
        let secondSidecar = try writeFile(at: ["2024-04-09_001.jpg.json"])
        let blocker = try writeFile(at: ["2024", "04", "09", "2024-04-09_001.jpg.json"])
        try Data("occupant".utf8).write(to: blocker)

        let plan = try ReorganizeExecutor().plan(destinationRoot: temporaryDirectoryURL, targetStructure: .yyyyMMDD)

        XCTAssertEqual(plan.unrecognizedCount, 0)
        let destinations = Dictionary(
            uniqueKeysWithValues: plan.moves.map { (URL(fileURLWithPath: $0.sourcePath).lastPathComponent, $0.destinationPath) }
        )
        let day = temporaryDirectoryURL.appendingPathComponent("2024/04/08")
        XCTAssertEqual(destinations["2024-04-08_001.jpg.json"], day.appendingPathComponent("2024-04-08_001.jpg.json").standardizedFileURL.path)
        XCTAssertEqual(
            destinations["2024-04-08_001.jpg.supplemental-metadata.json"],
            day.appendingPathComponent("2024-04-08_001.jpg.supplemental-metadata.json").standardizedFileURL.path
        )
        XCTAssertEqual(
            destinations["Unknown_002.heic.json"],
            temporaryDirectoryURL.appendingPathComponent("Unknown_Date/Unknown_002.heic.json").standardizedFileURL.path
        )

        let result = try ReorganizeExecutor().execute(plan: plan)

        XCTAssertEqual(result.failedCount, 0)
        for moved in [photo, plain, supplemental, unknownPhoto, unknownSidecar, secondPhoto] {
            XCTAssertFalse(FileManager.default.fileExists(atPath: moved.path), "\(moved.lastPathComponent) should have moved")
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: day.appendingPathComponent("2024-04-08_001.jpg.json").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: day.appendingPathComponent("2024-04-08_001.jpg.supplemental-metadata.json").path))
        // Occupied name: skipped, source kept, occupant intact.
        XCTAssertTrue(FileManager.default.fileExists(atPath: secondSidecar.path))
        XCTAssertEqual(try Data(contentsOf: blocker), Data("occupant".utf8))
        XCTAssertEqual(result.skippedCount, 1)
    }

    /// Only the exact form Chronoframe writes is a companion: other `.json`
    /// names stay unrecognized and are never moved.
    func testPlanKeepsLookalikeJSONNamesUnrecognized() throws {
        try writeFile(at: ["IMG_1234.jpg.json"])
        try writeFile(at: ["2024-04-08_001.notes.json"])
        try writeFile(at: ["2024-04-08_notes.jpg.json"])
        try writeFile(at: ["2024-04-08_001.jpg.other-metadata.json"])
        try writeFile(at: ["2024-04-08_001.supplemental-metadata.json"])

        let plan = try ReorganizeExecutor().plan(destinationRoot: temporaryDirectoryURL, targetStructure: .yyyyMMDD)

        XCTAssertEqual(plan.moves.count, 0)
        XCTAssertEqual(plan.unrecognizedCount, 5)
    }

    /// The companion extension strip is narrow: a companion extension on a
    /// name that is not `<managed name>.<media ext>.<companion ext>` stays
    /// unrecognized, and a non-companion double extension is untouched.
    func testPlanKeepsLookalikeCompanionNamesUnrecognized() throws {
        try writeFile(at: ["2024-04-08_001.notes.xmp"])
        try writeFile(at: ["2024-04-08_001.jpg.txt"])
        try writeFile(at: ["2024-04-08_notes.jpg.xmp"])
        try writeFile(at: ["IMG_1234.jpg.xmp"])

        let plan = try ReorganizeExecutor().plan(
            destinationRoot: temporaryDirectoryURL,
            targetStructure: .yyyyMMDD
        )

        XCTAssertEqual(plan.moves.count, 0)
        XCTAssertEqual(plan.unrecognizedCount, 4)
    }

    // AGENTS-INVARIANT: 4
    /// An appended-form companion travels with its photo, and an existing file
    /// at the companion's new name is never overwritten.
    func testExecuteMovesAppendedFormCompanionAndNeverOverwritesExistingOne() throws {
        let photo = try writeFile(at: ["2024-04-08_001.jpg"])
        let companion = try writeFile(at: ["2024-04-08_001.jpg.xmp"])
        let secondPhoto = try writeFile(at: ["2024-04-09_001.jpg"])
        let secondCompanion = try writeFile(at: ["2024-04-09_001.jpg.xmp"])
        let blocker = try writeFile(at: ["2024", "04", "09", "2024-04-09_001.jpg.xmp"])
        try Data("occupant".utf8).write(to: blocker)

        let plan = try ReorganizeExecutor().plan(
            destinationRoot: temporaryDirectoryURL,
            targetStructure: .yyyyMMDD
        )
        let result = try ReorganizeExecutor().execute(plan: plan)

        XCTAssertEqual(result.failedCount, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: photo.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: companion.path))
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: temporaryDirectoryURL.appendingPathComponent("2024/04/08/2024-04-08_001.jpg").path
        ))
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: temporaryDirectoryURL.appendingPathComponent("2024/04/08/2024-04-08_001.jpg.xmp").path
        ))

        // Occupied companion destination: skipped, source kept, occupant intact.
        XCTAssertFalse(FileManager.default.fileExists(atPath: secondPhoto.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: secondCompanion.path))
        XCTAssertEqual(try Data(contentsOf: blocker), Data("occupant".utf8))
        XCTAssertEqual(result.skippedCount, 1)
    }

    func testPlanRoutesUnknownDateFilesUnderUnknownDateBucket() throws {
        try writeFile(at: ["Unknown_Date", "Unknown_001.jpg"])

        let plan = try ReorganizeExecutor().plan(
            destinationRoot: temporaryDirectoryURL,
            targetStructure: .yyyyMMDD
        )

        // Already in Unknown_Date — same target since no date components are required.
        XCTAssertEqual(plan.moves.count, 0)
        XCTAssertEqual(plan.unchangedCount, 1)
    }

    func testPlanYYYYMonEventDetectsAndPreservesEventFolder() throws {
        // Source layout: 2024/Apr/Birthday/2024-04-08_001.jpg
        try writeFile(at: ["2024", "Apr", "Birthday", "2024-04-08_001.jpg"])

        // Reorg INTO yyyyMonEvent → unchanged.
        let plan = try ReorganizeExecutor().plan(
            destinationRoot: temporaryDirectoryURL,
            targetStructure: .yyyyMonEvent
        )
        XCTAssertEqual(plan.moves.count, 0)
        XCTAssertEqual(plan.unchangedCount, 1)
    }

    func testPlanMigratesYYYYMMDDIntoYYYYMonEventWithoutEvent() throws {
        try writeFile(at: ["2024", "04", "08", "2024-04-08_001.jpg"])

        let plan = try ReorganizeExecutor().plan(
            destinationRoot: temporaryDirectoryURL,
            targetStructure: .yyyyMonEvent
        )

        // No event known → file lands directly under YYYY/Mon/.
        XCTAssertEqual(plan.moves.count, 1)
        XCTAssertEqual(
            plan.moves[0].destinationPath,
            temporaryDirectoryURL.appendingPathComponent("2024/Apr/2024-04-08_001.jpg").standardizedFileURL.path
        )
    }

    func testPlanPreservesUnknownDateEventFolderInYYYYMonEvent() throws {
        try writeFile(at: ["Unknown_Date", "Birthday", "Unknown_001.jpg"])

        let plan = try ReorganizeExecutor().plan(
            destinationRoot: temporaryDirectoryURL,
            targetStructure: .yyyyMonEvent
        )

        XCTAssertEqual(plan.moves.count, 0)
        XCTAssertEqual(plan.unchangedCount, 1)
    }

    func testPlanSkipsSymlinkFiles() throws {
        let targetURL = try writeFile(at: ["2024-04-08_001.jpg"])
        let linkURL = temporaryDirectoryURL.appendingPathComponent("2024-04-09_001.jpg")
        try FileManager.default.createSymbolicLink(at: linkURL, withDestinationURL: targetURL)

        let plan = try ReorganizeExecutor().plan(
            destinationRoot: temporaryDirectoryURL,
            targetStructure: .yyyyMMDD
        )

        XCTAssertEqual(plan.moves.map(\.sourcePath), [targetURL.standardizedFileURL.path])
    }

    // MARK: - Execute

    func testExecuteMovesFilesAndCleansEmptyParents() throws {
        let fileURL = try writeFile(at: ["2024-04-08_001.HEIC"])

        let plan = try ReorganizeExecutor().plan(
            destinationRoot: temporaryDirectoryURL,
            targetStructure: .yyyyMMDD
        )

        let result = try ReorganizeExecutor().execute(plan: plan)

        XCTAssertEqual(result.movedCount, 1)
        XCTAssertEqual(result.failedCount, 0)
        XCTAssertEqual(result.skippedCount, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: temporaryDirectoryURL.appendingPathComponent("2024/04/08/2024-04-08_001.HEIC").path
        ))
    }

    func testExecuteWritesCompletedReceipt() throws {
        try writeFile(at: ["2024-04-08_001.HEIC"])
        let plan = try ReorganizeExecutor().plan(
            destinationRoot: temporaryDirectoryURL,
            targetStructure: .yyyyMMDD
        )

        let result = try ReorganizeExecutor().execute(plan: plan)
        let receipt = try decodeReceipt(at: try XCTUnwrap(result.receiptPath))

        XCTAssertEqual(receipt.schemaVersion, 2)
        XCTAssertEqual(receipt.operation, "reorganize")
        XCTAssertEqual(receipt.status, "COMPLETED")
        XCTAssertEqual(receipt.destinationRoot, temporaryDirectoryURL.standardizedFileURL.path)
        XCTAssertNotNil(receipt.finishedAt)
        XCTAssertNil(receipt.abortReason)
        XCTAssertEqual(receipt.items.count, 1)
        XCTAssertEqual(receipt.items[0].completed, true)
        XCTAssertTrue(receipt.items[0].destinationPath.hasSuffix("2024/04/08/2024-04-08_001.HEIC"))
    }

    func testExecuteRemovesEmptyParentDirectory() throws {
        let fileURL = try writeFile(at: ["2024", "04", "08", "2024-04-08_001.HEIC"])
        let plan = try ReorganizeExecutor().plan(
            destinationRoot: temporaryDirectoryURL,
            targetStructure: .flat
        )
        XCTAssertEqual(plan.moves.count, 1)

        _ = try ReorganizeExecutor().execute(plan: plan)

        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: temporaryDirectoryURL.appendingPathComponent("2024/04/08").path
            ),
            "Empty leaf directory should be cleaned up"
        )
    }

    func testExecuteSkipsWhenDestinationAlreadyExists() throws {
        // Pretend we got into a state where both old and new locations exist.
        let oldURL = try writeFile(at: ["2024-04-08_001.HEIC"])
        try writeFile(at: ["2024", "04", "08", "2024-04-08_001.HEIC"])

        let plan = try ReorganizeExecutor().plan(
            destinationRoot: temporaryDirectoryURL,
            targetStructure: .yyyyMMDD
        )

        let issues = Recorder<RunIssue>()
        let observer = ReorganizeExecutionObserver(onIssue: { issues.append($0) })
        let result = try ReorganizeExecutor().execute(plan: plan, observer: observer)

        XCTAssertEqual(result.movedCount, 0)
        XCTAssertEqual(result.skippedCount, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: oldURL.path), "Source must be preserved on collision")
        XCTAssertEqual(issues.count, 1)
        XCTAssertTrue(issues.values[0].message.contains("Destination exists"))
    }

    func testExecuteSkipsMovesEscapingDestinationRoot() throws {
        let outsideURL = temporaryDirectoryURL
            .deletingLastPathComponent()
            .appendingPathComponent("outside-\(UUID().uuidString).jpg")
        try Data("outside".utf8).write(to: outsideURL)
        defer { try? FileManager.default.removeItem(at: outsideURL) }

        let plan = ReorganizePlan(
            destinationRoot: temporaryDirectoryURL.path,
            targetStructure: .yyyyMMDD,
            moves: [
                ReorganizeMove(
                    sourcePath: outsideURL.path,
                    destinationPath: temporaryDirectoryURL.appendingPathComponent("2024/04/08/2024-04-08_001.jpg").path
                ),
            ],
            unchangedCount: 0,
            unrecognizedCount: 0
        )
        let issues = Recorder<RunIssue>()

        let result = try ReorganizeExecutor().execute(
            plan: plan,
            observer: ReorganizeExecutionObserver(onIssue: { issues.append($0) })
        )

        XCTAssertEqual(result.movedCount, 0)
        XCTAssertEqual(result.skippedCount, 1)
        XCTAssertTrue(issues.values.first?.message.contains("escaped") == true)
    }

    // AGENTS-INVARIANT: 1
    func testExecuteRefusesLinkedYearEvenWhenItsTargetIsInsideTheLibrary() throws {
        let source = try writeFile(at: ["2024-04-08_001.jpg"])
        let executor = ReorganizeExecutor()
        let plan = try executor.plan(destinationRoot: temporaryDirectoryURL, targetStructure: .yyyyMMDD)
        let redirected = temporaryDirectoryURL.appendingPathComponent("other")
        try FileManager.default.createDirectory(at: redirected, withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(
            at: temporaryDirectoryURL.appendingPathComponent("2024"), withDestinationURL: redirected
        )

        let result = try executor.execute(plan: plan)

        XCTAssertEqual(result.movedCount, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: redirected.path), [])
        let receipt = try decodeReceipt(at: try XCTUnwrap(result.receiptPath))
        XCTAssertFalse(receipt.items.contains(where: \.completed))
    }

    // AGENTS-INVARIANT: 1
    func testExecuteReopensSourceWithoutLinksAfterPreflightEvenForIdenticalBytes() throws {
        let original = try writeFile(at: ["library", "2024", "2024-04-08_001.jpg"])
        let outside = try writeFile(at: ["outside", original.lastPathComponent])
        let year = original.deletingLastPathComponent()
        let library = year.deletingLastPathComponent()
        let parked = library.appendingPathComponent("parked")
        let executor = ReorganizeExecutor()
        let plan = try executor.plan(destinationRoot: library, targetStructure: .flat)

        let result = try executor.execute(plan: plan, isCancelled: {
            do {
                try FileManager.default.moveItem(at: year, to: parked)
                try FileManager.default.createSymbolicLink(at: year, withDestinationURL: outside.deletingLastPathComponent())
            } catch { XCTFail("Could not swap source folder: \(error)") }
            return false
        })

        XCTAssertEqual(result.movedCount, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: outside.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: parked.appendingPathComponent(original.lastPathComponent).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: library.appendingPathComponent(original.lastPathComponent).path))
    }

    // AGENTS-INVARIANT: 1
    // AGENTS-INVARIANT: 8
    func testRevertRefusesLinkedOriginalAncestorWithMissingDescendants() throws {
        let moved = try writeFile(at: ["library", "2024-04-08_001.jpg"])
        let original = temporaryDirectoryURL.appendingPathComponent("library/2024/04/08/2024-04-08_001.jpg")
        let redirected = temporaryDirectoryURL.appendingPathComponent("outside")
        try FileManager.default.createDirectory(at: redirected, withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(
            at: temporaryDirectoryURL.appendingPathComponent("library/2024"), withDestinationURL: redirected
        )
        let receipt = try writeReceipt(items: [
            .init(sourcePath: original.path, destinationPath: moved.path,
                  hash: try FileIdentityHasher().hashIdentity(at: moved).rawValue, completed: true),
        ])

        let result = try ReorganizeExecutor().revert(receiptURL: receipt, destinationBoundary: moved.deletingLastPathComponent())

        XCTAssertEqual(result.movedCount, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: moved.path))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: redirected.path), [])
    }

    func testExecuteSkipsMissingSourceDuringPreflight() throws {
        let missingURL = temporaryDirectoryURL.appendingPathComponent("missing.jpg")
        let destinationURL = temporaryDirectoryURL.appendingPathComponent("2024/04/08/missing.jpg")
        let plan = ReorganizePlan(
            destinationRoot: temporaryDirectoryURL.path,
            targetStructure: .yyyyMMDD,
            moves: [
                ReorganizeMove(sourcePath: missingURL.path, destinationPath: destinationURL.path),
            ],
            unchangedCount: 0,
            unrecognizedCount: 0
        )
        let issues = Recorder<RunIssue>()

        let result = try ReorganizeExecutor().execute(
            plan: plan,
            observer: ReorganizeExecutionObserver(onIssue: { issues.append($0) })
        )
        let receipt = try decodeReceipt(at: try XCTUnwrap(result.receiptPath))

        XCTAssertEqual(result.skippedCount, 1)
        XCTAssertEqual(receipt.items.count, 0)
        XCTAssertTrue(issues.values.first?.message.contains("Source no longer exists") == true)
    }

    func testExecuteSkipsUnhashableSourceDuringPreflight() throws {
        let directoryURL = temporaryDirectoryURL.appendingPathComponent("2024-04-08_001.jpg", isDirectory: true)
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        let plan = ReorganizePlan(
            destinationRoot: temporaryDirectoryURL.path,
            targetStructure: .yyyyMMDD,
            moves: [
                ReorganizeMove(
                    sourcePath: directoryURL.path,
                    destinationPath: temporaryDirectoryURL.appendingPathComponent("2024/04/08/2024-04-08_001.jpg").path
                ),
            ],
            unchangedCount: 0,
            unrecognizedCount: 0
        )
        let issues = Recorder<RunIssue>()

        let result = try ReorganizeExecutor().execute(
            plan: plan,
            observer: ReorganizeExecutionObserver(onIssue: { issues.append($0) })
        )

        XCTAssertEqual(result.skippedCount, 1)
        XCTAssertTrue(issues.values.first?.message.contains("Could not prepare") == true)
    }

    func testExecuteRecordsMoveFailureWithoutMarkingReceiptItemCompleted() throws {
        let sourceURL = try writeFile(at: ["2024-04-08_001.jpg"])
        let blockedParentURL = temporaryDirectoryURL.appendingPathComponent("blocked")
        try Data("not a directory".utf8).write(to: blockedParentURL)
        let plan = ReorganizePlan(
            destinationRoot: temporaryDirectoryURL.path,
            targetStructure: .yyyyMMDD,
            moves: [
                ReorganizeMove(
                    sourcePath: sourceURL.path,
                    destinationPath: blockedParentURL.appendingPathComponent("2024-04-08_001.jpg").path
                ),
            ],
            unchangedCount: 0,
            unrecognizedCount: 0
        )
        let issues = Recorder<RunIssue>()

        let result = try ReorganizeExecutor().execute(
            plan: plan,
            observer: ReorganizeExecutionObserver(onIssue: { issues.append($0) })
        )
        let receipt = try decodeReceipt(at: try XCTUnwrap(result.receiptPath))

        XCTAssertEqual(result.failedCount, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: sourceURL.path))
        XCTAssertEqual(receipt.items.first?.completed, false)
        XCTAssertTrue(issues.values.first?.message.contains("Could not move") == true)
    }

    func testExecuteHonorsCancellation() throws {
        try writeFile(at: ["2024-04-08_001.HEIC"])
        try writeFile(at: ["2024-04-09_001.HEIC"])
        let plan = try ReorganizeExecutor().plan(
            destinationRoot: temporaryDirectoryURL,
            targetStructure: .yyyyMMDD
        )
        XCTAssertEqual(plan.moves.count, 2)

        let flag = AtomicFlag()
        let observer = ReorganizeExecutionObserver(onTaskProgress: { _, _ in flag.set(true) })

        let result = try ReorganizeExecutor().execute(
            plan: plan,
            observer: observer,
            isCancelled: { flag.value }
        )

        XCTAssertEqual(result.movedCount, 1, "Cancellation should stop the loop after one move")
    }

    func testExecuteCancellationFinalizesAbortedReceipt() throws {
        try writeFile(at: ["2024-04-08_001.HEIC"])
        try writeFile(at: ["2024-04-09_001.HEIC"])
        let plan = try ReorganizeExecutor().plan(
            destinationRoot: temporaryDirectoryURL,
            targetStructure: .yyyyMMDD
        )
        let cancellationGate = AtomicCounter()

        let result = try ReorganizeExecutor().execute(
            plan: plan,
            isCancelled: { cancellationGate.incrementAndGet() > 1 }
        )
        let receipt = try decodeReceipt(at: try XCTUnwrap(result.receiptPath))

        XCTAssertEqual(result.movedCount, 1)
        XCTAssertEqual(receipt.status, "ABORTED")
        XCTAssertNotNil(receipt.abortReason)
        XCTAssertEqual(receipt.items.filter(\.completed).count, 1)
    }

    func testExecuteReportsProgressEachStep() throws {
        try writeFile(at: ["2024-04-08_001.HEIC"])
        try writeFile(at: ["2024-04-08_002.HEIC"])
        try writeFile(at: ["2024-04-09_001.HEIC"])
        let plan = try ReorganizeExecutor().plan(
            destinationRoot: temporaryDirectoryURL,
            targetStructure: .yyyyMMDD
        )

        let startTotal = Box<Int>(-1)
        let progressEvents = Recorder<(Int, Int)>()
        let observer = ReorganizeExecutionObserver(
            onTaskStart: { total in startTotal.set(total) },
            onTaskProgress: { completed, total in progressEvents.append((completed, total)) }
        )

        _ = try ReorganizeExecutor().execute(plan: plan, observer: observer)

        XCTAssertEqual(startTotal.value, 3)
        XCTAssertEqual(progressEvents.count, 3)
        XCTAssertEqual(progressEvents.values.last?.0, 3)
        XCTAssertEqual(progressEvents.values.last?.1, 3)
    }

    func testExecuteEmptyPlanIsNoOp() throws {
        let plan = ReorganizePlan(
            destinationRoot: temporaryDirectoryURL.path,
            targetStructure: .yyyyMMDD,
            moves: [],
            unchangedCount: 0,
            unrecognizedCount: 0
        )
        let result = try ReorganizeExecutor().execute(plan: plan)
        XCTAssertEqual(result.movedCount, 0)
        XCTAssertEqual(result.skippedCount, 0)
        XCTAssertEqual(result.failedCount, 0)
        XCTAssertEqual(result.totalMoves, 0)
    }

    // MARK: - Revert

    func testRevertRestoresCompletedReorganizeMoveWhenHashMatches() throws {
        let originalURL = try writeFile(at: ["2024-04-08_001.HEIC"])
        let plan = try ReorganizeExecutor().plan(
            destinationRoot: temporaryDirectoryURL,
            targetStructure: .yyyyMMDD
        )
        let executeResult = try ReorganizeExecutor().execute(plan: plan)
        let receiptURL = URL(fileURLWithPath: try XCTUnwrap(executeResult.receiptPath))
        let movedURL = temporaryDirectoryURL.appendingPathComponent("2024/04/08/2024-04-08_001.HEIC")

        let revertResult = try ReorganizeExecutor().revert(receiptURL: receiptURL)

        XCTAssertEqual(revertResult.movedCount, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: originalURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: movedURL.path))
    }

    /// The day folders a layout change made go with their last file, up to the first folder that
    /// still holds something, and never the library itself.
    func testRevertRemovesTheFoldersItEmptied() throws {
        try writeFile(at: ["2024-04-08_001.HEIC"])
        try writeFile(at: ["2024-05-09_001.HEIC"])
        let plan = try ReorganizeExecutor().plan(destinationRoot: temporaryDirectoryURL, targetStructure: .yyyyMMDD)
        let receiptURL = URL(fileURLWithPath: try XCTUnwrap(ReorganizeExecutor().execute(plan: plan).receiptPath))
        let note = try writeFile(at: ["2024", "05", "note.txt"])

        let result = try ReorganizeExecutor().revert(receiptURL: receiptURL)

        XCTAssertEqual(result.movedCount, 2)
        let path = { (relative: String) in self.temporaryDirectoryURL.appendingPathComponent(relative).path }
        XCTAssertFalse(FileManager.default.fileExists(atPath: path("2024/04")))
        XCTAssertFalse(FileManager.default.fileExists(atPath: path("2024/05/09")))
        XCTAssertTrue(FileManager.default.fileExists(atPath: note.path), "a folder that holds anything stays")
    }

    func testRevertSkipsChangedMovedFile() throws {
        let originalURL = try writeFile(at: ["2024-04-08_001.HEIC"])
        let plan = try ReorganizeExecutor().plan(
            destinationRoot: temporaryDirectoryURL,
            targetStructure: .yyyyMMDD
        )
        let executeResult = try ReorganizeExecutor().execute(plan: plan)
        let receiptURL = URL(fileURLWithPath: try XCTUnwrap(executeResult.receiptPath))
        let movedURL = temporaryDirectoryURL.appendingPathComponent("2024/04/08/2024-04-08_001.HEIC")
        try Data("changed".utf8).write(to: movedURL)
        let issues = Recorder<RunIssue>()

        let revertResult = try ReorganizeExecutor().revert(
            receiptURL: receiptURL,
            observer: ReorganizeExecutionObserver(onIssue: { issues.append($0) })
        )

        XCTAssertEqual(revertResult.skippedCount, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: originalURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: movedURL.path))
        XCTAssertTrue(issues.values.first?.message.contains("changed") == true)
    }

    func testRevertSkipsReceiptPathsEscapingRoot() throws {
        let outsideURL = temporaryDirectoryURL
            .deletingLastPathComponent()
            .appendingPathComponent("outside-reorg-\(UUID().uuidString).jpg")
        try Data("outside".utf8).write(to: outsideURL)
        defer { try? FileManager.default.removeItem(at: outsideURL) }
        let receiptURL = try writeReceipt(
            items: [
                ReorganizeAuditReceipt.Item(
                    sourcePath: temporaryDirectoryURL.appendingPathComponent("original.jpg").path,
                    destinationPath: outsideURL.path,
                    hash: "7_outside",
                    completed: true
                ),
            ]
        )
        let issues = Recorder<RunIssue>()

        let result = try ReorganizeExecutor().revert(
            receiptURL: receiptURL,
            observer: ReorganizeExecutionObserver(onIssue: { issues.append($0) })
        )

        XCTAssertEqual(result.skippedCount, 1)
        XCTAssertTrue(issues.values.first?.message.contains("escaped") == true)
    }

    func testRevertSkipsSymlinkEscapedReceiptPathsInsideRoot() throws {
        let outsideRoot = temporaryDirectoryURL
            .deletingLastPathComponent()
            .appendingPathComponent("outside-reorg-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: outsideRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: outsideRoot) }

        let outsideURL = outsideRoot.appendingPathComponent("outside.jpg")
        try Data("outside".utf8).write(to: outsideURL)
        let linkURL = temporaryDirectoryURL.appendingPathComponent("linked")
        try FileManager.default.createSymbolicLink(at: linkURL, withDestinationURL: outsideRoot)
        let escapedReceiptPath = linkURL.appendingPathComponent("outside.jpg")

        let receiptURL = try writeReceipt(
            items: [
                ReorganizeAuditReceipt.Item(
                    sourcePath: temporaryDirectoryURL.appendingPathComponent("original.jpg").path,
                    destinationPath: escapedReceiptPath.path,
                    hash: "7_outside",
                    completed: true
                ),
            ]
        )
        let issues = Recorder<RunIssue>()

        let result = try ReorganizeExecutor().revert(
            receiptURL: receiptURL,
            observer: ReorganizeExecutionObserver(onIssue: { issues.append($0) })
        )

        XCTAssertEqual(result.skippedCount, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: outsideURL.path))
        XCTAssertTrue(issues.values.first?.message.contains("escaped") == true)
    }

    func testRevertSkipsMissingMovedFile() throws {
        let receiptURL = try writeReceipt(
            items: [
                ReorganizeAuditReceipt.Item(
                    sourcePath: temporaryDirectoryURL.appendingPathComponent("original.jpg").path,
                    destinationPath: temporaryDirectoryURL.appendingPathComponent("missing.jpg").path,
                    hash: "7_missing",
                    completed: true
                ),
            ]
        )
        let issues = Recorder<RunIssue>()

        let result = try ReorganizeExecutor().revert(
            receiptURL: receiptURL,
            observer: ReorganizeExecutionObserver(onIssue: { issues.append($0) })
        )

        XCTAssertEqual(result.skippedCount, 1)
        XCTAssertTrue(issues.values.first?.message.contains("no longer present") == true)
    }

    func testRevertSkipsWhenOriginalPathAlreadyExists() throws {
        let originalURL = try writeFile(at: ["2024-04-08_001.HEIC"])
        let plan = try ReorganizeExecutor().plan(
            destinationRoot: temporaryDirectoryURL,
            targetStructure: .yyyyMMDD
        )
        let executeResult = try ReorganizeExecutor().execute(plan: plan)
        let receiptURL = URL(fileURLWithPath: try XCTUnwrap(executeResult.receiptPath))
        try Data("new file".utf8).write(to: originalURL)

        let issues = Recorder<RunIssue>()
        let revertResult = try ReorganizeExecutor().revert(
            receiptURL: receiptURL,
            observer: ReorganizeExecutionObserver(onIssue: { issues.append($0) })
        )

        XCTAssertEqual(revertResult.skippedCount, 1)
        XCTAssertTrue(issues.values.first?.message.contains("Original path already exists") == true)
    }

    func testRevertReportsRestoreFailure() throws {
        let movedURL = try writeFile(at: ["2024", "04", "08", "2024-04-08_001.jpg"])
        let identity = try FileIdentityHasher().hashIdentity(at: movedURL)
        let blockedParent = temporaryDirectoryURL.appendingPathComponent("blocked")
        try Data("not a directory".utf8).write(to: blockedParent)
        let receiptURL = try writeReceipt(
            items: [
                ReorganizeAuditReceipt.Item(
                    sourcePath: blockedParent.appendingPathComponent("2024-04-08_001.jpg").path,
                    destinationPath: movedURL.path,
                    hash: identity.rawValue,
                    completed: true
                ),
            ]
        )
        let issues = Recorder<RunIssue>()

        let result = try ReorganizeExecutor().revert(
            receiptURL: receiptURL,
            observer: ReorganizeExecutionObserver(onIssue: { issues.append($0) })
        )

        XCTAssertEqual(result.failedCount, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: movedURL.path))
        XCTAssertTrue(issues.values.first?.message.contains("Could not restore") == true)
    }

    // MARK: - Exclusive move (INV-28)

    // AGENTS-INVARIANT: 28
    func testExecuteNeverReplacesAFileThatAppearsAfterTheExistenceCheck() throws {
        let sourceURL = try writeFile(at: ["2024-04-08_001.HEIC"])
        let plan = try ReorganizeExecutor().plan(destinationRoot: temporaryDirectoryURL, targetStructure: .yyyyMMDD)
        let targetURL = try XCTUnwrap(plan.moves.first).destinationPath
        // A concurrent writer creates the target after the executor's fileExists check, just before the rename.
        let operations = InjectableReorganizeFileOperations { source, destination in
            try? FileManager.default.createDirectory(
                atPath: (destination as NSString).deletingLastPathComponent,
                withIntermediateDirectories: true
            )
            try? Data("someone else".utf8).write(to: URL(fileURLWithPath: destination))
            return nil
        }
        let issues = Recorder<RunIssue>()

        let result = try ReorganizeExecutor(fileOperations: operations).execute(
            plan: plan,
            observer: ReorganizeExecutionObserver(onIssue: { issues.append($0) })
        )
        let receipt = try decodeReceipt(at: try XCTUnwrap(result.receiptPath))

        XCTAssertEqual(result.movedCount, 0)
        XCTAssertEqual(result.skippedCount, 1)
        XCTAssertEqual(result.failedCount, 0)
        XCTAssertEqual(try String(contentsOfFile: targetURL, encoding: .utf8), "someone else")
        XCTAssertEqual(try String(contentsOf: sourceURL, encoding: .utf8), "test")
        XCTAssertEqual(receipt.items.first?.completed, false)
        XCTAssertEqual(receipt.items.first?.mutationState, .skipped)
        XCTAssertTrue(issues.values.first?.message.contains("Destination exists") == true)
        XCTAssertEqual(operations.moveItemCount, 0)
    }

    // AGENTS-INVARIANT: 28
    func testExecuteOnRemoteDestinationAbortsWhenExclusiveRenameIsUnsupported() throws {
        let firstURL = try writeFile(at: ["2024-04-08_001.HEIC"])
        let secondURL = try writeFile(at: ["2024-04-09_001.HEIC"])
        let plan = try ReorganizeExecutor().plan(destinationRoot: temporaryDirectoryURL, targetStructure: .yyyyMMDD)
        XCTAssertEqual(plan.moves.count, 2)
        let operations = InjectableReorganizeFileOperations { _, _ in ENOTSUP }
        let issues = Recorder<RunIssue>()

        let result = try ReorganizeExecutor(
            fileOperations: operations,
            remotePolicyProvider: { _ in Self.remotePolicy() }
        ).execute(
            plan: plan,
            observer: ReorganizeExecutionObserver(onIssue: { issues.append($0) })
        )
        let receipt = try decodeReceipt(at: try XCTUnwrap(result.receiptPath))

        XCTAssertEqual(result.movedCount, 0)
        XCTAssertEqual(operations.exclusiveRenameCount, 1, "The run stops at the first unsupported rename")
        XCTAssertEqual(operations.moveItemCount, 0, "Remote policy never falls back to moveItem")
        XCTAssertTrue(FileManager.default.fileExists(atPath: firstURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: secondURL.path))
        XCTAssertEqual(receipt.status, "ABORTED")
        XCTAssertNotNil(receipt.abortReason)
        XCTAssertEqual(result.failedCount, 1, "The stopped move counts as a failure so the run cannot read as complete")
        XCTAssertEqual(result.abortReason, receipt.abortReason)
        XCTAssertTrue(receipt.items.allSatisfy { !$0.completed })
        XCTAssertTrue(issues.values.contains { $0.severity == .error })
    }

    func testExecuteOnLocalDestinationFallsBackWhenExclusiveRenameIsUnsupported() throws {
        let sourceURL = try writeFile(at: ["2024-04-08_001.HEIC"])
        let plan = try ReorganizeExecutor().plan(destinationRoot: temporaryDirectoryURL, targetStructure: .yyyyMMDD)
        let operations = InjectableReorganizeFileOperations { _, _ in ENOTSUP }

        let result = try ReorganizeExecutor(fileOperations: operations).execute(plan: plan)

        XCTAssertEqual(result.movedCount, 1)
        XCTAssertEqual(operations.moveItemCount, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: sourceURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: try XCTUnwrap(plan.moves.first).destinationPath))
    }

    // AGENTS-INVARIANT: 1
    // AGENTS-INVARIANT: 28
    func testLocalFallbackRefusesYearSwappedForLinkAfterExclusiveRenameAttempt() throws {
        let source = try writeFile(at: ["library", "2024-04-08_001.jpg"])
        let library = source.deletingLastPathComponent()
        let redirected = temporaryDirectoryURL.appendingPathComponent("outside")
        try FileManager.default.createDirectory(at: redirected, withIntermediateDirectories: false)
        let plan = try ReorganizeExecutor().plan(destinationRoot: library, targetStructure: .yyyy)
        let operations = InjectableReorganizeFileOperations { _, _ in
            let year = library.appendingPathComponent("2024")
            do {
                try FileManager.default.moveItem(at: year, to: library.appendingPathComponent("parked"))
                try FileManager.default.createSymbolicLink(at: year, withDestinationURL: redirected)
                return ENOTSUP
            } catch { return EIO }
        }

        let result = try ReorganizeExecutor(fileOperations: operations).execute(plan: plan)

        XCTAssertEqual(operations.exclusiveRenameCount, 1)
        XCTAssertEqual(result.movedCount, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: redirected.path), [])
        XCTAssertTrue(try library.appendingPathComponent("2024").resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true)
    }

    func testExecuteOnLocalFallbackStillSkipsAnExistingDestination() throws {
        let sourceURL = try writeFile(at: ["2024-04-08_001.HEIC"])
        let plan = try ReorganizeExecutor().plan(destinationRoot: temporaryDirectoryURL, targetStructure: .yyyyMMDD)
        let operations = InjectableReorganizeFileOperations { _, destination in
            try? FileManager.default.createDirectory(
                atPath: (destination as NSString).deletingLastPathComponent,
                withIntermediateDirectories: true
            )
            try? Data("someone else".utf8).write(to: URL(fileURLWithPath: destination))
            return ENOTSUP
        }

        let result = try ReorganizeExecutor(fileOperations: operations).execute(plan: plan)

        XCTAssertEqual(result.skippedCount, 1)
        XCTAssertEqual(operations.moveItemCount, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: sourceURL.path))
        XCTAssertEqual(try String(contentsOfFile: try XCTUnwrap(plan.moves.first).destinationPath, encoding: .utf8), "someone else")
    }

    // AGENTS-INVARIANT: 28
    func testRevertNeverReplacesAFileThatAppearsAfterTheExistenceCheck() throws {
        let originalURL = try writeFile(at: ["2024-04-08_001.HEIC"])
        let plan = try ReorganizeExecutor().plan(destinationRoot: temporaryDirectoryURL, targetStructure: .yyyyMMDD)
        let executeResult = try ReorganizeExecutor().execute(plan: plan)
        let receiptURL = URL(fileURLWithPath: try XCTUnwrap(executeResult.receiptPath))
        let movedPath = try XCTUnwrap(plan.moves.first).destinationPath
        let operations = InjectableReorganizeFileOperations { _, destination in
            try? Data("someone else".utf8).write(to: URL(fileURLWithPath: destination))
            return nil
        }
        let issues = Recorder<RunIssue>()

        let result = try ReorganizeExecutor(fileOperations: operations).revert(
            receiptURL: receiptURL,
            observer: ReorganizeExecutionObserver(onIssue: { issues.append($0) })
        )

        XCTAssertEqual(result.movedCount, 0)
        XCTAssertEqual(result.skippedCount, 1)
        XCTAssertEqual(try String(contentsOf: originalURL, encoding: .utf8), "someone else")
        XCTAssertEqual(try String(contentsOfFile: movedPath, encoding: .utf8), "test")
        XCTAssertTrue(issues.values.first?.message.contains("Original path already exists") == true)
        XCTAssertEqual(operations.moveItemCount, 0)
    }

    // AGENTS-INVARIANT: 28
    func testRevertOnRemoteDestinationStopsWhenExclusiveRenameIsUnsupported() throws {
        let first = try writeFile(at: ["2024-04-08_001.HEIC"])
        let second = try writeFile(at: ["2024-04-09_001.HEIC"])
        let plan = try ReorganizeExecutor().plan(destinationRoot: temporaryDirectoryURL, targetStructure: .yyyyMMDD)
        let executeResult = try ReorganizeExecutor().execute(plan: plan)
        XCTAssertEqual(executeResult.movedCount, 2)
        let receiptURL = URL(fileURLWithPath: try XCTUnwrap(executeResult.receiptPath))
        let operations = InjectableReorganizeFileOperations { _, _ in ENOTSUP }
        let issues = Recorder<RunIssue>()

        let result = try ReorganizeExecutor(
            fileOperations: operations,
            remotePolicyProvider: { _ in Self.remotePolicy() }
        ).revert(
            receiptURL: receiptURL,
            observer: ReorganizeExecutionObserver(onIssue: { issues.append($0) })
        )

        XCTAssertEqual(result.movedCount, 0)
        XCTAssertEqual(result.failedCount, 1)
        XCTAssertEqual(operations.exclusiveRenameCount, 1, "The restore stops at the first unsupported rename")
        XCTAssertNotNil(result.abortReason)
        XCTAssertEqual(operations.moveItemCount, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: second.path))
        XCTAssertTrue(issues.values.contains { $0.severity == .error })
    }

    func testRevertOnLocalDestinationFallsBackWhenExclusiveRenameIsUnsupported() throws {
        let originalURL = try writeFile(at: ["2024-04-08_001.HEIC"])
        let plan = try ReorganizeExecutor().plan(destinationRoot: temporaryDirectoryURL, targetStructure: .yyyyMMDD)
        let executeResult = try ReorganizeExecutor().execute(plan: plan)
        let receiptURL = URL(fileURLWithPath: try XCTUnwrap(executeResult.receiptPath))
        let operations = InjectableReorganizeFileOperations { _, _ in ENOTSUP }

        let result = try ReorganizeExecutor(fileOperations: operations).revert(receiptURL: receiptURL)

        XCTAssertEqual(result.movedCount, 1)
        XCTAssertEqual(operations.moveItemCount, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: originalURL.path))
    }

    // AGENTS-INVARIANT: 8
    // AGENTS-INVARIANT: 28
    func testRevertIgnoresTamperedReceiptDestinationRootForBoundaryAndRemotePolicy() throws {
        let outsideDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ReorganizeOutside-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: outsideDir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: outsideDir) }

        let movedOutside = outsideDir.appendingPathComponent("moved.jpg")
        let targetOutside = outsideDir.appendingPathComponent("restored.jpg")
        try Data("outside-photo".utf8).write(to: movedOutside)
        let hash = try FileIdentityHasher().hashIdentity(at: movedOutside).rawValue

        let logsDir = temporaryDirectoryURL.appendingPathComponent(".organize_logs", isDirectory: true)
        try FileManager.default.createDirectory(at: logsDir, withIntermediateDirectories: true)
        let receiptURL = logsDir.appendingPathComponent("reorganize_audit_receipt_tampered.json")
        let receipt = ReorganizeAuditReceipt(
            schemaVersion: 2,
            runID: UUID(),
            operation: "reorganize",
            status: "COMPLETED",
            startedAt: Date(),
            finishedAt: Date(),
            destinationRoot: outsideDir.standardizedFileURL.path,
            items: [
                ReorganizeAuditReceipt.Item(
                    sourcePath: targetOutside.path,
                    destinationPath: movedOutside.path,
                    hash: hash,
                    completed: true
                ),
            ],
            abortReason: nil
        )
        try JSONEncoder().encode(receipt).write(to: receiptURL)

        let policyQueriedPaths = Recorder<String>()
        let executor = ReorganizeExecutor(
            fileOperations: InjectableReorganizeFileOperations { _, _ in nil },
            remotePolicyProvider: { url in
                policyQueriedPaths.append(url.standardizedFileURL.path)
                return .local
            }
        )
        let result = try executor.revert(receiptURL: receiptURL)

        XCTAssertEqual(result.movedCount, 0, "Tampered receipt.destinationRoot must not authorize moves outside the library boundary")
        XCTAssertEqual(result.skippedCount, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: movedOutside.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: targetOutside.path))
        XCTAssertEqual(
            policyQueriedPaths.values,
            [temporaryDirectoryURL.standardizedFileURL.path],
            "remotePolicyProvider must classify the trusted boundary, not receipt.destinationRoot"
        )
    }

    // AGENTS-INVARIANT: 8
    func testRevertRefusesReceiptOutsideOrganizeLogsWithoutExplicitBoundary() throws {
        let moved = try writeFile(at: ["2024", "04", "08", "2024-04-08_001.HEIC"])
        let original = temporaryDirectoryURL.appendingPathComponent("2024-04-08_001.HEIC")
        let hash = try FileIdentityHasher().hashIdentity(at: moved).rawValue
        let receipt = ReorganizeAuditReceipt(
            schemaVersion: 2,
            runID: UUID(),
            operation: "reorganize",
            status: "COMPLETED",
            startedAt: Date(),
            finishedAt: Date(),
            destinationRoot: temporaryDirectoryURL.standardizedFileURL.path,
            items: [
                ReorganizeAuditReceipt.Item(
                    sourcePath: original.path,
                    destinationPath: moved.path,
                    hash: hash,
                    completed: true
                ),
            ],
            abortReason: nil
        )
        let strayReceiptURL = temporaryDirectoryURL.appendingPathComponent("stray-reorganize-receipt.json")
        try JSONEncoder().encode(receipt).write(to: strayReceiptURL)

        XCTAssertThrowsError(try ReorganizeExecutor().revert(receiptURL: strayReceiptURL)) { error in
            XCTAssertEqual(
                error as? ReorganizeRevertError,
                .missingDestinationBoundary(receiptPath: strayReceiptURL.path)
            )
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: moved.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: original.path))

        // With an explicit boundary, reverting the same stray receipt succeeds within that boundary.
        let result = try ReorganizeExecutor().revert(
            receiptURL: strayReceiptURL,
            destinationBoundary: temporaryDirectoryURL
        )
        XCTAssertEqual(result.movedCount, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: original.path))
    }

    private static func remotePolicy() -> NASRemoteCopyPolicy {
        NASRemoteCopyPolicy(
            isRemote: true,
            volume: NASVolumeObservation(
                kind: .remote,
                fileSystemType: "smbfs",
                mountPoint: "/Volumes/Photos",
                serverHost: "nas.local",
                shareName: "Photos",
                fileSystemID: 1,
                observedPath: "/Volumes/Photos"
            )
        )
    }

    /// Real filesystem operations, except that `beforeExclusiveRename` runs first for each exclusive
    /// rename: it may create a competing file, and returns an errno to report instead of renaming
    /// (nil performs the real `RENAME_EXCL` rename).
    private final class InjectableReorganizeFileOperations: ReorganizeFileOperations, @unchecked Sendable {
        private let lock = NSLock()
        private var _moveItemCount = 0
        private var _exclusiveRenameCount = 0
        private let beforeExclusiveRename: @Sendable (String, String) -> Int32?
        var moveItemCount: Int { lock.withLock { _moveItemCount } }
        var exclusiveRenameCount: Int { lock.withLock { _exclusiveRenameCount } }

        init(beforeExclusiveRename: @escaping @Sendable (String, String) -> Int32?) {
            self.beforeExclusiveRename = beforeExclusiveRename
        }

        func fileExists(atPath path: String) -> Bool { FileManager.default.fileExists(atPath: path) }
        func fileExists(atPath path: String, isDirectory: UnsafeMutablePointer<ObjCBool>?) -> Bool {
            FileManager.default.fileExists(atPath: path, isDirectory: isDirectory)
        }
        func createDirectory(at url: URL, withIntermediateDirectories createIntermediates: Bool) throws {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: createIntermediates)
        }
        func moveItem(at source: ReorganizeLocation, to destination: ReorganizeLocation) throws {
            lock.withLock { _moveItemCount += 1 }
            try source.moveClaimingName(to: destination)
        }
        func exclusiveRename(from source: ReorganizeLocation, to destination: ReorganizeLocation) -> Int32 {
            lock.withLock { _exclusiveRenameCount += 1 }
            if let injected = beforeExclusiveRename(source.path, destination.path) { return injected }
            return source.exclusiveRename(to: destination)
        }
        func enumerator(
            at url: URL,
            includingPropertiesForKeys keys: [URLResourceKey]?,
            options mask: FileManager.DirectoryEnumerationOptions
        ) -> FileManager.DirectoryEnumerator? {
            FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys, options: mask)
        }
    }

    // MARK: - Helpers

    @discardableResult
    private func writeFile(at relativeComponents: [String]) throws -> URL {
        var url = temporaryDirectoryURL!
        for (index, component) in relativeComponents.enumerated() {
            if index < relativeComponents.count - 1 {
                url.appendPathComponent(component, isDirectory: true)
            } else {
                url.appendPathComponent(component)
            }
        }
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("test".utf8).write(to: url)
        return url
    }

    private func decodeReceipt(at path: String) throws -> ReorganizeAuditReceipt {
        try JSONDecoder().decode(
            ReorganizeAuditReceipt.self,
            from: Data(contentsOf: URL(fileURLWithPath: path))
        )
    }

    private func writeReceipt(items: [ReorganizeAuditReceipt.Item]) throws -> URL {
        let receipt = ReorganizeAuditReceipt(
            schemaVersion: 1,
            runID: UUID(),
            operation: "reorganize",
            status: "COMPLETED",
            startedAt: Date(),
            finishedAt: Date(),
            destinationRoot: temporaryDirectoryURL.standardizedFileURL.path,
            items: items,
            abortReason: nil
        )
        let logsDirectory = temporaryDirectoryURL.appendingPathComponent(".organize_logs", isDirectory: true)
        try FileManager.default.createDirectory(at: logsDirectory, withIntermediateDirectories: true)
        let receiptURL = logsDirectory.appendingPathComponent("reorganize-test-receipt-\(UUID().uuidString).json")
        try JSONEncoder().encode(receipt).write(to: receiptURL)
        return receiptURL
    }

    private final class AtomicFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var _value = false
        var value: Bool {
            lock.lock(); defer { lock.unlock() }
            return _value
        }
        func set(_ newValue: Bool) {
            lock.lock(); defer { lock.unlock() }
            _value = newValue
        }
    }

    private final class AtomicCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0

        func incrementAndGet() -> Int {
            lock.lock(); defer { lock.unlock() }
            value += 1
            return value
        }
    }

    private final class Recorder<Element>: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [Element] = []
        func append(_ value: Element) {
            lock.lock(); defer { lock.unlock() }
            items.append(value)
        }
        var values: [Element] {
            lock.lock(); defer { lock.unlock() }
            return items
        }
        var count: Int { values.count }
    }

    private final class Box<T>: @unchecked Sendable {
        private let lock = NSLock()
        private var _value: T
        init(_ value: T) { self._value = value }
        var value: T {
            lock.lock(); defer { lock.unlock() }
            return _value
        }
        func set(_ newValue: T) {
            lock.lock(); defer { lock.unlock() }
            _value = newValue
        }
    }
}
