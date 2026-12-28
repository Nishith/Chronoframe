import XCTest
#if canImport(ChronoframeCore)
import ChronoframeCore
#endif
@testable import ChronoframeApp

/// What an undo that removed nothing says (chronoframe-planning#93, #94).
@MainActor
final class UndoResultScreenTests: XCTestCase {
    private let unreachable = "The drive or folder can't be reached, so nothing was removed. Reconnect the drive or put the folder back, then choose Undo again."
    private let nothingRemoved = "No copies were removed. They were changed after the copy, or the folder was renamed or moved. If you renamed or moved it, change it back and choose Undo again."

    private func model(
        status: RunStatus = .reverted,
        metrics: RunMetrics = RunMetrics(),
        stopReason: RunStopReason? = nil,
        error: String? = nil,
        task: String = "Revert complete"
    ) -> RunWorkspaceModel {
        RunWorkspaceModel(
            context: RunWorkspaceContext(
                status: status, currentMode: .revert, currentTaskTitle: task, currentPhase: nil,
                progress: 0, metrics: metrics,
                summary: RunSummary(
                    status: status, title: "", metrics: metrics,
                    artifacts: RunArtifactPaths(destinationRoot: "/Dest"),
                    failureMessage: error, stopReason: stopReason
                ),
                lastErrorMessage: error, warningCount: 0, errorCount: 0, issueCount: 0, logEntries: [],
                historyDestinationRoot: "", currentSourceRoot: "", canStartRun: true
            )
        )
    }

    private func spoken(_ model: RunWorkspaceModel) -> String? {
        RunAnnouncementPlanner.announcement(
            from: .init(status: .running, phase: .revert, progress: 0.5),
            to: .init(model: model)
        )
    }

    // AGENTS-INVARIANT: 30
    func testUnreachableDriveReadsUndoNotFinished() {
        let result = model(status: .failed, stopReason: .undoDestinationUnreachable, error: unreachable, task: "Failed")
        XCTAssertEqual(result.heroState.title, "Undo not finished")
        XCTAssertEqual(result.heroState.message, unreachable)
        XCTAssertEqual(result.nowSummaryValue, "Undo not finished")
        XCTAssertEqual(result.destinationSummaryValue, "/Dest")
        XCTAssertEqual(spoken(result), "Undo not finished. The drive or folder can't be reached, so nothing was changed.")
        XCTAssertEqual(
            RunIssuesPanel.suggestedFixes(for: [], stopReason: result.stopReason).first,
            "Reconnect the drive or put the folder back, then choose Undo again."
        )
    }

    // AGENTS-INVARIANT: 30
    func testUndoThatKeptEveryCopyNeverSaysComplete() {
        // A renamed folder: every copy in the receipt is outside it, so all are kept.
        let result = model(metrics: RunMetrics(revertedCount: 0, skippedCount: 10_100))
        XCTAssertEqual(result.heroState.title, "Nothing was removed")
        XCTAssertEqual(result.heroState.message, nothingRemoved)
        XCTAssertNotEqual(result.heroState.tone, .success)
        XCTAssertEqual(result.nowSummaryValue, "Nothing was removed")
        XCTAssertEqual(result.outcomeSummaryMessage, nothingRemoved)
        XCTAssertEqual(result.throughputSummaryValue, "Needs attention")
        XCTAssertEqual(spoken(result), "Nothing was removed. The copies were changed, or the folder was renamed or moved.")
    }

    func testUndoWhoseCopiesAreAlreadyGoneDoesNotClaimToHaveRemovedThem() {
        let result = model(metrics: RunMetrics(revertedCount: 0, missingCount: 3))
        XCTAssertEqual(result.heroState.title, "Nothing to undo")
        XCTAssertEqual(result.heroState.message, "The copies in that receipt are no longer there, so there was nothing to remove.")
        XCTAssertEqual(result.nowSummaryValue, "Nothing to undo")
        XCTAssertEqual(spoken(result), "Nothing to undo.")
    }

    func testUndoThatRemovedSomethingKeepsTodaysWording() {
        let result = model(metrics: RunMetrics(revertedCount: 1, skippedCount: 2, missingCount: 1))
        XCTAssertEqual(result.heroState.title, "Undo complete")
        XCTAssertEqual(spoken(result), "Undo complete.")
        // Unreachable copies still win over kept ones.
        XCTAssertEqual(model(metrics: RunMetrics(skippedCount: 2, unavailableCount: 1)).heroState.title, "Undo not finished")
    }
}
