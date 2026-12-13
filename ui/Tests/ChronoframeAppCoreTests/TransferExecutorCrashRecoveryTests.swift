import Foundation
import XCTest
@testable import ChronoframeCore

/// Phase 1 finding #3 regression: a crashed organize run used to
/// leave the destination with copied files but no recoverable audit
/// receipt — the `StreamingAuditReceiptWriter` only wrote the JSON
/// receipt at `finish()`, so SIGKILL/power-loss between transfers
/// produced no Run History entry. The fix writes a PENDING receipt
/// at init time and adds `TransferExecutor.recoverInterruptedRuns(at:)`
/// that consolidates PENDING receipts + their `.transfers.tmp` spools
/// into ABORTED receipts the user can revert.
final class TransferExecutorCrashRecoveryTests: XCTestCase {
    private var temporaryDirectoryURL: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        temporaryDirectoryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("TransferExecutorCrashRecovery-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporaryDirectoryURL, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let temporaryDirectoryURL {
            try? FileManager.default.removeItem(at: temporaryDirectoryURL)
        }
        temporaryDirectoryURL = nil
        try super.tearDownWithError()
    }

    func testRecoveryConsolidatesPendingReceiptAndSpoolIntoAbortedReceipt() throws {
        let logsDirectory = temporaryDirectoryURL.appendingPathComponent(".organize_logs", isDirectory: true)
        try FileManager.default.createDirectory(at: logsDirectory, withIntermediateDirectories: true)

        // Simulate a crashed run: a PENDING receipt header plus a
        // spool containing two completed transfers. The shape mirrors
        // exactly what `StreamingAuditReceiptWriter` writes during a
        // normal run before `finish()` rewrites the receipt.
        let runID = UUID().uuidString
        let stem = "audit_receipt_20260518_120000_\(runID)"
        let receiptURL = logsDirectory.appendingPathComponent("\(stem).json")
        let spoolURL = logsDirectory.appendingPathComponent("\(stem).transfers.tmp")

        let pendingHeader: [String: Any] = [
            "schemaVersion": 2,
            "runID": runID,
            "operation": "organize",
            "status": "PENDING",
            "timestamp": "2026-05-18T12:00:00Z",
            "startedAt": "2026-05-18T12:00:00Z",
            "transferSpool": spoolURL.lastPathComponent,
            "transfers": [],
        ]
        let pendingData = try JSONSerialization.data(withJSONObject: pendingHeader, options: [.prettyPrinted])
        try pendingData.write(to: receiptURL, options: [.atomic])

        let spoolBody = """
            {"dest":"/dst/2024/01/01/IMG_01.jpg","hash":"100_aaa","source":"/src/IMG_01.jpg"},
            {"dest":"/dst/2024/01/02/IMG_02.jpg","hash":"200_bbb","source":"/src/IMG_02.jpg"}
        """
        try spoolBody.data(using: .utf8)!.write(to: spoolURL, options: [.atomic])

        // Now run the recovery sweep.
        let executor = makeExecutor()
        let recovered = executor.recoverInterruptedRuns(at: temporaryDirectoryURL)
        XCTAssertEqual(recovered, 1, "Exactly one PENDING receipt should be consolidated")

        // Spool is removed.
        XCTAssertFalse(FileManager.default.fileExists(atPath: spoolURL.path))

        // Receipt was rewritten as ABORTED with the spool's transfers
        // inlined.
        let consolidatedData = try Data(contentsOf: receiptURL)
        let consolidated = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: consolidatedData) as? [String: Any]
        )
        XCTAssertEqual(consolidated["status"] as? String, "ABORTED")
        XCTAssertEqual(consolidated["runID"] as? String, runID)
        XCTAssertNotNil(consolidated["recoveredAt"])
        let transfers = try XCTUnwrap(consolidated["transfers"] as? [[String: Any]])
        XCTAssertEqual(transfers.count, 2)
        XCTAssertEqual(transfers[0]["source"] as? String, "/src/IMG_01.jpg")
        XCTAssertEqual(transfers[1]["dest"] as? String, "/dst/2024/01/02/IMG_02.jpg")
    }

    private static let obj1 = #"{"dest":"/dst/IMG_01.jpg","hash":"100_aaa","source":"/src/IMG_01.jpg"}"#
    private static let obj2 = #"{"dest":"/dst/IMG_02.jpg","hash":"200_bbb","source":"/src/IMG_02.jpg"}"#

    /// A crash between `appendTransfer`'s separator and object writes can
    /// leave the spool ending in a trailing `,\n`. Recovery must drop that
    /// dangling separator and still produce a receipt that parses and reverts.
    func testRecoveryToleratesTrailingSeparatorInSpool() throws {
        // Mirrors a SIGKILL right after the separator for a third transfer was
        // written but before its object: `…{obj2},\n`.
        let receiptURL = try writePendingRun(
            spoolBody: framedSpool([Self.obj1, Self.obj2]) + ",\n"
        )

        let recovered = makeExecutor().recoverInterruptedRuns(at: temporaryDirectoryURL)
        XCTAssertEqual(recovered, 1)

        let transfers = try transfers(in: receiptURL)
        XCTAssertEqual(transfers.count, 2, "the dangling separator must be dropped, both complete entries kept")
        XCTAssertEqual(transfers[1]["source"] as? String, "/src/IMG_02.jpg")

        // The recovered receipt must be loadable by the revert path.
        let receipt = try RevertExecutor().loadReceipt(at: receiptURL)
        XCTAssertEqual(receipt.transfers.count, 2)
    }

    /// A crash mid-object leaves a half-written final fragment. Recovery must
    /// drop only that fragment and keep every complete prior transfer.
    func testRecoveryDropsPartialTrailingObjectInSpool() throws {
        let receiptURL = try writePendingRun(
            spoolBody: framedSpool([Self.obj1, Self.obj2]) + ",\n    " + #"{"dest":"/dst/IMG_03.jpg","hash":"300_cc"#
        )

        let recovered = makeExecutor().recoverInterruptedRuns(at: temporaryDirectoryURL)
        XCTAssertEqual(recovered, 1)

        let transfers = try transfers(in: receiptURL)
        XCTAssertEqual(transfers.count, 2, "the truncated third object must be dropped")
        XCTAssertEqual(transfers[0]["dest"] as? String, "/dst/IMG_01.jpg")
        XCTAssertEqual(transfers[1]["dest"] as? String, "/dst/IMG_02.jpg")

        let receipt = try RevertExecutor().loadReceipt(at: receiptURL)
        XCTAssertEqual(receipt.transfers.count, 2)
    }

    /// A crash mid-object can cut the final fragment inside a multi-byte
    /// character, leaving bytes that are not valid UTF-8. That must cost only
    /// the torn fragment, not every complete transfer before it.
    // AGENTS-INVARIANT: 9
    func testRecoveryKeepsCompleteEntriesWhenTornTailSplitsAMultiByteCharacter() throws {
        let cafe = #"{"dest":"/dst/Café_01.jpg","hash":"100_aaa","source":"/src/Café_01.jpg"}"#
        var spool = Data(framedSpool([cafe, Self.obj2]).utf8)
        // `,\n    {"dest":"/dst/Caf` then the first byte of the two-byte "é" only.
        spool.append(Data((",\n    " + #"{"dest":"/dst/Caf"#).utf8))
        spool.append(0xC3)
        XCTAssertNil(String(data: spool, encoding: .utf8), "precondition: the spool is not valid UTF-8 as a whole")
        let receiptURL = try writePendingRun(spoolData: spool)

        let recovered = makeExecutor().recoverInterruptedRuns(at: temporaryDirectoryURL)
        XCTAssertEqual(recovered, 1)

        let transfers = try transfers(in: receiptURL)
        XCTAssertEqual(transfers.count, 2, "only the torn third entry may be dropped")
        XCTAssertEqual(transfers[0]["dest"] as? String, "/dst/Café_01.jpg", "complete entries must keep their exact paths")
        XCTAssertEqual(transfers[1]["dest"] as? String, "/dst/IMG_02.jpg")
        let receipt = try RevertExecutor().loadReceipt(at: receiptURL)
        XCTAssertEqual(receipt.transfers.count, 2)
    }

    /// An invalid byte sequence inside an earlier entry drops that entry only;
    /// it is never repaired into a different path.
    // AGENTS-INVARIANT: 9
    func testRecoveryDropsOnlyTheEntryWithInvalidUTF8AndNeverRewritesIt() throws {
        var corrupt = Data(#"{"dest":"/dst/Bad"#.utf8)
        corrupt.append(contentsOf: [0xFF, 0xFE])
        corrupt.append(Data(#".jpg","hash":"9_zz","source":"/src/Bad.jpg"}"#.utf8))
        var spool = Data(("    " + Self.obj1 + ",\n    ").utf8)
        spool.append(corrupt)
        spool.append(Data((",\n    " + Self.obj2).utf8))
        let receiptURL = try writePendingRun(spoolData: spool)

        XCTAssertEqual(makeExecutor().recoverInterruptedRuns(at: temporaryDirectoryURL), 1)
        let dests = try transfers(in: receiptURL).compactMap { $0["dest"] as? String }
        XCTAssertEqual(dests, ["/dst/IMG_01.jpg", "/dst/IMG_02.jpg"])
    }

    /// Frame JSON objects exactly as `StreamingAuditReceiptWriter.appendTransfer`
    /// does: each entry indented four spaces, entries joined by `,\n`.
    private func framedSpool(_ objects: [String]) -> String {
        objects.enumerated()
            .map { index, object in (index > 0 ? ",\n" : "") + "    " + object }
            .joined()
    }

    func testRecoveryLeavesCompletedReceiptsAlone() throws {
        let logsDirectory = temporaryDirectoryURL.appendingPathComponent(".organize_logs", isDirectory: true)
        try FileManager.default.createDirectory(at: logsDirectory, withIntermediateDirectories: true)

        let receiptURL = logsDirectory.appendingPathComponent("audit_receipt_20260518_120000_completed.json")
        let completed: [String: Any] = [
            "schemaVersion": 2,
            "status": "COMPLETED",
            "transfers": [
                ["source": "/s", "dest": "/d", "hash": "1_x"] as [String: Any],
            ] as [Any],
        ]
        let data = try JSONSerialization.data(withJSONObject: completed, options: [.prettyPrinted])
        try data.write(to: receiptURL)
        let originalSize = (try FileManager.default.attributesOfItem(atPath: receiptURL.path)[.size] as? NSNumber)?.intValue

        let executor = makeExecutor()
        let recovered = executor.recoverInterruptedRuns(at: temporaryDirectoryURL)
        XCTAssertEqual(recovered, 0, "COMPLETED receipts must not be rewritten by the recovery sweep")

        let postSize = (try FileManager.default.attributesOfItem(atPath: receiptURL.path)[.size] as? NSNumber)?.intValue
        XCTAssertEqual(originalSize, postSize, "Receipt file should not have been touched")
    }

    private func makeExecutor() -> TransferExecutor {
        TransferExecutor()
    }

    /// Write a PENDING receipt header + spool pair (mirroring a crashed run)
    /// and return the receipt URL.
    @discardableResult
    private func writePendingRun(spoolBody: String) throws -> URL {
        try writePendingRun(spoolData: Data(spoolBody.utf8))
    }

    @discardableResult
    private func writePendingRun(spoolData: Data) throws -> URL {
        let logsDirectory = temporaryDirectoryURL.appendingPathComponent(".organize_logs", isDirectory: true)
        try FileManager.default.createDirectory(at: logsDirectory, withIntermediateDirectories: true)

        let runID = UUID().uuidString
        let stem = "audit_receipt_20260518_120000_\(runID)"
        let receiptURL = logsDirectory.appendingPathComponent("\(stem).json")
        let spoolURL = logsDirectory.appendingPathComponent("\(stem).transfers.tmp")

        let pendingHeader: [String: Any] = [
            "schemaVersion": 2,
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
        try spoolData.write(to: spoolURL, options: [.atomic])
        return receiptURL
    }

    private func transfers(in receiptURL: URL) throws -> [[String: Any]] {
        let data = try Data(contentsOf: receiptURL)
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["status"] as? String, "ABORTED")
        return try XCTUnwrap(object["transfers"] as? [[String: Any]])
    }
}
