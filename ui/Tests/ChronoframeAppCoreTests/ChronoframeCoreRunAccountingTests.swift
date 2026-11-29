import Foundation
import XCTest
@testable import ChronoframeCore

/// Covers the "every photo is accounted for" numbers (FRX C-01) and the two
/// model fields that WP-02 adds so older stored data keeps decoding (C-03, C-05).
final class ChronoframeCoreRunAccountingTests: XCTestCase {
    /// 10 found = 5 new + 2 exact copies + 2 already there + 1 unreadable, and
    /// one sidecar companion that rides along in `plannedCount`.
    private func balancedMetrics() -> RunMetrics {
        RunMetrics(
            discoveredCount: 10,
            plannedCount: 8,
            alreadyInDestinationCount: 2,
            duplicateCount: 2,
            hashErrorCount: 1,
            plannedCompanionCount: 1
        )
    }

    func testPreviewBalancedWhenCategoriesSumToFound() {
        let accounting = RunAccounting.preview(balancedMetrics())

        XCTAssertEqual(accounting.found, 10)
        XCTAssertEqual(accounting.new, 5)
        XCTAssertEqual(accounting.extraCopies, 2)
        XCTAssertEqual(accounting.alreadyThere, 2)
        XCTAssertEqual(accounting.unreadable, 1)
        XCTAssertEqual(accounting.remainder, 0)
        XCTAssertTrue(accounting.isBalanced)
        XCTAssertEqual(accounting.copiedMedia, 0, "a preview has copied nothing")
        XCTAssertEqual(accounting.notCopied, 0, "a preview has no not-copied count")
    }

    func testPreviewNewExcludesCopiesAndCompanions() {
        let metrics = RunMetrics(
            discoveredCount: 3,
            plannedCount: 10,
            duplicateCount: 4,
            plannedCompanionCount: 3
        )

        XCTAssertEqual(RunAccounting.preview(metrics).new, 3, "10 planned - 4 copies - 3 companions")

        // Never negative, even when the counts contradict each other.
        let contradictory = RunMetrics(plannedCount: 2, duplicateCount: 4, plannedCompanionCount: 3)
        XCTAssertEqual(RunAccounting.preview(contradictory).new, 0)
    }

    func testPreviewRemainderIsSignedWhenCountsDisagree() {
        var tooFew = balancedMetrics()
        tooFew.discoveredCount = 13
        let positive = RunAccounting.preview(tooFew)
        XCTAssertEqual(positive.remainder, 3)
        XCTAssertFalse(positive.isBalanced)

        var tooMany = balancedMetrics()
        tooMany.discoveredCount = 8
        let negative = RunAccounting.preview(tooMany)
        XCTAssertEqual(negative.remainder, -2, "a negative remainder is a real disagreement and is not clamped")
        XCTAssertFalse(negative.isBalanced)
    }

    func testFinishedCopiedMediaExcludesCompanions() {
        var metrics = balancedMetrics()
        metrics.copiedCount = 8
        metrics.copiedCompanionCount = 1

        let accounting = RunAccounting.finished(metrics)

        XCTAssertEqual(accounting.copiedMedia, 7, "8 copied - 1 companion")
        XCTAssertEqual(accounting.notCopied, 0)
        XCTAssertEqual(accounting.remainder, 0)
        XCTAssertTrue(accounting.isBalanced)
    }

    func testFinishedNotCopiedWhenFewerCopiedThanPlanned() {
        var metrics = balancedMetrics()
        metrics.copiedCount = 5
        metrics.copiedCompanionCount = 1

        let accounting = RunAccounting.finished(metrics)

        XCTAssertEqual(accounting.copiedMedia, 4)
        XCTAssertEqual(accounting.notCopied, 3, "(5 new + 2 copies) - 4 copied")

        // More copied than planned never goes negative.
        var extra = balancedMetrics()
        extra.copiedCount = 20
        XCTAssertEqual(RunAccounting.finished(extra).notCopied, 0)
    }

    /// A free batch reduces the plan but not what discovery found, so the sum
    /// falls short of `found` and the difference is what is left for later.
    func testFreeBatchLeavesPositiveRemainder() {
        let metrics = RunMetrics(
            discoveredCount: 1_000,
            plannedCount: 500,
            alreadyInDestinationCount: 100,
            duplicateCount: 0,
            hashErrorCount: 0,
            copiedCount: 500,
            plannedCompanionCount: 0,
            copiedCompanionCount: 0
        )

        let accounting = RunAccounting.finished(metrics)

        XCTAssertEqual(accounting.remainder, 400)
        XCTAssertFalse(accounting.isBalanced)
        XCTAssertEqual(accounting.notCopied, 0)
    }

    func testRunArtifactPathsDecodesWithoutReceiptPath() throws {
        let older = """
        {"destinationRoot":"/Volumes/Archive","reportPath":"/r.csv","logsDirectoryPath":"/Volumes/Archive/.organize_logs"}
        """

        let decoded = try JSONDecoder().decode(RunArtifactPaths.self, from: Data(older.utf8))

        XCTAssertEqual(decoded.destinationRoot, "/Volumes/Archive")
        XCTAssertNil(decoded.receiptPath)

        let withReceipt = RunArtifactPaths(destinationRoot: "/d", receiptPath: "/d/.organize_logs/audit_receipt_x.json")
        let roundTripped = try JSONDecoder().decode(
            RunArtifactPaths.self,
            from: JSONEncoder().encode(withReceipt)
        )
        XCTAssertEqual(roundTripped, withReceipt)
    }

    func testRunMetricsDecodesWithoutNewFilesByMonth() throws {
        let older = #"{"discoveredCount":4,"plannedCount":3}"#

        let decoded = try JSONDecoder().decode(RunMetrics.self, from: Data(older.utf8))

        XCTAssertEqual(decoded.discoveredCount, 4)
        XCTAssertEqual(decoded.newFilesByMonth, [:])

        var metrics = RunMetrics()
        metrics.newFilesByMonth = ["2026-10": 12]
        let roundTripped = try JSONDecoder().decode(RunMetrics.self, from: JSONEncoder().encode(metrics))
        XCTAssertEqual(roundTripped.newFilesByMonth, ["2026-10": 12])
    }
}
