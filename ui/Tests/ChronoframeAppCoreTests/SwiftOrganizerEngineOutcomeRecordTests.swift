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

    override func setUpWithError() throws {
        try super.setUpWithError()
        temporaryDirectoryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("SwiftOrganizerEngineOutcomeRecordTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporaryDirectoryURL, withIntermediateDirectories: true)
        // Discovery reports symlink-resolved paths (/private/var, not /var).
        if let real = realpath(temporaryDirectoryURL.path, nil) {
            temporaryDirectoryURL = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            free(real)
        }
    }

    override func tearDownWithError() throws {
        if let temporaryDirectoryURL {
            try? FileManager.default.removeItem(at: temporaryDirectoryURL)
        }
        temporaryDirectoryURL = nil
        try super.tearDownWithError()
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

    func testAlreadyUpToDateWritesNoRecord() async throws {
        let (source, destination) = try makeFolders()
        try Data("alpha".utf8).write(to: source.appendingPathComponent("IMG_20240102_101010.jpg"))
        let engine = makeEngine()

        let first = try completeSummary(try await collect(try engine.start(transferConfiguration(source, destination))))
        XCTAssertEqual(first.status, .finished)
        let afterFirst = try recordFiles(in: destination)
        XCTAssertEqual(afterFirst.count, 1)

        let second = try completeSummary(try await collect(try engine.start(transferConfiguration(source, destination))))
        XCTAssertEqual(second.status, .nothingToCopy)
        XCTAssertNil(second.artifacts.outcomeRecordPath)
        XCTAssertEqual(try recordFiles(in: destination), afterFirst, "An up-to-date copy writes no record (D-FAA-108)")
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
