import Foundation
import XCTest
@testable import ChronoframeCore

final class MutationRecoveryCoordinatorTests: XCTestCase {
    private final class PresenceStub: FilesystemPresenceChecking, @unchecked Sendable {
        var overrides: [String: FilesystemPresence] = [:]
        private let fallback = POSIXFilesystemPresenceChecker()
        func presence(at path: String) -> FilesystemPresence {
            overrides[path] ?? fallback.presence(at: path)
        }
    }

    private func makeDestination() throws -> URL {
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("MutationRecovery-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: url.appendingPathComponent(".organize_logs", isDirectory: true),
            withIntermediateDirectories: true
        )
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func writePendingReceipt(
        destination: URL,
        originalPath: String,
        size: Int64
    ) throws -> URL {
        let url = destination.appendingPathComponent(".organize_logs/dedupe_audit_receipt_test.json")
        let receipt = DeduplicateAuditReceipt(
            createdAt: Date(),
            destinationRoot: destination.path,
            items: [DeduplicateAuditReceipt.Item(
                originalPath: originalPath,
                sizeBytes: size,
                trashURL: nil,
                method: .trash,
                clusterID: UUID(),
                clusterKind: .exactDuplicate
            )],
            bytesReclaimed: 0
        )
        try ReceiptDurability.durablyWrite(data: try JSONEncoder.dedupe.encode(receipt), to: url)
        return url
    }

    private func writeJournal(_ record: DeduplicateSpoolRecord, receiptURL: URL) throws {
        let spoolURL = DeduplicateExecutor.spoolURL(for: receiptURL)
        var data = try JSONEncoder.dedupeSpool.encode(record)
        data.append(Data("\n".utf8))
        try data.write(to: spoolURL)
    }

    private func writePendingReorganizeReceipt(
        destination: URL,
        items: [ReorganizeAuditReceipt.Item],
        recordedDestinationRoot: String? = nil
    ) throws -> URL {
        let url = destination.appendingPathComponent(
            ".organize_logs/reorganize_audit_receipt_test.json"
        )
        let receipt = ReorganizeAuditReceipt(
            schemaVersion: 2,
            runID: UUID(),
            operation: "reorganize",
            status: "PENDING",
            startedAt: Date(),
            finishedAt: nil,
            destinationRoot: recordedDestinationRoot ?? destination.path,
            items: items,
            abortReason: nil
        )
        try ReceiptDurability.durablyWrite(data: try JSONEncoder().encode(receipt), to: url)
        return url
    }

    func testLegacyJournalRecordDecodesAsCompleted() throws {
        let data = Data(#"{"originalPath":"/a.jpg","trashURL":"file:///Trash/a.jpg"}"#.utf8)
        let record = try JSONDecoder.dedupe.decode(DeduplicateSpoolRecord.self, from: data)
        XCTAssertEqual(record.schemaVersion, 1)
        XCTAssertEqual(record.state, .trashed)
        XCTAssertEqual(record.actualTrashURL, "file:///Trash/a.jpg")
    }

    func testQuarantineIsRestoredAndRepeatedRecoveryIsIdempotent() throws {
        let destination = try makeDestination()
        let original = destination.appendingPathComponent("photo.jpg")
        let quarantine = destination.appendingPathComponent(".chronoframe-quarantine-photo.jpg")
        try Data([1, 2, 3]).write(to: quarantine)
        let identity = try FileIdentityHasher().hashIdentity(at: quarantine)
        let receiptURL = try writePendingReceipt(
            destination: destination,
            originalPath: original.path,
            size: identity.size
        )
        try writeJournal(DeduplicateSpoolRecord(
            state: .quarantined,
            originalPath: original.path,
            quarantinePath: quarantine.path,
            expectedIdentity: identity
        ), receiptURL: receiptURL)

        let coordinator = MutationRecoveryCoordinator()
        let first = coordinator.recover(destinationRoot: destination)
        let second = coordinator.recover(destinationRoot: destination)

        XCTAssertEqual(first.recoveredItemCount, 1)
        XCTAssertEqual(second.recoveredItemCount, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: original.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: quarantine.path))
        let receipt = try JSONDecoder.dedupe.decode(
            DeduplicateAuditReceipt.self,
            from: Data(contentsOf: receiptURL)
        )
        XCTAssertEqual(receipt.status, "ABORTED")
        XCTAssertTrue(receipt.items.isEmpty)
    }

    func testSandboxDeniedTrashBecomesUnverifiedAndRetainsJournal() throws {
        let destination = try makeDestination()
        let original = destination.appendingPathComponent("gone.jpg")
        let quarantine = destination.appendingPathComponent(".chronoframe-quarantine-gone.jpg")
        let predicted = URL(fileURLWithPath: "/Users/test/.Trash/gone.jpg")
        let receiptURL = try writePendingReceipt(destination: destination, originalPath: original.path, size: 3)
        try writeJournal(DeduplicateSpoolRecord(
            state: .quarantined,
            originalPath: original.path,
            quarantinePath: quarantine.path,
            expectedIdentity: FileIdentity(size: 3, digest: "abc"),
            predictedTrashURL: predicted.absoluteString
        ), receiptURL: receiptURL)
        let presence = PresenceStub()
        presence.overrides[predicted.path] = .inaccessible

        let report = MutationRecoveryCoordinator(presenceChecker: presence)
            .recover(destinationRoot: destination)

        XCTAssertEqual(report.recoveryState, .trashLocationUnverified)
        XCTAssertTrue(FileManager.default.fileExists(atPath: DeduplicateExecutor.spoolURL(for: receiptURL).path))
        let receipt = try JSONDecoder.dedupe.decode(
            DeduplicateAuditReceipt.self,
            from: Data(contentsOf: receiptURL)
        )
        XCTAssertEqual(receipt.status, "ABORTED")
        XCTAssertEqual(receipt.recoveryState, .trashLocationUnverified)
    }

    func testInaccessibleExternalDestinationReportsNeedsVolume() {
        let destination = URL(fileURLWithPath: "/Volumes/Chronoframe Offline", isDirectory: true)
        let presence = PresenceStub()
        presence.overrides[destination.appendingPathComponent(".organize_logs").path] = .inaccessible

        let report = MutationRecoveryCoordinator(presenceChecker: presence)
            .recover(destinationRoot: destination)

        XCTAssertEqual(report.pendingItemCount, 1)
        XCTAssertEqual(
            report.recoveryState,
            .needsVolume(volumeName: "Chronoframe Offline", volumeIdentifier: nil)
        )
    }

    func testPendingDedupeWithoutSpoolClassifiesUntouchedAndMissingPaths() throws {
        let destination = try makeDestination()
        let untouched = destination.appendingPathComponent("untouched.jpg")
        try Data("original".utf8).write(to: untouched)
        let receiptURL = try writePendingReceipt(
            destination: destination,
            originalPath: untouched.path,
            size: 8
        )

        let first = MutationRecoveryCoordinator().recover(destinationRoot: destination)
        XCTAssertEqual(first.recoveredItemCount, 1)
        XCTAssertNil(first.recoveryState)
        var receipt = try JSONDecoder.dedupe.decode(
            DeduplicateAuditReceipt.self,
            from: Data(contentsOf: receiptURL)
        )
        XCTAssertEqual(receipt.status, "ABORTED")
        XCTAssertTrue(receipt.items.isEmpty)

        receipt.status = "PENDING"
        receipt.finishedAt = nil
        receipt.items = [DeduplicateAuditReceipt.Item(
            originalPath: destination.appendingPathComponent("missing.jpg").path,
            sizeBytes: 4,
            trashURL: nil,
            method: .trash,
            clusterID: UUID(),
            clusterKind: .exactDuplicate
        )]
        try ReceiptDurability.durablyWrite(data: try JSONEncoder.dedupe.encode(receipt), to: receiptURL)

        let second = MutationRecoveryCoordinator().recover(destinationRoot: destination)
        XCTAssertEqual(second.pendingItemCount, 1)
        XCTAssertEqual(second.recoveryState, .manualActionRequired)
    }

    func testTransferRecoveryFinalizesMatchingCopyAndPreservesMismatch() throws {
        let destination = try makeDestination()
        let matching = destination.appendingPathComponent("matching.jpg")
        let mismatch = destination.appendingPathComponent("mismatch.jpg")
        let expectedMismatch = destination.appendingPathComponent("expected-mismatch.jpg")
        try Data("matching".utf8).write(to: matching)
        try Data("unexpected".utf8).write(to: mismatch)
        try Data("expected".utf8).write(to: expectedMismatch)
        let matchingIdentity = try FileIdentityHasher().hashIdentity(at: matching)
        let mismatchIdentity = try FileIdentityHasher().hashIdentity(at: expectedMismatch)

        let database = try OrganizerDatabase(
            url: destination.appendingPathComponent(".organize_cache.db")
        )
        try database.enqueueQueuedJobs([
            QueuedCopyJob(
                sourcePath: "/source/matching.jpg",
                destinationPath: matching.path,
                hash: matchingIdentity.rawValue,
                status: .pending,
                runID: UUID(),
                intendedDestinationPath: matching.path,
                actualDestinationPath: matching.path,
                mutationState: .finalized
            ),
            QueuedCopyJob(
                sourcePath: "/source/mismatch.jpg",
                destinationPath: mismatch.path,
                hash: mismatchIdentity.rawValue,
                status: .pending,
                runID: UUID(),
                intendedDestinationPath: mismatch.path,
                actualDestinationPath: mismatch.path,
                mutationState: .finalized
            ),
        ])
        database.close()

        let report = MutationRecoveryCoordinator().recover(destinationRoot: destination)

        XCTAssertEqual(report.recoveredItemCount, 1)
        XCTAssertEqual(report.pendingItemCount, 1)
        XCTAssertEqual(report.recoveryState, .manualActionRequired)
        let verificationDatabase = try OrganizerDatabase(
            url: destination.appendingPathComponent(".organize_cache.db")
        )
        defer { verificationDatabase.close() }
        let jobs = try verificationDatabase.loadQueuedJobs(orderByInsertion: true)
        XCTAssertEqual(jobs[0].status, .copied)
        XCTAssertEqual(jobs[1].status, .pending)
    }

    // AGENTS-INVARIANT: 30
    func testTransferRecoveryDoesNotClaimAMatchingFileOutsideTheSelectedDestination() throws {
        let destination = try makeDestination()
        let other = try makeDestination().appendingPathComponent("elsewhere.jpg")
        try Data("matching".utf8).write(to: other)
        let databaseURL = destination.appendingPathComponent(".organize_cache.db")
        let database = try OrganizerDatabase(url: databaseURL)
        try database.enqueueQueuedJobs([
            QueuedCopyJob(
                sourcePath: "/source/photo.jpg", destinationPath: destination.appendingPathComponent("photo.jpg").path,
                hash: try FileIdentityHasher().hashIdentity(at: other).rawValue, status: .pending,
                runID: UUID(), actualDestinationPath: other.path, mutationState: .finalized)
        ])
        database.close()
        let report = MutationRecoveryCoordinator().recover(destinationRoot: destination)
        XCTAssertEqual(report.recoveredItemCount, 0)
        XCTAssertEqual(report.pendingItemCount, 1)
        XCTAssertEqual(report.recoveryState, .manualActionRequired)
        let reopened = try OrganizerDatabase(url: databaseURL)
        defer { reopened.close() }
        XCTAssertEqual(try reopened.pendingJobCount(), 1)
    }

    func testTransferRecoveryKeepsMissingAndInaccessibleDestinationsPending() throws {
        let destination = try makeDestination()
        let missing = destination.appendingPathComponent("missing-copy.jpg")
        let inaccessible = "/Volumes/Offline Drive/inaccessible-copy.jpg"
        let database = try OrganizerDatabase(
            url: destination.appendingPathComponent(".organize_cache.db")
        )
        try database.enqueueQueuedJobs([
            QueuedCopyJob(
                sourcePath: "/source/missing.jpg",
                destinationPath: missing.path,
                hash: FileIdentity(size: 1, digest: "one").rawValue,
                status: .pending,
                intendedDestinationPath: missing.path,
                mutationState: .intended
            ),
            QueuedCopyJob(
                sourcePath: "/source/inaccessible.jpg",
                destinationPath: inaccessible,
                hash: FileIdentity(size: 1, digest: "two").rawValue,
                status: .pending,
                intendedDestinationPath: inaccessible,
                mutationState: .intended
            ),
        ])
        database.close()
        let presence = PresenceStub()
        presence.overrides[inaccessible] = .inaccessible

        let report = MutationRecoveryCoordinator(presenceChecker: presence)
            .recover(destinationRoot: destination)

        XCTAssertEqual(report.pendingItemCount, 2)
        XCTAssertEqual(
            report.recoveryState,
            .needsVolume(volumeName: "Offline Drive", volumeIdentifier: nil)
        )
    }

    func testReorganizeRecoveryReconcilesUntouchedAndMovedItems() throws {
        let destination = try makeDestination()
        let source = destination.appendingPathComponent("source.jpg")
        let absentDestination = destination.appendingPathComponent("future/source.jpg")
        let movedDestination = destination.appendingPathComponent("moved.jpg")
        try Data("source".utf8).write(to: source)
        try Data("moved".utf8).write(to: movedDestination)
        let movedIdentity = try FileIdentityHasher().hashIdentity(at: movedDestination)
        let receiptURL = try writePendingReorganizeReceipt(destination: destination, items: [
            ReorganizeAuditReceipt.Item(
                sourcePath: source.path,
                destinationPath: absentDestination.path,
                hash: try FileIdentityHasher().hashIdentity(at: source).rawValue,
                completed: false,
                mutationState: .intended
            ),
            ReorganizeAuditReceipt.Item(
                sourcePath: destination.appendingPathComponent("old-moved.jpg").path,
                destinationPath: movedDestination.path,
                hash: movedIdentity.rawValue,
                completed: false,
                mutationState: .intended
            ),
        ])

        let report = MutationRecoveryCoordinator().recover(destinationRoot: destination)

        XCTAssertEqual(report.recoveredItemCount, 2)
        XCTAssertNil(report.recoveryState)
        let receipt = try JSONDecoder().decode(
            ReorganizeAuditReceipt.self,
            from: Data(contentsOf: receiptURL)
        )
        XCTAssertEqual(receipt.status, "ABORTED")
        XCTAssertEqual(receipt.items[0].mutationState, .intended)
        XCTAssertEqual(receipt.items[1].mutationState, .moved)
        XCTAssertTrue(receipt.items[1].completed)
    }

    func testReorganizeRecoveryPreservesMismatchForManualAction() throws {
        let destination = try makeDestination()
        let movedDestination = destination.appendingPathComponent("wrong.jpg")
        try Data("wrong".utf8).write(to: movedDestination)
        let receiptURL = try writePendingReorganizeReceipt(destination: destination, items: [
            ReorganizeAuditReceipt.Item(
                sourcePath: destination.appendingPathComponent("gone.jpg").path,
                destinationPath: movedDestination.path,
                hash: FileIdentity(size: 5, digest: "expected").rawValue,
                completed: false,
                mutationState: .intended
            ),
        ])

        let report = MutationRecoveryCoordinator().recover(destinationRoot: destination)

        XCTAssertEqual(report.pendingItemCount, 1)
        XCTAssertEqual(report.recoveryState, .manualActionRequired)
        let receipt = try JSONDecoder().decode(
            ReorganizeAuditReceipt.self,
            from: Data(contentsOf: receiptURL)
        )
        XCTAssertEqual(receipt.items[0].mutationState, .failed)
    }

    func testTransferRecoveryRejectsMalformedExpectedIdentity() throws {
        let destination = try makeDestination()
        let finalURL = destination.appendingPathComponent("malformed-hash.jpg")
        try Data("copy".utf8).write(to: finalURL)
        let database = try OrganizerDatabase(
            url: destination.appendingPathComponent(".organize_cache.db")
        )
        try database.enqueueQueuedJobs([
            QueuedCopyJob(
                sourcePath: "/source/malformed-hash.jpg",
                destinationPath: finalURL.path,
                hash: "not-a-file-identity",
                status: .pending,
                runID: UUID(),
                intendedDestinationPath: nil,
                actualDestinationPath: nil,
                mutationState: .finalized
            ),
        ])
        database.close()

        let report = MutationRecoveryCoordinator().recover(destinationRoot: destination)

        XCTAssertEqual(report.pendingItemCount, 1)
        XCTAssertEqual(report.recoveryState, .manualActionRequired)
    }

    func testReorganizeInaccessibleDriveRemainsPending() throws {
        let destination = try makeDestination()
        let source = "/Volumes/Offline Drive/source.jpg"
        let final = "/Volumes/Offline Drive/final.jpg"
        let receiptURL = try writePendingReorganizeReceipt(
            destination: destination,
            items: [ReorganizeAuditReceipt.Item(
                sourcePath: source,
                destinationPath: final,
                hash: FileIdentity(size: 1, digest: "expected").rawValue,
                completed: false,
                mutationState: .intended
            )],
            recordedDestinationRoot: "/Volumes/Offline Drive"
        )
        let presence = PresenceStub()
        presence.overrides[source] = .inaccessible
        presence.overrides[final] = .inaccessible

        let report = MutationRecoveryCoordinator(presenceChecker: presence)
            .recover(destinationRoot: destination)

        XCTAssertEqual(
            report.recoveryState,
            .needsVolume(volumeName: "Offline Drive", volumeIdentifier: nil)
        )
        let receipt = try JSONDecoder().decode(
            ReorganizeAuditReceipt.self,
            from: Data(contentsOf: receiptURL)
        )
        XCTAssertEqual(receipt.status, "PENDING")
        XCTAssertNil(receipt.finishedAt)
    }

    func testReorganizeAmbiguousDoublePresenceRequiresManualAction() throws {
        let destination = try makeDestination()
        let source = destination.appendingPathComponent("both-source.jpg")
        let final = destination.appendingPathComponent("both-final.jpg")
        try Data("source".utf8).write(to: source)
        try Data("final".utf8).write(to: final)
        _ = try writePendingReorganizeReceipt(destination: destination, items: [
            ReorganizeAuditReceipt.Item(
                sourcePath: source.path,
                destinationPath: final.path,
                hash: try FileIdentityHasher().hashIdentity(at: source).rawValue,
                completed: false,
                mutationState: .intended
            ),
        ])

        let report = MutationRecoveryCoordinator().recover(destinationRoot: destination)

        XCTAssertEqual(report.pendingItemCount, 1)
        XCTAssertEqual(report.recoveryState, .manualActionRequired)
    }

    func testDedupeIntendedRecordWithOriginalPresentIsUntouched() throws {
        let destination = try makeDestination()
        let original = destination.appendingPathComponent("never-mutated.jpg")
        try Data("safe".utf8).write(to: original)
        let receiptURL = try writePendingReceipt(
            destination: destination,
            originalPath: original.path,
            size: 4
        )
        try writeJournal(DeduplicateSpoolRecord(
            state: .intent,
            originalPath: original.path,
            quarantinePath: nil,
            expectedIdentity: try FileIdentityHasher().hashIdentity(at: original)
        ), receiptURL: receiptURL)

        let report = MutationRecoveryCoordinator().recover(destinationRoot: destination)

        XCTAssertEqual(report.recoveredItemCount, 1)
        XCTAssertNil(report.recoveryState)
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: DeduplicateExecutor.spoolURL(for: receiptURL).path
        ))
    }

    func testDedupeQuarantineAndOriginalBothPresentRequireManualAction() throws {
        let destination = try makeDestination()
        let original = destination.appendingPathComponent("recreated.jpg")
        let quarantine = destination.appendingPathComponent(".chronoframe-quarantine-recreated.jpg")
        try Data("original".utf8).write(to: original)
        try Data("quarantine".utf8).write(to: quarantine)
        let receiptURL = try writePendingReceipt(
            destination: destination,
            originalPath: original.path,
            size: 10
        )
        try writeJournal(DeduplicateSpoolRecord(
            state: .quarantined,
            originalPath: original.path,
            quarantinePath: quarantine.path,
            expectedIdentity: try FileIdentityHasher().hashIdentity(at: quarantine)
        ), receiptURL: receiptURL)

        let report = MutationRecoveryCoordinator().recover(destinationRoot: destination)

        XCTAssertEqual(report.pendingItemCount, 1)
        XCTAssertEqual(report.recoveryState, .manualActionRequired)
        XCTAssertTrue(FileManager.default.fileExists(atPath: original.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: quarantine.path))
    }

    func testDedupeTrashIdentityMismatchRequiresManualAction() throws {
        let destination = try makeDestination()
        let original = destination.appendingPathComponent("gone-mismatch.jpg")
        let trash = destination.appendingPathComponent("unexpected-trash.jpg")
        let expectedFile = destination.appendingPathComponent("expected-trash.jpg")
        try Data("unexpected".utf8).write(to: trash)
        try Data("expected".utf8).write(to: expectedFile)
        let receiptURL = try writePendingReceipt(
            destination: destination,
            originalPath: original.path,
            size: 8
        )
        try writeJournal(DeduplicateSpoolRecord(
            state: .trashed,
            originalPath: original.path,
            expectedIdentity: try FileIdentityHasher().hashIdentity(at: expectedFile),
            actualTrashURL: trash.absoluteString
        ), receiptURL: receiptURL)

        let report = MutationRecoveryCoordinator().recover(destinationRoot: destination)

        XCTAssertEqual(report.pendingItemCount, 1)
        XCTAssertEqual(report.recoveryState, .manualActionRequired)
        XCTAssertTrue(FileManager.default.fileExists(atPath: trash.path))
    }

    func testLegacyTrashedJournalFinalizesAccessibleTrash() throws {
        let destination = try makeDestination()
        let original = destination.appendingPathComponent("legacy.jpg")
        let trash = destination.appendingPathComponent("legacy-trash.jpg")
        try Data("legacy".utf8).write(to: trash)
        let receiptURL = try writePendingReceipt(
            destination: destination,
            originalPath: original.path,
            size: 6
        )
        let legacy = Data(
            "{\"originalPath\":\"\(original.path)\",\"trashURL\":\"\(trash.absoluteString)\"}\n".utf8
        )
        try legacy.write(to: DeduplicateExecutor.spoolURL(for: receiptURL))

        let report = MutationRecoveryCoordinator().recover(destinationRoot: destination)

        XCTAssertEqual(report.recoveredItemCount, 1)
        XCTAssertNil(report.recoveryState)
        let receipt = try JSONDecoder.dedupe.decode(
            DeduplicateAuditReceipt.self,
            from: Data(contentsOf: receiptURL)
        )
        XCTAssertEqual(receipt.items.first?.trashURL, trash.absoluteString)
    }

    func testDedupeInaccessibleOriginalWithoutSpoolNeedsDrive() throws {
        let destination = try makeDestination()
        let original = "/Volumes/Archive Drive/offline.jpg"
        _ = try writePendingReceipt(
            destination: destination,
            originalPath: original,
            size: 10
        )
        let presence = PresenceStub()
        presence.overrides[original] = .inaccessible

        let report = MutationRecoveryCoordinator(presenceChecker: presence)
            .recover(destinationRoot: destination)

        XCTAssertEqual(report.pendingItemCount, 1)
        XCTAssertEqual(
            report.recoveryState,
            .needsVolume(volumeName: "Archive Drive", volumeIdentifier: nil)
        )
    }

    // AGENTS-INVARIANT: 9
    // AGENTS-INVARIANT: 30
    func testRecoverConsolidatesPendingOrganizeReceiptSoItIsRevertable() throws {
        let destination = try makeDestination()
        let logs = destination.appendingPathComponent(".organize_logs", isDirectory: true)
        let copied = destination.appendingPathComponent("2026-05-18_001.jpg")
        try Data("copied-bytes".utf8).write(to: copied)
        let identity = try FileIdentityHasher().hashIdentity(at: copied)

        let runID = UUID().uuidString
        let stem = "audit_receipt_20260518_120000_\(runID)"
        let receiptURL = logs.appendingPathComponent("\(stem).json")
        let spoolURL = logs.appendingPathComponent("\(stem).transfers.tmp")

        let pendingHeader: [String: Any] = [
            "schemaVersion": 3,
            "runID": runID,
            "operation": "organize",
            "status": "PENDING",
            "timestamp": "2026-05-18T12:00:00Z",
            "startedAt": "2026-05-18T12:00:00Z",
            "transferSpool": spoolURL.lastPathComponent,
            "transfers": [],
        ]
        try JSONSerialization.data(withJSONObject: pendingHeader, options: [.prettyPrinted])
            .write(to: receiptURL, options: [.atomic])
        let spoolEntry = try JSONSerialization.data(
            withJSONObject: ["dest": copied.path, "hash": identity.rawValue, "source": "/src/a.jpg"],
            options: [.sortedKeys]
        )
        try (Data("    ".utf8) + spoolEntry).write(to: spoolURL, options: [.atomic])

        let report = MutationRecoveryCoordinator().recover(destinationRoot: destination)

        XCTAssertEqual(report.recoveredItemCount, 1)
        XCTAssertEqual(report.pendingItemCount, 0)
        XCTAssertNil(report.recoveryState)
        XCTAssertFalse(FileManager.default.fileExists(atPath: spoolURL.path))
        let loaded = try RevertExecutor().loadReceipt(at: receiptURL)
        XCTAssertEqual(loaded.status, "ABORTED")
        XCTAssertEqual(loaded.transfers.count, 1)
        XCTAssertEqual(loaded.transfers.first?.dest, copied.path)
    }

    // AGENTS-INVARIANT: 9
    // AGENTS-INVARIANT: 30
    func testRecoverSurfacesUnreadableLogsDirectoryAndStillRecoversTransferJobs() throws {
        let destination = try makeDestination()
        let logs = destination.appendingPathComponent(".organize_logs", isDirectory: true)
        let copied = destination.appendingPathComponent("matching.jpg")
        try Data("matching".utf8).write(to: copied)
        let identity = try FileIdentityHasher().hashIdentity(at: copied)

        let database = try OrganizerDatabase(
            url: destination.appendingPathComponent(".organize_cache.db")
        )
        try database.enqueueQueuedJobs([
            QueuedCopyJob(
                sourcePath: "/source/matching.jpg",
                destinationPath: copied.path,
                hash: identity.rawValue,
                status: .pending,
                runID: UUID(),
                intendedDestinationPath: copied.path,
                actualDestinationPath: copied.path,
                mutationState: .finalized
            ),
        ])
        database.close()

        // Make .organize_logs unreadable (lstat succeeds, contentsOfDirectory fails with EACCES).
        XCTAssertEqual(chmod(logs.path, 0), 0)
        addTeardownBlock { _ = chmod(logs.path, S_IRWXU) }
        try XCTSkipIf(
            (try? FileManager.default.contentsOfDirectory(atPath: logs.path)) != nil,
            "Directory remained readable (running with elevated privileges)."
        )

        let report = MutationRecoveryCoordinator().recover(destinationRoot: destination)

        XCTAssertEqual(report.recoveredItemCount, 1, "Transfer jobs must still be recovered when .organize_logs cannot be listed")
        XCTAssertGreaterThanOrEqual(report.pendingItemCount, 1, "Unreadable .organize_logs must not be reported as a clean pass")
        XCTAssertEqual(report.recoveryState, .manualActionRequired)

        let verifyDB = try OrganizerDatabase(
            url: destination.appendingPathComponent(".organize_cache.db")
        )
        defer { verifyDB.close() }
        let jobs = try verifyDB.loadQueuedJobs(orderByInsertion: true)
        XCTAssertEqual(jobs.first?.status, .copied)
    }

    // AGENTS-INVARIANT: 9
    // AGENTS-INVARIANT: 20
    func testDedupeRecoveryKeepsSpoolAndReportsPendingWhenReceiptWriteFails() throws {
        let destination = try makeDestination()
        let original = destination.appendingPathComponent("trashed.jpg")
        let trash = destination.appendingPathComponent("trashed-in-trash.jpg")
        try Data("trashed-bytes".utf8).write(to: trash)
        let identity = try FileIdentityHasher().hashIdentity(at: trash)
        let receiptURL = try writePendingReceipt(
            destination: destination,
            originalPath: original.path,
            size: identity.size
        )
        let spoolURL = DeduplicateExecutor.spoolURL(for: receiptURL)
        try writeJournal(DeduplicateSpoolRecord(
            state: .trashed,
            originalPath: original.path,
            expectedIdentity: identity,
            actualTrashURL: trash.absoluteString
        ), receiptURL: receiptURL)

        let savedFull = ReceiptDurability.fullFsyncProvider
        let savedPolicy = ReceiptDurability.remotePolicyProvider
        addTeardownBlock {
            ReceiptDurability.fullFsyncProvider = savedFull
            ReceiptDurability.remotePolicyProvider = savedPolicy
        }
        ReceiptDurability.remotePolicyProvider = { _ in .local }
        ReceiptDurability.fullFsyncProvider = { _ in
            errno = EIO
            return -1
        }

        let report = MutationRecoveryCoordinator().recover(destinationRoot: destination)

        XCTAssertTrue(
            FileManager.default.fileExists(atPath: spoolURL.path),
            "Spool journal must NOT be deleted when durablyWrite fails (INV-09/20)"
        )
        XCTAssertGreaterThanOrEqual(report.pendingItemCount, 1)
        XCTAssertNotNil(report.recoveryState)
        let receipt = try JSONDecoder.dedupe.decode(
            DeduplicateAuditReceipt.self,
            from: Data(contentsOf: receiptURL)
        )
        XCTAssertEqual(receipt.status, "PENDING")
    }

    // AGENTS-INVARIANT: 9
    func testReorganizeRecoveryReportsPendingWhenReceiptWriteFails() throws {
        let destination = try makeDestination()
        let source = destination.appendingPathComponent("source.jpg")
        try Data("source".utf8).write(to: source)
        let absentDest = destination.appendingPathComponent("2024/source.jpg")
        let receiptURL = try writePendingReorganizeReceipt(destination: destination, items: [
            ReorganizeAuditReceipt.Item(
                sourcePath: source.path,
                destinationPath: absentDest.path,
                hash: "6_source",
                completed: false
            ),
        ])

        let savedFull = ReceiptDurability.fullFsyncProvider
        let savedPolicy = ReceiptDurability.remotePolicyProvider
        addTeardownBlock {
            ReceiptDurability.fullFsyncProvider = savedFull
            ReceiptDurability.remotePolicyProvider = savedPolicy
        }
        ReceiptDurability.remotePolicyProvider = { _ in .local }
        ReceiptDurability.fullFsyncProvider = { _ in
            errno = EIO
            return -1
        }

        let report = MutationRecoveryCoordinator().recover(destinationRoot: destination)

        XCTAssertGreaterThanOrEqual(report.pendingItemCount, 1)
        XCTAssertNotNil(report.recoveryState)
        let receipt = try JSONDecoder().decode(ReorganizeAuditReceipt.self, from: Data(contentsOf: receiptURL))
        XCTAssertEqual(receipt.status, "PENDING")
    }

    // AGENTS-INVARIANT: 9
    // AGENTS-INVARIANT: 26
    // AGENTS-INVARIANT: 30
    func testRecoverRefusesSymlinkOrganizeSpoolAndReportsPending() throws {
        let destination = try makeDestination()
        let logs = destination.appendingPathComponent(".organize_logs", isDirectory: true)
        let runID = UUID().uuidString
        let stem = "audit_receipt_20260518_120000_\(runID)"
        let receiptURL = logs.appendingPathComponent("\(stem).json")
        let spoolURL = logs.appendingPathComponent("\(stem).transfers.tmp")

        let pendingHeader: [String: Any] = [
            "schemaVersion": 3,
            "runID": runID,
            "operation": "organize",
            "status": "PENDING",
            "transfers": [],
        ]
        try JSONSerialization.data(withJSONObject: pendingHeader, options: [.prettyPrinted])
            .write(to: receiptURL, options: [.atomic])
        // Plant a dangling symlink at the spool path (INV-26).
        try FileManager.default.createSymbolicLink(
            at: spoolURL,
            withDestinationURL: destination.appendingPathComponent("missing-target.tmp")
        )

        let report = MutationRecoveryCoordinator().recover(destinationRoot: destination)

        XCTAssertEqual(report.recoveredItemCount, 0)
        XCTAssertGreaterThanOrEqual(report.pendingItemCount, 1)
        XCTAssertEqual(report.recoveryState, .manualActionRequired)
        let raw = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: receiptURL)) as? [String: Any])
        XCTAssertEqual(raw["status"] as? String, "PENDING")
    }

    // AGENTS-INVARIANT: 9
    func testRecoverLeavesOrganizeReceiptPendingWhenSpoolCannotBeRead() throws {
        let destination = try makeDestination()
        let logs = destination.appendingPathComponent(".organize_logs", isDirectory: true)
        let runID = UUID().uuidString
        let stem = "audit_receipt_20260518_120000_\(runID)"
        let receiptURL = logs.appendingPathComponent("\(stem).json")
        let spoolURL = logs.appendingPathComponent("\(stem).transfers.tmp")

        let pendingHeader: [String: Any] = [
            "schemaVersion": 3,
            "runID": runID,
            "operation": "organize",
            "status": "PENDING",
            "transfers": [],
        ]
        try JSONSerialization.data(withJSONObject: pendingHeader, options: [.prettyPrinted])
            .write(to: receiptURL, options: [.atomic])
        let spoolEntry = #"    {"source":"/source/a.jpg","dest":"\#(destination.path)/a.jpg","hash":"abc","status":"COPIED"}"#
        try Data(spoolEntry.utf8).write(to: spoolURL)
        // A transient read failure (EACCES here; EIO/ETIMEDOUT on a flaky NAS) is not an
        // empty journal. Recovery must not finalize the receipt without the spool's transfers.
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: spoolURL.path)
        addTeardownBlock {
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: spoolURL.path)
        }

        let report = MutationRecoveryCoordinator().recover(destinationRoot: destination)

        XCTAssertEqual(report.recoveredItemCount, 0)
        XCTAssertGreaterThanOrEqual(report.pendingItemCount, 1)
        let raw = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: receiptURL)) as? [String: Any])
        XCTAssertEqual(raw["status"] as? String, "PENDING", "An unreadable spool must not finalize the receipt as ABORTED")
        XCTAssertTrue(FileManager.default.fileExists(atPath: spoolURL.path), "The spool must be retained for a later recovery")

        // Positive: once the spool is readable again, the next recovery finalizes it with its transfer.
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: spoolURL.path)
        _ = MutationRecoveryCoordinator().recover(destinationRoot: destination)
        let recovered = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: receiptURL)) as? [String: Any])
        XCTAssertEqual(recovered["status"] as? String, "ABORTED")
        XCTAssertEqual((recovered["transfers"] as? [[String: Any]])?.count, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: spoolURL.path))
    }

    // AGENTS-INVARIANT: 9
    // AGENTS-INVARIANT: 30
    func testRecoverHandlesMissingOrganizeLogsDirectoryAndRecoversTransferJobs() throws {
        let destination = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("MutationRecoveryNoLogs-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: destination) }

        let copied = destination.appendingPathComponent("matching.jpg")
        try Data("matching".utf8).write(to: copied)
        let identity = try FileIdentityHasher().hashIdentity(at: copied)

        let database = try OrganizerDatabase(url: destination.appendingPathComponent(".organize_cache.db"))
        try database.enqueueQueuedJobs([
            QueuedCopyJob(
                sourcePath: "/source/matching.jpg",
                destinationPath: copied.path,
                hash: identity.rawValue,
                status: .pending,
                runID: UUID(),
                intendedDestinationPath: copied.path,
                actualDestinationPath: copied.path,
                mutationState: .finalized
            ),
        ])
        database.close()

        let report = MutationRecoveryCoordinator().recover(destinationRoot: destination)

        XCTAssertEqual(report.recoveredItemCount, 1)
        XCTAssertEqual(report.pendingItemCount, 0)
        XCTAssertNil(report.recoveryState)
    }

    // AGENTS-INVARIANT: 9
    // AGENTS-INVARIANT: 20
    func testDedupeRecoveryTreatsRestoredSpoolRecordAsUntouchedEvenWhenPredictedTrashInaccessible() throws {
        let destination = try makeDestination()
        let original = destination.appendingPathComponent("IMG.CR2")
        try Data("raw-bytes".utf8).write(to: original)
        let identity = try FileIdentityHasher().hashIdentity(at: original)
        let predicted = URL(fileURLWithPath: "/Users/test/.Trash/IMG.CR2")
        let receiptURL = try writePendingReceipt(
            destination: destination,
            originalPath: original.path,
            size: identity.size
        )
        let spoolURL = DeduplicateExecutor.spoolURL(for: receiptURL)
        let trashed = DeduplicateSpoolRecord(
            state: .trashed,
            originalPath: original.path,
            expectedIdentity: identity,
            predictedTrashURL: predicted.absoluteString,
            actualTrashURL: predicted.absoluteString
        )
        let restored = DeduplicateSpoolRecord(
            state: .restored,
            originalPath: original.path,
            expectedIdentity: identity,
            predictedTrashURL: predicted.absoluteString,
            actualTrashURL: nil
        )
        var bytes = try JSONEncoder.dedupeSpool.encode(trashed)
        bytes.append(Data("\n".utf8))
        bytes.append(try JSONEncoder.dedupeSpool.encode(restored))
        bytes.append(Data("\n".utf8))
        try bytes.write(to: spoolURL)

        let presence = PresenceStub()
        presence.overrides[predicted.path] = .inaccessible

        let report = MutationRecoveryCoordinator(presenceChecker: presence)
            .recover(destinationRoot: destination)

        XCTAssertEqual(report.recoveredItemCount, 1)
        XCTAssertEqual(report.pendingItemCount, 0)
        XCTAssertNil(report.recoveryState)
        XCTAssertFalse(FileManager.default.fileExists(atPath: spoolURL.path))
        let receipt = try JSONDecoder.dedupe.decode(DeduplicateAuditReceipt.self, from: Data(contentsOf: receiptURL))
        XCTAssertEqual(receipt.status, "ABORTED")
        XCTAssertTrue(receipt.items.isEmpty)
    }
}
