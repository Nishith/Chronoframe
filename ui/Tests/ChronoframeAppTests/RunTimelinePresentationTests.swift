#if canImport(ChronoframeAppCore)
import ChronoframeAppCore
#endif
import XCTest
@testable import ChronoframeApp

/// The Run timeline is a distribution of *planned* transfers by month. The
/// engine reports `copiedCount` for the run as a whole and never per month,
/// so no bar may claim a month is finished, and the surrounding labels must
/// not describe the chart as the whole source library.
@MainActor
final class RunTimelinePresentationTests: XCTestCase {
    private func makeView(
        status: RunStatus,
        phase: RunPhase? = nil,
        planned: Int,
        copied: Int,
        buckets: [DateHistogramBucket],
        failed: Int = 0,
        alreadyInDestination: Int = 0,
        usedFreeTestBatch: Bool = false,
        warnings: Int = 0
    ) -> RunTimelineView {
        RunTimelineView(
            model: RunWorkspaceModel(
                context: RunWorkspaceContext(
                    status: status,
                    currentMode: status == .dryRunFinished ? .preview : .transfer,
                    currentTaskTitle: "Timeline",
                    currentPhase: phase,
                    progress: 0.5,
                    metrics: RunMetrics(
                        plannedCount: planned,
                        alreadyInDestinationCount: alreadyInDestination,
                        copiedCount: copied,
                        failedCount: failed,
                        dateHistogram: buckets
                    ),
                    summary: nil,
                    lastErrorMessage: nil,
                    warningCount: warnings,
                    errorCount: 0,
                    issueCount: 0,
                    logEntries: [],
                    historyDestinationRoot: "/Volumes/Archive",
                    currentSourceRoot: "/Volumes/Ingest",
                    canStartRun: false,
                    usedFreeTestBatch: usedFreeTestBatch
                )
            )
        )
    }

    private var sampleBuckets: [DateHistogramBucket] {
        [
            DateHistogramBucket(key: "2021-04", plannedCount: 40),
            DateHistogramBucket(key: "2021-05", plannedCount: 30),
            DateHistogramBucket(key: "2022-01", plannedCount: 30),
        ]
    }

    func testSubtitleDoesNotSayEveryFrameIsHomeWhenFilesFailed() {
        let clean = makeView(status: .finished, planned: 100, copied: 100, buckets: sampleBuckets)
        XCTAssertEqual(clean.subtitle, "Every frame is home.")

        let failed = makeView(status: .finished, planned: 100, copied: 98, buckets: sampleBuckets, failed: 2)
        XCTAssertEqual(failed.subtitle, "Finished, but some files were not copied. See Problems for details.")
    }

    func testNothingToCopySubtitleOnlyClaimsAFullLibraryWhenFilesWereFoundThere() {
        let upToDate = makeView(status: .nothingToCopy, planned: 0, copied: 0, buckets: [], alreadyInDestination: 12)
        XCTAssertEqual(upToDate.subtitle, "Your organized library already has everything it needs.")

        let emptySource = makeView(status: .nothingToCopy, planned: 0, copied: 0, buckets: [])
        XCTAssertEqual(emptySource.subtitle, "No files to copy were found in these folders.")

        // A free test batch that reduced to nothing: warning only, library count non-zero.
        let batch = makeView(
            status: .nothingToCopy, planned: 0, copied: 0, buckets: [],
            alreadyInDestination: 12, usedFreeTestBatch: true, warnings: 1
        )
        XCTAssertEqual(batch.subtitle, "Nothing was copied. See Problems for why.")
    }

    func testPartwayThroughACopyNoBarClaimsItsMonthIsDone() {
        let view = makeView(status: .running, phase: .copy, planned: 100, copied: 55, buckets: sampleBuckets)

        // 55 copied would previously have drained left-to-right and filled the
        // first two months completely. Aggregate copies prove nothing about
        // which months those files belonged to.
        XCTAssertEqual(view.barFills, [0, 0, 0])
    }

    func testFinishedRunDoesNotForceEveryBarToComplete() {
        let finished = makeView(status: .finished, planned: 100, copied: 100, buckets: sampleBuckets)
        XCTAssertEqual(finished.barFills, [0, 0, 0])

        let nothingToCopy = makeView(status: .nothingToCopy, planned: 0, copied: 0, buckets: sampleBuckets)
        XCTAssertEqual(nothingToCopy.barFills, [0, 0, 0])
    }

    func testAggregateProgressIsReportedSeparatelyFromTheChart() {
        let running = makeView(status: .running, phase: .copy, planned: 100, copied: 55, buckets: sampleBuckets)
        XCTAssertEqual(running.progressCaption, "55 of 100 planned files copied so far")

        let finished = makeView(status: .finished, planned: 100, copied: 98, buckets: sampleBuckets)
        XCTAssertEqual(finished.progressCaption, "98 of 100 planned files copied")

        let stopped = makeView(status: .failed, planned: 100, copied: 12, buckets: sampleBuckets)
        XCTAssertEqual(stopped.progressCaption, "12 of 100 planned files copied before the run stopped")

        // A preview has planned nothing yet to copy: no aggregate claim.
        let preview = makeView(status: .dryRunFinished, planned: 100, copied: 0, buckets: sampleBuckets)
        XCTAssertNil(preview.progressCaption)
    }

    func testLabelsScopeTheDistributionToPlannedTransfers() {
        let preview = makeView(status: .dryRunFinished, planned: 100, copied: 0, buckets: sampleBuckets)

        XCTAssertEqual(preview.rangeCaption, "2021–2022 · 100 planned files")
        XCTAssertFalse(preview.subtitle.contains("your source"))
        XCTAssertEqual(preview.subtitle, "Each bar is one month of files this plan will copy.")

        let running = makeView(status: .running, phase: .copy, planned: 100, copied: 55, buckets: sampleBuckets)
        XCTAssertEqual(running.subtitle, "Each bar is one month of files this plan is copying.")

        let single = makeView(
            status: .dryRunFinished,
            planned: 40,
            copied: 0,
            buckets: [DateHistogramBucket(key: "2021-04", plannedCount: 40)]
        )
        XCTAssertEqual(single.rangeCaption, "2021 · 40 planned files")
    }

    func testAccessibilityValueSeparatesPlannedDistributionFromAggregateProgress() {
        let running = makeView(status: .running, phase: .copy, planned: 100, copied: 55, buckets: sampleBuckets)
        XCTAssertEqual(
            running.accessibilityValue(selectedKey: nil),
            "100 planned files across 3 months. 55 copied so far for the run as a whole. Unselected."
        )
        XCTAssertEqual(
            running.accessibilityValue(selectedKey: "2021-05"),
            "Selected month: May 2021. 100 planned files across 3 months. 55 copied so far for the run as a whole."
        )
    }

    func testAccessibilityValueIsPreviewAppropriateAndStatusAware() {
        // A preview has copied nothing: no "0 copied so far", and the month is
        // spoken, not read as "2021-05".
        let preview = makeView(status: .dryRunFinished, planned: 100, copied: 0, buckets: sampleBuckets)
        XCTAssertEqual(preview.accessibilityValue(selectedKey: nil), "100 planned files across 3 months. Unselected.")
        XCTAssertEqual(
            preview.accessibilityValue(selectedKey: "2021-05"),
            "Selected month: May 2021. 100 planned files across 3 months."
        )
        XCTAssertFalse(preview.accessibilityValue(selectedKey: "2021-05").contains("2021-05"))

        let finished = makeView(status: .finished, planned: 100, copied: 98, buckets: sampleBuckets)
        XCTAssertEqual(
            finished.accessibilityValue(selectedKey: nil),
            "100 planned files across 3 months. 98 copied for the run as a whole. Unselected."
        )

        let stopped = makeView(status: .failed, planned: 100, copied: 12, buckets: sampleBuckets)
        XCTAssertEqual(
            stopped.accessibilityValue(selectedKey: nil),
            "100 planned files across 3 months. 12 copied before the run stopped. Unselected."
        )
    }

    func testGermanAccessibilityTemplatesAreTranslated() throws {
        let german = try germanAppBundle()
        for key in [
            "Selected month: %@.",
            "Unselected.",
            "%lld copied so far for the run as a whole.",
            "%lld copied for the run as a whole.",
            "%lld copied before the run stopped.",
        ] {
            let value = german.localizedString(forKey: key, value: "MISSING", table: nil)
            XCTAssertNotEqual(value, "MISSING", key)
            XCTAssertNotEqual(value, key, key)
        }
    }

    // MARK: - Singular counts

    /// "1 planned files" and "across 1 months" read as errors in English and
    /// worse in German, so a count of 1 chooses a complete singular phrase.
    func testACountOfOneUsesSingularPhrases() {
        let one = [DateHistogramBucket(key: "2021-04", plannedCount: 1)]
        let view = makeView(status: .running, phase: .copy, planned: 1, copied: 0, buckets: one)

        XCTAssertEqual(view.progressCaption, "0 of 1 planned file copied so far")
        XCTAssertEqual(view.rangeCaption, "2021 · 1 planned file")
        XCTAssertEqual(
            view.accessibilityValue(selectedKey: nil),
            "1 planned file across 1 month. 0 copied so far for the run as a whole. Unselected."
        )
        XCTAssertEqual(
            view.accessibilityValue(selectedKey: "2021-04"),
            "Selected month: April 2021. 1 planned file across 1 month. 0 copied so far for the run as a whole."
        )
    }

    func testOtherCountsKeepThePluralPhrases() {
        XCTAssertEqual(TimelinePlurals.plannedFiles(0), "0 planned files")
        XCTAssertEqual(TimelinePlurals.plannedFiles(2), "2 planned files")
        XCTAssertEqual(TimelinePlurals.acrossMonths(3), "across 3 months")
    }

    func testPhasesCompleteUsesTheSingularForOnePhase() throws {
        XCTAssertEqual(TimelinePlurals.phasesComplete(0, of: 1), "0 of 1 phase complete")
        XCTAssertEqual(TimelinePlurals.phasesComplete(1, of: 1), "1 of 1 phase complete")
        XCTAssertEqual(TimelinePlurals.phasesComplete(2, of: 5), "2 of 5 phases complete")
        XCTAssertEqual(TimelinePlurals.phasesComplete(0, of: 0), "0 of 0 phases complete")
        let german = try germanAppBundle()
        XCTAssertEqual(TimelinePlurals.phasesComplete(1, of: 1, bundle: german), "1 von 1 Phase abgeschlossen")
        XCTAssertEqual(TimelinePlurals.phasesComplete(2, of: 5, bundle: german), "2 von 5 Phasen abgeschlossen")
    }

    func testGermanSingularPhrasesAgreeWithTheirCase() throws {
        let german = try germanAppBundle()
        XCTAssertEqual(TimelinePlurals.plannedFiles(1, bundle: german), "1 geplante Datei")
        XCTAssertEqual(TimelinePlurals.plannedFiles(12, bundle: german), "12 geplante Dateien")
        XCTAssertEqual(TimelinePlurals.ofPlannedFiles(1, bundle: german), "von 1 geplanten Datei")
        XCTAssertEqual(TimelinePlurals.ofPlannedFiles(12, bundle: german), "von 12 geplanten Dateien")
        XCTAssertEqual(TimelinePlurals.acrossMonths(1, bundle: german), "in 1 Monat")
        XCTAssertEqual(TimelinePlurals.acrossMonths(3, bundle: german), "in 3 Monaten")
    }

    // MARK: - Photos on arrival (C-25)

    func testDefaultSelectionIsNewestDatedBucket() {
        let buckets = [
            DateHistogramBucket(key: "2021-04", plannedCount: 40),
            DateHistogramBucket(key: "2022-01", plannedCount: 30),
            DateHistogramBucket(key: "2021-05", plannedCount: 30),
            DateHistogramBucket(key: "Unknown", plannedCount: 9),
        ]
        XCTAssertEqual(
            RunTimelineView.defaultSelectionKey(buckets: buckets, status: .dryRunFinished, selectedKey: nil),
            "2022-01"
        )
        // Only a ready preview selects anything, and never over a choice already made.
        XCTAssertNil(RunTimelineView.defaultSelectionKey(buckets: buckets, status: .running, selectedKey: nil))
        XCTAssertNil(RunTimelineView.defaultSelectionKey(buckets: buckets, status: .finished, selectedKey: nil))
        XCTAssertNil(RunTimelineView.defaultSelectionKey(buckets: buckets, status: .dryRunFinished, selectedKey: "2021-04"))
    }

    func testNoDefaultSelectionWithoutDatedBuckets() {
        XCTAssertNil(RunTimelineView.defaultSelectionKey(buckets: [], status: .dryRunFinished, selectedKey: nil))
        XCTAssertNil(RunTimelineView.defaultSelectionKey(
            buckets: [DateHistogramBucket(key: "Unknown", plannedCount: 9)],
            status: .dryRunFinished,
            selectedKey: nil
        ))
    }

    func testSelectedBucketTitle() {
        XCTAssertEqual(RunTimelineView.selectedBucketTitle(key: "2026-10", count: 212), "October 2026: 212 photos and videos")
        XCTAssertEqual(RunTimelineView.selectedBucketTitle(key: "2026-10", count: 1), "October 2026: 1 photo or video")
        XCTAssertEqual(
            RunTimelineView.selectedBucketTitle(key: "2026-10", count: 1_204),
            "October 2026: \((1_204).formatted()) photos and videos"
        )
        XCTAssertEqual(RunTimelineView.selectedBucketTitle(key: "Unknown", count: 9), "Unknown Date: 9 photos and videos")
    }

    // MARK: - Empty chart (chronoframe-planning#90)

    func testEmptyTimelineSaysNothingNewWhenFilesWereFound() {
        func message(_ status: RunStatus, alreadyThere: Int) -> String {
            makeView(status: status, planned: 0, copied: 0, buckets: [], alreadyInDestination: alreadyThere).emptyStateMessage
        }
        XCTAssertEqual(message(.dryRunFinished, alreadyThere: 10_000), "Nothing new to copy.")
        XCTAssertEqual(message(.nothingToCopy, alreadyThere: 10_000), "Nothing new to copy.")
        XCTAssertEqual(message(.dryRunFinished, alreadyThere: 0), "No dated files found in these folders.")
        // A stopped or failed run never finished planning.
        XCTAssertEqual(message(.cancelled, alreadyThere: 10), "No dated files found in these folders.")
    }
}
