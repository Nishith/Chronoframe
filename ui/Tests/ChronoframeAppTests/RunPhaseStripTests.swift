import XCTest
#if canImport(ChronoframeCore)
import ChronoframeCore
#endif
@testable import ChronoframeApp

/// The stage strip shows the stages of the run it belongs to, and ends full
/// only when the run succeeded (chronoframe-planning#126).
@MainActor
final class RunPhaseStripTests: XCTestCase {
    private let previewStages: [RunPhase] = [.discovery, .sourceHashing, .destinationIndexing, .classification]
    private var copyStages: [RunPhase] { previewStages + [.copy] }

    private func model(
        _ status: RunStatus,
        _ mode: RunMode,
        phase: RunPhase?,
        metrics: RunMetrics = RunMetrics()
    ) -> RunWorkspaceModel {
        RunWorkspaceModel(
            context: RunWorkspaceContext(
                status: status, currentMode: mode, currentTaskTitle: "", currentPhase: phase,
                progress: 1, metrics: metrics, summary: nil,
                lastErrorMessage: nil, warningCount: 0, errorCount: 0, issueCount: 0, logEntries: [],
                historyDestinationRoot: "", currentSourceRoot: "", canStartRun: true
            )
        )
    }

    private func assertAllComplete(
        _ model: RunWorkspaceModel,
        stages: [RunPhase],
        spoken: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertEqual(model.phaseEntries.map(\.phase), stages, file: file, line: line)
        XCTAssertEqual(model.phaseEntries.map(\.state), stages.map { _ in .complete }, file: file, line: line)
        XCTAssertEqual(model.phaseStripAccessibilityValue, spoken, file: file, line: line)
    }

    func testFinishedPreviewShowsFourCompleteStages() {
        assertAllComplete(
            model(.dryRunFinished, .preview, phase: .classification),
            stages: previewStages, spoken: "4 of 4 phases complete"
        )
    }

    func testFinishedCopyShowsFiveCompleteStages() {
        assertAllComplete(
            model(.finished, .transfer, phase: .copy),
            stages: copyStages, spoken: "5 of 5 phases complete"
        )
        // Nothing needed copying: the copy stage is never entered, and the run
        // still ended well.
        assertAllComplete(
            model(.nothingToCopy, .transfer, phase: .classification),
            stages: copyStages, spoken: "5 of 5 phases complete"
        )
    }

    func testFinishedUndoAndLayoutChangeShowOneCompleteStage() {
        assertAllComplete(
            model(.reverted, .revert, phase: .revert, metrics: RunMetrics(revertedCount: 4)),
            stages: [.revert], spoken: "1 of 1 phase complete"
        )
        assertAllComplete(
            model(.revertEmpty, .revert, phase: .revert),
            stages: [.revert], spoken: "1 of 1 phase complete"
        )
        assertAllComplete(
            model(.reorganized, .reorganize, phase: .reorganize),
            stages: [.reorganize], spoken: "1 of 1 phase complete"
        )
    }

    func testRunningCopyShowsWhereItIs() {
        let running = model(.running, .transfer, phase: .destinationIndexing)
        XCTAssertEqual(running.phaseEntries.map(\.state), [.complete, .complete, .current, .pending, .pending])
        XCTAssertEqual(running.phaseStripAccessibilityValue, "2 of 5 phases complete")
    }

    func testFailedAndStoppedRunsShowWhereTheyStopped() {
        for status in [RunStatus.failed, .cancelled] {
            let stopped = model(status, .transfer, phase: .copy)
            XCTAssertEqual(stopped.phaseEntries.map(\.state), [.complete, .complete, .complete, .complete, .current])
            XCTAssertEqual(stopped.phaseStripAccessibilityValue, "4 of 5 phases complete")
        }
        let preview = model(.failed, .preview, phase: .sourceHashing)
        XCTAssertEqual(preview.phaseEntries.map(\.state), [.complete, .current, .pending, .pending])
        XCTAssertEqual(preview.phaseStripAccessibilityValue, "1 of 4 phases complete")
    }

    /// An undo that must be repeated, or that removed nothing, is not a success.
    func testAnUndoThatDidNotSucceedIsNotShownComplete() {
        for metrics in [RunMetrics(revertedCount: 2, unavailableCount: 1), RunMetrics(skippedCount: 3)] {
            let undo = model(.reverted, .revert, phase: .revert, metrics: metrics)
            XCTAssertEqual(undo.phaseEntries.map(\.state), [.current])
            XCTAssertEqual(undo.phaseStripAccessibilityValue, "0 of 1 phase complete")
        }
    }
}
