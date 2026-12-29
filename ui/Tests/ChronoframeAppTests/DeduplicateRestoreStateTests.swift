import XCTest
@testable import ChronoframeApp
@testable import ChronoframeAppCore
@testable import ChronoframeCore

@MainActor
final class DeduplicateRestoreStateTests: XCTestCase {
    private func summary(restored: Int, failed: Int) -> DeduplicateCommitSummary {
        DeduplicateCommitSummary(
            deletedCount: restored, failedCount: failed, bytesReclaimed: 0,
            receiptPath: "/tmp/receipt.json", hardDelete: false
        )
    }

    func testRestoredHeadlineFollowsTheCounts() {
        let cases: [(restored: Int, failed: Int, title: String, isSuccess: Bool)] = [
            (3, 0, "Files restored from Trash", true),
            (2, 1, "Some files were restored", false),
            (0, 200, "Nothing was restored", false),
            (0, 0, "Nothing to restore", false),
        ]
        for expected in cases {
            let headline = DeduplicateView.revertedHeadline(
                for: summary(restored: expected.restored, failed: expected.failed)
            )
            XCTAssertEqual(headline.title, expected.title)
            XCTAssertEqual(headline.isSuccess, expected.isSuccess, expected.title)
        }
    }

    func testRestoredCopyDoesNotPointAtHistoryDetailsThatDoNotExist() {
        let failedOnly = DeduplicateView.revertedStatusCopy(for: summary(restored: 0, failed: 200))
        XCTAssertNil(failedOnly.message, "\"Restored 0 files\" says nothing")
        XCTAssertEqual(failedOnly.warning, "200 items could not be restored and were left as they are.")

        XCTAssertEqual(
            DeduplicateView.revertedStatusCopy(for: summary(restored: 1, failed: 1)).warning,
            "1 item could not be restored and was left as it is."
        )

        let nothing = DeduplicateView.revertedStatusCopy(for: summary(restored: 0, failed: 0))
        XCTAssertEqual(nothing.message, "There was nothing left to move back from the Trash.")
        XCTAssertNil(nothing.warning)
    }

    /// History lists no per-file failures, so the screen must not send anyone there (planning#142).
    func testCompletedCopyDoesNotPointAtHistoryDetailsThatDoNotExist() throws {
        let one = DeduplicateView.completedStatusCopy(for: summary(restored: 3, failed: 1))
        XCTAssertEqual(one.warning, "1 item could not be moved to the Trash and was not deleted.")
        let many = DeduplicateView.completedStatusCopy(for: summary(restored: 0, failed: 200))
        XCTAssertEqual(many.warning, "200 items could not be moved to the Trash and were not deleted.")

        let german = try germanAppBundle()
        XCTAssertEqual(
            german.localizedString(
                forKey: "1 item could not be moved to the Trash and was not deleted.", value: nil, table: nil
            ),
            "1 Element konnte nicht in den Papierkorb bewegt werden und wurde nicht gelöscht."
        )
        XCTAssertEqual(
            german.localizedString(
                forKey: "%lld items could not be moved to the Trash and were not deleted.", value: nil, table: nil
            ),
            "%lld Elemente konnten nicht in den Papierkorb bewegt werden und wurden nicht gelöscht."
        )
    }

    /// When the record of a cleanup could not be saved, the engine's failure count is not a count of
    /// files that stayed where they were, and History does have the unfinished record (planning#142).
    func testAnUnsavedCleanupRecordIsNotReportedAsFilesThatDidNotMove() async throws {
        let engine = RestoreStreamDeduplicateEngine()
        let store = DeduplicateSessionStore(engine: engine)
        let configuration = DeduplicateConfiguration(destinationPath: "/tmp/dedupe-commit")

        store.commitReviewed(configuration: configuration)
        engine.commitContinuation?.yield(.criticalReceiptFailure(errorMessage: "disk full"))
        engine.commitContinuation?.yield(.complete(summary(restored: 3, failed: 1)))
        engine.commitContinuation?.finish()
        for _ in 0..<200 where store.status != .completed { try await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertEqual(store.status, .completed)
        XCTAssertTrue(store.commitRecordIsIncomplete)

        let copy = DeduplicateView.completedStatusCopy(
            for: store.commitSummary, recordIsIncomplete: store.commitRecordIsIncomplete
        )
        let expected = "The record of this cleanup could not be completed, so some files may need your attention. Open History to check."
        XCTAssertEqual(copy.warning, expected)
        XCTAssertNotEqual(
            try germanAppBundle().localizedString(forKey: expected, value: nil, table: nil), expected
        )

        store.commitReviewed(configuration: configuration)
        XCTAssertFalse(store.commitRecordIsIncomplete, "the next cleanup starts clean")
    }

    func testCommitTellsItsOwnerWhenTheStreamHasEnded() async throws {
        let engine = RestoreStreamDeduplicateEngine()
        let store = DeduplicateSessionStore(engine: engine)
        var finished = 0
        store.onCommitFinished = { finished += 1 }

        store.commitReviewed(configuration: DeduplicateConfiguration(destinationPath: "/tmp/dedupe-commit"))
        engine.commitContinuation?.yield(.complete(summary(restored: 0, failed: 1)))
        for _ in 0..<200 where store.status != .completed { try await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertEqual(store.status, .completed)
        XCTAssertEqual(finished, 0, "The engine still holds the folder lock until its stream ends")

        engine.commitContinuation?.finish()
        for _ in 0..<200 where finished == 0 { try await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertEqual(finished, 1)
    }

    func testRestoredCleanupIsNotOfferedAgain() {
        func entry(_ restoredAt: Date?) -> RunHistoryEntry {
            RunHistoryEntry(
                kind: .dedupeAuditReceipt, title: "Deduplicate Receipt",
                path: "/tmp/dedupe_audit_receipt.json", createdAt: Date(), restoredAt: restoredAt
            )
        }

        XCTAssertTrue(RunHistoryView.offersUndo(for: entry(nil)))
        XCTAssertEqual(RunHistoryView.recoveryTitle(for: entry(nil)), "Duplicate cleanup can be restored")
        XCTAssertFalse(RunHistoryView.offersUndo(for: entry(Date())))
        XCTAssertEqual(RunHistoryView.recoveryTitle(for: entry(Date())), "Duplicate cleanup was restored")
    }

    func testRevertTellsItsOwnerWhenTheStreamHasEnded() async throws {
        let engine = RestoreStreamDeduplicateEngine()
        let store = DeduplicateSessionStore(engine: engine)
        var finished = 0
        store.onRevertFinished = { finished += 1 }

        store.revert(receiptURL: URL(fileURLWithPath: "/tmp/receipt.json"), destinationRoot: "/tmp")
        engine.continuation?.yield(.complete(summary(restored: 1, failed: 0)))
        for _ in 0..<200 where store.status != .reverted { try await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertEqual(store.status, .reverted)
        XCTAssertEqual(finished, 0, "The engine still holds the folder lock until its stream ends")

        engine.continuation?.finish()
        for _ in 0..<200 where finished == 0 { try await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertEqual(finished, 1)
    }
}

@MainActor
private final class RestoreStreamDeduplicateEngine: DeduplicateEngine {
    var continuation: AsyncThrowingStream<DeduplicateCommitEvent, Error>.Continuation?
    var commitContinuation: AsyncThrowingStream<DeduplicateCommitEvent, Error>.Continuation?

    func scan(_ configuration: DeduplicateConfiguration) throws -> AsyncThrowingStream<DeduplicateEvent, Error> {
        AsyncThrowingStream { $0.finish() }
    }

    func cancelCurrentScan() {}

    func commit(
        plan: DeduplicationPlan,
        configuration: DeduplicateConfiguration
    ) throws -> AsyncThrowingStream<DeduplicateCommitEvent, Error> {
        AsyncThrowingStream { self.commitContinuation = $0 }
    }

    func revert(receiptURL: URL, destinationRoot: String) throws -> AsyncThrowingStream<DeduplicateCommitEvent, Error> {
        AsyncThrowingStream { self.continuation = $0 }
    }
}
