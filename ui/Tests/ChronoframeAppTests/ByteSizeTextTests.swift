import XCTest
@testable import ChronoframeApp
#if canImport(ChronoframeAppCore)
import ChronoframeAppCore
#endif
#if canImport(ChronoframeCore)
import ChronoframeCore
#endif

/// The words around a file size, at each place that used to format it itself. These strings
/// must not change when the formatting is shared (chronoframe-planning#165).
@MainActor
final class ByteSizeTextTests: XCTestCase {
    func testLibraryHealth() {
        let card = LibraryHealthCard(
            id: "test", title: "Test", value: "1", message: "unused",
            severity: .attention, messageDetails: .duplicateBytes(2_000_000)
        )
        XCTAssertEqual(LibraryHealthCopy.message(card), "2 MB could be freed after you review them.")
    }

    func testNASGroupAndTotals() {
        let group = NASExactGroup(digest: "d", size: 500, kind: .photo, memberRelativePaths: ["a/x.jpg", "b/x.jpg"])
        let row = NASAccessibilityText.groupRow(group: group, keeper: nil, isChoiceStale: false)
        XCTAssertTrue(row.contains("2 identical copies of x.jpg, 500 bytes each"), row)
        XCTAssertEqual(
            NASLibraryCopy.redundantBytesLabel(bytes: 2_000_000),
            "2 MB in identical extra copies (logical size, not space freed)"
        )
    }

    func testRunByteProgress() {
        let model = RunWorkspaceModel(context: RunWorkspaceContext(
            status: .running, currentMode: .transfer, currentTaskTitle: "", currentPhase: nil,
            progress: 0, metrics: RunMetrics(bytesCopied: 0, bytesTotal: 2_000_000), summary: nil,
            lastErrorMessage: nil, warningCount: 0, errorCount: 0, issueCount: 0, logEntries: [],
            historyDestinationRoot: "", currentSourceRoot: "", canStartRun: true
        ))
        XCTAssertEqual(model.byteProgressSummaryValue, "Zero KB of 2 MB")
    }

    func testTrashConfirmationAndKeeperReason() {
        let message = DeduplicateView.trashCommitMessage(byteCount: 20_000_000_000, availableCapacity: 500)
        XCTAssertTrue(message.contains("This selection uses 20 GB."), message)
        XCTAssertTrue(message.contains("This volume has only 500 bytes available"), message)
        XCTAssertEqual(
            MatchReasonFormatter.keeperSummary(KeeperReason(factors: [.largerFile(delta: 500)])),
            "Kept: larger file (+500 bytes)"
        )
    }

    /// Deduplicate's rows and footer start at kilobytes, on purpose (chronoframe-planning#108).
    func testDeduplicateSizesStartAtKilobytes() {
        XCTAssertEqual(DeduplicateByteCount.string(8_000), "8 KB")
        XCTAssertFalse(DeduplicateByteCount.string(500).contains("bytes"))
    }
}
