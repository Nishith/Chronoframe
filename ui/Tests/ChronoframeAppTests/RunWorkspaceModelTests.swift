#if canImport(ChronoframeAppCore)
import ChronoframeAppCore
#endif
#if canImport(ChronoframeCore)
import ChronoframeCore
#endif
import XCTest
@testable import ChronoframeApp

final class RunWorkspaceModelTests: XCTestCase {
    func testPreviewReviewStateComputesTransferReadinessAndIssueSummary() {
        let model = RunWorkspaceModel(
            context: RunWorkspaceContext(
                status: .dryRunFinished,
                currentMode: .preview,
                currentTaskTitle: "Preview complete",
                currentPhase: .classification,
                progress: 1,
                metrics: RunMetrics(
                    discoveredCount: 84,
                    plannedCount: 42,
                    alreadyInDestinationCount: 29,
                    duplicateCount: 7,
                    hashErrorCount: 1,
                    copiedCount: 0,
                    failedCount: 0,
                    errorCount: 1
                ),
                summary: RunSummary(
                    status: .dryRunFinished,
                    title: "Preview complete",
                    metrics: RunMetrics(plannedCount: 42),
                    artifacts: RunArtifactPaths(destinationRoot: "/Volumes/Archive")
                ),
                lastErrorMessage: nil,
                warningCount: 1,
                errorCount: 1,
                issueCount: 1,
                logEntries: [
                    RunWorkspaceLogLine(id: 1, text: "WARNING: review metadata"),
                    RunWorkspaceLogLine(id: 2, text: "ERROR: hashing failed"),
                ],
                historyDestinationRoot: "/Volumes/Archive",
                currentSourceRoot: "/Volumes/Ingest",
                canStartRun: true
            )
        )

        XCTAssertEqual(model.heroState.badgeTitle, "Preview ready")
        XCTAssertTrue(model.showsPreviewReview)
        XCTAssertTrue(model.canStartTransferFromPreview)
        XCTAssertEqual(model.issueSummaryValue, "1 warning, 1 error")
        XCTAssertEqual(model.tabTitle(.issues), "Problems (2)")
        XCTAssertEqual(model.sourceSummaryValue, "/Volumes/Ingest")
    }

    func testFailedStateRoutesToIssuesAndFormatsArtifactsFallback() {
        let model = RunWorkspaceModel(
            context: RunWorkspaceContext(
                status: .failed,
                currentMode: .transfer,
                currentTaskTitle: "Failed",
                currentPhase: .copy,
                progress: 0.5,
                metrics: RunMetrics(failedCount: 3, errorCount: 2),
                summary: nil,
                lastErrorMessage: "Disk became unavailable",
                warningCount: 0,
                errorCount: 2,
                issueCount: 3,
                logEntries: [
                    RunWorkspaceLogLine(id: 1, text: "ERROR: disk unavailable"),
                ],
                historyDestinationRoot: "/Volumes/Fallback",
                currentSourceRoot: "",
                canStartRun: true
            )
        )

        XCTAssertEqual(model.heroState.primaryAction, .showIssues)
        XCTAssertEqual(model.heroState.message, "Disk became unavailable")
        XCTAssertEqual(model.destinationSummaryValue, "/Volumes/Fallback")
        XCTAssertEqual(model.sourceSummaryValue, "Your folders will appear here once you choose them.")
        XCTAssertEqual(model.issueEntries.count, 1)
        XCTAssertEqual(model.issueTone, .danger)
    }

    func testRunningTransferFormatsVisibleProgressDetails() {
        let model = RunWorkspaceModel(
            context: RunWorkspaceContext(
                status: .running,
                currentMode: .transfer,
                currentTaskTitle: "Copying files...",
                currentPhase: .copy,
                progress: 0.85,
                metrics: RunMetrics(
                    plannedCount: 8_271,
                    copiedCount: 7_064,
                    bytesCopied: 1_500_000,
                    bytesTotal: 3_000_000,
                    speedMBps: 12.3,
                    etaSeconds: 95
                ),
                summary: nil,
                lastErrorMessage: nil,
                warningCount: 0,
                errorCount: 0,
                issueCount: 0,
                logEntries: [],
                historyDestinationRoot: "/Volumes/Archive",
                currentSourceRoot: "/Volumes/Ingest",
                canStartRun: true
            )
        )

        XCTAssertTrue(model.showsCopyProgressDetails)
        XCTAssertEqual(model.fileProgressSummaryValue, "7,064 of 8,271 files · 85%")
        XCTAssertEqual(model.throughputSummaryValue, "12.3 MB/s · 1m 35s")
        XCTAssertNotEqual(model.byteProgressSummaryValue, "Measuring")
    }

    func testStalePreviewReviewDisablesTransfer() {
        let model = RunWorkspaceModel(
            context: RunWorkspaceContext(
                status: .dryRunFinished,
                currentMode: .preview,
                currentTaskTitle: "Preview complete",
                currentPhase: .classification,
                progress: 1,
                metrics: RunMetrics(plannedCount: 3),
                summary: nil,
                lastErrorMessage: nil,
                warningCount: 0,
                errorCount: 0,
                issueCount: 0,
                logEntries: [],
                historyDestinationRoot: "/Volumes/Archive",
                currentSourceRoot: "/Volumes/Ingest",
                canStartRun: true,
                previewReviewIsStale: true,
                previewReviewSummary: PreviewReviewSummary(totalCount: 3, readyCount: 3),
                previewReviewPath: "/Volumes/Archive/.organize_logs/preview_review.jsonl"
            )
        )

        XCTAssertFalse(model.canStartTransferFromPreview)
        XCTAssertTrue(model.previewHeadline.sentence.contains("Rebuild the preview"))
        XCTAssertEqual(model.tabTitle(.review), "Review")
    }

    // MARK: - Plain copy (C-09)

    private struct HeroRow {
        let label: String
        let status: RunStatus
        let mode: RunMode?
        let canStart: Bool
        let title: String
        let message: String
        let badge: String
    }

    private func heroModel(
        status: RunStatus,
        mode: RunMode? = nil,
        canStart: Bool = true,
        copied: Int = 0,
        planned: Int = 0,
        alreadyInDestination: Int = 0,
        removed: Int = 0,
        lastError: String? = nil
    ) -> RunWorkspaceModel {
        RunWorkspaceModel(
            context: RunWorkspaceContext(
                status: status,
                currentMode: mode,
                currentTaskTitle: "",
                currentPhase: nil,
                progress: 0,
                metrics: RunMetrics(plannedCount: planned, alreadyInDestinationCount: alreadyInDestination, copiedCount: copied, revertedCount: removed),
                summary: nil,
                lastErrorMessage: lastError,
                warningCount: 0,
                errorCount: 0,
                issueCount: 0,
                logEntries: [],
                historyDestinationRoot: "",
                currentSourceRoot: "",
                canStartRun: canStart
            )
        )
    }

    func testHeroCopyMatchesContractForEveryStatus() {
        let rows: [HeroRow] = [
            HeroRow(label: "idle can start", status: .idle, mode: nil, canStart: true,
                    title: "Preview the plan first",
                    message: "A preview copies nothing. It shows where every photo and video would go, so you can check before copying.",
                    badge: "Not started"),
            HeroRow(label: "idle cannot", status: .idle, mode: nil, canStart: false,
                    title: "Choose your folders first",
                    message: "Add the folders to organize and a destination, then come back here to preview and copy.",
                    badge: "Not started"),
            HeroRow(label: "preflighting", status: .preflighting, mode: nil, canStart: true,
                    title: "Getting ready",
                    message: "Chronoframe is checking your folders before it starts.",
                    badge: "Preparing"),
            HeroRow(label: "running preview", status: .running, mode: .preview, canStart: true,
                    title: "Building the preview",
                    message: "Your originals are never changed and nothing is copied yet. You can keep using your Mac.",
                    badge: "Previewing"),
            HeroRow(label: "running transfer", status: .running, mode: .transfer, canStart: true,
                    title: "Copying your photos",
                    message: "You can keep using your Mac. Originals are only read, never changed.",
                    badge: "Copying"),
            HeroRow(label: "finished", status: .finished, mode: nil, canStart: true,
                    title: "Copy complete",
                    message: "64,212 photos and videos are in your organized library. Your originals were not changed.",
                    badge: "Done"),
            HeroRow(label: "nothingToCopy", status: .nothingToCopy, mode: nil, canStart: true,
                    title: "Already up to date",
                    message: "Everything in these folders is already in your organized library. Nothing was copied.",
                    badge: "Up to date"),
            HeroRow(label: "cancelled", status: .cancelled, mode: nil, canStart: true,
                    title: "Stopped",
                    message: "Chronoframe stopped before finishing. Files already copied stay in place and your originals were not changed. Preview again when you are ready.",
                    badge: "Stopped"),
            HeroRow(label: "failed default", status: .failed, mode: nil, canStart: true,
                    title: "Something needs attention",
                    message: "Chronoframe could not finish. Your originals were not changed. Check that both folders are available, then try again.",
                    badge: "Needs attention"),
            HeroRow(label: "reverted", status: .reverted, mode: nil, canStart: true,
                    title: "Undo complete",
                    message: "Removed 64,212 copies.",
                    badge: "Undone"),
            HeroRow(label: "revertEmpty", status: .revertEmpty, mode: nil, canStart: true,
                    title: "Nothing to undo",
                    message: "That receipt lists no copies.",
                    badge: "Empty"),
            HeroRow(label: "reorganized", status: .reorganized, mode: nil, canStart: true,
                    title: "Layout updated",
                    message: "Chronoframe moved the files in your organized library into the new folder layout.",
                    badge: "Updated"),
            HeroRow(label: "nothingToReorganize", status: .nothingToReorganize, mode: nil, canStart: true,
                    title: "Layout already matches",
                    message: "Every file is already in the chosen layout. Nothing was moved.",
                    badge: "Up to date"),
        ]
        for row in rows {
            let model = heroModel(status: row.status, mode: row.mode, canStart: row.canStart, copied: 64_212, alreadyInDestination: 64_212, removed: 64_212)
            let hero = model.heroState
            XCTAssertEqual(hero.title, row.title, row.label)
            XCTAssertEqual(hero.message, row.message, row.label)
            XCTAssertEqual(hero.badgeTitle, row.badge, row.label)
        }

        // dryRunFinished: the message is the headline sentence.
        let preview = heroModel(status: .dryRunFinished, mode: .preview, planned: 3)
        XCTAssertEqual(preview.heroState.title, "Preview ready")
        XCTAssertEqual(preview.heroState.message, preview.previewHeadline.sentence)
        XCTAssertEqual(preview.heroState.badgeTitle, "Preview ready")

        // finished: singular form.
        XCTAssertEqual(
            heroModel(status: .finished, copied: 1).heroState.message,
            "1 photo or video is in your organized library. Your originals were not changed."
        )

        // failed: the recorded error message wins.
        XCTAssertEqual(
            heroModel(status: .failed, lastError: "The destination disk is full.").heroState.message,
            "The destination disk is full."
        )
    }

    /// A preview that plans nothing still leads to the full file list, and says
    /// "up to date" only when that is what happened (chronoframe-planning#89).
    func testPreviewWithNothingToCopyOffersTheFileList() {
        func hero(_ metrics: RunMetrics, stale: Bool = false) -> RunHeroState {
            RunWorkspaceModel(context: RunWorkspaceContext(
                status: .dryRunFinished, currentMode: .preview, currentTaskTitle: "", currentPhase: nil,
                progress: 1, metrics: metrics, summary: nil, lastErrorMessage: nil,
                warningCount: 0, errorCount: 0, issueCount: 0, logEntries: [],
                historyDestinationRoot: "", currentSourceRoot: "",
                canStartRun: true, previewReviewIsStale: stale
            )).heroState
        }

        let upToDate = hero(RunMetrics(discoveredCount: 10, alreadyInDestinationCount: 10))
        XCTAssertEqual(upToDate.title, "Already up to date")
        XCTAssertEqual(upToDate.badgeTitle, "Up to date")
        XCTAssertEqual(upToDate.message, "Everything here is already in your organized library. Nothing needs copying.")
        XCTAssertEqual(upToDate.primaryAction, .seeEveryFile)

        let unreadable = hero(RunMetrics(discoveredCount: 3, hashErrorCount: 3))
        XCTAssertEqual(unreadable.title, "Preview ready")
        XCTAssertEqual(unreadable.primaryAction, .seeEveryFile)
        let mixed = hero(RunMetrics(discoveredCount: 3, alreadyInDestinationCount: 2, hashErrorCount: 1))
        XCTAssertEqual(mixed.title, "Preview ready", "an unread file may be new")
        XCTAssertEqual(mixed.primaryAction, .seeEveryFile)

        // No files means no list to open; the way on is other folders.
        XCTAssertEqual(hero(RunMetrics()).primaryAction, .setup)
        // A changed date can change the plan, so a stale preview is not "up to date".
        let stale = hero(RunMetrics(discoveredCount: 10, alreadyInDestinationCount: 10), stale: true)
        XCTAssertEqual(stale.title, "Preview ready")
        XCTAssertEqual(stale.primaryAction, .transfer)
        XCTAssertEqual(hero(RunMetrics(discoveredCount: 3, plannedCount: 3)).primaryAction, .transfer)
    }

    /// Folders are chosen and only the destination is missing
    /// (chronoframe-planning#164).
    func testIdleNamesTheMissingDestinationAndTheChosenFolders() {
        func model(source: String, folders: [String] = [], run: String = "") -> RunWorkspaceModel {
            RunWorkspaceModel(context: RunWorkspaceContext(
                status: .idle, currentMode: nil, currentTaskTitle: "", currentPhase: nil,
                progress: 0, metrics: RunMetrics(), summary: nil, lastErrorMessage: nil,
                warningCount: 0, errorCount: 0, issueCount: 0, logEntries: [],
                historyDestinationRoot: "", currentSourceRoot: run, canStartRun: false,
                setupSourceRoot: source, setupSourceFolders: folders
            ))
        }
        let staged = DroppedItemStager.stagingRoot.appendingPathComponent("abc").path
        let chosen = model(source: staged, folders: ["/Volumes/A/One", "/Volumes/A/Two"])
        XCTAssertEqual(chosen.heroState.title, "Choose a destination")
        XCTAssertEqual(chosen.heroState.message, "Your folders are chosen. Add a destination, then come back here to preview and copy.")
        XCTAssertEqual(chosen.heroState.primaryAction, .setup)
        XCTAssertEqual(chosen.sourceSummaryValue, "One, Two")
        XCTAssertEqual(model(source: "/Volumes/A/One").sourceSummaryValue, "/Volumes/A/One")
        XCTAssertEqual(model(source: "/Setup", run: "/Run").sourceSummaryValue, "/Run", "a run names its own source")

        let none = model(source: "")
        XCTAssertEqual(none.heroState.title, "Choose your folders first")
        XCTAssertEqual(none.sourceSummaryValue, "Your folders will appear here once you choose them.")
    }

    func testRunningPreviewMessageDoesNotClaimItOnlyReads() {
        let message = heroModel(status: .running, mode: .preview).heroState.message
        XCTAssertEqual(message, "Your originals are never changed and nothing is copied yet. You can keep using your Mac.")
        // The preview writes its own report, log and cache into the destination.
        XCTAssertFalse(message.contains("only reading"))

        // The running transfer message is unchanged.
        XCTAssertEqual(
            heroModel(status: .running, mode: .transfer).heroState.message,
            "You can keep using your Mac. Originals are only read, never changed."
        )
    }

    func testHeroCopyNeverSaysTransferOrRun() {
        let statuses: [RunStatus] = [
            .idle, .preflighting, .running, .dryRunFinished, .finished, .nothingToCopy,
            .cancelled, .failed, .reverted, .revertEmpty, .reorganized, .nothingToReorganize,
        ]
        var models: [(String, RunWorkspaceModel)] = []
        for status in statuses {
            for canStart in [true, false] {
                models.append(("\(status) canStart=\(canStart)", heroModel(status: status, mode: .transfer, canStart: canStart, copied: 5, planned: 5)))
            }
        }
        models.append(("running preview", heroModel(status: .running, mode: .preview)))
        let banned = try! NSRegularExpression(pattern: "\\b(transfer|run)\\b", options: [.caseInsensitive])
        for (label, model) in models {
            let hero = model.heroState
            for text in [hero.title, hero.message, hero.badgeTitle] {
                let range = NSRange(text.startIndex..., in: text)
                XCTAssertNil(banned.firstMatch(in: text, range: range), "\(label): \"\(text)\"")
            }
        }
    }

    // AGENTS-INVARIANT: 10
    func testFailureAndStopCopySayOriginalsNotChanged() {
        for status in [RunStatus.failed, .cancelled] {
            let message = heroModel(status: status).heroState.message
            XCTAssertTrue(
                message.localizedCaseInsensitiveContains("originals were not changed"),
                "\(status): \(message)"
            )
        }
    }

    func testMetricTileTitlesMatchContract() {
        let tiles = heroModel(status: .dryRunFinished).metrics
        XCTAssertEqual(tiles.map(\.title), ["Found", "To Copy", "Already There", "Exact Copies", "Problems", "Copied"])
        XCTAssertEqual(tiles.map(\.caption), [
            "Photos and videos in your folders.",
            "New files in the plan.",
            "Skipped because the same file is already in the library.",
            "Set aside in the Duplicate folder.",
            "Warnings and files that could not be copied or checked.",
            "Files copied so far.",
        ])

        let review = heroModel(status: .dryRunFinished).previewReviewSummaryTiles
        XCTAssertEqual(review.map(\.title), ["Ready", "Needs Attention", "No Date", "Exact Copies"])
        XCTAssertEqual(review.map(\.caption), [
            "Ready to copy.",
            "No date, an unsure date, or unreadable.",
            "Go to the Unknown_Date folder unless you set a date.",
            "Exact copies, set aside in the Duplicate folder.",
        ])
    }

    func testTabTitlesMatchContract() {
        let quiet = heroModel(status: .dryRunFinished)
        XCTAssertEqual(quiet.tabTitle(.overview), "Overview")
        XCTAssertEqual(quiet.tabTitle(.review), "Review")
        XCTAssertEqual(quiet.tabTitle(.issues), "Problems")
        XCTAssertEqual(quiet.tabTitle(.console), "Activity")

        let busy = RunWorkspaceModel(
            context: RunWorkspaceContext(
                status: .dryRunFinished,
                currentMode: .preview,
                currentTaskTitle: "",
                currentPhase: nil,
                progress: 1,
                metrics: RunMetrics(),
                summary: nil,
                lastErrorMessage: nil,
                warningCount: 2,
                errorCount: 1,
                issueCount: 0,
                logEntries: [],
                historyDestinationRoot: "",
                currentSourceRoot: "",
                canStartRun: true,
                previewReviewSummary: PreviewReviewSummary(needsAttentionCount: 4)
            )
        )
        XCTAssertEqual(busy.tabTitle(.review), "Review (4)")
        XCTAssertEqual(busy.tabTitle(.issues), "Problems (3)")
    }

    func testThroughputSaysDoneWhenFinishedAndStartingOnlyBeforeTheRunEnds() {
        for status in [RunStatus.finished, .nothingToCopy, .reverted, .reorganized] {
            XCTAssertEqual(heroModel(status: status).throughputSummaryValue, "Done", "\(status)")
        }
        for status in [RunStatus.running, .preflighting] {
            XCTAssertEqual(heroModel(status: status).throughputSummaryValue, "Starting…", "\(status)")
        }
        // Nothing measures the whole run, so an ended one shows no rate rather
        // than claiming it is starting (chronoframe-planning#134).
        for status in [RunStatus.idle, .dryRunFinished, .failed, .cancelled, .revertEmpty, .nothingToReorganize] {
            XCTAssertNil(heroModel(status: status).throughputSummaryValue, "\(status)")
        }
    }

    /// Every file was copied and the engine was still writing the receipt: the
    /// Rate line read "Starting…" at 100% (chronoframe-planning#134).
    func testThroughputSaysFinishingOnceEveryFileHasBeenCopied() {
        func rate(progress: Double) -> String? {
            RunWorkspaceModel(
                context: RunWorkspaceContext(
                    status: .running, currentMode: .transfer, currentTaskTitle: "", currentPhase: .copy,
                    progress: progress,
                    metrics: RunMetrics(plannedCount: 10_100, copiedCount: progress > 0 ? 10_100 : 0),
                    summary: nil, lastErrorMessage: nil,
                    warningCount: 0, errorCount: 0, issueCount: 0, logEntries: [],
                    historyDestinationRoot: "", currentSourceRoot: "", canStartRun: false
                )
            ).throughputSummaryValue
        }

        XCTAssertEqual(rate(progress: 1), "Finishing…")
        XCTAssertEqual(rate(progress: 0), "Starting…")
    }

    func testOutcomeSummaryMessagesMatchContract() {
        XCTAssertEqual(
            heroModel(status: .finished).outcomeSummaryMessage,
            "Your originals were not changed. The report and the receipt for undoing this copy are in History."
        )
        // No metrics means nothing was found in the library, which is not "up to date".
        XCTAssertEqual(heroModel(status: .nothingToCopy).outcomeSummaryMessage, "No files to copy were found.")
        XCTAssertEqual(
            heroModel(status: .reverted, removed: 2).outcomeSummaryMessage,
            "Removed 2 copies."
        )
        XCTAssertEqual(
            heroModel(status: .reorganized).outcomeSummaryMessage,
            "Files were moved into the chosen layout and a receipt was saved."
        )
        XCTAssertEqual(
            heroModel(status: .nothingToReorganize).outcomeSummaryMessage,
            "The library already matches the chosen layout."
        )
    }

    func testPlainCopyForSupportingPanelsHasNoEngineVocabulary() {
        let quiet = heroModel(status: .failed)
        XCTAssertEqual(quiet.issueSummaryValue, "No problems reported")
        XCTAssertEqual(
            quiet.issueWorkspaceSummary,
            "No warnings or errors have been reported yet. If something changes, this view will pull the important problems out of the full activity log."
        )
        XCTAssertEqual(
            heroModel(status: .failed).sourceSummaryValue,
            "Your folders will appear here once you choose them."
        )
        XCTAssertEqual(
            heroModel(status: .failed).destinationSummaryValue,
            "Your destination will appear here once you choose one."
        )
    }

    func testNowLineReadsNotStartedWhenTaskIsEmptyOrIdle() {
        func now(_ title: String) -> String {
            RunWorkspaceModel(
                context: RunWorkspaceContext(
                    status: .idle, currentMode: nil, currentTaskTitle: title, currentPhase: nil,
                    progress: 0, metrics: RunMetrics(), summary: nil, lastErrorMessage: nil,
                    warningCount: 0, errorCount: 0, issueCount: 0, logEntries: [],
                    historyDestinationRoot: "", currentSourceRoot: "", canStartRun: false
                )
            ).nowSummaryValue
        }
        XCTAssertEqual(now(""), "Not started")
        XCTAssertEqual(now("Idle"), "Not started")
        XCTAssertEqual(now("Copying files..."), "Copying files...")
    }

    // MARK: - More problems than the log keeps (chronoframe-planning#101)

    func testProblemsTabSaysWhenItCannotListEveryProblem() {
        func model(warnings: Int, errors: Int = 0, lines: [String]) -> RunWorkspaceModel {
            RunWorkspaceModel(
                context: RunWorkspaceContext(
                    status: .reverted, currentMode: nil, currentTaskTitle: "", currentPhase: nil,
                    progress: 1, metrics: RunMetrics(), summary: nil, lastErrorMessage: nil,
                    warningCount: warnings, errorCount: errors, issueCount: 0,
                    logEntries: lines.enumerated().map { RunWorkspaceLogLine(id: $0.offset, text: $0.element) },
                    historyDestinationRoot: "", currentSourceRoot: "", canStartRun: false
                )
            )
        }
        let two = ["WARNING: one", "ERROR: two", "Undo complete"]

        let many = model(warnings: 10_100, lines: two)
        XCTAssertEqual(many.problemCount, 10_100)
        XCTAssertEqual(many.tabTitle(.issues), "Problems (10,100)")
        XCTAssertEqual(many.unlistedProblemsNote, "Only the latest 2 warnings and errors are listed here.")

        XCTAssertEqual(
            model(warnings: 5, lines: ["WARNING: one"]).unlistedProblemsNote,
            "Only the latest warning or error is listed here."
        )
        XCTAssertEqual(
            model(warnings: 5, lines: ["Undo complete"]).unlistedProblemsNote,
            "The warnings and errors are too far back in this run to list here."
        )
        XCTAssertNil(model(warnings: 1, errors: 1, lines: two).unlistedProblemsNote)
        XCTAssertNil(model(warnings: 0, lines: []).unlistedProblemsNote)
    }

    // MARK: - Grouping separators (chronoframe-planning#133)

    func testProblemAndWarningCountsAreGrouped() {
        let model = RunWorkspaceModel(
            context: RunWorkspaceContext(
                status: .reverted, currentMode: .revert, currentTaskTitle: "", currentPhase: nil,
                progress: 1, metrics: RunMetrics(), summary: nil, lastErrorMessage: nil,
                warningCount: 10_100, errorCount: 1_200, issueCount: 2_300, logEntries: [],
                historyDestinationRoot: "", currentSourceRoot: "", canStartRun: false,
                previewReviewSummary: PreviewReviewSummary(needsAttentionCount: 1_500)
            )
        )

        XCTAssertEqual(model.issueSummaryValue, "10,100 warnings, 1,200 errors, 1,100 other problems")
        XCTAssertEqual(model.tabTitle(.issues), "Problems (12,400)")
        XCTAssertEqual(model.tabTitle(.review), "Review (1,500)")
        XCTAssertEqual(model.warningCountText, "10,100")
        XCTAssertEqual(model.errorCountText, "1,200")
        XCTAssertEqual(model.problemCountText, "12,400")

        let german = Locale(identifier: "de_DE")
        XCTAssertEqual(RunWorkspaceModel.countText(10_100, locale: german), "10.100")
        XCTAssertEqual(RunWorkspaceModel.countText(10_100, locale: Locale(identifier: "en_US")), "10,100")
        XCTAssertEqual(RunWorkspaceModel.countText(999, locale: german), "999")
    }

    /// The Review tiles read "20.0K" under tiles that read "20,000"
    /// (chronoframe-planning#132).
    func testTilesWriteLargeCountsInFull() {
        var metrics = RunMetrics()
        metrics.discoveredCount = 2_000_000
        metrics.plannedCount = 20_000
        let model = RunWorkspaceModel(
            context: RunWorkspaceContext(
                status: .dryRunFinished, currentMode: .preview, currentTaskTitle: "", currentPhase: nil,
                progress: 1, metrics: metrics, summary: nil, lastErrorMessage: nil,
                warningCount: 0, errorCount: 0, issueCount: 0, logEntries: [],
                historyDestinationRoot: "", currentSourceRoot: "", canStartRun: true,
                previewReviewSummary: PreviewReviewSummary(
                    readyCount: 20_000, needsAttentionCount: 1_250, unknownDateCount: 999, duplicateCount: 1_000_000
                )
            )
        )

        XCTAssertEqual(model.previewReviewSummaryTiles.map(\.value), ["20,000", "1,250", "999", "1,000,000"])
        XCTAssertEqual(Array(model.metrics.prefix(2).map(\.value)), ["2,000,000", "20,000"])
    }

    // MARK: - Sidecars in the ticker (chronoframe-planning#135)

    /// "200 found, 400 to copy": "found" counts photos and videos, the plan
    /// also counts the sidecars copied with them.
    func testToCopyLabelSaysHowManyOfTheFilesAreSidecars() {
        func label(planned: Int, sidecars: Int) -> String {
            RunWorkspaceModel(
                context: RunWorkspaceContext(
                    status: .dryRunFinished, currentMode: .preview, currentTaskTitle: "", currentPhase: nil,
                    progress: 1,
                    metrics: RunMetrics(discoveredCount: 200, plannedCount: planned, plannedCompanionCount: sidecars),
                    summary: nil, lastErrorMessage: nil,
                    warningCount: 0, errorCount: 0, issueCount: 0, logEntries: [],
                    historyDestinationRoot: "", currentSourceRoot: "", canStartRun: true
                )
            ).toCopyTickerLabel
        }

        XCTAssertEqual(label(planned: 400, sidecars: 200), "to copy, incl. 200 sidecar files")
        XCTAssertEqual(label(planned: 201, sidecars: 1), "to copy, incl. 1 sidecar file")
        XCTAssertEqual(label(planned: 200, sidecars: 0), "to copy")
    }

    func testToCopySidecarLabelIsGerman() throws {
        let german = try germanAppBundle()
        let metrics = RunMetrics(plannedCount: 2_400, plannedCompanionCount: 1_200)

        XCTAssertEqual(
            RunWorkspaceModel.toCopyTickerLabel(metrics: metrics, locale: Locale(identifier: "de_DE"), bundle: german),
            "zu kopieren, inkl. 1.200 Begleitdateien"
        )
    }

    // MARK: - isBlankIdle (design-critique fix #7)

    func testIsBlankIdleRequiresBothIdleStatusAndZeroDiscoveredFiles() {
        // Idle with nothing discovered → blank idle (show onboarding card, not empty sections)
        XCTAssertTrue(makeModel(status: .idle, discoveredCount: 0).isBlankIdle)

        // Idle but files were already discovered in this session → not blank
        XCTAssertFalse(makeModel(status: .idle, discoveredCount: 1).isBlankIdle)
        XCTAssertFalse(makeModel(status: .idle, discoveredCount: 200).isBlankIdle)

        // Active/terminal states are never blank idle regardless of count
        XCTAssertFalse(makeModel(status: .running, discoveredCount: 0).isBlankIdle)
        XCTAssertFalse(makeModel(status: .preflighting, discoveredCount: 0).isBlankIdle)
        XCTAssertFalse(makeModel(status: .finished, discoveredCount: 0).isBlankIdle)
        XCTAssertFalse(makeModel(status: .dryRunFinished, discoveredCount: 0).isBlankIdle)
        XCTAssertFalse(makeModel(status: .failed, discoveredCount: 0).isBlankIdle)
    }

    // MARK: - Next step after a copy (C-10)

    func testNextStepOnlyAfterFinishedCopyWithCopies() {
        XCTAssertEqual(nextStepModel(status: .finished, copied: 3).nextStep, .findDuplicates(setAsideCount: 0))
        XCTAssertNil(nextStepModel(status: .finished, copied: 0).nextStep)
        for status in [RunStatus.dryRunFinished, .reverted, .nothingToCopy, .failed] {
            XCTAssertNil(nextStepModel(status: status, copied: 5).nextStep, "\(status)")
        }
    }

    func testNextStepCarriesSetAsideCount() {
        XCTAssertEqual(
            nextStepModel(status: .finished, copied: 10, duplicates: 4).nextStep,
            .findDuplicates(setAsideCount: 4)
        )
    }

    func testNextStepBodyWithAndWithoutSetAsideCopies() {
        XCTAssertEqual(
            nextStepModel(status: .finished, copied: 10, duplicates: 1200).nextStepBody,
            "\((1200).formatted()) exact copies were set aside in the Duplicate folder during this copy. Deduplicate checks the whole organized library, including look-alikes. Nothing is removed until you approve it."
        )
        XCTAssertEqual(
            nextStepModel(status: .finished, copied: 10, duplicates: 1).nextStepBody,
            "1 exact copy was set aside in the Duplicate folder during this copy. Deduplicate checks the whole organized library, including look-alikes. Nothing is removed until you approve it."
        )
        XCTAssertEqual(
            nextStepModel(status: .finished, copied: 10, duplicates: 0).nextStepBody,
            "Deduplicate checks your organized library for exact copies and look-alikes. Nothing is removed until you approve it."
        )
    }

    func testNextStepBodySaysNothingRemovedUntilApproved() {
        for duplicates in [0, 1, 7] {
            let body = nextStepModel(status: .finished, copied: 10, duplicates: duplicates).nextStepBody
            XCTAssertTrue(body.hasSuffix("Nothing is removed until you approve it."), body)
        }
    }

    private func nextStepModel(status: RunStatus, copied: Int, duplicates: Int = 0) -> RunWorkspaceModel {
        RunWorkspaceModel(
            context: RunWorkspaceContext(
                status: status,
                currentMode: nil,
                currentTaskTitle: "",
                currentPhase: nil,
                progress: 0,
                metrics: RunMetrics(duplicateCount: duplicates, copiedCount: copied),
                summary: nil,
                lastErrorMessage: nil,
                warningCount: 0,
                errorCount: 0,
                issueCount: 0,
                logEntries: [],
                historyDestinationRoot: "",
                currentSourceRoot: "",
                canStartRun: false
            )
        )
    }

    // MARK: - Free limit on the preview (FRX C-07)

    private func freeCopyModel(
        status: RunStatus = .dryRunFinished,
        planned: Int,
        remaining: Int?,
        newFilesByMonth: [String: Int] = [:],
        stale: Bool = false
    ) -> RunWorkspaceModel {
        RunWorkspaceModel(
            context: RunWorkspaceContext(
                status: status,
                currentMode: .preview,
                currentTaskTitle: "",
                currentPhase: nil,
                progress: 1,
                metrics: RunMetrics(plannedCount: planned, newFilesByMonth: newFilesByMonth),
                summary: nil,
                lastErrorMessage: nil,
                warningCount: 0,
                errorCount: 0,
                issueCount: 0,
                logEntries: [],
                historyDestinationRoot: "/Volumes/Archive",
                currentSourceRoot: "/Volumes/Ingest",
                canStartRun: true,
                previewReviewIsStale: stale,
                organizeAllowanceRemaining: remaining
            )
        )
    }

    private func monthYear(_ key: String) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? calendar.timeZone
        let parts = key.split(separator: "-").compactMap { Int($0) }
        let date = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: 1)) ?? Date()
        let formatter = DateFormatter()
        formatter.locale = .current
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.setLocalizedDateFormatFromTemplate("MMMMyyyy")
        return formatter.string(from: date)
    }

    func testFreeCopyStateNotMeteredWithoutAllowance() {
        XCTAssertEqual(freeCopyModel(planned: 18_412, remaining: nil).freeCopyState, .notMetered)
        XCTAssertNil(freeCopyModel(planned: 18_412, remaining: nil).freeCopyLine)
        XCTAssertEqual(freeCopyModel(planned: 18_412, remaining: nil).heroState.primaryAction, .transfer)
        // Not a ready preview: nothing to evaluate even with a balance.
        XCTAssertEqual(freeCopyModel(status: .running, planned: 18_412, remaining: 500).freeCopyState, .notMetered)
        XCTAssertEqual(freeCopyModel(status: .finished, planned: 18_412, remaining: 500).freeCopyState, .notMetered)
        XCTAssertEqual(freeCopyModel(planned: 0, remaining: 500).freeCopyState, .notMetered)
    }

    func testFreeCopyStateFitsWhenPlanWithinAllowance() {
        XCTAssertEqual(freeCopyModel(planned: 40, remaining: 500).freeCopyState, .fits(remaining: 500))
        XCTAssertEqual(freeCopyModel(planned: 500, remaining: 500).freeCopyState, .fits(remaining: 500))
        let model = freeCopyModel(planned: 40, remaining: 500)
        XCTAssertEqual(model.heroState.primaryAction, .transfer)
        XCTAssertNil(model.freeCopyLine)
    }

    func testFreeCopyStateOverAllowanceSuggestsNewestFittingMonth() {
        // 2026-10 is the newest month but does not fit; 2026-09 is the newest that does.
        let byMonth = ["2026-10": 900, "2026-09": 148, "2026-08": 40]
        let state = freeCopyModel(planned: 18_412, remaining: 500, newFilesByMonth: byMonth).freeCopyState
        let options = FreeMonthBatchPlanner.options(newFilesByMonth: byMonth, remaining: 500)
        XCTAssertEqual(
            state,
            .overAllowance(
                remaining: 500, planned: 18_412, options: options,
                suggested: FreeMonthBatchPlanner.suggestedOption(options)
            )
        )
        guard case let .overAllowance(_, _, listed, suggested) = state else {
            return XCTFail("Expected overAllowance, got \(state)")
        }
        XCTAssertEqual(listed.map(\.key), ["2026-10", "2026-09", "2026-08"])
        XCTAssertEqual(suggested?.key, "2026-09")
        XCTAssertEqual(suggested?.fileCount, 148)

        // Nothing dated and new: still over, but nothing to offer.
        guard case let .overAllowance(_, _, noOptions, noSuggestion) = freeCopyModel(planned: 90, remaining: 50).freeCopyState else {
            return XCTFail("Expected overAllowance without options")
        }
        XCTAssertTrue(noOptions.isEmpty)
        XCTAssertNil(noSuggestion)
    }

    func testFreeCopyStateSpentWhenNothingRemains() {
        XCTAssertEqual(freeCopyModel(planned: 300, remaining: 0).freeCopyState, .spent(planned: 300))
        XCTAssertEqual(freeCopyModel(planned: 300, remaining: -3).freeCopyState, .spent(planned: 300))
        let model = freeCopyModel(planned: 300, remaining: 0, newFilesByMonth: ["2026-10": 10])
        XCTAssertEqual(model.heroState.primaryAction, .unlockEverything)
        XCTAssertEqual(
            model.freeCopyLine,
            "Your free copies are used up. This plan has \(300.formatted()) files."
        )
        XCTAssertEqual(
            freeCopyModel(planned: 1, remaining: 0).freeCopyLine,
            "Your free copies are used up. This plan has 1 file."
        )
    }

    func testFreeCopyStateNotOfferedForStalePreview() {
        let byMonth = ["2026-10": 212]
        XCTAssertEqual(
            freeCopyModel(planned: 18_412, remaining: 500, newFilesByMonth: byMonth, stale: true).freeCopyState,
            .notMetered
        )
        XCTAssertEqual(
            freeCopyModel(planned: 18_412, remaining: 0, newFilesByMonth: byMonth, stale: true).freeCopyState,
            .notMetered
        )
        // Stale previews keep the existing disabled Start Copying.
        XCTAssertEqual(
            freeCopyModel(planned: 18_412, remaining: 500, newFilesByMonth: byMonth, stale: true).heroState.primaryAction,
            .transfer
        )
    }

    func testOverAllowanceHeroHidesStartCopying() {
        let withMonths = freeCopyModel(planned: 18_412, remaining: 500, newFilesByMonth: ["2026-10": 212])
        XCTAssertEqual(withMonths.heroState.primaryAction, .freeMonthCopy)
        XCTAssertNotEqual(withMonths.heroState.primaryAction, .transfer)

        // No dated new files: only "Unlock to Copy Everything" is offered.
        let noMonths = freeCopyModel(planned: 18_412, remaining: 500)
        XCTAssertEqual(noMonths.heroState.primaryAction, .unlockEverything)
        XCTAssertNotEqual(noMonths.heroState.primaryAction, .transfer)

        // The rest of the hero is untouched.
        XCTAssertEqual(withMonths.heroState.title, "Preview ready")
        XCTAssertEqual(withMonths.heroState.badgeTitle, "Preview ready")
    }

    func testOverAllowanceLineNamesBothNumbersAndTheSuggestedMonth() {
        let fitting = freeCopyModel(
            planned: 18_412, remaining: 500,
            newFilesByMonth: ["2026-10": 212, "2026-09": 148, "2026-08": 734]
        )
        XCTAssertEqual(
            fitting.freeCopyLine,
            "You can copy \(500.formatted()) files free. This plan has \(18_412.formatted()) files. "
                + "The newest month that fits is \(monthYear("2026-10")): \(212.formatted()) files."
        )

        // A single file in the suggested month takes the file's singular form.
        XCTAssertEqual(
            freeCopyModel(planned: 900, remaining: 500, newFilesByMonth: ["2026-10": 1]).freeCopyLine,
            "You can copy \(500.formatted()) files free. This plan has \(900.formatted()) files. "
                + "The newest month that fits is \(monthYear("2026-10")): 1 file."
        )

        // Every month is bigger than what is left: the free copy takes its first days.
        XCTAssertEqual(
            freeCopyModel(planned: 18_412, remaining: 500, newFilesByMonth: ["2026-10": 900, "2026-09": 700]).freeCopyLine,
            "You can copy \(500.formatted()) files free. This plan has \(18_412.formatted()) files. "
                + "\(monthYear("2026-10")) is larger than that, so the free copy takes its first days."
        )

        // No options: the numbers alone.
        XCTAssertEqual(
            freeCopyModel(planned: 18_412, remaining: 500).freeCopyLine,
            "You can copy \(500.formatted()) files free. This plan has \(18_412.formatted()) files."
        )
        XCTAssertEqual(
            freeCopyModel(planned: 18_412, remaining: 1).freeCopyLine,
            "You can copy 1 file free. This plan has \(18_412.formatted()) files."
        )
    }

    func testOverAllowanceLineSaysFilesWithTheirOwnSingularAndPlural() {
        func line(planned: Int) -> String? {
            RunFreeCopyText.line(for: .overAllowance(remaining: 0, planned: planned, options: [], suggested: nil))
        }
        XCTAssertEqual(line(planned: 2), "You can copy 0 files free. This plan has 2 files.")
        XCTAssertEqual(line(planned: 1), "You can copy 0 files free. This plan has 1 file.")
        XCTAssertEqual(line(planned: 18_412), "You can copy 0 files free. This plan has \(18_412.formatted()) files.")
    }

    func testFreeMonthButtonAndMenuTitles() {
        let options = FreeMonthBatchPlanner.options(newFilesByMonth: ["2026-10": 212, "2026-08": 734], remaining: 500)
        XCTAssertEqual(RunFreeCopyText.copyButtonTitle(for: options[0]), "Copy \(monthYear("2026-10")) Free…")
        XCTAssertEqual(RunFreeCopyText.menuTitle(for: options[0]), "\(monthYear("2026-10")) · \(212.formatted()) files")
        XCTAssertEqual(RunFreeCopyText.menuTitle(for: options[1]), "\(monthYear("2026-08")) · \(734.formatted()) files")
        let suggested = FreeMonthBatchPlanner.suggestedOption(options)
        // The suggested month is always enabled; one that does not fit is not.
        XCTAssertTrue(RunFreeCopyText.isMenuOptionEnabled(options[0], suggested: suggested))
        XCTAssertFalse(RunFreeCopyText.isMenuOptionEnabled(options[1], suggested: suggested))
        let partial = FreeMonthBatchPlanner.options(newFilesByMonth: ["2026-10": 900], remaining: 500)
        XCTAssertTrue(RunFreeCopyText.isMenuOptionEnabled(partial[0], suggested: FreeMonthBatchPlanner.suggestedOption(partial)))
    }

    // MARK: - Accounted-for line (FRX C-02)

    private func accountingModel(
        status: RunStatus,
        metrics: RunMetrics,
        previewReviewIsStale: Bool = false,
        copiedBatchSourcePaths: Set<String>? = nil
    ) -> RunWorkspaceModel {
        RunWorkspaceModel(
            context: RunWorkspaceContext(
                status: status,
                currentMode: nil,
                currentTaskTitle: "",
                currentPhase: nil,
                progress: 0,
                metrics: metrics,
                summary: RunSummary(
                    status: status,
                    title: "",
                    metrics: metrics,
                    artifacts: RunArtifactPaths(),
                    copiedBatchSourcePaths: copiedBatchSourcePaths
                ),
                lastErrorMessage: nil,
                warningCount: 0,
                errorCount: 0,
                issueCount: 0,
                logEntries: [],
                historyDestinationRoot: "",
                currentSourceRoot: "",
                canStartRun: true,
                previewReviewIsStale: previewReviewIsStale
            )
        )
    }

    func testAccountingLineOnlyForReadyPreviewAndFinishedCopy() {
        // 4,263 found = 4,163 new + 37 exact copies + 63 already there.
        let metrics = RunMetrics(
            discoveredCount: 4_263,
            plannedCount: 4_200,
            alreadyInDestinationCount: 63,
            duplicateCount: 37,
            copiedCount: 4_200
        )

        XCTAssertEqual(
            accountingModel(status: .dryRunFinished, metrics: metrics).accountingLine,
            "Every one of the \(4_263.formatted()) photos and videos Chronoframe found is listed below."
        )
        XCTAssertNil(
            accountingModel(status: .dryRunFinished, metrics: metrics, previewReviewIsStale: true).accountingLine,
            "A stale preview no longer describes the folders"
        )
        XCTAssertEqual(
            accountingModel(status: .finished, metrics: metrics).accountingLine,
            "All \(4_263.formatted()) photos and videos Chronoframe found are accounted for: \(4_200.formatted()) copied, \(63.formatted()) already in your library."
        )

        for status in [RunStatus.nothingToCopy, .reverted, .reorganized, .failed, .running] {
            XCTAssertNil(accountingModel(status: status, metrics: metrics).accountingLine, "\(status)")
        }
        for status in [RunStatus.idle, .preflighting, .cancelled, .revertEmpty, .nothingToReorganize] {
            XCTAssertNil(accountingModel(status: status, metrics: metrics).accountingLine, "\(status)")
        }
        XCTAssertNil(accountingModel(status: .dryRunFinished, metrics: RunMetrics()).accountingLine)
        XCTAssertNil(accountingModel(status: .finished, metrics: RunMetrics()).accountingLine)
    }

    func testAccountingLineReadsTheFreeBatchFromTheSummary() {
        let metrics = RunMetrics(discoveredCount: 4_263, plannedCount: 500, duplicateCount: 20, copiedCount: 500)

        XCTAssertEqual(
            accountingModel(status: .finished, metrics: metrics, copiedBatchSourcePaths: ["/a.jpg"]).accountingLine,
            "Chronoframe found \(4_263.formatted()) photos and videos. This free copy handled \(500.formatted()); \(3_763.formatted()) are waiting for the next copy."
        )
        XCTAssertEqual(
            accountingModel(status: .finished, metrics: metrics).accountingLine,
            "Chronoframe found \(4_263.formatted()) photos and videos, and \(3_763.formatted()) are not accounted for in this copy. Open History for the full record."
        )
    }

    @MainActor
    func testCopyCompleteAndPreviewFixturesAreBalanced() async {
        let complete = UITestAppStateFactory.make(scenario: .runCopyComplete)
        let completeFinished = await waitForCondition(timeoutNanoseconds: 2_000_000_000) {
            complete.runSessionStore.summary?.status == .finished
        }
        XCTAssertTrue(completeFinished)
        let completeModel = RunWorkspaceModel(
            runSessionStore: complete.runSessionStore,
            runLogStore: complete.runLogStore,
            historyStore: complete.historyStore,
            canStartRun: complete.canStartRun
        )
        XCTAssertEqual(completeModel.outcomeMetrics.discoveredCount, 4_263)
        XCTAssertTrue(RunAccounting.finished(completeModel.outcomeMetrics).isBalanced)
        XCTAssertEqual(
            completeModel.accountingLine,
            "All \(4_263.formatted()) photos and videos Chronoframe found are accounted for: \(4_200.formatted()) copied, \(63.formatted()) already in your library."
        )

        let review = UITestAppStateFactory.make(scenario: .runPreviewReview)
        let reviewFinished = await waitForCondition(timeoutNanoseconds: 2_000_000_000) {
            review.runSessionStore.summary?.status == .dryRunFinished
        }
        XCTAssertTrue(reviewFinished)
        let reviewModel = RunWorkspaceModel(
            runSessionStore: review.runSessionStore,
            runLogStore: review.runLogStore,
            historyStore: review.historyStore,
            canStartRun: review.canStartRun
        )
        XCTAssertEqual(reviewModel.context.metrics.discoveredCount, 72)
        XCTAssertTrue(RunAccounting.preview(reviewModel.context.metrics).isBalanced)
        XCTAssertEqual(
            reviewModel.accountingLine,
            "Every one of the \(72.formatted()) photos and videos Chronoframe found is listed below."
        )
    }

    // MARK: - Outcome record button and Undo wording (FAA WP-06a)

    private func outcomeModel(
        status: RunStatus,
        metrics: RunMetrics,
        outcomeRecordPath: String?,
        taskTitle: String = ""
    ) -> RunWorkspaceModel {
        RunWorkspaceModel(
            context: RunWorkspaceContext(
                status: status,
                currentMode: nil,
                currentTaskTitle: taskTitle,
                currentPhase: nil,
                progress: 0,
                metrics: metrics,
                summary: RunSummary(
                    status: status,
                    title: "",
                    metrics: metrics,
                    artifacts: RunArtifactPaths(
                        destinationRoot: "/Dest",
                        receiptPath: "/Dest/.organize_logs/audit_receipt_x.json",
                        outcomeRecordPath: outcomeRecordPath
                    )
                ),
                lastErrorMessage: nil,
                warningCount: 0,
                errorCount: 0,
                issueCount: 0,
                logEntries: [],
                historyDestinationRoot: "",
                currentSourceRoot: "",
                canStartRun: true
            )
        )
    }

    func testSeeEveryFileOnlyWithOutcomeRecordPath() {
        let metrics = RunMetrics(discoveredCount: 3, plannedCount: 3, copiedCount: 3)
        let with = outcomeModel(
            status: .finished, metrics: metrics,
            outcomeRecordPath: "/Dest/.organize_logs/run_outcome_x.json"
        )
        XCTAssertEqual(with.outcomeRecordPath, "/Dest/.organize_logs/run_outcome_x.json")
        XCTAssertTrue(with.showsSeeEveryFile)

        let without = outcomeModel(status: .finished, metrics: metrics, outcomeRecordPath: nil)
        XCTAssertNil(without.outcomeRecordPath)
        XCTAssertFalse(without.showsSeeEveryFile)

        // No summary at all (for example an idle workspace).
        XCTAssertFalse(heroModel(status: .finished).showsSeeEveryFile)
        XCTAssertEqual(AccessibilityIdentifiers.runOutcomeSeeEveryFile, "run.outcome.seeEveryFile")
        XCTAssertTrue(AccessibilityIdentifiers.all.contains(AccessibilityIdentifiers.runOutcomeSeeEveryFile))
    }

    // MARK: - See Every File after a copy that failed (FAA WP-12, C-17)

    func testFailedCopyWithARecordOffersSeeEveryFile() {
        let model = outcomeModel(
            status: .failed,
            metrics: RunMetrics(discoveredCount: 3, failedCount: 3),
            outcomeRecordPath: "/Dest/.organize_logs/run_outcome_x.json"
        )
        XCTAssertTrue(model.showsSeeEveryFile)
        XCTAssertTrue(model.showsSeeEveryFileAfterFailure)

        // The finished card keeps its own gating and never uses the failure one.
        let finished = outcomeModel(
            status: .finished,
            metrics: RunMetrics(discoveredCount: 3, copiedCount: 3),
            outcomeRecordPath: "/Dest/.organize_logs/run_outcome_x.json"
        )
        XCTAssertTrue(finished.showsSeeEveryFile)
        XCTAssertFalse(finished.showsSeeEveryFileAfterFailure)
    }

    func testFailedCopyWithoutARecordOffersNoButton() {
        let metrics = RunMetrics(discoveredCount: 3, failedCount: 3)
        XCTAssertFalse(
            outcomeModel(status: .failed, metrics: metrics, outcomeRecordPath: nil)
                .showsSeeEveryFileAfterFailure
        )
        XCTAssertFalse(
            outcomeModel(status: .failed, metrics: metrics, outcomeRecordPath: "")
                .showsSeeEveryFileAfterFailure
        )
        // No summary at all.
        XCTAssertFalse(heroModel(status: .failed).showsSeeEveryFileAfterFailure)
    }

    func testFailedCopyStillShowsNoSummaryCard() {
        let model = outcomeModel(
            status: .failed,
            metrics: RunMetrics(discoveredCount: 3, failedCount: 3),
            outcomeRecordPath: "/Dest/.organize_logs/run_outcome_x.json"
        )
        XCTAssertFalse(model.showsOutcomeSummary)
        XCTAssertTrue(model.showsSeeEveryFileAfterFailure)
    }

    func testUndoCountsReachTheAnnouncementPlanner() {
        let model = outcomeModel(
            status: .reverted,
            metrics: RunMetrics(revertedCount: 2, unavailableCount: 5),
            outcomeRecordPath: nil
        )
        let snapshot = RunAnnouncementPlanner.Snapshot(model: model)
        XCTAssertEqual(snapshot.revertedCount, 2)
        XCTAssertEqual(snapshot.unavailableCount, 5)
        XCTAssertEqual(snapshot.status, .reverted)
        let old = RunAnnouncementPlanner.Snapshot(status: .running, phase: nil, progress: 1)
        XCTAssertEqual(
            RunAnnouncementPlanner.announcement(from: old, to: snapshot),
            "Undo not finished. Some copies could not be checked. Nothing there was removed."
        )
    }

    @MainActor
    func testPartialUndoIsAlsoNotFinished() {
        let partial = outcomeModel(
            status: .reverted,
            metrics: RunMetrics(revertedCount: 4, unavailableCount: 2),
            outcomeRecordPath: nil,
            taskTitle: "Undo complete"
        )
        XCTAssertEqual(partial.heroState.title, "Undo not finished")
        XCTAssertEqual(partial.nowSummaryValue, "Undo not finished")
        XCTAssertEqual(partial.throughputSummaryValue, "Needs attention")
        XCTAssertEqual(partial.heroState.tone, .warning)
        XCTAssertNotEqual(RunTimelineView(model: partial).subtitle, "Files restored to their original state.")
    }

    func testAccountingLineUnchangedByOutcomeRecord() {
        let metrics = RunMetrics(
            discoveredCount: 10, plannedCount: 6, alreadyInDestinationCount: 3, hashErrorCount: 1, copiedCount: 6
        )
        let with = outcomeModel(
            status: .finished, metrics: metrics,
            outcomeRecordPath: "/Dest/.organize_logs/run_outcome_x.json"
        )
        let without = outcomeModel(status: .finished, metrics: metrics, outcomeRecordPath: nil)
        XCTAssertNotNil(with.accountingLine)
        XCTAssertEqual(with.accountingLine, without.accountingLine)
        XCTAssertEqual(
            with.accountingLine,
            RunAccountingText.finishedLine(RunAccounting.finished(metrics), isFreeBatch: false)
        )
    }

    func testUndoMessageNamesUncheckedCopies() {
        let some = outcomeModel(
            status: .reverted,
            metrics: RunMetrics(revertedCount: 4, unavailableCount: 3),
            outcomeRecordPath: nil
        )
        let sentence = "3 copies could not be checked because the drive or folder can't be reached. Nothing there was removed. Reconnect it and choose Undo again."
        XCTAssertEqual(some.outcomeSummaryMessage, "Removed 4 copies. " + sentence)
        // An undo that must be repeated is not complete (D-FAA-197), and the
        // message must not claim everything in the receipt was removed.
        XCTAssertEqual(some.heroState.title, "Undo not finished")
        XCTAssertEqual(some.heroState.message, "Removed 4 copies. " + sentence)

        let one = outcomeModel(
            status: .reverted,
            metrics: RunMetrics(revertedCount: 4, unavailableCount: 1),
            outcomeRecordPath: nil
        )
        XCTAssertEqual(
            one.outcomeSummaryMessage,
            "Removed 4 copies. 1 copy could not be checked because the drive or folder can't be reached. Nothing there was removed. Reconnect it and choose Undo again."
        )

        // Nothing unavailable: the undo says what it removed.
        let clean = outcomeModel(status: .reverted, metrics: RunMetrics(revertedCount: 4), outcomeRecordPath: nil)
        XCTAssertEqual(clean.outcomeSummaryMessage, "Removed 4 copies.")
        XCTAssertEqual(clean.heroState.title, "Undo complete")
        XCTAssertEqual(clean.heroState.message, "Removed 4 copies.")
    }

    @MainActor
    func testUndoTitleNotFinishedWhenNothingCouldBeChecked() {
        let none = outcomeModel(
            status: .reverted,
            metrics: RunMetrics(revertedCount: 0, unavailableCount: 5),
            outcomeRecordPath: nil
        )
        let hero = none.heroState
        XCTAssertEqual(hero.title, "Undo not finished")
        XCTAssertEqual(
            hero.message,
            "5 copies could not be checked because the drive or folder can't be reached. Nothing there was removed. Reconnect it and choose Undo again."
        )
        XCTAssertFalse(hero.message.contains("removed the copies"))
        XCTAssertNotEqual(hero.tone, .success)
        XCTAssertNotEqual(hero.badgeTitle, "Undone")

        // The hero's "Now" row shows the hero title, not the engine's "Undo complete".
        let engineTitled = outcomeModel(
            status: .reverted,
            metrics: RunMetrics(revertedCount: 0, unavailableCount: 5),
            outcomeRecordPath: nil,
            taskTitle: "Undo complete"
        )
        XCTAssertEqual(engineTitled.nowSummaryValue, "Undo not finished")
        // With nothing unavailable the row is exactly the engine title, as before.
        let cleanEngineTitled = outcomeModel(
            status: .reverted,
            metrics: RunMetrics(revertedCount: 4),
            outcomeRecordPath: nil,
            taskTitle: "Undo complete"
        )
        XCTAssertEqual(cleanEngineTitled.nowSummaryValue, "Undo complete")
        // The throughput tile does not say "Done" either.
        XCTAssertEqual(engineTitled.throughputSummaryValue, "Needs attention")
        XCTAssertEqual(cleanEngineTitled.throughputSummaryValue, "Done")

        // The same words reach the timeline, so no surface claims the files were restored.
        XCTAssertNotEqual(RunTimelineView(model: none).subtitle, "Files restored to their original state.")
        XCTAssertEqual(
            RunTimelineView(model: heroModel(status: .reverted)).subtitle,
            "Files restored to their original state."
        )

        // The VoiceOver announcement does not say "Undo complete." either.
        let old = RunAnnouncementPlanner.Snapshot(status: .running, phase: nil, progress: 1)
        let unfinished = RunAnnouncementPlanner.Snapshot(
            status: .reverted, phase: nil, progress: 1, revertedCount: 0, unavailableCount: 5
        )
        XCTAssertEqual(
            RunAnnouncementPlanner.announcement(from: old, to: unfinished),
            "Undo not finished. Some copies could not be checked. Nothing there was removed."
        )
        // Some copies removed, some not checked: still not finished.
        let partial = RunAnnouncementPlanner.Snapshot(
            status: .reverted, phase: nil, progress: 1, revertedCount: 2, unavailableCount: 5
        )
        XCTAssertEqual(
            RunAnnouncementPlanner.announcement(from: old, to: partial),
            "Undo not finished. Some copies could not be checked. Nothing there was removed."
        )
        let clean = RunAnnouncementPlanner.Snapshot(status: .reverted, phase: nil, progress: 1, revertedCount: 2)
        XCTAssertEqual(RunAnnouncementPlanner.announcement(from: old, to: clean), "Undo complete.")
    }

    // MARK: - Helpers

    private func makeModel(status: RunStatus, discoveredCount: Int = 0) -> RunWorkspaceModel {
        RunWorkspaceModel(
            context: RunWorkspaceContext(
                status: status,
                currentMode: nil,
                currentTaskTitle: "",
                currentPhase: nil,
                progress: 0,
                metrics: RunMetrics(discoveredCount: discoveredCount),
                summary: nil,
                lastErrorMessage: nil,
                warningCount: 0,
                errorCount: 0,
                issueCount: 0,
                logEntries: [],
                historyDestinationRoot: "",
                currentSourceRoot: "",
                canStartRun: false
            )
        )
    }
}
