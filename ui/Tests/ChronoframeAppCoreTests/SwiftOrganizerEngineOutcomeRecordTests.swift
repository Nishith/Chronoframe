import Darwin
import Foundation
import XCTest
@testable import ChronoframeAppCore

/// WP-02 (find-and-account C-03): the engine writes the per-file outcome record
/// after the executor returns and before the final summary, and never lets a
/// failure to do so change the run's status.
@MainActor
final class SwiftOrganizerEngineOutcomeRecordTests: XCTestCase {
    private var temporaryDirectoryURL: URL!

    override func setUp() async throws {
        temporaryDirectoryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("SwiftOrganizerEngineOutcomeRecordTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporaryDirectoryURL, withIntermediateDirectories: true)
        // Discovery reports symlink-resolved paths (/private/var, not /var).
        if let real = realpath(temporaryDirectoryURL.path, nil) {
            temporaryDirectoryURL = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            free(real)
        }
    }

    override func tearDown() async throws {
        if let temporaryDirectoryURL {
            try? FileManager.default.removeItem(at: temporaryDirectoryURL)
        }
        temporaryDirectoryURL = nil
    }

    // MARK: - Tests

    func testTransferWritesOutcomeRecordWithReceiptPathAndCounts() async throws {
        let (source, destination) = try makeFolders()
        let newFile = source.appendingPathComponent("IMG_20240102_101010.jpg")
        let existing = source.appendingPathComponent("IMG_20230505_101010.jpg")
        let notes = source.appendingPathComponent("notes.txt")
        try Data("new-bytes".utf8).write(to: newFile)
        try Data("existing-bytes".utf8).write(to: existing)
        try Data("not media".utf8).write(to: notes)
        // The destination already holds the same bytes as `existing`.
        let alreadyThere = destination.appendingPathComponent("2023/05/05/2023-05-05_001.jpg")
        try FileManager.default.createDirectory(at: alreadyThere.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("existing-bytes".utf8).write(to: alreadyThere)

        let engine = makeEngine()
        let events = try await collect(try engine.start(transferConfiguration(source, destination)))
        let summary = try completeSummary(events)

        XCTAssertEqual(summary.status, .finished)
        let receiptPath = try XCTUnwrap(summary.artifacts.receiptPath)
        let recordPath = try XCTUnwrap(summary.artifacts.outcomeRecordPath)
        XCTAssertTrue(FileManager.default.fileExists(atPath: recordPath))

        let record = try RunOutcomeRecordIO.read(at: URL(fileURLWithPath: recordPath))
        XCTAssertEqual(record.scope, .full)
        XCTAssertEqual(record.sourceKind, .folder)
        XCTAssertEqual(record.runStatus, RunStatus.finished.rawValue)
        XCTAssertEqual(record.sourceRoot, source.path)
        XCTAssertEqual(record.destinationRoot, destination.path)
        XCTAssertEqual(record.receiptRelativePaths, [".organize_logs/" + URL(fileURLWithPath: receiptPath).lastPathComponent])
        XCTAssertEqual(record.count(.copiedVerified, includingCompanions: false), 1)
        XCTAssertEqual(record.count(.alreadyPresent, includingCompanions: false), 1)
        XCTAssertEqual(record.exclusions.total, 1)
        XCTAssertEqual(record.exclusions.counts[RunExclusionReason.unsupportedType.rawValue], 1)
        XCTAssertTrue(record.isComplete)

        let copied = try XCTUnwrap(record.items.first { $0.outcome == .copiedVerified })
        XCTAssertEqual(copied.sourcePath, newFile.path)
        XCTAssertNotNil(copied.destinationPath)

        let reconciliation = RunOutcomeReconciliation.check(record, against: RunAccounting.finished(summary.metrics))
        XCTAssertTrue(reconciliation.agrees, "difference \(reconciliation.difference)")
    }

    func testRecordListsCompanionUnderItsOwner() async throws {
        let (source, destination) = try makeFolders()
        let photo = source.appendingPathComponent("IMG_20240102_101010.jpg")
        let sidecar = source.appendingPathComponent("IMG_20240102_101010.xmp")
        try Data("photo".utf8).write(to: photo)
        try Data("<xmp/>".utf8).write(to: sidecar)

        let events = try await collect(try makeEngine().start(transferConfiguration(source, destination)))
        let summary = try completeSummary(events)
        let record = try RunOutcomeRecordIO.read(at: URL(fileURLWithPath: try XCTUnwrap(summary.artifacts.outcomeRecordPath)))

        let companion = try XCTUnwrap(record.items.first { $0.sourcePath == sidecar.path })
        XCTAssertEqual(companion.role, .companion)
        XCTAssertEqual(companion.ownerSourcePath, photo.path)
        XCTAssertEqual(companion.outcome, .copiedVerified)
        XCTAssertEqual(record.count(.copiedVerified, includingCompanions: true), 2)
        XCTAssertEqual(record.count(.copiedVerified, includingCompanions: false), 1)
        XCTAssertEqual(record.mediaItemCount, 1)
    }

    func testCancelledTransferLeavesUnresolvedItems() async throws {
        let (source, destination) = try makeFolders()
        for index in 1...20 {
            let day = String(format: "%02d", index)
            try Data("original-\(index)".utf8).write(to: source.appendingPathComponent("IMG_202401\(day)_101010.jpg"))
        }
        // Let one real verified copy land, then keep disk space unavailable so the
        // remaining workers cannot race to completion before cancellation.
        var executor = TransferExecutor()
        executor.freeDiskSpaceProvider = { _ in
            let copies = FileManager.default.enumerator(at: destination, includingPropertiesForKeys: nil)?
                .compactMap { $0 as? URL }.filter { $0.pathExtension == "jpg" } ?? []
            return copies.isEmpty ? Int64.max : 0
        }
        let engine = makeEngine(transferExecutor: executor)
        var configuration = transferConfiguration(source, destination)
        configuration.parallelTransferEnabled = false

        var finalSummary: RunSummary?
        var sawPause = false
        for try await event in try engine.start(configuration) {
            if case let .issue(issue) = event, issue.message.contains("Paused: Insufficient disk space"), !sawPause {
                sawPause = true
                engine.cancelCurrentRun()
            }
            if case let .complete(summary) = event { finalSummary = summary }
        }
        XCTAssertTrue(sawPause)
        let summary = try XCTUnwrap(finalSummary)
        XCTAssertEqual(summary.status, .cancelled)

        let record = try RunOutcomeRecordIO.read(at: URL(fileURLWithPath: try XCTUnwrap(summary.artifacts.outcomeRecordPath)))
        XCTAssertEqual(record.runStatus, RunStatus.cancelled.rawValue)
        XCTAssertEqual(record.count(.copiedVerified, includingCompanions: true), summary.metrics.copiedCount)
        let unresolved = record.items.filter { $0.outcome == .unresolved }
        XCTAssertFalse(unresolved.isEmpty)
        XCTAssertTrue(unresolved.allSatisfy { $0.detail == "pending" })
        XCTAssertEqual(record.items.count, 20)
        XCTAssertFalse(record.isComplete)
    }

    func testRecordWriteFailureIsWarningNotRunFailure() async throws {
        let (source, destination) = try makeFolders()
        try Data("alpha".utf8).write(to: source.appendingPathComponent("IMG_20240102_101010.jpg"))

        let engine = makeEngine()
        engine.outcomeRecordWriter = { _, _, _ in
            throw NSError(domain: NSPOSIXErrorDomain, code: 13, userInfo: [NSLocalizedDescriptionKey: "Permission denied (errno 13)"])
        }
        let events = try await collect(try engine.start(transferConfiguration(source, destination)))
        let summary = try completeSummary(events)

        XCTAssertEqual(summary.status, .finished, "A record that could not be saved never changes the run status")
        XCTAssertEqual(summary.title, "Done")
        XCTAssertEqual(summary.metrics.copiedCount, 1)
        XCTAssertNotNil(summary.artifacts.receiptPath)
        XCTAssertNil(summary.artifacts.outcomeRecordPath)

        let expected = CoreL10n.text("Chronoframe couldn't save the list of every file for this copy. Your copies and the receipt are not affected.")
        let warnings = events.compactMap { event -> RunIssue? in
            if case let .issue(issue) = event, issue.severity == .warning, issue.message == expected { return issue }
            return nil
        }
        XCTAssertEqual(warnings.count, 1)
        let message = try XCTUnwrap(warnings.first).message
        XCTAssertFalse(message.contains("errno"))
        XCTAssertFalse(message.contains("13"))
        XCTAssertFalse(message.contains("Permission denied"))
        XCTAssertEqual(summary.metrics.errorCount, 0)
        XCTAssertTrue(try recordFiles(in: destination).isEmpty)
    }

    func testArtifactsExposeOutcomeRecordPath() async throws {
        let (source, destination) = try makeFolders()
        try Data("alpha".utf8).write(to: source.appendingPathComponent("IMG_20240102_101010.jpg"))

        let events = try await collect(try makeEngine().start(transferConfiguration(source, destination)))
        let summary = try completeSummary(events)

        let receiptName = URL(fileURLWithPath: try XCTUnwrap(summary.artifacts.receiptPath)).lastPathComponent
        let recordURL = URL(fileURLWithPath: try XCTUnwrap(summary.artifacts.outcomeRecordPath))
        let stem = String(receiptName.dropFirst("audit_receipt_".count).dropLast(".json".count))
        XCTAssertEqual(recordURL.lastPathComponent, "run_outcome_\(stem).json")
        XCTAssertEqual(recordURL.deletingLastPathComponent().path, try XCTUnwrap(summary.artifacts.logsDirectoryPath))
        XCTAssertEqual(try recordFiles(in: destination), [recordURL.lastPathComponent])
        XCTAssertTrue(receiptName.contains(try XCTUnwrap(try RunOutcomeRecordIO.read(at: recordURL)).runID.uuidString))
    }

    func testResumedTransferWritesResumedRecordAndReceiptPath() async throws {
        let (source, destination) = try makeFolders()
        let file = source.appendingPathComponent("incoming/photo.jpg")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("resume-data".utf8).write(to: file)
        let identity = try FileIdentityHasher().hashIdentity(at: file)

        let runID = UUID()
        let database = try OrganizerDatabase(url: destination.appendingPathComponent(".organize_cache.db"))
        try database.enqueueQueuedJobs([
            QueuedCopyJob(
                sourcePath: file.path,
                destinationPath: destination.appendingPathComponent("2023/06/15/2023-06-15_001.jpg").path,
                hash: identity.rawValue,
                status: .pending,
                runID: runID
            ),
        ])
        database.close()

        let events = try await collect(try makeEngine().resume(transferConfiguration(source, destination)))
        let summary = try completeSummary(events)
        XCTAssertEqual(summary.status, .finished)

        let receiptPath = try XCTUnwrap(summary.artifacts.receiptPath, "D-FAA-109: a continued copy exposes its receipt")
        XCTAssertTrue(FileManager.default.fileExists(atPath: receiptPath))
        let recordURL = URL(fileURLWithPath: try XCTUnwrap(summary.artifacts.outcomeRecordPath))
        XCTAssertTrue(recordURL.lastPathComponent.hasSuffix("_resumed.json"), recordURL.lastPathComponent)

        let record = try RunOutcomeRecordIO.read(at: recordURL)
        XCTAssertEqual(record.scope, .resumed)
        XCTAssertEqual(record.runID, runID)
        XCTAssertFalse(record.isComplete)
        XCTAssertEqual(record.items.count, 1)
        XCTAssertEqual(record.items.first?.sourcePath, file.path)
        XCTAssertEqual(record.items.first?.outcome, .copiedVerified)
        XCTAssertEqual(record.receiptRelativePaths, [".organize_logs/" + URL(fileURLWithPath: receiptPath).lastPathComponent])
    }

    /// Files that failed or were skipped before the copy stopped are not tried again by a resume.
    /// It used to finish as "Done" with "0 failed" while they were still missing (planning#170).
    // AGENTS-INVARIANT: 30
    func testResumedTransferCountsFilesTheEarlierPartLeftBehind() async throws {
        let (source, destination) = try makeFolders()
        let runID = UUID()
        _ = try seedPendingJob(source: source, destination: destination, runID: runID)
        let database = try OrganizerDatabase(url: destination.appendingPathComponent(".organize_cache.db"))
        func leftBehind(_ name: String, _ status: CopyJobStatus, _ run: UUID) -> QueuedCopyJob {
            QueuedCopyJob(
                sourcePath: source.appendingPathComponent(name).path,
                destinationPath: destination.appendingPathComponent("2023/05/01/\(name)").path,
                hash: FileIdentity(size: 4, digest: name).rawValue, status: status, runID: run
            )
        }
        try database.enqueueQueuedJobs([
            leftBehind("a.jpg", .failed, runID), leftBehind("b.jpg", .failed, runID),
            leftBehind("c.jpg", .skipped, runID), leftBehind("other-run.jpg", .failed, UUID()),
        ])
        database.close()

        let events = try await collect(try makeEngine().resume(transferConfiguration(source, destination)))
        let summary = try completeSummary(events)

        XCTAssertEqual(summary.status, .failed)
        XCTAssertEqual(summary.title, "Transfer incomplete")
        XCTAssertEqual(summary.metrics.copiedCount, 1)
        XCTAssertEqual(summary.metrics.failedCount, 2)
        XCTAssertEqual(summary.metrics.skippedCount, 1)
        XCTAssertEqual(summary.metrics.plannedCount, 4)
        XCTAssertEqual(
            summary.failureMessage,
            "The resumed transfer did not finish: 2 failed and 1 was skipped. Originals were left untouched."
        )
        let copied = events.compactMap { event -> RunPhaseResult? in
            if case let .phaseCompleted(phase: .copy, result: result) = event { return result }
            return nil
        }
        XCTAssertEqual(copied.map(\.failedCount), [2], "the CLI and the run log print this count")
    }

    func testPhotosRunRecordCarriesAssetIdentifiersAndSourceKind() async throws {
        let (source, destination) = try makeFolders()
        let photo = source.appendingPathComponent("IMG_20240102_101010.jpg")
        let sidecar = source.appendingPathComponent("IMG_20240102_101010.xmp")
        try Data("photo".utf8).write(to: photo)
        try Data("<xmp/>".utf8).write(to: sidecar)

        var configuration = transferConfiguration(source, destination)
        configuration.sourceAssetIdentifiers = [photo.path: "ASSET-1/L0/001"]
        let events = try await collect(try makeEngine().start(configuration))
        let summary = try completeSummary(events)
        let record = try RunOutcomeRecordIO.read(at: URL(fileURLWithPath: try XCTUnwrap(summary.artifacts.outcomeRecordPath)))

        XCTAssertEqual(record.sourceKind, .applePhotos)
        let item = try XCTUnwrap(record.items.first { $0.sourcePath == photo.path })
        XCTAssertEqual(item.photosAssetIdentifier, "ASSET-1/L0/001")
        let companion = try XCTUnwrap(record.items.first { $0.sourcePath == sidecar.path })
        XCTAssertNil(companion.photosAssetIdentifier, "Only mapped paths carry an identifier")
    }

    func testResumedPhotosRunRecordCarriesAssetIdentifiers() async throws {
        let (source, destination) = try makeFolders()
        let file = try seedPendingJob(source: source, destination: destination, runID: UUID())
        var configuration = transferConfiguration(source, destination)
        configuration.sourceAssetIdentifiers = [file.path: "ASSET-2"]

        let events = try await collect(try makeEngine().resume(configuration))
        let summary = try completeSummary(events)
        let record = try RunOutcomeRecordIO.read(at: URL(fileURLWithPath: try XCTUnwrap(summary.artifacts.outcomeRecordPath)))

        XCTAssertEqual(record.scope, .resumed)
        XCTAssertEqual(record.sourceKind, .applePhotos)
        XCTAssertEqual(record.items.first { $0.sourcePath == file.path }?.photosAssetIdentifier, "ASSET-2")
    }

    func testRunConfigurationDecodesWithoutAssetIdentifiers() throws {
        let legacy = try JSONDecoder().decode(RunConfiguration.self, from: Data(#"{"mode":"transfer"}"#.utf8))
        XCTAssertEqual(legacy.sourceAssetIdentifiers, [:])

        var configuration = RunConfiguration(mode: .transfer)
        configuration.sourceAssetIdentifiers = ["/staging/a.jpg": "ASSET-3"]
        let decoded = try JSONDecoder().decode(RunConfiguration.self, from: JSONEncoder().encode(configuration))
        XCTAssertEqual(decoded, configuration)
        XCTAssertEqual(decoded.sourceAssetIdentifiers, ["/staging/a.jpg": "ASSET-3"])
    }

    func testResumedTransferWithTwoReceiptsLeavesReceiptPathNil() async throws {
        let (source, destination) = try makeFolders()
        let runID = UUID()
        let file = try seedPendingJob(source: source, destination: destination, runID: runID)
        // An earlier, interrupted attempt of the same run already wrote a receipt.
        try writeReceipt(
            named: "audit_receipt_20200101_000000_\(runID.uuidString).json",
            in: destination,
            contents: #"{"schemaVersion":3,"status":"ABORTED","totalJobs":0,"transfers":[],"runID":"\#(runID.uuidString)"}"#
        )

        let summary = try completeSummary(try await collect(try makeEngine().resume(transferConfiguration(source, destination))))
        XCTAssertEqual(summary.status, .finished)
        XCTAssertEqual(
            SwiftOrganizerEngine.receiptURLs(runID: runID, logsDirectoryPath: summary.artifacts.logsDirectoryPath).count,
            2
        )
        XCTAssertNil(summary.artifacts.receiptPath, "D-FAA-144: Undo is not offered for a copy split across receipts")

        let recordURL = URL(fileURLWithPath: try XCTUnwrap(summary.artifacts.outcomeRecordPath))
        let record = try RunOutcomeRecordIO.read(at: recordURL)
        XCTAssertEqual(record.scope, .resumed)
        XCTAssertEqual(record.receiptRelativePaths.count, 2)
        XCTAssertEqual(record.items.first { $0.sourcePath == file.path }?.outcome, .copiedVerified)
    }

    func testUnreadableReceiptStillWritesRecordWithOneWarning() async throws {
        let (source, destination) = try makeFolders()
        let runID = UUID()
        let file = try seedPendingJob(source: source, destination: destination, runID: runID)
        let brokenName = "audit_receipt_20200101_000000_\(runID.uuidString).json"
        try writeReceipt(named: brokenName, in: destination, contents: "{not valid json")

        let events = try await collect(try makeEngine().resume(transferConfiguration(source, destination)))
        let summary = try completeSummary(events)

        XCTAssertEqual(summary.status, .finished, "An unreadable receipt never changes the run status")
        let expected = CoreL10n.text("Chronoframe couldn't save the list of every file for this copy. Your copies and the receipt are not affected.")
        let warnings = events.compactMap { event -> RunIssue? in
            if case let .issue(issue) = event, issue.severity == .warning, issue.message == expected { return issue }
            return nil
        }
        XCTAssertEqual(warnings.count, 1)

        let recordURL = URL(fileURLWithPath: try XCTUnwrap(summary.artifacts.outcomeRecordPath))
        let record = try RunOutcomeRecordIO.read(at: recordURL)
        XCTAssertFalse(record.receiptRelativePaths.contains { $0.hasSuffix(brokenName) })
        XCTAssertEqual(record.items.first { $0.sourcePath == file.path }?.outcome, .copiedVerified)
    }

    func testFreeBatchRecordHasFreeBatchScopeAndWaitingItems() async throws {
        let (source, destination) = try makeFolders()
        let inBatch = source.appendingPathComponent("IMG_20240102_101010.jpg")
        let outside = source.appendingPathComponent("IMG_20240103_101010.jpg")
        try Data("alpha".utf8).write(to: inBatch)
        try Data("beta".utf8).write(to: outside)
        let batch = FreeTestBatchSelection(confirmedIdentities: [
            inBatch.path: try FileIdentityHasher().hashIdentity(at: inBatch),
        ])

        let events = try await collect(try makeEngine().start(transferConfiguration(source, destination), batch: batch))
        let summary = try completeSummary(events)
        XCTAssertEqual(summary.status, .finished)
        XCTAssertEqual(summary.metrics.copiedCount, 1)

        let record = try RunOutcomeRecordIO.read(at: URL(fileURLWithPath: try XCTUnwrap(summary.artifacts.outcomeRecordPath)))
        XCTAssertEqual(record.scope, .freeBatch)
        XCTAssertEqual(record.items.first { $0.sourcePath == inBatch.path }?.outcome, .copiedVerified)
        XCTAssertEqual(record.items.first { $0.sourcePath == outside.path }?.outcome, .waiting)
        XCTAssertEqual(record.count(.waiting, includingCompanions: true), 1)
        XCTAssertFalse(record.isComplete)
    }

    // AGENTS-INVARIANT: 30
    func testFreeBatchRecordListsSidecarOfAPhotoOutsideTheBatchAsWaiting() async throws {
        let (source, destination) = try makeFolders()
        let inBatch = source.appendingPathComponent("IMG_20240102_101010.jpg")
        let inBatchSidecar = source.appendingPathComponent("IMG_20240102_101010.xmp")
        let outside = source.appendingPathComponent("IMG_20240103_101010.jpg")
        let outsideSidecar = source.appendingPathComponent("IMG_20240103_101010.xmp")
        try Data("alpha".utf8).write(to: inBatch)
        try Data("<xmp-a/>".utf8).write(to: inBatchSidecar)
        try Data("beta".utf8).write(to: outside)
        try Data("<xmp-b/>".utf8).write(to: outsideSidecar)
        let batch = FreeTestBatchSelection(confirmedIdentities: [
            inBatch.path: try FileIdentityHasher().hashIdentity(at: inBatch),
            inBatchSidecar.path: try FileIdentityHasher().hashIdentity(at: inBatchSidecar),
        ])

        let events = try await collect(try makeEngine().start(transferConfiguration(source, destination), batch: batch))
        let summary = try completeSummary(events)
        XCTAssertEqual(summary.status, .finished)

        let record = try RunOutcomeRecordIO.read(at: URL(fileURLWithPath: try XCTUnwrap(summary.artifacts.outcomeRecordPath)))
        XCTAssertEqual(record.scope, .freeBatch)
        XCTAssertEqual(record.items.first { $0.sourcePath == inBatchSidecar.path }?.outcome, .copiedVerified)
        let waitingSidecar = try XCTUnwrap(
            record.items.first { $0.sourcePath == outsideSidecar.path },
            "One outcome per file found: the sidecar of a photo outside the batch is listed"
        )
        XCTAssertEqual(waitingSidecar.role, .companion)
        XCTAssertEqual(waitingSidecar.ownerSourcePath, outside.path)
        XCTAssertEqual(waitingSidecar.outcome, .waiting)
        XCTAssertEqual(record.items.first { $0.sourcePath == outside.path }?.outcome, .waiting)
        XCTAssertEqual(record.count(.waiting, includingCompanions: true), 2)
    }

    // MARK: - Endings that copy nothing (WP-08, C-13, D-FAA-213)

    func testAlreadyUpToDateWritesRecordOfAlreadyPresentFiles() async throws {
        let (source, destination) = try makeFolders()
        let photo = source.appendingPathComponent("IMG_20240102_101010.jpg")
        let sidecar = source.appendingPathComponent("IMG_20240102_101010.xmp")
        try Data("alpha".utf8).write(to: photo)
        try Data("<xmp/>".utf8).write(to: sidecar)
        let engine = makeEngine()

        let first = try completeSummary(try await collect(try engine.start(transferConfiguration(source, destination))))
        XCTAssertEqual(first.status, .finished)
        let afterFirst = try recordFiles(in: destination)
        XCTAssertEqual(afterFirst.count, 1)
        let receiptsAfterFirst = try receiptFiles(in: destination)

        let second = try completeSummary(try await collect(try engine.start(transferConfiguration(source, destination))))
        XCTAssertEqual(second.status, .nothingToCopy)
        XCTAssertEqual(second.title, "Already up to date")
        XCTAssertNil(second.artifacts.receiptPath)
        let recordURL = URL(fileURLWithPath: try XCTUnwrap(second.artifacts.outcomeRecordPath))
        let afterSecond = try recordFiles(in: destination)
        XCTAssertEqual(afterSecond.count, 2, "The first copy's record is never replaced")
        XCTAssertTrue(Set(afterFirst).isSubset(of: Set(afterSecond)))
        XCTAssertEqual(try receiptFiles(in: destination), receiptsAfterFirst, "No receipt is written")

        let record = try RunOutcomeRecordIO.read(at: recordURL)
        XCTAssertEqual(record.scope, .full)
        XCTAssertEqual(record.runStatus, RunStatus.nothingToCopy.rawValue)
        XCTAssertEqual(record.receiptRelativePaths, [])
        XCTAssertEqual(record.sourceRoot, source.path)
        XCTAssertEqual(record.destinationRoot, destination.path)
        XCTAssertEqual(
            recordURL.lastPathComponent,
            "run_outcome_\(Self.stampFormatter.string(from: record.startedAt))_\(record.runID.uuidString).json"
        )
        let media = record.items.filter { $0.role != .companion }
        XCTAssertEqual(media.count, 1)
        XCTAssertTrue(media.allSatisfy { $0.outcome == .alreadyPresent })
        XCTAssertEqual(media.first?.sourcePath, photo.path)
        XCTAssertNotNil(media.first?.destinationPath)
        XCTAssertEqual(record.count(.copiedVerified, includingCompanions: true), 0)

        let reconciliation = RunOutcomeReconciliation.check(record, against: RunAccounting.finished(second.metrics))
        XCTAssertTrue(reconciliation.agrees, "difference \(reconciliation.difference)")
        // The sidecar is already in the destination too, so the plan has no entry
        // for it: the record lists only what the plan lists, and claims nothing more.
        XCTAssertEqual(record.items.map(\.sourcePath), [photo.path])
        XCTAssertTrue(record.isComplete, "Every file found is accounted for")
    }

    func testUnreadableOnlyCopyWritesRecord() async throws {
        let (source, destination) = try makeFolders()
        let bad = source.appendingPathComponent("camera/IMG_20240102_101010.jpg")
        try FileManager.default.createDirectory(at: bad.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("unreadable".utf8).write(to: bad)
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o000)], ofItemAtPath: bad.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o644)], ofItemAtPath: bad.path) }
        let logs = destination.appendingPathComponent(".organize_logs", isDirectory: true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: logs.path), "A first copy into an empty destination has no logs folder yet")

        let summary = try completeSummary(try await collect(try makeEngine().start(transferConfiguration(source, destination))))

        XCTAssertEqual(summary.status, .failed)
        XCTAssertEqual(summary.title, "Some files couldn't be read")
        XCTAssertNil(summary.artifacts.receiptPath)
        let recordURL = URL(fileURLWithPath: try XCTUnwrap(summary.artifacts.outcomeRecordPath))
        XCTAssertEqual(recordURL.deletingLastPathComponent().path, logs.path)
        XCTAssertEqual(try receiptFiles(in: destination), [])

        let record = try RunOutcomeRecordIO.read(at: recordURL)
        XCTAssertEqual(record.scope, .full)
        XCTAssertEqual(record.runStatus, RunStatus.failed.rawValue)
        XCTAssertEqual(record.receiptRelativePaths, [])
        XCTAssertEqual(record.items.map(\.sourcePath), [bad.path])
        XCTAssertEqual(record.items.first?.outcome, .unreadable)
        XCTAssertEqual(record.count(.unreadable, includingCompanions: true), 1)
        XCTAssertTrue(record.isComplete, "Unreadable is an accounted outcome, not an unresolved one")
        let reconciliation = RunOutcomeReconciliation.check(record, against: RunAccounting.finished(summary.metrics))
        XCTAssertTrue(reconciliation.agrees, "difference \(reconciliation.difference)")
    }

    func testEmptyFreeBatchWritesFreeBatchRecordWithWaitingItems() async throws {
        let (source, destination) = try makeFolders()
        let planned = source.appendingPathComponent("IMG_20240102_101010.jpg")
        let alreadyThere = source.appendingPathComponent("IMG_20230505_101010.jpg")
        try Data("alpha".utf8).write(to: planned)
        try Data("existing-bytes".utf8).write(to: alreadyThere)
        let existing = destination.appendingPathComponent("2023/05/05/2023-05-05_001.jpg")
        try FileManager.default.createDirectory(at: existing.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("existing-bytes".utf8).write(to: existing)
        // The confirmed file has since gone: the batch reduces to nothing.
        let gone = source.appendingPathComponent("IMG_20240103_101010.jpg")
        let batch = FreeTestBatchSelection(confirmedIdentities: [
            gone.path: try FileIdentityHasher().hashIdentity(at: planned),
        ])

        let summary = try completeSummary(try await collect(try makeEngine().start(transferConfiguration(source, destination), batch: batch)))

        XCTAssertEqual(summary.status, .nothingToCopy)
        XCTAssertEqual(summary.title, "Nothing left to copy")
        XCTAssertEqual(summary.copiedBatchSourcePaths, [])
        XCTAssertNil(summary.artifacts.receiptPath)
        let record = try RunOutcomeRecordIO.read(at: URL(fileURLWithPath: try XCTUnwrap(summary.artifacts.outcomeRecordPath)))
        XCTAssertEqual(record.scope, .freeBatch)
        XCTAssertEqual(record.receiptRelativePaths, [])
        XCTAssertEqual(record.items.first { $0.sourcePath == planned.path }?.outcome, .waiting)
        XCTAssertEqual(record.items.first { $0.sourcePath == alreadyThere.path }?.outcome, .alreadyPresent)
        XCTAssertEqual(record.count(.waiting, includingCompanions: true), 1)
        XCTAssertEqual(record.count(.copiedVerified, includingCompanions: true), 0)
        XCTAssertFalse(record.isComplete)
        XCTAssertEqual(try receiptFiles(in: destination), [])
    }

    func testNoCopyEndingKeepsStatusTitleAndMetrics() async throws {
        // Already up to date.
        do {
            let (source, destination) = try makeFolders()
            try Data("alpha".utf8).write(to: source.appendingPathComponent("IMG_20240102_101010.jpg"))
            let engine = makeEngine()
            _ = try await collect(try engine.start(transferConfiguration(source, destination)))
            let events = try await collect(try engine.start(transferConfiguration(source, destination)))
            let summary = try completeSummary(events)
            XCTAssertEqual(summary.status, .nothingToCopy)
            XCTAssertEqual(summary.title, "Already up to date")
            XCTAssertNil(summary.failureMessage)
            XCTAssertNil(summary.copiedBatchSourcePaths)
            XCTAssertEqual(summary.metrics, RunMetrics(
                discoveredCount: 1, plannedCount: 0, alreadyInDestinationCount: 1,
                duplicateCount: 0, hashErrorCount: 0, dateHistogram: summary.metrics.dateHistogram
            ))
            try await assertNoCopyArtifactsAndEvents(destination: destination, events: events, summary: summary) { engine in
                try await self.collect(try engine.start(self.transferConfiguration(source, destination)))
            }
            try? FileManager.default.removeItem(at: source)
            try? FileManager.default.removeItem(at: destination)
        }

        // Unreadable only.
        do {
            let (source, destination) = try makeFolders()
            let bad = source.appendingPathComponent("IMG_20240102_101010.jpg")
            try Data("unreadable".utf8).write(to: bad)
            try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o000)], ofItemAtPath: bad.path)
            defer { try? FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o644)], ofItemAtPath: bad.path) }
            let events = try await collect(try makeEngine().start(transferConfiguration(source, destination)))
            let summary = try completeSummary(events)
            XCTAssertEqual(summary.status, .failed)
            XCTAssertEqual(summary.title, "Some files couldn't be read")
            XCTAssertEqual(summary.failureMessage, CorePlurals.unreadableSourceFiles(1))
            XCTAssertNil(summary.copiedBatchSourcePaths)
            XCTAssertEqual(summary.metrics, RunMetrics(
                discoveredCount: 1, plannedCount: 0, alreadyInDestinationCount: 0,
                duplicateCount: 0, hashErrorCount: 1, dateHistogram: summary.metrics.dateHistogram
            ))
            try await assertNoCopyArtifactsAndEvents(destination: destination, events: events, summary: summary) { engine in
                try await self.collect(try engine.start(self.transferConfiguration(source, destination)))
            }
            try? FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o644)], ofItemAtPath: bad.path)
            try? FileManager.default.removeItem(at: source)
            try? FileManager.default.removeItem(at: destination)
        }

        // Empty free batch.
        do {
            let (source, destination) = try makeFolders()
            let planned = source.appendingPathComponent("IMG_20240102_101010.jpg")
            try Data("alpha".utf8).write(to: planned)
            let batch = FreeTestBatchSelection(confirmedIdentities: [
                source.appendingPathComponent("gone.jpg").path: try FileIdentityHasher().hashIdentity(at: planned),
            ])
            let events = try await collect(try makeEngine().start(transferConfiguration(source, destination), batch: batch))
            let summary = try completeSummary(events)
            XCTAssertEqual(summary.status, .nothingToCopy)
            XCTAssertEqual(summary.title, "Nothing left to copy")
            XCTAssertNil(summary.failureMessage)
            XCTAssertEqual(summary.copiedBatchSourcePaths, [])
            XCTAssertEqual(summary.metrics, RunMetrics(
                discoveredCount: 1, plannedCount: 0, alreadyInDestinationCount: 0,
                duplicateCount: 0, hashErrorCount: 0, dateHistogram: summary.metrics.dateHistogram
            ))
            try await assertNoCopyArtifactsAndEvents(destination: destination, events: events, summary: summary) { engine in
                try await self.collect(try engine.start(self.transferConfiguration(source, destination), batch: batch))
            }
        }
    }

    func testNoCopyRecordWriteFailureIsOneWarning() async throws {
        let (source, destination) = try makeFolders()
        try Data("alpha".utf8).write(to: source.appendingPathComponent("IMG_20240102_101010.jpg"))
        let engine = makeEngine()
        _ = try await collect(try engine.start(transferConfiguration(source, destination)))
        engine.outcomeRecordWriter = { _, _, _ in
            throw NSError(domain: NSPOSIXErrorDomain, code: 13, userInfo: [NSLocalizedDescriptionKey: "Permission denied (errno 13)"])
        }

        let events = try await collect(try engine.start(transferConfiguration(source, destination)))
        let summary = try completeSummary(events)

        XCTAssertEqual(summary.status, .nothingToCopy)
        XCTAssertEqual(summary.title, "Already up to date")
        XCTAssertNil(summary.artifacts.outcomeRecordPath)
        XCTAssertEqual(summary.metrics.errorCount, 0)
        let expected = CoreL10n.text("Chronoframe couldn't save the list of every file for this copy. Your copies and the receipt are not affected.")
        let warnings = events.compactMap { event -> RunIssue? in
            if case let .issue(issue) = event, issue.severity == .warning, issue.message == expected { return issue }
            return nil
        }
        XCTAssertEqual(warnings.count, 1)
        XCTAssertFalse(try XCTUnwrap(warnings.first).message.contains("errno"))
        // Just before the copy completes.
        guard case .issue = events[events.count - 2], case .complete = events[events.count - 1] else {
            return XCTFail("The warning must be the event just before .complete")
        }
        XCTAssertEqual(try recordFiles(in: destination).count, 1, "Only the first copy's record exists")
    }

    // MARK: - One no-copy record per source folder (WP-11, C-16, D-FAA-251)

    /// A source whose only file the destination already holds, so every copy of
    /// it is an "Already up to date" ending.
    private func makeAlreadyThereFolders() throws -> (source: URL, destination: URL) {
        let (source, destination) = try makeFolders()
        try Data("existing-bytes".utf8).write(to: source.appendingPathComponent("IMG_20230505_101010.jpg"))
        let alreadyThere = destination.appendingPathComponent("2023/05/05/2023-05-05_001.jpg")
        try FileManager.default.createDirectory(at: alreadyThere.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("existing-bytes".utf8).write(to: alreadyThere)
        return (source, destination)
    }

    func testSecondAlreadyUpToDateCopyLeavesOneRecord() async throws {
        let (source, destination) = try makeAlreadyThereFolders()
        let engine = makeEngine()

        let first = try completeSummary(try await collect(try engine.start(transferConfiguration(source, destination))))
        XCTAssertEqual(first.status, .nothingToCopy)
        let firstRecord = try XCTUnwrap(first.artifacts.outcomeRecordPath)
        XCTAssertEqual(try recordFiles(in: destination).count, 1)

        let second = try completeSummary(try await collect(try engine.start(transferConfiguration(source, destination))))
        XCTAssertEqual(second.status, .nothingToCopy)
        let secondRecord = try XCTUnwrap(second.artifacts.outcomeRecordPath)

        XCTAssertNotEqual(firstRecord, secondRecord)
        XCTAssertEqual(try recordFiles(in: destination), [URL(fileURLWithPath: secondRecord).lastPathComponent])
        XCTAssertFalse(FileManager.default.fileExists(atPath: firstRecord))
        XCTAssertTrue(FileManager.default.fileExists(atPath: secondRecord))
        XCTAssertEqual(try receiptFiles(in: destination), [], "No receipt is written or removed")
    }

    func testAlreadyUpToDateCopyKeepsTheRecordOfTheRealCopy() async throws {
        let (source, destination) = try makeFolders()
        try Data("alpha".utf8).write(to: source.appendingPathComponent("IMG_20240102_101010.jpg"))
        let engine = makeEngine()

        let real = try completeSummary(try await collect(try engine.start(transferConfiguration(source, destination))))
        XCTAssertEqual(real.status, .finished)
        let realRecord = try XCTUnwrap(real.artifacts.outcomeRecordPath)
        let realReceipt = try XCTUnwrap(real.artifacts.receiptPath)

        let second = try completeSummary(try await collect(try engine.start(transferConfiguration(source, destination))))
        XCTAssertEqual(second.status, .nothingToCopy)
        let secondRecord = try XCTUnwrap(second.artifacts.outcomeRecordPath)
        XCTAssertEqual(try recordFiles(in: destination).count, 2)

        let third = try completeSummary(try await collect(try engine.start(transferConfiguration(source, destination))))
        XCTAssertEqual(third.status, .nothingToCopy)
        let thirdRecord = try XCTUnwrap(third.artifacts.outcomeRecordPath)

        XCTAssertEqual(
            try recordFiles(in: destination),
            [realRecord, thirdRecord].map { URL(fileURLWithPath: $0).lastPathComponent }.sorted()
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: realRecord))
        XCTAssertTrue(FileManager.default.fileExists(atPath: realReceipt))
        XCTAssertFalse(FileManager.default.fileExists(atPath: secondRecord))
        XCTAssertEqual(try RunOutcomeRecordIO.read(at: URL(fileURLWithPath: realRecord)).count(.copiedVerified, includingCompanions: true), 1)
    }

    func testFailedNoCopyWriteRemovesNothing() async throws {
        let (source, destination) = try makeAlreadyThereFolders()
        let engine = makeEngine()
        let first = try completeSummary(try await collect(try engine.start(transferConfiguration(source, destination))))
        let firstRecord = try XCTUnwrap(first.artifacts.outcomeRecordPath)
        engine.outcomeRecordWriter = { _, _, _ in
            throw NSError(domain: NSCocoaErrorDomain, code: 1)
        }

        let second = try completeSummary(try await collect(try engine.start(transferConfiguration(source, destination))))

        XCTAssertEqual(second.status, .nothingToCopy)
        XCTAssertNil(second.artifacts.outcomeRecordPath)
        XCTAssertTrue(FileManager.default.fileExists(atPath: firstRecord), "A failed write must not remove the earlier record")
        XCTAssertEqual(try recordFiles(in: destination), [URL(fileURLWithPath: firstRecord).lastPathComponent])
    }

    func testResumeWithNothingPendingStillWritesNoRecord() async throws {
        let (source, destination) = try makeFolders()
        let summary = try completeSummary(try await collect(try makeEngine().resume(transferConfiguration(source, destination))))
        XCTAssertEqual(summary.status, .nothingToCopy)
        XCTAssertNil(summary.artifacts.outcomeRecordPath)
        XCTAssertEqual(try recordFiles(in: destination), [])
    }

    func testReceiptURLsListsEveryReceiptOfARunSortedByName() throws {
        let logs = temporaryDirectoryURL.appendingPathComponent("logs", isDirectory: true)
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        let runID = UUID()
        let other = UUID()
        for name in [
            "audit_receipt_20240102_101010_\(runID.uuidString)_2.json",
            "audit_receipt_20240102_101010_\(runID.uuidString).json",
            "audit_receipt_20240102_101010_\(other.uuidString).json",
            "run_outcome_20240102_101010_\(runID.uuidString).json",
            "audit_receipt_20240102_101010_\(runID.uuidString).json.spool",
        ] {
            try Data("{}".utf8).write(to: logs.appendingPathComponent(name))
        }

        let urls = SwiftOrganizerEngine.receiptURLs(runID: runID, logsDirectoryPath: logs.path)
        XCTAssertEqual(urls.map(\.lastPathComponent), [
            "audit_receipt_20240102_101010_\(runID.uuidString).json",
            "audit_receipt_20240102_101010_\(runID.uuidString)_2.json",
        ])
        XCTAssertEqual(SwiftOrganizerEngine.receiptURLs(runID: runID, logsDirectoryPath: nil), [])
        XCTAssertEqual(SwiftOrganizerEngine.receiptURLs(runID: UUID(), logsDirectoryPath: logs.path), [])
    }

    // MARK: - Helpers

    private func makeFolders() throws -> (source: URL, destination: URL) {
        let source = temporaryDirectoryURL.appendingPathComponent("source", isDirectory: true)
        let destination = temporaryDirectoryURL.appendingPathComponent("dest", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        return (source, destination)
    }

    private func makeEngine(transferExecutor: TransferExecutor = TransferExecutor()) -> SwiftOrganizerEngine {
        SwiftOrganizerEngine(
            authorizer: UnrestrictedTrialAuthorizer(),
            profilesRepository: OutcomeTestProfilesRepository(
                profilesFileURL: temporaryDirectoryURL.appendingPathComponent("profiles.yaml")
            ),
            transferExecutor: transferExecutor
        )
    }

    private func transferConfiguration(_ source: URL, _ destination: URL) -> RunConfiguration {
        RunConfiguration(mode: .transfer, sourcePath: source.path, destinationPath: destination.path)
    }

    private func collect(_ stream: AsyncThrowingStream<RunEvent, Error>) async throws -> [RunEvent] {
        var events: [RunEvent] = []
        for try await event in stream { events.append(event) }
        return events
    }

    private func completeSummary(_ events: [RunEvent]) throws -> RunSummary {
        for event in events.reversed() {
            if case let .complete(summary) = event { return summary }
        }
        XCTFail("The stream ended without a complete event")
        throw MissingCompleteEvent()
    }

    private struct MissingCompleteEvent: Error {}

    /// A pending queue row for `runID`, as an interrupted copy leaves behind.
    private func seedPendingJob(source: URL, destination: URL, runID: UUID) throws -> URL {
        let file = source.appendingPathComponent("incoming/photo.jpg")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("resume-data".utf8).write(to: file)
        let identity = try FileIdentityHasher().hashIdentity(at: file)
        let database = try OrganizerDatabase(url: destination.appendingPathComponent(".organize_cache.db"))
        try database.enqueueQueuedJobs([
            QueuedCopyJob(
                sourcePath: file.path,
                destinationPath: destination.appendingPathComponent("2023/06/15/2023-06-15_001.jpg").path,
                hash: identity.rawValue,
                status: .pending,
                runID: runID
            ),
        ])
        database.close()
        return file
    }

    private func writeReceipt(named name: String, in destination: URL, contents: String) throws {
        let logs = destination.appendingPathComponent(".organize_logs", isDirectory: true)
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        try Data(contents.utf8).write(to: logs.appendingPathComponent(name))
    }

    private static let stampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        return formatter
    }()

    private func receiptFiles(in destination: URL) throws -> [String] {
        let logs = destination.appendingPathComponent(".organize_logs", isDirectory: true)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: logs.path)) ?? []
        return names.filter { $0.hasPrefix("audit_receipt_") }.sorted()
    }

    private func eventLabel(_ event: RunEvent) -> String {
        switch event {
        case .startup: return "startup"
        case let .phaseStarted(phase, _): return "phaseStarted:\(phase)"
        case let .phaseProgress(phase, _, _, _, _, _, _): return "phaseProgress:\(phase)"
        case let .phaseCompleted(phase, _): return "phaseCompleted:\(phase)"
        case .copyPlanReady: return "copyPlanReady"
        case .dateHistogram: return "dateHistogram"
        case let .issue(issue): return "issue:\(issue.severity):\(issue.message)"
        case .prompt: return "prompt"
        case .complete: return "complete"
        }
    }

    /// The artifacts other than the record path are what the ending produced
    /// before this change (the executor's `artifactPaths`). With the record write
    /// failing, the same ending emits the same events plus one warning just
    /// before `.complete`, and the same summary apart from the record path.
    private func assertNoCopyArtifactsAndEvents(
        destination: URL,
        events: [RunEvent],
        summary: RunSummary,
        rerunWithFailingWriter: (SwiftOrganizerEngine) async throws -> [RunEvent],
        file: StaticString = #filePath,
        line: UInt = #line
    ) async throws {
        var artifacts = summary.artifacts
        XCTAssertNotNil(artifacts.outcomeRecordPath, file: file, line: line)
        artifacts.outcomeRecordPath = nil
        XCTAssertEqual(artifacts, TransferExecutor().artifactPaths(destinationRoot: destination), file: file, line: line)

        let failing = makeEngine()
        failing.outcomeRecordWriter = { _, _, _ in throw NSError(domain: NSCocoaErrorDomain, code: 1) }
        let failedEvents = try await rerunWithFailingWriter(failing)
        let failedSummary = try completeSummary(failedEvents)
        XCTAssertEqual(failedSummary.status, summary.status, file: file, line: line)
        XCTAssertEqual(failedSummary.title, summary.title, file: file, line: line)
        XCTAssertEqual(failedSummary.metrics, summary.metrics, file: file, line: line)
        XCTAssertEqual(failedSummary.failureMessage, summary.failureMessage, file: file, line: line)
        XCTAssertEqual(failedSummary.copiedBatchSourcePaths, summary.copiedBatchSourcePaths, file: file, line: line)
        XCTAssertNil(failedSummary.artifacts.outcomeRecordPath, file: file, line: line)

        let warning = "issue:warning:" + CoreL10n.text("Chronoframe couldn't save the list of every file for this copy. Your copies and the receipt are not affected.")
        var expected = events.map(eventLabel)
        expected.insert(warning, at: expected.count - 1)
        XCTAssertEqual(failedEvents.map(eventLabel), expected, file: file, line: line)
    }

    private func recordFiles(in destination: URL) throws -> [String] {
        let logs = destination.appendingPathComponent(".organize_logs", isDirectory: true)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: logs.path)) ?? []
        return names.filter { $0.hasPrefix("run_outcome_") }.sorted()
    }
}

private final class OutcomeTestProfilesRepository: ProfilesRepositorying {
    private let storedProfilesFileURL: URL

    init(profilesFileURL: URL) {
        self.storedProfilesFileURL = profilesFileURL
    }

    func profilesFileURL() -> URL { storedProfilesFileURL }
    func loadProfiles() throws -> [Profile] { [] }
    func save(profile: Profile) throws {}
    func deleteProfile(named name: String) throws {}
}
