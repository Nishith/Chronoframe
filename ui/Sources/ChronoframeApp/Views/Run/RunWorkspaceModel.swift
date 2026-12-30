import Foundation
import SwiftUI
#if canImport(ChronoframeAppCore)
import ChronoframeAppCore
#endif
#if canImport(ChronoframeCore)
import ChronoframeCore
#endif

enum RunWorkspaceTab: String, CaseIterable, Identifiable {
    case overview
    case review
    case issues
    case console

    var id: String { rawValue }
}

enum RunWorkspaceTone: String, Equatable {
    case idle
    case ready
    case active
    case success
    case warning
    case danger
    case accent
    case muted

    var color: SwiftUI.Color {
        switch self {
        case .idle:
            return DesignTokens.Status.idle
        case .ready:
            return DesignTokens.Status.ready
        case .active:
            return DesignTokens.Status.active
        case .success:
            return DesignTokens.Status.success
        case .warning:
            return DesignTokens.Color.warning
        case .danger:
            return DesignTokens.Color.danger
        case .accent:
            return DesignTokens.Color.sky
        case .muted:
            return DesignTokens.Color.inkMuted
        }
    }
}

enum RunHeroPrimaryAction: Equatable {
    case setup
    case preview
    case transfer
    /// Over the free allowance with a month to offer: copy that month free,
    /// choose another, or unlock (FRX C-07).
    case freeMonthCopy
    /// The free copies are spent, or nothing dated can be offered: unlock only.
    case unlockEverything
    case cancel
    case openDestination
    case showIssues
    /// The preview found files but plans no copy: open the list of all of them.
    case seeEveryFile
}

/// An undo that ended without removing anything. None of these may read as
/// "Undo complete" (chronoframe-planning#93, #94).
enum RunUndoProblem: Equatable {
    /// The drive or folder holding the copies and the receipt can't be reached.
    case destinationUnreachable
    /// Every copy still there was kept: changed since the copy, or listed in a
    /// folder that has since been renamed or moved (INV-08 refuses those).
    case nothingRemoved
    /// Every copy in the receipt was already gone.
    case alreadyGone
}

/// What a finished layout change, or the undo of one, did.
enum RunLayoutResult: Equatable {
    case updated
    case undone
    /// The undo put some files back; others are still where the change left them.
    case undoUnfinished
    /// Not one file was moved, so nothing may read as done.
    case nothingMoved
}

struct RunHeroState: Equatable {
    let title: String
    let message: String
    let badgeTitle: String
    let badgeSymbol: String
    let heroSymbol: String
    let tone: RunWorkspaceTone
    let primaryAction: RunHeroPrimaryAction?
}

struct RunMetricTileModel: Identifiable, Equatable {
    let id: String
    let title: String
    let value: String
    let caption: String
    let tone: RunWorkspaceTone
}

struct RunIssueLineModel: Identifiable, Equatable {
    let id: Int
    let text: String
    let tone: RunWorkspaceTone
}

struct RunWorkspaceLogLine: Identifiable, Equatable {
    let id: Int
    let text: String
}

struct RunPhaseTimelineEntry: Identifiable, Equatable {
    enum State: Equatable {
        case pending
        case current
        case complete
    }

    let phase: RunPhase
    let state: State

    var id: RunPhase { phase }
}

struct RunWorkspaceContext {
    var status: RunStatus
    var currentMode: RunMode?
    var currentTaskTitle: String
    var currentPhase: RunPhase?
    var progress: Double
    var metrics: RunMetrics
    var summary: RunSummary?
    var lastErrorMessage: String?
    var warningCount: Int
    var errorCount: Int
    var issueCount: Int
    var logEntries: [RunWorkspaceLogLine]
    var historyDestinationRoot: String
    var currentSourceRoot: String
    /// The folders behind a staged source; empty for a plain folder.
    var sourceFolders: [String]
    /// What Setup lists now, shown until a run names its own source.
    var setupSourceRoot: String
    var setupSourceFolders: [String]
    /// Destination the run was asked for, used when it ended before the engine
    /// resolved one (#81).
    var requestedDestinationRoot: String
    var canStartRun: Bool
    /// Why Setup's folders can't be previewed, when a listed one can't be reached.
    var blockedSourceMessage: String?
    var previewReviewIsStale: Bool
    /// A review change is still being saved; copying waits for it.
    var previewReviewHasPendingWrites: Bool
    var previewReviewSummary: PreviewReviewSummary
    var previewReviewPath: String?
    /// Active source file URL during the transfer phase. Drives the
    /// NowCopyingCard's live QuickLook thumbnail; `nil` outside copy.
    var currentFileURL: URL?
    /// The user asked to stop and the engine has not finished stopping yet.
    var isCancelling: Bool
    /// Edited-version counts when this run belongs to a Photos import that ran
    /// with "Include edited versions"; nil for every other run.
    var photosEditedVersionCounts: PhotosImportEditedVersionCounts?
    /// Free organize copies left on this device's allowance; nil when the
    /// allowance does not apply or is not known (FRX C-07).
    var organizeAllowanceRemaining: Int?
    /// The run was limited to a confirmed free test batch. A batch that
    /// reduces to nothing finishes as `.nothingToCopy` with only a warning, so
    /// this is the one signal that says the library is not "up to date".
    var usedFreeTestBatch: Bool
    /// The run puts back an earlier layout change instead of making one.
    var undoesLayoutChange: Bool

    init(
        status: RunStatus,
        currentMode: RunMode?,
        currentTaskTitle: String,
        currentPhase: RunPhase?,
        progress: Double,
        metrics: RunMetrics,
        summary: RunSummary?,
        lastErrorMessage: String?,
        warningCount: Int,
        errorCount: Int,
        issueCount: Int,
        logEntries: [RunWorkspaceLogLine],
        historyDestinationRoot: String,
        currentSourceRoot: String,
        canStartRun: Bool,
        previewReviewIsStale: Bool = false,
        previewReviewSummary: PreviewReviewSummary = PreviewReviewSummary(),
        previewReviewPath: String? = nil,
        currentFileURL: URL? = nil,
        isCancelling: Bool = false,
        photosEditedVersionCounts: PhotosImportEditedVersionCounts? = nil,
        organizeAllowanceRemaining: Int? = nil,
        usedFreeTestBatch: Bool = false,
        requestedDestinationRoot: String = "",
        previewReviewHasPendingWrites: Bool = false,
        sourceFolders: [String] = [],
        blockedSourceMessage: String? = nil,
        setupSourceRoot: String = "",
        setupSourceFolders: [String] = [],
        undoesLayoutChange: Bool = false
    ) {
        self.status = status
        self.currentMode = currentMode
        self.currentTaskTitle = currentTaskTitle
        self.currentPhase = currentPhase
        self.progress = progress
        self.metrics = metrics
        self.summary = summary
        self.lastErrorMessage = lastErrorMessage
        self.warningCount = warningCount
        self.errorCount = errorCount
        self.issueCount = issueCount
        self.logEntries = logEntries
        self.historyDestinationRoot = historyDestinationRoot
        self.currentSourceRoot = currentSourceRoot
        self.sourceFolders = sourceFolders
        self.setupSourceRoot = setupSourceRoot
        self.setupSourceFolders = setupSourceFolders
        self.canStartRun = canStartRun
        self.blockedSourceMessage = blockedSourceMessage
        self.previewReviewIsStale = previewReviewIsStale
        self.previewReviewHasPendingWrites = previewReviewHasPendingWrites
        self.previewReviewSummary = previewReviewSummary
        self.previewReviewPath = previewReviewPath
        self.currentFileURL = currentFileURL
        self.isCancelling = isCancelling
        self.photosEditedVersionCounts = photosEditedVersionCounts
        self.organizeAllowanceRemaining = organizeAllowanceRemaining
        self.usedFreeTestBatch = usedFreeTestBatch
        self.undoesLayoutChange = undoesLayoutChange
        self.requestedDestinationRoot = requestedDestinationRoot
    }
}

/// What the preview says about the free limit (FRX C-07).
enum RunFreeCopyState: Equatable {
    case notMetered
    case fits(remaining: Int)
    case overAllowance(remaining: Int, planned: Int, options: [FreeMonthOption], suggested: FreeMonthOption?)
    case spent(planned: Int)
}

enum RunNextStep: Equatable {
    case findDuplicates(setAsideCount: Int)
}

struct RunWorkspaceModel {
    let context: RunWorkspaceContext

    @MainActor
    init(
        runSessionStore: RunSessionStore,
        runLogStore: RunLogStore,
        historyStore: HistoryStore,
        canStartRun: Bool,
        previewReviewStore: PreviewReviewStore? = nil,
        photosEditedVersionCounts: PhotosImportEditedVersionCounts? = nil,
        organizeAllowanceRemaining: Int? = nil,
        blockedSourceMessage: String? = nil,
        setupSourceRoot: String = "",
        setupSourceFolders: [String] = []
    ) {
        self.init(
            context: RunWorkspaceContext(
                status: runSessionStore.status,
                currentMode: runSessionStore.currentMode,
                currentTaskTitle: runSessionStore.currentTaskTitle,
                currentPhase: runSessionStore.currentPhase,
                progress: runSessionStore.progress,
                metrics: runSessionStore.metrics,
                summary: runSessionStore.summary,
                lastErrorMessage: runSessionStore.lastErrorMessage,
                warningCount: runLogStore.warningCount,
                errorCount: runLogStore.errorCount,
                issueCount: runSessionStore.issueCount,
                logEntries: Array(runLogStore.entries).map { entry in
                    RunWorkspaceLogLine(id: entry.id, text: entry.text)
                },
                historyDestinationRoot: historyStore.destinationRoot,
                currentSourceRoot: runSessionStore.lastPreflight?.resolvedSourcePath
                    ?? runSessionStore.lastPreflight?.configuration.sourcePath
                    ?? runSessionStore.requestedConfiguration?.sourcePath
                    ?? "",
                canStartRun: canStartRun,
                previewReviewIsStale: previewReviewStore?.isStale ?? false,
                previewReviewSummary: previewReviewStore?.summary ?? PreviewReviewSummary(),
                previewReviewPath: runSessionStore.summary?.artifacts.previewReviewPath,
                currentFileURL: runSessionStore.currentFileURL,
                isCancelling: runSessionStore.isCancelling,
                photosEditedVersionCounts: photosEditedVersionCounts,
                organizeAllowanceRemaining: organizeAllowanceRemaining,
                usedFreeTestBatch: runSessionStore.runUsedFreeTestBatch,
                requestedDestinationRoot: runSessionStore.requestedConfiguration?.destinationPath ?? "",
                previewReviewHasPendingWrites: previewReviewStore?.hasPendingWrites ?? false,
                sourceFolders: runSessionStore.requestedSourceFolders,
                blockedSourceMessage: blockedSourceMessage,
                setupSourceRoot: setupSourceRoot,
                setupSourceFolders: setupSourceFolders,
                undoesLayoutChange: runSessionStore.runUndoesLayoutChange
            )
        )
    }

    init(context: RunWorkspaceContext) {
        self.context = context
    }

    var previewHeadline: RunPreviewHeadline {
        RunPreviewHeadline(
            metrics: context.metrics,
            review: context.previewReviewSummary,
            isStale: context.previewReviewIsStale
        )
    }

    /// "N edited photos will also be saved", in the preview of a Photos import.
    var photosEditedPreviewLine: String? {
        guard context.status == .dryRunFinished else { return nil }
        return PhotosImportEditsSummaryText.previewLine(for: context.photosEditedVersionCounts)
    }

    /// Originals / edited versions / could-not-save lines, in the summary of a
    /// finished Photos import run.
    var photosEditedSummaryLines: [String] {
        guard context.status == .finished else { return [] }
        return PhotosImportEditsSummaryText.lines(for: context.photosEditedVersionCounts)
    }

    /// Final totals outrank the last progress sample: the engine's summary is
    /// what actually happened, including files that failed or were reduced by
    /// revalidation.
    var outcomeMetrics: RunMetrics { context.summary?.metrics ?? context.metrics }

    /// Nil when the undo removed something, or when some copies could not be
    /// checked, which has its own wording (D-FAA-197).
    var undoProblem: RunUndoProblem? {
        if context.status == .failed, stopReason == .undoDestinationUnreachable {
            return .destinationUnreachable
        }
        let metrics = outcomeMetrics
        guard context.status == .reverted, metrics.unavailableCount == 0, metrics.revertedCount == 0 else { return nil }
        if metrics.skippedCount > 0 { return .nothingRemoved }
        return metrics.missingCount > 0 ? .alreadyGone : nil
    }

    /// Nil unless a layout change or its undo has finished.
    var layoutResult: RunLayoutResult? {
        guard context.status == .reorganized else { return nil }
        let metrics = outcomeMetrics
        let left = metrics.skippedCount + metrics.failedCount
        if metrics.movedCount == 0, left > 0 || context.undoesLayoutChange { return .nothingMoved }
        guard context.undoesLayoutChange else { return .updated }
        return left > 0 ? .undoUnfinished : .undone
    }

    private var layoutUndoMessage: String {
        let metrics = outcomeMetrics
        let movedBack = PluralPhrases.filesMovedBack(metrics.movedCount)
        let left = metrics.skippedCount + metrics.failedCount
        return left > 0 ? movedBack + " " + PluralPhrases.filesNotMovedBack(left) : movedBack
    }

    private var layoutNothingMovedMessage: String {
        context.undoesLayoutChange
            ? String(localized: "No files were moved back. They were changed or moved after the layout change, or it was already undone.", bundle: .module)
            : String(localized: "No files were moved into the new layout. See Problems for why.", bundle: .module)
    }

    private var nothingRemovedMessage: String {
        String(localized: "No copies were removed. They were changed after the copy, or the folder was renamed or moved. If you renamed or moved it, change it back and choose Undo again.", bundle: .module)
    }

    private var copiesAlreadyGoneMessage: String {
        String(localized: "The copies in that receipt are no longer there, so there was nothing to remove.", bundle: .module)
    }

    /// What a finished undo did, in the counts the revert reported.
    private var undoResultMessage: String {
        let metrics = outcomeMetrics
        let removed = PluralPhrases.copiesRemoved(metrics.revertedCount)
        guard metrics.skippedCount > 0 else { return removed }
        return removed + " " + PluralPhrases.copiesKeptByUndo(metrics.skippedCount)
    }

    /// An undo that must be repeated still says what it did remove.
    private var undoUnfinishedMessage: String {
        let metrics = outcomeMetrics
        let unchecked = PluralPhrases.copiesCouldNotBeChecked(metrics.unavailableCount)
        guard metrics.revertedCount > 0 else { return unchecked }
        return PluralPhrases.copiesRemoved(metrics.revertedCount) + " " + unchecked
    }

    var hasOutcomeIssues: Bool {
        outcomeMetrics.failedCount > 0 || outcomeMetrics.errorCount > 0
            || outcomeMetrics.hashErrorCount > 0 || context.issueCount > 0
    }

    /// What the "Stopping…" hero says. Only a copy writes a receipt and leaves
    /// copied files behind; a preview copies nothing, and undo and reorganize
    /// have their own leftovers.
    private func stoppingMessage(for mode: RunMode) -> String {
        switch mode {
        case .preview:
            return String(localized: "Waiting for Chronoframe to stop. Your originals are not changed and nothing has been copied.", bundle: .module)
        case .revert:
            return String(localized: "Waiting for Chronoframe to stop. Your originals are not changed. Copies already undone stay undone.", bundle: .module)
        case .reorganize:
            return String(localized: "Waiting for Chronoframe to stop. Your originals are not changed. Files already moved stay where they are.", bundle: .module)
        case .transfer:
            return String(localized: "Waiting for Chronoframe to stop and save its receipt. Your originals are not changed. Files already copied stay in place.", bundle: .module)
        }
    }

    /// A `.nothingToCopy` run says "Already up to date" only when files were
    /// found in the library and nothing went wrong. An empty source, a free test
    /// batch whose files moved (a warning, not an error), or a run with
    /// problems all end here too and must not claim that.
    var nothingToCopyIsNotUpToDate: Bool {
        hasOutcomeIssues || context.usedFreeTestBatch || outcomeMetrics.alreadyInDestinationCount == 0
    }

    /// Evaluated only for a ready, current preview with something to copy; every
    /// other situation is `.notMetered` so the hero stays as it was.
    var freeCopyState: RunFreeCopyState {
        guard context.status == .dryRunFinished,
              context.metrics.plannedCount > 0,
              !context.previewReviewIsStale,
              let remaining = context.organizeAllowanceRemaining
        else { return .notMetered }

        let planned = context.metrics.plannedCount
        if remaining <= 0 { return .spent(planned: planned) }
        if planned <= remaining { return .fits(remaining: remaining) }

        let options = FreeMonthBatchPlanner.options(
            newFilesByMonth: context.metrics.newFilesByMonth,
            remaining: remaining
        )
        return .overAllowance(
            remaining: remaining,
            planned: planned,
            options: options,
            suggested: FreeMonthBatchPlanner.suggestedOption(options)
        )
    }

    /// The extra line under the preview headline when the plan is over the free
    /// limit; nil when the limit is not in play.
    var freeCopyLine: String? {
        RunFreeCopyText.line(for: freeCopyState)
    }

    /// Files were found and none of them needs copying.
    var foundFilesButPlansNoCopy: Bool {
        context.metrics.plannedCount == 0
            && (context.metrics.discoveredCount > 0 || context.metrics.alreadyInDestinationCount > 0)
    }

    /// A current preview whose files are all in the library already. A file that
    /// could not be read may be new, so it rules this out.
    private var previewIsUpToDate: Bool {
        foundFilesButPlansNoCopy
            && !context.previewReviewIsStale
            && context.metrics.alreadyInDestinationCount > 0
            && max(context.metrics.hashErrorCount, context.previewReviewSummary.hashErrorCount) == 0
    }

    private var previewPrimaryAction: RunHeroPrimaryAction {
        // Nothing to copy: Start Copying could only stay off, so lead to the
        // full list, or to other folders when nothing was found (#89).
        if context.metrics.plannedCount == 0, !context.previewReviewIsStale {
            return foundFilesButPlansNoCopy ? .seeEveryFile : .setup
        }
        switch freeCopyState {
        case .notMetered, .fits:
            return .transfer
        case let .overAllowance(_, _, _, suggested):
            return suggested == nil ? .unlockEverything : .freeMonthCopy
        case .spent:
            return .unlockEverything
        }
    }

    var heroState: RunHeroState {
        switch context.status {
        case .idle:
            if !context.canStartRun, let blocked = context.blockedSourceMessage {
                return RunHeroState(
                    title: String(localized: "Folder can't be reached", bundle: .module),
                    message: blocked,
                    badgeTitle: String(localized: "Not started", bundle: .module),
                    badgeSymbol: "exclamationmark.triangle",
                    heroSymbol: "eye",
                    tone: .idle,
                    primaryAction: .setup
                )
            }
            // Setup has folders and nothing blocks them, so only the destination is missing.
            if !context.canStartRun, !context.setupSourceRoot.isEmpty {
                return RunHeroState(
                    title: String(localized: "Choose a destination", bundle: .module),
                    message: String(localized: "Your folders are chosen. Add a destination, then come back here to preview and copy.", bundle: .module),
                    badgeTitle: String(localized: "Not started", bundle: .module),
                    badgeSymbol: "circle.dashed",
                    heroSymbol: "eye",
                    tone: .idle,
                    primaryAction: .setup
                )
            }
            return RunHeroState(
                title: context.canStartRun ? String(localized: "Preview the plan first", bundle: .module) : String(localized: "Choose your folders first", bundle: .module),
                message: context.canStartRun
                    ? String(localized: "A preview copies nothing. It shows where every photo and video would go, so you can check before copying.", bundle: .module)
                    : String(localized: "Add the folders to organize and a destination, then come back here to preview and copy.", bundle: .module),
                badgeTitle: String(localized: "Not started", bundle: .module),
                badgeSymbol: "circle.dashed",
                heroSymbol: "eye",
                tone: context.canStartRun ? .ready : .idle,
                primaryAction: context.canStartRun ? .preview : .setup
            )

        case .preflighting:
            return RunHeroState(
                title: String(localized: "Getting ready", bundle: .module),
                message: String(localized: "Chronoframe is checking your folders before it starts.", bundle: .module),
                badgeTitle: String(localized: "Preparing", bundle: .module),
                badgeSymbol: "clock.arrow.circlepath",
                heroSymbol: "clock.arrow.circlepath",
                tone: .ready,
                primaryAction: nil
            )

        case .running:
            let mode = context.currentMode ?? .transfer
            if context.isCancelling {
                return RunHeroState(
                    title: String(localized: "Stopping…", bundle: .module),
                    message: stoppingMessage(for: mode),
                    badgeTitle: String(localized: "Stopping…", bundle: .module),
                    badgeSymbol: "arrow.triangle.2.circlepath",
                    heroSymbol: "bolt.horizontal.circle",
                    tone: .active,
                    primaryAction: .cancel
                )
            }
            if mode == .revert || mode == .reorganize {
                let trimmedTask = context.currentTaskTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                let reorganizeTitle = trimmedTask.isEmpty
                    ? String(localized: "Moving files", bundle: .module)
                    : context.currentTaskTitle
                return RunHeroState(
                    title: mode == .revert ? String(localized: "Undoing the copy", bundle: .module) : reorganizeTitle,
                    message: String(localized: "You can keep using your Mac. Your originals are not changed.", bundle: .module),
                    badgeTitle: mode == .revert ? String(localized: "Undoing", bundle: .module) : String(localized: "Moving files", bundle: .module),
                    badgeSymbol: "arrow.triangle.2.circlepath",
                    heroSymbol: "bolt.horizontal.circle",
                    tone: .active,
                    primaryAction: .cancel
                )
            }
            return RunHeroState(
                title: mode == .preview ? String(localized: "Building the preview", bundle: .module) : String(localized: "Copying your photos", bundle: .module),
                message: mode == .preview
                    ? String(localized: "Your originals are never changed and nothing is copied yet. You can keep using your Mac.", bundle: .module)
                    : String(localized: "You can keep using your Mac. Originals are only read, never changed.", bundle: .module),
                badgeTitle: mode == .preview ? String(localized: "Previewing", bundle: .module) : String(localized: "Copying", bundle: .module),
                badgeSymbol: "arrow.triangle.2.circlepath",
                heroSymbol: "bolt.horizontal.circle",
                tone: .active,
                primaryAction: .cancel
            )

        case .dryRunFinished:
            return RunHeroState(
                title: previewIsUpToDate
                    ? String(localized: "Already up to date", bundle: .module)
                    : String(localized: "Preview ready", bundle: .module),
                message: previewHeadline.sentence,
                badgeTitle: previewIsUpToDate
                    ? String(localized: "Up to date", bundle: .module)
                    : String(localized: "Preview ready", bundle: .module),
                badgeSymbol: "checkmark.circle.fill",
                heroSymbol: "doc.text.magnifyingglass",
                tone: .ready,
                primaryAction: previewPrimaryAction
            )

        case .finished where hasOutcomeIssues:
            let failed = outcomeMetrics.failedCount
            let copied = outcomeMetrics.copiedCount
            let message = failed > 0
                ? String(localized: "\(String(CountText.string(copied))) copied, \(String(CountText.string(failed))) could not be copied. Your originals were not changed. See Problems for details.", bundle: .module)
                : String(localized: "\(String(CountText.string(copied))) copied, but Chronoframe reported problems. Your originals were not changed. See Problems for details.", bundle: .module)
            return RunHeroState(
                title: String(localized: "Copy finished with problems", bundle: .module),
                message: message,
                badgeTitle: String(localized: "Needs attention", bundle: .module),
                badgeSymbol: "exclamationmark.triangle.fill",
                heroSymbol: "exclamationmark.triangle.fill",
                tone: .warning,
                primaryAction: .showIssues
            )

        case .finished:
            let copied = context.metrics.copiedCount
            let sidecars = min(max(0, context.metrics.copiedCompanionCount), copied)
            let message: String
            if sidecars > 0 {
                message = String(
                    format: AppLocalization.string("%1$@, %2$@ are in your organized library. Your originals were not changed.", bundle: .module),
                    PluralPhrases.photosAndVideos(copied - sidecars),
                    PluralPhrases.sidecarFiles(sidecars)
                )
            } else {
                let subject = copied == 1 ? String(localized: "1 photo or video is", bundle: .module) : String(localized: "\(String(CountText.string(copied))) photos and videos are", bundle: .module)
                message = String(localized: "\(String(subject)) in your organized library. Your originals were not changed.", bundle: .module)
            }
            return RunHeroState(
                title: String(localized: "Copy complete", bundle: .module),
                message: message,
                badgeTitle: String(localized: "Done", bundle: .module),
                badgeSymbol: "checkmark.circle.fill",
                heroSymbol: "checkmark.circle.fill",
                tone: .success,
                primaryAction: .openDestination
            )

        case .nothingToCopy where nothingToCopyIsNotUpToDate:
            // "Already up to date" is only true when files were found in the
            // library and nothing went wrong. A free test batch whose files
            // moved, an empty source, or a run with problems all end here too.
            let needsAttention = hasOutcomeIssues || context.usedFreeTestBatch
            let message: String
            if context.usedFreeTestBatch {
                message = String(localized: "The files in that batch have moved or changed, so nothing was copied. Your originals were not changed. See Problems for why.", bundle: .module)
            } else if hasOutcomeIssues {
                message = String(localized: "Chronoframe copied nothing this time. Your originals were not changed. See Problems for why.", bundle: .module)
            } else {
                message = String(localized: "Chronoframe found nothing to copy. Your originals were not changed.", bundle: .module)
            }
            return RunHeroState(
                title: String(localized: "Nothing was copied", bundle: .module),
                message: message,
                badgeTitle: String(localized: "Nothing copied", bundle: .module),
                badgeSymbol: "info.circle.fill",
                heroSymbol: "info.circle.fill",
                tone: needsAttention ? .warning : .ready,
                primaryAction: needsAttention ? .showIssues : .openDestination
            )

        case .nothingToCopy:
            return RunHeroState(
                title: String(localized: "Already up to date", bundle: .module),
                message: String(localized: "Everything in these folders is already in your organized library. Nothing was copied.", bundle: .module),
                badgeTitle: String(localized: "Up to date", bundle: .module),
                badgeSymbol: "checkmark.seal.fill",
                heroSymbol: "checkmark.seal.fill",
                tone: .success,
                primaryAction: .openDestination
            )

        case .cancelled:
            return RunHeroState(
                title: String(localized: "Stopped", bundle: .module),
                message: String(localized: "Chronoframe stopped before finishing. Files already copied stay in place and your originals were not changed. Preview again when you are ready.", bundle: .module),
                badgeTitle: String(localized: "Stopped", bundle: .module),
                badgeSymbol: "pause.circle.fill",
                heroSymbol: "pause.circle.fill",
                tone: .warning,
                primaryAction: context.canStartRun ? .preview : .setup
            )

        case .failed where undoProblem == .destinationUnreachable:
            return RunHeroState(
                title: String(localized: "Undo not finished", bundle: .module),
                message: context.lastErrorMessage ?? "",
                badgeTitle: String(localized: "Needs attention", bundle: .module),
                badgeSymbol: "exclamationmark.triangle.fill",
                heroSymbol: "exclamationmark.triangle.fill",
                tone: .warning,
                primaryAction: .showIssues
            )

        case .failed:
            return RunHeroState(
                title: String(localized: "Something needs attention", bundle: .module),
                message: context.lastErrorMessage ?? String(localized: "Chronoframe could not finish. Your originals were not changed. Check that both folders are available, then try again.", bundle: .module),
                badgeTitle: String(localized: "Needs attention", bundle: .module),
                badgeSymbol: "exclamationmark.octagon.fill",
                heroSymbol: "exclamationmark.triangle.fill",
                tone: .danger,
                // A refused destination is fixed by choosing another folder.
                primaryAction: stopReason == .destinationRefused ? .setup : .showIssues
            )

        case .reverted where outcomeMetrics.unavailableCount > 0:
            // Some copies could not be checked (the drive or folder can't be
            // reached). An undo that must be repeated is not complete, and
            // the message never says they were removed (D-FAA-113, D-FAA-197).
            return RunHeroState(
                title: String(localized: "Undo not finished", bundle: .module),
                message: undoUnfinishedMessage,
                badgeTitle: String(localized: "Needs attention", bundle: .module),
                badgeSymbol: "exclamationmark.triangle.fill",
                heroSymbol: "exclamationmark.triangle.fill",
                tone: .warning,
                primaryAction: .openDestination
            )

        case .reverted where undoProblem == .nothingRemoved:
            return RunHeroState(
                title: String(localized: "Nothing was removed", bundle: .module),
                message: nothingRemovedMessage,
                badgeTitle: String(localized: "Needs attention", bundle: .module),
                badgeSymbol: "exclamationmark.triangle.fill",
                heroSymbol: "exclamationmark.triangle.fill",
                tone: .warning,
                primaryAction: .openDestination
            )

        case .reverted where undoProblem == .alreadyGone:
            return RunHeroState(
                title: String(localized: "Nothing to undo", bundle: .module),
                message: copiesAlreadyGoneMessage,
                badgeTitle: String(localized: "Empty", bundle: .module),
                badgeSymbol: "tray",
                heroSymbol: "tray",
                tone: .ready,
                primaryAction: .openDestination
            )

        case .reverted:
            return RunHeroState(
                title: String(localized: "Undo complete", bundle: .module),
                message: undoResultMessage,
                badgeTitle: String(localized: "Undone", bundle: .module),
                badgeSymbol: "arrow.uturn.backward.circle.fill",
                heroSymbol: "arrow.uturn.backward.circle.fill",
                tone: .success,
                primaryAction: .openDestination
            )

        case .revertEmpty:
            return RunHeroState(
                title: String(localized: "Nothing to undo", bundle: .module),
                message: String(localized: "That receipt lists no copies.", bundle: .module),
                badgeTitle: String(localized: "Empty", bundle: .module),
                badgeSymbol: "tray",
                heroSymbol: "tray",
                tone: .ready,
                primaryAction: .openDestination
            )

        case .reorganized where layoutResult == .nothingMoved:
            return RunHeroState(
                title: String(localized: "Nothing was moved", bundle: .module),
                message: layoutNothingMovedMessage,
                badgeTitle: String(localized: "Needs attention", bundle: .module),
                badgeSymbol: "exclamationmark.triangle.fill",
                heroSymbol: "exclamationmark.triangle.fill",
                tone: .warning,
                primaryAction: problemCount > 0 ? .showIssues : .openDestination
            )

        case .reorganized where layoutResult == .undoUnfinished:
            return RunHeroState(
                title: String(localized: "Undo not finished", bundle: .module),
                message: layoutUndoMessage,
                badgeTitle: String(localized: "Needs attention", bundle: .module),
                badgeSymbol: "exclamationmark.triangle.fill",
                heroSymbol: "exclamationmark.triangle.fill",
                tone: .warning,
                primaryAction: .showIssues
            )

        case .reorganized where layoutResult == .undone:
            return RunHeroState(
                title: String(localized: "Layout change undone", bundle: .module),
                message: layoutUndoMessage,
                badgeTitle: String(localized: "Undone", bundle: .module),
                badgeSymbol: "arrow.uturn.backward.circle.fill",
                heroSymbol: "arrow.uturn.backward.circle.fill",
                tone: .success,
                primaryAction: .openDestination
            )

        case .reorganized:
            return RunHeroState(
                title: String(localized: "Layout updated", bundle: .module),
                message: String(localized: "Chronoframe moved the files in your organized library into the new folder layout.", bundle: .module),
                badgeTitle: String(localized: "Updated", bundle: .module),
                badgeSymbol: "rectangle.3.offgrid.fill",
                heroSymbol: "rectangle.3.offgrid.fill",
                tone: .success,
                primaryAction: .openDestination
            )

        case .nothingToReorganize:
            return RunHeroState(
                title: String(localized: "Layout already matches", bundle: .module),
                message: String(localized: "Every file is already in the chosen layout. Nothing was moved.", bundle: .module),
                badgeTitle: String(localized: "Up to date", bundle: .module),
                badgeSymbol: "checkmark.seal.fill",
                heroSymbol: "checkmark.seal.fill",
                tone: .success,
                primaryAction: .openDestination
            )
        }
    }

    var showsProgressSurface: Bool {
        context.currentPhase != nil || context.status == .running
    }

    /// True when no run has ever completed and the session is idle —
    /// used to replace empty placeholder sections with onboarding copy.
    var isBlankIdle: Bool {
        context.status == .idle && context.metrics.discoveredCount == 0
    }

    var progressAccessibilityValue: String {
        if context.status == .running
            && context.progress == 0
            && context.currentPhase != nil
            && context.currentPhase != .copy {
            return String(localized: "Scanning", bundle: .module)
        }
        return "\(Int(context.progress * 100))%"
    }

    var destinationRoot: String? {
        let destination = context.summary?.artifacts.destinationRoot ?? context.historyDestinationRoot
        if !destination.isEmpty { return destination }
        return context.requestedDestinationRoot.isEmpty ? nil : context.requestedDestinationRoot
    }

    var destinationSummaryValue: String {
        destinationRoot ?? String(localized: "Your destination will appear here once you choose one.", bundle: .module)
    }

    var sourceRoot: String? {
        let source = context.currentSourceRoot.isEmpty ? context.setupSourceRoot : context.currentSourceRoot
        return source.isEmpty ? nil : source
    }

    var sourceSummaryValue: String {
        let folders = context.currentSourceRoot.isEmpty ? context.setupSourceFolders : context.sourceFolders
        return sourceRoot.map { SourceFolderText.text(sourcePath: $0, folders: folders) }
            ?? String(localized: "Your folders will appear here once you choose them.", bundle: .module)
    }

    /// The one number "Problems" means everywhere (ticker, tab, tile, summary
    /// lines): every warning, plus the larger of the logged errors and the
    /// file-level issues the engine counted. An error line and the file-level
    /// issue behind it are the same problem, so they are not added together.
    var problemCount: Int {
        context.warningCount + max(context.errorCount, context.issueCount)
    }

    var warningCountText: String { CountText.string(context.warningCount) }
    var errorCountText: String { CountText.string(context.errorCount) }
    var problemCountText: String { CountText.string(problemCount) }

    /// Label under the ticker's "to copy" figure. "Found" counts photos and
    /// videos, while the plan also counts the sidecar files copied with them,
    /// so the label says how many of the files those are
    /// (chronoframe-planning#135). Display only: the metrics are unchanged.
    var toCopyTickerLabel: String { Self.toCopyTickerLabel(metrics: context.metrics) }

    static func toCopyTickerLabel(metrics: RunMetrics, locale: Locale = .current, bundle: Bundle = .module) -> String {
        let sidecars = min(max(0, metrics.plannedCompanionCount), metrics.plannedCount)
        guard sidecars > 0 else { return AppLocalization.string("to copy", bundle: bundle) }
        return AppLocalization.format(
            "to copy, incl. %@",
            PluralPhrases.sidecarFiles(sidecars, locale: locale, bundle: bundle),
            bundle: bundle
        )
    }

    var issueSummaryValue: String {
        let warningCount = context.warningCount
        let errorCount = context.errorCount
        // File-level issues with no matching error line; the rest are already
        // counted as errors.
        let issueCount = max(0, context.issueCount - errorCount)
        if problemCount == 0 {
            return String(localized: "No problems reported", bundle: .module)
        }
        var parts: [String] = []
        if warningCount > 0 {
            parts.append(warningCount == 1
                ? String(localized: "1 warning", bundle: .module)
                : String(localized: "\(String(CountText.string(warningCount))) warnings", bundle: .module))
        }
        if errorCount > 0 {
            parts.append(errorCount == 1
                ? String(localized: "1 error", bundle: .module)
                : String(localized: "\(String(CountText.string(errorCount))) errors", bundle: .module))
        }
        if issueCount > 0 {
            parts.append(issueCount == 1
                ? String(localized: "1 other problem", bundle: .module)
                : String(localized: "\(String(CountText.string(issueCount))) other problems", bundle: .module))
        }
        return parts.joined(separator: ", ")
    }

    /// Value of the hero's "Now" line. An empty or idle task reads as "Not started".
    var nowSummaryValue: String {
        // The engine's "Undo complete" would contradict the hero (D-FAA-197).
        // So would "Reorganize undone" when nothing, or not everything, was moved.
        if undoProblem != nil || (context.status == .reverted && outcomeMetrics.unavailableCount > 0)
            || layoutNeedsAttention {
            return heroState.title
        }
        let task = context.currentTaskTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if task.isEmpty || task.caseInsensitiveCompare("Idle") == .orderedSame {
            return String(localized: "Not started", bundle: .module)
        }
        return task
    }

    private var layoutNeedsAttention: Bool {
        layoutResult == .nothingMoved || layoutResult == .undoUnfinished
    }

    var issueTone: RunWorkspaceTone {
        if context.errorCount > 0 || context.issueCount > 0 {
            return .danger
        }
        if context.warningCount > 0 {
            return .warning
        }
        return .success
    }

    var warningTone: RunWorkspaceTone {
        context.warningCount > 0 ? .warning : .muted
    }

    var errorTone: RunWorkspaceTone {
        context.errorCount > 0 ? .danger : .muted
    }

    var speedSummaryValue: String {
        context.metrics.speedMBps > 0 ? String(format: "%.1f MB/s", context.metrics.speedMBps) : "—"
    }

    var etaSummaryValue: String {
        formattedETA(context.metrics.etaSeconds)
    }

    var showsCopyProgressDetails: Bool {
        context.currentPhase == .copy || context.metrics.copiedCount > 0
    }

    var fileProgressSummaryValue: String {
        let total = max(context.metrics.plannedCount, 0)
        let copied = max(context.metrics.copiedCount, 0)
        guard total > 0 else {
            return copied > 0 ? String(localized: "\(String(CountText.string(copied))) files copied", bundle: .module) : String(localized: "Getting ready to copy", bundle: .module)
        }

        let percent = min(100, max(0, Int((Double(copied) / Double(total) * 100).rounded())))
        return String(localized: "\(String(CountText.string(copied))) of \(String(CountText.string(total))) files · \(String(percent))%", bundle: .module)
    }

    var byteProgressSummaryValue: String {
        guard context.metrics.bytesTotal > 0 else {
            return String(localized: "Measuring", bundle: .module)
        }

        return String(localized: "\(String(ByteSizeText.string(context.metrics.bytesCopied))) of \(String(ByteSizeText.string(context.metrics.bytesTotal)))", bundle: .module)
    }

    /// Value of the "Rate" line, or nil when there is nothing true to say:
    /// no average is kept for a run that has ended (chronoframe-planning#134).
    var throughputSummaryValue: String? {
        let speed = speedSummaryValue
        let eta = etaSummaryValue
        if speed == "—", eta == "—" {
            switch context.status {
            case .reverted where outcomeMetrics.unavailableCount > 0 || undoProblem == .nothingRemoved:
                return String(localized: "Needs attention", bundle: .module)
            case .reorganized where layoutNeedsAttention:
                return String(localized: "Needs attention", bundle: .module)
            case .finished where hasOutcomeIssues:
                return String(localized: "Needs attention", bundle: .module)
            case .nothingToCopy where hasOutcomeIssues || context.usedFreeTestBatch:
                return String(localized: "Needs attention", bundle: .module)
            case .finished, .nothingToCopy, .reverted, .reorganized:
                return String(localized: "Done", bundle: .module)
            case .running where context.currentPhase == .copy && context.progress >= 1:
                // Every file is done; the receipt is still being written.
                return String(localized: "Finishing…", bundle: .module)
            case .running, .preflighting:
                return String(localized: "Starting…", bundle: .module)
            case .idle, .dryRunFinished, .revertEmpty, .nothingToReorganize, .cancelled, .failed:
                return nil
            }
        }
        if eta == "—" {
            return speed
        }
        return "\(speed) · \(eta)"
    }

    /// The stages a run of this kind goes through, in order. A copy never
    /// enters undo or layout change, and those have one stage each.
    private var runStages: [RunPhase] {
        let planning: [RunPhase] = [.discovery, .sourceHashing, .destinationIndexing, .classification]
        switch context.currentMode ?? .transfer {
        case .preview: return planning
        case .transfer: return planning + [.copy]
        case .revert: return [.revert]
        case .reorganize: return [.reorganize]
        }
    }

    /// Whether the run got all the way through. A failed or stopped run shows
    /// where it stopped, and so does an undo that has to be repeated or that
    /// removed nothing.
    private var endedSuccessfully: Bool {
        switch context.status {
        case .dryRunFinished, .finished, .nothingToCopy, .revertEmpty, .nothingToReorganize:
            return true
        case .reorganized:
            return !layoutNeedsAttention
        case .reverted:
            return outcomeMetrics.unavailableCount == 0 && undoProblem != .nothingRemoved
        case .idle, .preflighting, .running, .cancelled, .failed:
            return false
        }
    }

    var phaseEntries: [RunPhaseTimelineEntry] {
        let order = RunPhase.allCases
        let currentIndex = context.currentPhase.flatMap { order.firstIndex(of: $0) }
        return runStages.map { phase in
            let state: RunPhaseTimelineEntry.State
            if endedSuccessfully {
                state = .complete
            } else if let currentIndex, let phaseIndex = order.firstIndex(of: phase), phaseIndex <= currentIndex {
                state = phaseIndex < currentIndex ? .complete : .current
            } else {
                state = .pending
            }
            return RunPhaseTimelineEntry(phase: phase, state: state)
        }
    }

    /// What VoiceOver reads for the stage strip.
    var phaseStripAccessibilityValue: String {
        let entries = phaseEntries
        return TimelinePlurals.phasesComplete(entries.filter { $0.state == .complete }.count, of: entries.count)
    }

    var phaseStripTooltip: String {
        let entries = phaseEntries
        let complete = entries.filter { $0.state == .complete }.map { $0.phase.displayTitle }
        let current = entries.filter { $0.state == .current }.map { $0.phase.displayTitle }
        let pending = entries.filter { $0.state == .pending }.map { $0.phase.displayTitle }

        func line(color: String, label: String, names: [String]) -> String {
            let joined = names.isEmpty ? String(localized: "none", bundle: .module) : names.joined(separator: ", ")
            return "\(color) · \(label) (\(names.count)): \(joined)"
        }

        return [
            String(localized: "Phase progress", bundle: .module),
            line(color: String(localized: "Green", bundle: .module), label: String(localized: "Complete", bundle: .module), names: complete),
            line(color: String(localized: "Yellow", bundle: .module), label: String(localized: "Current", bundle: .module), names: current),
            line(color: String(localized: "Gray", bundle: .module), label: String(localized: "Pending", bundle: .module), names: pending),
        ].joined(separator: "\n")
    }

    /// Undo and layout changes work inside the library: they have no source
    /// folder and date nothing (chronoframe-planning#96).
    private var worksOnlyInLibrary: Bool {
        context.currentMode == .revert || context.currentMode == .reorganize
    }

    /// A run that ended before any file was dated has nothing to chart, and
    /// "No dated files found" would blame the folders for it (#81).
    var showsTimeline: Bool {
        !worksOnlyInLibrary && !(context.status == .failed && context.metrics.dateHistogram.isEmpty)
    }

    var showsSourceLine: Bool { !worksOnlyInLibrary }

    /// An undo or a layout change copies nothing, so the copy counts would all
    /// read zero (chronoframe-planning#121, #170).
    var showsCopyTiles: Bool { !worksOnlyInLibrary }

    var showsPreviewReview: Bool {
        context.status == .dryRunFinished
    }

    /// Path of the copy's outcome record, when the engine wrote one.
    var outcomeRecordPath: String? {
        context.summary?.artifacts.outcomeRecordPath
    }

    /// "See Every File…" is offered only when there is a record to open.
    var showsSeeEveryFile: Bool {
        if let path = outcomeRecordPath, !path.isEmpty { return true }
        return false
    }

    /// A copy that failed has no Summary card, but when it still wrote a Copy
    /// Summary the Run screen offers the same "See Every File…" button.
    var showsSeeEveryFileAfterFailure: Bool {
        context.status == .failed && showsSeeEveryFile
    }

    var showsOutcomeSummary: Bool {
        switch context.status {
        case .finished, .nothingToCopy, .reverted, .reorganized, .nothingToReorganize:
            return true
        default:
            return false
        }
    }

    var nextStep: RunNextStep? {
        context.status == .finished && context.metrics.copiedCount > 0
            ? .findDuplicates(setAsideCount: context.metrics.duplicateCount)
            : nil
    }

    var nextStepBody: String {
        let setAside = context.metrics.duplicateCount
        let closing = String(localized: "Nothing is removed until you approve it.", bundle: .module)
        if setAside > 1 {
            return String(localized: "\(String(CountText.string(setAside))) exact copies were set aside in the Duplicate folder during this copy. Deduplicate checks the whole organized library, including look-alikes. \(String(closing))", bundle: .module)
        }
        if setAside == 1 {
            return String(localized: "1 exact copy was set aside in the Duplicate folder during this copy. Deduplicate checks the whole organized library, including look-alikes. \(String(closing))", bundle: .module)
        }
        return String(localized: "Deduplicate checks your organized library for exact copies and look-alikes. \(String(closing))", bundle: .module)
    }

    var outcomeSummaryMessage: String {
        switch context.status {
        case .finished:
            return String(localized: "Your originals were not changed. The report and the receipt for undoing this copy are in History.", bundle: .module)
        case .nothingToCopy where hasOutcomeIssues || context.usedFreeTestBatch:
            return String(localized: "Nothing was copied. See Problems for why.", bundle: .module)
        case .nothingToCopy where nothingToCopyIsNotUpToDate:
            return String(localized: "No files to copy were found.", bundle: .module)
        case .nothingToCopy:
            return String(localized: "Nothing needed copying.", bundle: .module)
        case .reverted where outcomeMetrics.unavailableCount > 0:
            return undoUnfinishedMessage
        case .reverted where undoProblem == .nothingRemoved:
            return nothingRemovedMessage
        case .reverted where undoProblem == .alreadyGone:
            return copiesAlreadyGoneMessage
        case .reverted:
            return undoResultMessage
        case .reorganized where layoutResult == .nothingMoved:
            return layoutNothingMovedMessage
        case .reorganized where layoutResult != .updated:
            return layoutUndoMessage
        case .reorganized:
            return String(localized: "Files were moved into the chosen layout and a receipt was saved.", bundle: .module)
        case .nothingToReorganize:
            return String(localized: "The library already matches the chosen layout.", bundle: .module)
        default:
            return ""
        }
    }

    var canStartTransferFromPreview: Bool {
        Self.canStartCopying(
            plannedCount: context.metrics.plannedCount,
            canStartRun: context.canStartRun,
            previewIsStale: context.previewReviewIsStale || context.previewReviewHasPendingWrites
        )
    }

    /// The one rule for the Start Copying button and the menu command (#89).
    static func canStartCopying(plannedCount: Int, canStartRun: Bool, previewIsStale: Bool) -> Bool {
        CommandEnablement.canStartCopying(
            plannedCount: plannedCount, hasFolders: canStartRun, previewIsStale: previewIsStale
        )
    }

    var previewReviewPath: String? {
        context.previewReviewPath
    }

    var previewReviewSummaryTiles: [RunMetricTileModel] {
        let summary = context.previewReviewSummary
        return [
            RunMetricTileModel(
                id: "ready-review",
                title: String(localized: "Ready", bundle: .module),
                value: CountText.string(summary.readyCount),
                caption: String(localized: "Ready to copy.", bundle: .module),
                tone: .ready
            ),
            RunMetricTileModel(
                id: "attention-review",
                title: String(localized: "Needs Attention", bundle: .module),
                value: CountText.string(summary.needsAttentionCount),
                caption: String(localized: "No date, an unsure date, or unreadable.", bundle: .module),
                tone: summary.needsAttentionCount > 0 ? .warning : .success
            ),
            RunMetricTileModel(
                id: "unknown-review",
                title: String(localized: "No Date", bundle: .module),
                value: CountText.string(summary.unknownDateCount),
                caption: String(localized: "Go to the Unknown_Date folder unless you set a date.", bundle: .module),
                tone: summary.unknownDateCount > 0 ? .warning : .success
            ),
            RunMetricTileModel(
                id: "dupe-review",
                title: String(localized: "Exact Copies", bundle: .module),
                value: CountText.string(summary.duplicateCount),
                caption: String(localized: "Exact copies, set aside in the Duplicate folder.", bundle: .module),
                tone: summary.duplicateCount > 0 ? .warning : .muted
            ),
        ]
    }

    var metrics: [RunMetricTileModel] {
        [
            RunMetricTileModel(
                id: "discovered",
                title: String(localized: "Found", bundle: .module),
                value: CountText.string(context.metrics.discoveredCount),
                caption: String(localized: "Photos and videos in your folders.", bundle: .module),
                tone: .accent
            ),
            RunMetricTileModel(
                id: "planned",
                title: String(localized: "To Copy", bundle: .module),
                value: CountText.string(context.metrics.plannedCount),
                caption: String(localized: "New files in the plan.", bundle: .module),
                tone: .ready
            ),
            RunMetricTileModel(
                id: "already",
                title: String(localized: "Already There", bundle: .module),
                value: CountText.string(context.metrics.alreadyInDestinationCount),
                caption: String(localized: "Skipped because the same file is already in the library.", bundle: .module),
                tone: .success
            ),
            RunMetricTileModel(
                id: "duplicates",
                title: String(localized: "Exact Copies", bundle: .module),
                value: CountText.string(context.metrics.duplicateCount),
                caption: String(localized: "Set aside in the Duplicate folder.", bundle: .module),
                tone: .warning
            ),
            RunMetricTileModel(
                id: "issues",
                title: String(localized: "Problems", bundle: .module),
                value: CountText.string(problemCount),
                caption: String(localized: "Warnings and files that could not be copied or checked.", bundle: .module),
                tone: issueTone
            ),
            RunMetricTileModel(
                id: "copied",
                title: String(localized: "Copied", bundle: .module),
                value: CountText.string(context.metrics.copiedCount),
                caption: String(localized: "Files copied so far.", bundle: .module),
                tone: .success
            ),
        ]
    }

    /// Why the last copy stopped, when the app explains it on its own (#80).
    var stopReason: RunStopReason? {
        context.summary?.stopReason
    }

    var issueEntries: [RunIssueLineModel] {
        context.logEntries
            .filter { isIssueLine($0.text) }
            .map { entry in
                RunIssueLineModel(id: entry.id, text: entry.text, tone: tone(for: entry.text))
            }
    }

    /// Set when the log no longer holds every warning and error that was
    /// counted, so the Problems list is shorter than its total.
    var unlistedProblemsNote: String? {
        let listed = issueEntries.count
        guard context.warningCount + context.errorCount > listed else { return nil }
        switch listed {
        case 0:
            return String(localized: "The warnings and errors are too far back in this run to list here.", bundle: .module)
        case 1:
            return String(localized: "Only the latest warning or error is listed here.", bundle: .module)
        default:
            return String(localized: "Only the latest \(String(CountText.string(listed))) warnings and errors are listed here.", bundle: .module)
        }
    }

    var issueWorkspaceSummary: String {
        issueEntries.isEmpty
            ? String(localized: "No warnings or errors have been reported yet. If something changes, this view will pull the important problems out of the full activity log.", bundle: .module)
            : String(localized: "Warnings and errors are separated here so you can review the most important problems without scanning the entire activity log.", bundle: .module)
    }

    var reportPath: String? {
        context.summary?.artifacts.reportPath
    }

    var logsDirectoryPath: String? {
        context.summary?.artifacts.logsDirectoryPath
    }

    var consoleEntries: [RunWorkspaceLogLine] {
        context.logEntries
    }

    func tabTitle(_ tab: RunWorkspaceTab) -> String {
        switch tab {
        case .overview:
            return String(localized: "Overview", bundle: .module)
        case .review:
            let count = context.previewReviewSummary.needsAttentionCount
            return count > 0 ? String(localized: "Review (\(String(CountText.string(count))))", bundle: .module) : String(localized: "Review", bundle: .module)
        case .issues:
            let count = problemCount
            return count > 0 ? String(localized: "Problems (\(String(CountText.string(count))))", bundle: .module) : String(localized: "Problems", bundle: .module)
        case .console:
            return String(localized: "Activity", bundle: .module)
        }
    }

    func lineTone(for line: String) -> RunWorkspaceTone {
        tone(for: line)
    }

    func phaseAccessibilityLabel(for phase: RunPhase) -> String {
        guard let currentPhase = context.currentPhase else {
            return String(localized: "Phase \(String(phase.displayTitle)): not started", bundle: .module)
        }
        let currentIndex = RunPhase.allCases.firstIndex(of: currentPhase) ?? 0
        let phaseIndex = RunPhase.allCases.firstIndex(of: phase) ?? 0
        if phaseIndex < currentIndex {
            return String(localized: "Phase \(String(phase.displayTitle)): complete", bundle: .module)
        } else if phase == currentPhase {
            return String(localized: "Phase \(String(phase.displayTitle)): in progress", bundle: .module)
        } else {
            return String(localized: "Phase \(String(phase.displayTitle)): pending", bundle: .module)
        }
    }

    private func isIssueLine(_ line: String) -> Bool {
        line.hasPrefix("ERROR:") || line.hasPrefix("WARNING:") || line.hasPrefix("⚠")
    }

    private func tone(for line: String) -> RunWorkspaceTone {
        if line.hasPrefix("ERROR:") {
            return .danger
        }
        if isIssueLine(line) {
            return .warning
        }
        return .muted
    }

    private func formattedETA(_ eta: Double?) -> String {
        guard let eta, eta > 0 else { return "—" }
        let totalSeconds = Int(eta.rounded())
        if totalSeconds < 60 {
            return String(localized: "\(String(totalSeconds))s", bundle: .module)
        }
        if totalSeconds < 3_600 {
            return String(localized: "\(String(totalSeconds / 60))m \(String(totalSeconds % 60))s", bundle: .module)
        }
        return String(localized: "\(String(totalSeconds / 3_600))h \(String((totalSeconds % 3_600) / 60))m", bundle: .module)
    }
}

/// The words of the free-limit line and buttons, as pure functions so they can
/// be tested without a view (FRX C-07).
///
/// Every sentence is a `%@` template looked up whole and filled in afterwards,
/// never an interpolated sentence looked up.
enum RunFreeCopyText {
    static func line(for state: RunFreeCopyState) -> String? {
        switch state {
        case .notMetered, .fits:
            return nil

        case let .overAllowance(remaining, planned, _, suggested):
            let counts = String(
                format: AppLocalization.string("You can copy %1$@ free. This plan has %2$@."),
                PluralPhrases.files(remaining),
                PluralPhrases.files(planned)
            )
            guard let suggested else { return counts }
            let month = monthYearName(forKey: suggested.key)
            let advice = suggested.fits
                ? String(
                    format: AppLocalization.string("The newest month that fits is %1$@: %2$@."),
                    month,
                    PluralPhrases.files(suggested.fileCount)
                )
                : AppLocalization.format("%@ is larger than that, so the free copy takes its first days.", month)
            return counts + " " + advice

        case let .spent(planned):
            return AppLocalization.format(
                "Your free copies are used up. This plan has %@.",
                PluralPhrases.files(planned)
            )
        }
    }

    /// `Copy {Month Year} Free…`
    static func copyButtonTitle(for option: FreeMonthOption) -> String {
        AppLocalization.format("Copy %@ Free…", monthYearName(forKey: option.key))
    }

    /// `{Month Year} · {fileCount} files`
    static func menuTitle(for option: FreeMonthOption) -> String {
        "\(monthYearName(forKey: option.key)) · \(PluralPhrases.files(option.fileCount))"
    }

    /// A month that does not fit is disabled unless it is the suggested one.
    static func isMenuOptionEnabled(_ option: FreeMonthOption, suggested: FreeMonthOption?) -> Bool {
        option.fits || option.key == suggested?.key
    }

    /// `"2026-10"` as "October 2026" in the current locale; a key that is not
    /// `yyyy-MM` is shown as it is.
    static func monthYearName(forKey key: String) -> String {
        let parts = key.split(separator: "-")
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? calendar.timeZone
        guard parts.count == 2,
              let year = Int(parts[0]), let month = Int(parts[1]),
              let date = calendar.date(from: DateComponents(year: year, month: month, day: 1))
        else { return key }

        let formatter = DateFormatter()
        formatter.locale = .current
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.setLocalizedDateFormatFromTemplate("MMMMyyyy")
        return formatter.string(from: date)
    }
}
