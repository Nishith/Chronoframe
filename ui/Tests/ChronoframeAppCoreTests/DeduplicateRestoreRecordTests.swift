import Foundation
import XCTest
@testable import ChronoframeAppCore
@testable import ChronoframeCore

/// A restored cleanup is recorded beside its receipt, so History stops offering
/// Restore and a second restore does not report the files already back as failures.
final class DeduplicateRestoreRecordTests: XCTestCase {
    private var root: URL!
    private var logs: URL!
    private var receiptURL: URL!

    override func setUpWithError() throws {
        root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("DedupeRestoreRecord-\(UUID().uuidString)")
        logs = root.appendingPathComponent(".organize_logs", isDirectory: true)
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        receiptURL = logs.appendingPathComponent("dedupe_audit_receipt_20261227_101010_\(UUID().uuidString).json")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func original(_ name: String) -> URL { root.appendingPathComponent(name) }
    private func trashed(_ name: String) -> URL { root.appendingPathComponent("trash-\(name)") }

    /// Writes a completed receipt for files that now sit in the stand-in Trash.
    private func writeReceipt(_ names: [String]) throws {
        let items = try names.map { name in
            try Data("bytes of \(name)".utf8).write(to: trashed(name))
            let identity = try FileIdentityHasher().hashIdentity(at: trashed(name))
            return DeduplicateAuditReceipt.Item(
                originalPath: original(name).path,
                sizeBytes: identity.size,
                trashURL: trashed(name).absoluteString,
                method: .trash,
                clusterID: UUID(),
                clusterKind: .burst,
                expectedIdentity: identity
            )
        }
        let receipt = DeduplicateAuditReceipt(
            status: "COMPLETED",
            createdAt: Date(timeIntervalSince1970: 1_700_000_000),
            destinationRoot: root.path,
            items: items,
            bytesReclaimed: 1
        )
        try JSONEncoder.dedupe.encode(receipt).write(to: receiptURL)
    }

    private func restore() async throws -> DeduplicateCommitSummary {
        var summary: DeduplicateCommitSummary?
        for try await event in DeduplicateExecutor().revert(receiptURL: receiptURL, destinationBoundary: root) {
            if case let .complete(value) = event { summary = value }
        }
        return try XCTUnwrap(summary)
    }

    private func dedupeEntries() throws -> [RunHistoryEntry] {
        try RunHistoryIndexer().index(destinationRoot: root.path)
    }

    func testFullRestoreIsRecordedAndASecondRestoreHasNothingToDo() async throws {
        try writeReceipt(["a.jpg", "b.jpg"])
        let receiptBytes = try Data(contentsOf: receiptURL)
        XCTAssertNil(try dedupeEntries().first?.restoredAt)

        let first = try await restore()
        XCTAssertEqual(first.deletedCount, 2)

        let entries = try dedupeEntries()
        XCTAssertEqual(entries.map(\.kind), [.dedupeAuditReceipt], "The restore record is not a History artifact")
        XCTAssertNotNil(entries.first?.restoredAt)
        XCTAssertEqual(try Data(contentsOf: receiptURL), receiptBytes, "The receipt is never rewritten")

        let second = try await restore()
        XCTAssertEqual(second.deletedCount, 0)
        XCTAssertEqual(second.failedCount, 0)
        XCTAssertNotNil(try dedupeEntries().first?.restoredAt)
    }

    func testPartialRestoreStaysOfferedAndTheRemainderCanBeRestored() async throws {
        try writeReceipt(["a.jpg", "b.jpg"])
        try Data("someone else's file".utf8).write(to: original("b.jpg"))

        let first = try await restore()
        XCTAssertEqual(first.deletedCount, 1)
        XCTAssertEqual(first.failedCount, 1)
        XCTAssertNil(try dedupeEntries().first?.restoredAt)
        XCTAssertEqual(try Data(contentsOf: original("b.jpg")), Data("someone else's file".utf8))

        // A restored file the user has since edited is still not a failure.
        try Data("edited after restore".utf8).write(to: original("a.jpg"))
        try FileManager.default.removeItem(at: original("b.jpg"))

        let second = try await restore()
        XCTAssertEqual(second.deletedCount, 1)
        XCTAssertEqual(second.failedCount, 0)
        XCTAssertNotNil(try dedupeEntries().first?.restoredAt)
        XCTAssertEqual(try Data(contentsOf: original("a.jpg")), Data("edited after restore".utf8))
    }

    /// A restore made by an earlier build, or one that stopped before the record
    /// was written: the bytes the receipt names are already at their paths.
    func testFilesAlreadyBackWithoutARecordAreRecordedNotFailed() async throws {
        try writeReceipt(["a.jpg"])
        try FileManager.default.moveItem(at: trashed("a.jpg"), to: original("a.jpg"))

        let summary = try await restore()

        XCTAssertEqual(summary.deletedCount, 0)
        XCTAssertEqual(summary.failedCount, 0)
        XCTAssertNotNil(try dedupeEntries().first?.restoredAt)
    }

    /// The record says what is back now, not what was back once: a file that
    /// has returned to the Trash and cannot be restored keeps Restore offered.
    func testAFileBackInTheTrashAndRefusedKeepsTheCleanupUnrestored() async throws {
        try writeReceipt(["a.jpg", "b.jpg"])
        try Data("someone else's file".utf8).write(to: original("b.jpg"))
        let first = try await restore()
        XCTAssertEqual(first.deletedCount, 1)
        XCTAssertEqual(first.failedCount, 1)

        // a goes back to the Trash with different bytes; b's path is freed.
        try FileManager.default.moveItem(at: original("a.jpg"), to: trashed("a.jpg"))
        try Data("edited a, still the only copy".utf8).write(to: trashed("a.jpg"))
        try FileManager.default.removeItem(at: original("b.jpg"))

        let second = try await restore()

        XCTAssertEqual(second.deletedCount, 1)
        XCTAssertEqual(second.failedCount, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: original("a.jpg").path))
        XCTAssertEqual(DeduplicateRestoreRecord.load(for: receiptURL)?.restoredPaths, [original("b.jpg").path])
        XCTAssertNil(try dedupeEntries().first?.restoredAt)
    }

    /// Same, when nothing at all is back: the old "complete" record is replaced.
    func testARefusedRestoreReplacesACompleteRecord() async throws {
        try writeReceipt(["a.jpg"])
        _ = try await restore()
        XCTAssertNotNil(try dedupeEntries().first?.restoredAt)

        try FileManager.default.moveItem(at: original("a.jpg"), to: trashed("a.jpg"))
        try Data("edited a".utf8).write(to: trashed("a.jpg"))

        let second = try await restore()

        XCTAssertEqual(second.failedCount, 1)
        XCTAssertNil(try dedupeEntries().first?.restoredAt)
    }

    func testARecordNeverStopsAFileBeingRestored() async throws {
        try writeReceipt(["a.jpg"])
        try DeduplicateRestoreRecord(
            restoredPaths: [original("a.jpg").path], restoredAt: Date(), isComplete: true
        ).write(for: receiptURL)

        let summary = try await restore()

        XCTAssertEqual(summary.deletedCount, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: original("a.jpg").path))
    }

    func testRecordPlantedAsALinkIsNotRead() throws {
        try writeReceipt(["a.jpg"])
        let elsewhere = root.appendingPathComponent("elsewhere.json")
        try DeduplicateRestoreRecord(restoredPaths: [], restoredAt: Date(), isComplete: true)
            .write(for: elsewhere)
        try FileManager.default.createSymbolicLink(
            at: DeduplicateRestoreRecord.url(for: receiptURL),
            withDestinationURL: DeduplicateRestoreRecord.url(for: elsewhere)
        )

        XCTAssertNil(try dedupeEntries().first { $0.kind == .dedupeAuditReceipt }?.restoredAt)
    }
}
