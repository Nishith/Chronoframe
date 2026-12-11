#if canImport(ChronoframeAppCore)
import ChronoframeAppCore
#endif
import XCTest
@testable import ChronoframeApp

/// A run's hero, summary cards and VoiceOver announcement must describe what
/// the engine actually reported: the final summary (not the last progress
/// sample), problems when there were any, and a real "stopping" state.
final class RunOutcomeAccuracyTests: XCTestCase {
    private func model(
        status: RunStatus,
        progressMetrics: RunMetrics = RunMetrics(),
        summaryMetrics: RunMetrics? = nil,
        summaryFailureMessage: String? = nil,
        issueCount: Int = 0,
        warnings: Int = 0,
        errors: Int = 0,
        isCancelling: Bool = false,
        mode: RunMode = .transfer,
        usedFreeTestBatch: Bool = false
    ) -> RunWorkspaceModel {
        RunWorkspaceModel(
            context: RunWorkspaceContext(
                status: status,
                currentMode: mode,
                currentTaskTitle: "",
                currentPhase: nil,
                progress: 0,
                metrics: progressMetrics,
                summary: summaryMetrics.map {
                    RunSummary(
                        status: status,
                        title: "",
                        metrics: $0,
                        artifacts: RunArtifactPaths(),
                        failureMessage: summaryFailureMessage
                    )
                },
                lastErrorMessage: nil,
                warningCount: warnings,
                errorCount: errors,
                issueCount: issueCount,
                logEntries: [],
                historyDestinationRoot: "",
                currentSourceRoot: "",
                canStartRun: true,
                isCancelling: isCancelling,
                usedFreeTestBatch: usedFreeTestBatch
            )
        )
    }

    // MARK: Final totals

    func testOutcomeMetricsPreferTheFinalSummaryOverTheLastProgressSample() {
        let m = model(
            status: .finished,
            progressMetrics: RunMetrics(copiedCount: 9),
            summaryMetrics: RunMetrics(copiedCount: 7, failedCount: 2)
        )
        XCTAssertEqual(m.outcomeMetrics.copiedCount, 7)
        XCTAssertEqual(m.outcomeMetrics.failedCount, 2)
    }

    func testOutcomeMetricsFallBackToProgressWhenThereIsNoSummary() {
        let m = model(status: .running, progressMetrics: RunMetrics(copiedCount: 4))
        XCTAssertEqual(m.outcomeMetrics.copiedCount, 4)
    }

    func testOutcomeIssuesCoverFailedErroredUnreadableAndLoggedProblems() {
        XCTAssertFalse(model(status: .finished, summaryMetrics: RunMetrics(copiedCount: 3)).hasOutcomeIssues)
        XCTAssertTrue(model(status: .finished, summaryMetrics: RunMetrics(copiedCount: 3, failedCount: 1)).hasOutcomeIssues)
        XCTAssertTrue(model(status: .finished, summaryMetrics: RunMetrics(copiedCount: 3, errorCount: 1)).hasOutcomeIssues)
        XCTAssertTrue(model(status: .finished, summaryMetrics: RunMetrics(hashErrorCount: 1, copiedCount: 3)).hasOutcomeIssues)
        XCTAssertTrue(model(status: .finished, summaryMetrics: RunMetrics(copiedCount: 3), issueCount: 1).hasOutcomeIssues)
    }

    // MARK: Finished

    func testCleanFinishStaysACelebration() {
        let hero = model(status: .finished, summaryMetrics: RunMetrics(copiedCount: 3)).heroState
        XCTAssertEqual(hero.title, "Copy complete")
        XCTAssertEqual(hero.tone, .success)
    }

    func testFinishWithFailedFilesIsNotPresentedAsSuccess() {
        let hero = model(
            status: .finished,
            summaryMetrics: RunMetrics(copiedCount: 5, failedCount: 2),
            issueCount: 2
        ).heroState
        XCTAssertNotEqual(hero.title, "Copy complete")
        XCTAssertEqual(hero.tone, .warning)
        XCTAssertTrue(hero.message.contains("5"), hero.message)
        XCTAssertTrue(hero.message.contains("2"), hero.message)
        XCTAssertTrue(hero.message.contains("Your originals were not changed."), hero.message)
    }

    // MARK: Nothing to copy

    func testNothingToCopyClaimsAnUpToDateLibraryOnlyWhenFilesWereFoundThere() {
        let upToDate = model(
            status: .nothingToCopy,
            summaryMetrics: RunMetrics(alreadyInDestinationCount: 12)
        ).heroState
        XCTAssertEqual(upToDate.title, "Already up to date")

        let nothingFound = model(
            status: .nothingToCopy,
            summaryMetrics: RunMetrics(alreadyInDestinationCount: 0)
        ).heroState
        XCTAssertEqual(nothingFound.title, "Nothing was copied")
        XCTAssertFalse(nothingFound.message.contains("already in your organized library"))
        XCTAssertNil(
            try! NSRegularExpression(pattern: "\\b(transfer|run)\\b", options: [.caseInsensitive])
                .firstMatch(in: nothingFound.message, range: NSRange(nothingFound.message.startIndex..., in: nothingFound.message))
        )
    }

    func testNothingToCopyWithProblemsDoesNotClaimAnUpToDateLibrary() {
        // A free test batch whose files moved reports a warning and still
        // finishes as `.nothingToCopy`; the destination counts may be non-zero.
        let hero = model(
            status: .nothingToCopy,
            summaryMetrics: RunMetrics(alreadyInDestinationCount: 12),
            issueCount: 1
        ).heroState
        XCTAssertEqual(hero.title, "Nothing was copied")
        XCTAssertEqual(hero.tone, .warning)
        XCTAssertEqual(hero.primaryAction, .showIssues)
    }

    func testFreeTestBatchReducedToNothingIsNotUpToDateWithTheRealEngineShape() {
        // What SwiftOrganizerEngine emits when a confirmed batch matches no
        // planned transfer: one warning issue, no error, no failed or hash-error
        // counts, and a non-zero library count from the re-plan.
        let m = model(
            status: .nothingToCopy,
            summaryMetrics: RunMetrics(alreadyInDestinationCount: 12),
            warnings: 1,
            usedFreeTestBatch: true
        )
        XCTAssertFalse(m.hasOutcomeIssues, "the real flow does not raise outcome issues for a warning")
        XCTAssertTrue(m.nothingToCopyIsNotUpToDate)
        let hero = m.heroState
        XCTAssertEqual(hero.title, "Nothing was copied")
        XCTAssertEqual(hero.tone, .warning)
        XCTAssertEqual(hero.primaryAction, .showIssues)
        XCTAssertTrue(hero.message.contains("moved or changed"), hero.message)
        XCTAssertFalse(hero.message.contains("already in your organized library"))
    }

    func testSummaryTileAndOutcomeMessageDoNotCallAProblemRunDone() {
        let failed = model(status: .finished, summaryMetrics: RunMetrics(copiedCount: 98, failedCount: 2))
        XCTAssertEqual(failed.throughputSummaryValue, "Needs attention")

        let clean = model(status: .finished, summaryMetrics: RunMetrics(copiedCount: 100))
        XCTAssertEqual(clean.throughputSummaryValue, "Done")

        let batch = model(
            status: .nothingToCopy,
            summaryMetrics: RunMetrics(alreadyInDestinationCount: 12),
            warnings: 1,
            usedFreeTestBatch: true
        )
        XCTAssertEqual(batch.throughputSummaryValue, "Needs attention")
        XCTAssertEqual(batch.outcomeSummaryMessage, "Nothing was copied. See Problems for why.")

        let empty = model(status: .nothingToCopy, summaryMetrics: RunMetrics())
        XCTAssertEqual(empty.outcomeSummaryMessage, "No files to copy were found.")

        let upToDate = model(status: .nothingToCopy, summaryMetrics: RunMetrics(alreadyInDestinationCount: 12))
        XCTAssertEqual(upToDate.outcomeSummaryMessage, "Nothing needed copying.")
    }

    // MARK: Stopping

    // AGENTS-INVARIANT: 10
    func testRunningHeroSaysStoppingOnceCancellationIsRequested() {
        let hero = model(status: .running, isCancelling: true).heroState
        XCTAssertEqual(hero.title, "Stopping…")
        XCTAssertTrue(hero.message.contains("Your originals are not changed."), hero.message)
        XCTAssertEqual(hero.badgeTitle, "Stopping…")
    }

    func testStoppingMessageMatchesTheRunKind() {
        let preview = model(status: .running, isCancelling: true, mode: .preview).heroState.message
        XCTAssertFalse(preview.contains("receipt"), preview)
        XCTAssertFalse(preview.contains("already copied"), preview)
        XCTAssertTrue(preview.contains("Your originals are not changed"), preview)
        XCTAssertTrue(preview.contains("nothing has been copied"), preview)

        let transfer = model(status: .running, isCancelling: true, mode: .transfer).heroState.message
        XCTAssertTrue(transfer.contains("save its receipt"), transfer)
        XCTAssertTrue(transfer.contains("Files already copied stay in place"), transfer)

        for mode in [RunMode.revert, .reorganize] {
            let message = model(status: .running, isCancelling: true, mode: mode).heroState.message
            XCTAssertFalse(message.contains("already copied"), message)
            XCTAssertTrue(message.contains("Your originals are not changed"), message)
        }
    }

    func testRunningHeroIsUnchangedWhenNotCancelling() {
        XCTAssertEqual(model(status: .running).heroState.title, "Copying your photos")
    }

    // MARK: VoiceOver

    func testFinishAnnouncementDoesNotSpeakSuccessWhenThereWereProblems() {
        let old = RunAnnouncementPlanner.Snapshot(status: .running, phase: .copy, progress: 1)
        let clean = RunAnnouncementPlanner.Snapshot(status: .finished, phase: nil, progress: 1)
        let problems = RunAnnouncementPlanner.Snapshot(status: .finished, phase: nil, progress: 1, hasOutcomeIssues: true)

        XCTAssertEqual(RunAnnouncementPlanner.announcement(from: old, to: clean), "Copy complete.")
        XCTAssertEqual(
            RunAnnouncementPlanner.announcement(from: old, to: problems),
            "Copy finished with problems. Your original files were left untouched."
        )
    }

    func testNothingToCopyAnnouncementAgreesWithTheHero() {
        let old = RunAnnouncementPlanner.Snapshot(status: .running, phase: .copy, progress: 1)
        let upToDate = RunAnnouncementPlanner.Snapshot(status: .nothingToCopy, phase: nil, progress: 1)
        XCTAssertEqual(RunAnnouncementPlanner.announcement(from: old, to: upToDate), "Nothing new to copy.")

        // Built from the model, so the real flow's flags reach the planner: a
        // free test batch that reduced to nothing has only a warning.
        let batch = RunAnnouncementPlanner.Snapshot(model: model(
            status: .nothingToCopy,
            summaryMetrics: RunMetrics(alreadyInDestinationCount: 12),
            warnings: 1,
            usedFreeTestBatch: true
        ))
        XCTAssertEqual(RunAnnouncementPlanner.announcement(from: old, to: batch), "Nothing was copied. See Problems for why.")

        let withProblems = RunAnnouncementPlanner.Snapshot(model: model(
            status: .nothingToCopy,
            summaryMetrics: RunMetrics(alreadyInDestinationCount: 12, hashErrorCount: 1)
        ))
        XCTAssertEqual(RunAnnouncementPlanner.announcement(from: old, to: withProblems), "Nothing was copied. See Problems for why.")

        let empty = RunAnnouncementPlanner.Snapshot(model: model(status: .nothingToCopy, summaryMetrics: RunMetrics()))
        XCTAssertEqual(RunAnnouncementPlanner.announcement(from: old, to: empty), "No files to copy were found.")

        let genuinelyUpToDate = RunAnnouncementPlanner.Snapshot(model: model(
            status: .nothingToCopy,
            summaryMetrics: RunMetrics(alreadyInDestinationCount: 12)
        ))
        XCTAssertEqual(RunAnnouncementPlanner.announcement(from: old, to: genuinelyUpToDate), "Nothing new to copy.")
    }

    func testStoppingIsAnnouncedOnceWhenCancellationBegins() {
        let running = RunAnnouncementPlanner.Snapshot(status: .running, phase: .copy, progress: 0.4)
        let stopping = RunAnnouncementPlanner.Snapshot(status: .running, phase: .copy, progress: 0.4, isCancelling: true)

        let first = RunAnnouncementPlanner.detailedAnnouncement(from: running, to: stopping)
        XCTAssertEqual(first?.message, "Stopping…")
        XCTAssertEqual(first?.priority, .medium)
        XCTAssertNil(RunAnnouncementPlanner.detailedAnnouncement(from: stopping, to: stopping))
    }

    // MARK: Problem count

    /// "Problems" is one number everywhere: warnings plus the larger of the
    /// logged errors and the file-level issues, because an error line and the
    /// file that failed behind it are the same problem.
    func testProblemCountDoesNotCountAnErrorAndItsFileTwice() {
        let m = model(status: .dryRunFinished, issueCount: 1, warnings: 1, errors: 1, mode: .preview)
        XCTAssertEqual(m.problemCount, 2)
        XCTAssertEqual(m.issueSummaryValue, "1 warning, 1 error")
        XCTAssertEqual(m.tabTitle(.issues), "Problems (2)")
    }

    func testProblemCountKeepsFileIssuesThatHaveNoErrorLine() {
        let m = model(status: .finished, issueCount: 3, warnings: 0, errors: 1)
        XCTAssertEqual(m.problemCount, 3)
        XCTAssertEqual(m.issueSummaryValue, "1 error, 2 other problems")
        XCTAssertEqual(m.tabTitle(.issues), "Problems (3)")
    }

    func testProblemCountFromWarningsAloneAndFromNothing() {
        let warned = model(status: .dryRunFinished, warnings: 2, mode: .preview)
        XCTAssertEqual(warned.problemCount, 2)
        XCTAssertEqual(warned.issueSummaryValue, "2 warnings")

        let quiet = model(status: .dryRunFinished, mode: .preview)
        XCTAssertEqual(quiet.problemCount, 0)
        XCTAssertEqual(quiet.issueSummaryValue, "No problems reported")
        XCTAssertEqual(quiet.tabTitle(.issues), "Problems")
    }
}
