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
        task: String = "Undo complete",
        mode: RunMode = .revert,
        undoesLayoutChange: Bool = false
    ) -> RunWorkspaceModel {
        RunWorkspaceModel(
            context: RunWorkspaceContext(
                status: status, currentMode: mode, currentTaskTitle: task, currentPhase: nil,
                progress: 0, metrics: metrics,
                summary: RunSummary(
                    status: status, title: "", metrics: metrics,
                    artifacts: RunArtifactPaths(destinationRoot: "/Dest"),
                    failureMessage: error, stopReason: stopReason
                ),
                lastErrorMessage: error, warningCount: 0, errorCount: 0, issueCount: 0, logEntries: [],
                historyDestinationRoot: "", currentSourceRoot: "", canStartRun: true,
                undoesLayoutChange: undoesLayoutChange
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

    /// While it runs, an undo must not look like a new copy (chronoframe-planning#96).
    func testARunningUndoNeverReadsAsACopy() {
        let undo = model(status: .running, task: "Undoing…")
        XCTAssertEqual(undo.heroState.title, "Undoing the copy")
        XCTAssertEqual(undo.heroState.badgeTitle, "Undoing")
        XCTAssertEqual(undo.heroState.message, "You can keep using your Mac. Your originals are not changed.")
        XCTAssertFalse(undo.showsTimeline)
        XCTAssertFalse(undo.showsSourceLine)

        let layout = model(status: .running, task: "Undoing the layout change…", mode: .reorganize)
        XCTAssertEqual(layout.heroState.title, "Undoing the layout change…")
        XCTAssertEqual(layout.heroState.badgeTitle, "Moving files")
        XCTAssertFalse(layout.showsTimeline)
        XCTAssertFalse(layout.showsSourceLine)

        let blankLayout = model(status: .running, task: "   ", mode: .reorganize)
        XCTAssertEqual(blankLayout.heroState.title, "Moving files")

        // A copy is unchanged.
        let copy = model(status: .running, task: "Copying", mode: .transfer)
        XCTAssertEqual(copy.heroState.title, "Copying your photos")
        XCTAssertEqual(copy.heroState.badgeTitle, "Copying")
        XCTAssertTrue(copy.showsTimeline)
        XCTAssertTrue(copy.showsSourceLine)
    }

    func testUndoThatRemovedSomethingKeepsTodaysWording() {
        let result = model(metrics: RunMetrics(revertedCount: 1, skippedCount: 2, missingCount: 1))
        XCTAssertEqual(result.heroState.title, "Undo complete")
        XCTAssertEqual(spoken(result), "Undo complete.")
        // Unreachable copies still win over kept ones.
        XCTAssertEqual(model(metrics: RunMetrics(skippedCount: 2, unavailableCount: 1)).heroState.title, "Undo not finished")
    }

    // MARK: - Removed and kept counts (chronoframe-planning#121)

    private let keptOne = "Kept 1 copy that changed since the copy or couldn't be removed."

    func testFinishedUndoSaysHowManyCopiesWereRemovedAndKept() {
        let result = model(metrics: RunMetrics(revertedCount: 400, skippedCount: 3))
        let expected = "Removed 400 copies. Kept 3 copies that changed since the copy or couldn't be removed."
        XCTAssertEqual(result.heroState.message, expected)
        XCTAssertEqual(result.outcomeSummaryMessage, expected)

        let one = model(metrics: RunMetrics(revertedCount: 1, skippedCount: 1))
        XCTAssertEqual(one.outcomeSummaryMessage, "Removed 1 copy. \(keptOne)")
    }

    func testNothingIsSaidAboutKeptCopiesWhenNoneWereKept() {
        let result = model(metrics: RunMetrics(revertedCount: 400))
        XCTAssertEqual(result.heroState.message, "Removed 400 copies.")
        XCTAssertEqual(result.outcomeSummaryMessage, "Removed 400 copies.")
    }

    func testAnUnfinishedUndoSaysWhatItDidRemove() {
        let unchecked = "2 copies could not be checked because the drive or folder can't be reached. Nothing there was removed. Reconnect it and choose Undo again."

        let some = model(metrics: RunMetrics(revertedCount: 4, unavailableCount: 2))
        XCTAssertEqual(some.heroState.message, "Removed 4 copies. " + unchecked)
        XCTAssertEqual(some.outcomeSummaryMessage, "Removed 4 copies. " + unchecked)

        let none = model(metrics: RunMetrics(unavailableCount: 2))
        XCTAssertEqual(none.heroState.message, unchecked)
        XCTAssertEqual(none.outcomeSummaryMessage, unchecked)
    }

    func testAnUndoHidesTheCopyTiles() {
        XCTAssertFalse(model(metrics: RunMetrics(revertedCount: 4)).showsCopyTiles)
        XCTAssertFalse(model(status: .running).showsCopyTiles)
        XCTAssertFalse(model(status: .failed).showsCopyTiles)
        XCTAssertFalse(model(status: .reorganized, mode: .reorganize).showsCopyTiles, "nor does a layout change")
        XCTAssertTrue(model(status: .finished, mode: .transfer).showsCopyTiles)
        XCTAssertTrue(model(status: .dryRunFinished, mode: .preview).showsCopyTiles)
    }

    // MARK: - Layout changes (chronoframe-planning#170)

    private func layout(moved: Int, skipped: Int = 0, failed: Int = 0, undo: Bool) -> RunWorkspaceModel {
        model(
            status: .reorganized,
            metrics: RunMetrics(failedCount: failed, skippedCount: skipped, movedCount: moved),
            task: undo ? "Reorganize undone" : "Reorganize complete", mode: .reorganize, undoesLayoutChange: undo
        )
    }

    func testAnUndoneLayoutChangeSaysSo() {
        let result = layout(moved: 3, undo: true)
        XCTAssertEqual(result.heroState.title, "Layout change undone")
        XCTAssertEqual(result.heroState.message, "3 files were moved back to where they were before the layout change.")
        XCTAssertEqual(result.outcomeSummaryMessage, result.heroState.message)
        XCTAssertEqual(result.heroState.tone, .success)
        XCTAssertEqual(spoken(result), "Layout change undone.")
        XCTAssertEqual(layout(moved: 1, undo: true).heroState.message, "1 file was moved back to where it was before the layout change.")
    }

    func testALayoutUndoThatLeftFilesBehindSaysHowMany() {
        let result = layout(moved: 3, skipped: 1, failed: 1, undo: true)
        XCTAssertEqual(result.heroState.title, "Undo not finished")
        XCTAssertTrue(result.heroState.message.hasSuffix("2 files could not be moved back and were left where they are."), result.heroState.message)
        XCTAssertNotEqual(result.heroState.tone, .success)
        XCTAssertEqual(result.nowSummaryValue, "Undo not finished")
        XCTAssertEqual(result.throughputSummaryValue, "Needs attention")
        XCTAssertEqual(spoken(result), "Undo not finished. Some files were left where they are.")
    }

    func testALayoutRunThatMovedNothingNeverReadsAsDone() {
        for undo in [true, false] {
            let result = layout(moved: 0, skipped: 3, undo: undo)
            XCTAssertEqual(result.heroState.title, "Nothing was moved")
            XCTAssertNotEqual(result.heroState.tone, .success)
            XCTAssertEqual(result.nowSummaryValue, "Nothing was moved")
            XCTAssertEqual(result.throughputSummaryValue, "Needs attention")
            XCTAssertFalse(result.phaseEntries.contains { $0.state == .complete })
            XCTAssertEqual(spoken(result), "Nothing was moved.")
        }
        XCTAssertTrue(layout(moved: 0, skipped: 3, undo: true).outcomeSummaryMessage.hasPrefix("No files were moved back."))
        XCTAssertTrue(layout(moved: 0, skipped: 3, undo: false).outcomeSummaryMessage.hasPrefix("No files were moved into the new layout."))
    }

    func testANewLayoutKeepsItsWording() {
        let result = layout(moved: 3, undo: false)
        XCTAssertEqual(result.heroState.title, "Layout updated")
        XCTAssertEqual(spoken(result), "Layout updated.")
        XCTAssertEqual(result.throughputSummaryValue, "Done")
    }

    func testRemovedAndKeptPhrasesAreGermanInGerman() throws {
        let german = try germanAppBundle()
        XCTAssertTrue(PluralPhrases.filesMovedBack(1, bundle: german).hasPrefix("1 Datei wurde"))
        XCTAssertTrue(PluralPhrases.filesMovedBack(3, bundle: german).hasPrefix("3 Dateien wurden"))
        XCTAssertTrue(PluralPhrases.filesNotMovedBack(1, bundle: german).hasPrefix("1 Datei konnte"))
        XCTAssertTrue(PluralPhrases.filesNotMovedBack(3, bundle: german).hasPrefix("3 Dateien konnten"))
        XCTAssertEqual(PluralPhrases.copiesRemoved(1, bundle: german), "1 Kopie wurde entfernt.")
        XCTAssertEqual(PluralPhrases.copiesRemoved(4, bundle: german), "4 Kopien wurden entfernt.")
        XCTAssertEqual(
            PluralPhrases.copiesKeptByUndo(1, bundle: german),
            "1 Kopie wurde behalten, weil sie seit dem Kopieren geändert wurde oder nicht entfernt werden konnte."
        )
        XCTAssertEqual(
            PluralPhrases.copiesKeptByUndo(3, bundle: german),
            "3 Kopien wurden behalten, weil sie seit dem Kopieren geändert wurden oder nicht entfernt werden konnten."
        )
    }

}
