#if canImport(ChronoframeCore)
import ChronoframeCore
#endif
import Foundation
import Combine
import UserNotifications
#if canImport(AppKit)
import AppKit
#endif

/// Typed, once-per-run completion notice. Consumers that react to
/// finished runs (watched-source checkpoint advancement, import-context
/// cleanup) key off this record instead of correlating `$summary` with
/// the mutable `lastPreflight` — the record snapshots the run's identity
/// and resolved paths atomically at the moment it ends.
public struct RunCompletionRecord: Equatable, Sendable {
    /// Unique per accepted run request in this session.
    public let runToken: UUID
    public let mode: RunMode?
    public let status: RunStatus
    /// The resolved configuration the engine actually ran (nil for
    /// revert/reorganize flows, which have no RunConfiguration).
    public let configuration: RunConfiguration?
    public let resolvedSourcePath: String?
    public let resolvedDestinationPath: String?
    public let finishedAt: Date
    /// For a free test batch, the source paths the execution re-plan actually
    /// retained (a subset of what was confirmed), reported by the engine only
    /// when the run finishes — empty otherwise, so nothing is acknowledged.
    /// Nil when the run was not limited to a batch.
    public let batchSourcePaths: Set<String>?
    /// True when the run resumed a queue left by an earlier, interrupted run
    /// instead of planning from the current source.
    public let resumedPendingJobs: Bool

    public init(
        runToken: UUID,
        mode: RunMode?,
        status: RunStatus,
        configuration: RunConfiguration?,
        resolvedSourcePath: String?,
        resolvedDestinationPath: String?,
        finishedAt: Date,
        batchSourcePaths: Set<String>? = nil,
        resumedPendingJobs: Bool = false
    ) {
        self.runToken = runToken
        self.mode = mode
        self.status = status
        self.configuration = configuration
        self.resolvedSourcePath = resolvedSourcePath
        self.resolvedDestinationPath = resolvedDestinationPath
        self.finishedAt = finishedAt
        self.batchSourcePaths = batchSourcePaths
        self.resumedPendingJobs = resumedPendingJobs
    }
}

@MainActor
public final class RunSessionStore: ObservableObject {
    @Published public private(set) var status: RunStatus
    /// Cancellation is a request, not a terminal result. Keep consuming the
    /// engine's stream and holding folder access until it finalizes its receipt.
    @Published public private(set) var isCancelling = false
    @Published public private(set) var currentMode: RunMode?
    @Published public private(set) var currentTaskTitle: String
    @Published public private(set) var currentPhase: RunPhase?
    @Published public private(set) var progress: Double
    @Published public private(set) var metrics: RunMetrics
    @Published public private(set) var artifacts: RunArtifactPaths
    @Published public private(set) var summary: RunSummary?
    @Published public private(set) var prompt: RunPrompt?
    @Published public private(set) var lastPreflight: RunPreflight?
    /// The folders the current run was asked for. A run refused or broken while
    /// getting ready has no `lastPreflight`, and the Run screen still has to
    /// show which folders it was about (Nishith/chronoframe-planning#81).
    @Published public private(set) var requestedConfiguration: RunConfiguration?
    /// The folders behind a staged source, read when the run is requested: the
    /// staging folder is deleted as soon as the list changes. Empty for a plain
    /// folder (chronoframe-planning#86).
    @Published public private(set) var requestedSourceFolders: [String] = []
    @Published public private(set) var lastErrorMessage: String?
    /// Set instead of left to `lastErrorMessage` alone when a run was refused
    /// rather than broken.
    ///
    /// A refusal is not a failure, and the difference decides what the customer
    /// is offered: `allowanceSpent` may lead to the unlock, `purchaseUnconfirmed`
    /// must not, and the App Intent has to turn either into "open Chronoframe"
    /// rather than attempting a purchase in the background. Recovering that from
    /// the formatted message string would mean parsing English.
    @Published public private(set) var lastRefusal: TrialAuthorizationRefusal?

    /// A smaller run the remaining allowance covers, offered alongside the
    /// refusal (free-trial step 5, T15).
    ///
    /// Set only when the engine could honestly propose one. Nil means the only
    /// way forward is the unlock.
    @Published public private(set) var lastOfferedBatch: FreeTestBatch?

    /// Whether the run currently streaming is limited to a confirmed batch.
    private var currentRunUsedFreeTestBatch = false
    /// Whether the current (or most recently finished) run was limited to a
    /// confirmed free test batch. The Run screen needs it to tell a batch that
    /// reduced to nothing apart from a library that is genuinely up to date.
    public var runUsedFreeTestBatch: Bool { currentRunUsedFreeTestBatch }

    /// The run puts back an earlier layout change. It shares its mode and final
    /// status with the change itself, so only this tells the two apart.
    public private(set) var runUndoesLayoutChange = false
    /// Scope of the run currently streaming, carried into its completion
    /// record so consumers acknowledge only what the run could have handled.
    ///
    /// Seeded empty (not the confirmed selection) when a batch starts, and
    /// only ever widened by the engine's own completion summary
    /// (`RunSummary.copiedBatchSourcePaths`) once the run finishes — the
    /// confirmed selection can be larger than what the execution re-plan
    /// actually retained (`FreeTestBatchSelection.apply` drops a path whose
    /// identity changed or vanished), so acknowledging the confirmed set
    /// directly would checkpoint a file this run never copied.
    private var currentRunBatchSourcePaths: Set<String>?
    private var currentRunResumedPendingJobs = false
    @Published public private(set) var latestPreviewReviewPath: String?
    /// Source URL of the file currently being copied, surfaced by the
    /// transfer phase. UI uses it to render a live QuickLook thumbnail in
    /// the Now-Copying card. `nil` outside of the copy phase or when the
    /// engine has not yet reported a file (e.g. between phases).
    @Published public private(set) var currentFileURL: URL?
    /// Published exactly once per run, when it reaches a terminal state
    /// (complete, failed, or cancelled mid-run). See `RunCompletionRecord`.
    @Published public private(set) var lastRunCompletion: RunCompletionRecord?

    /// Identifies the current accepted run request; snapshotted into
    /// `RunCompletionRecord.runToken` so consumers can match a completion
    /// to the request they initiated.
    public private(set) var currentRunToken = UUID()

    /// What a finished preview looked like when a copy request began from it.
    ///
    /// A request clears the session before the engine can refuse it, so a
    /// refused month proposal would otherwise cost the person their preview.
    /// Held only to put that preview back if the refusal is dismissed (FRX
    /// H-FRX-2, "Not Now changes nothing"); status is `.dryRunFinished` by
    /// construction.
    private struct FinishedPreviewSnapshot {
        let currentMode: RunMode?
        let currentTaskTitle: String
        let currentPhase: RunPhase?
        let progress: Double
        let metrics: RunMetrics
        let artifacts: RunArtifactPaths
        let summary: RunSummary?
        let prompt: RunPrompt?
        let lastPreflight: RunPreflight?
        let requestedSourceFolders: [String]
        let lastErrorMessage: String?
        let latestPreviewReviewPath: String?
        let currentFileURL: URL?
        let logLines: [String]
    }

    /// Set by `requestRun` for a copy requested from a finished preview; dropped
    /// by every other request (`resetSessionState`) and consumed by
    /// `dismissRefusal`. Only ever read together with `lastRefusal`.
    private var previewBeforeCopyRequest: FinishedPreviewSnapshot?

    private let engine: any OrganizerEngine
    private let logStore: RunLogStore
    private let historyStore: HistoryStore
    private var streamTask: Task<Void, Never>?
    private var securityScope: SecurityScopedFolderAccess?
    private var preparedRun: PreparedRun?
    private var directOperationLease: DestinationOperationLease?
    private var directOperationCancellation: TaskCancellationCheck?
    /// Internal so tests can pause real undo moves at a deterministic boundary.
    var reorganizeRevertExecutor = ReorganizeExecutor()
    private var copySpeedLastSampleDate = Date()
    private var copySpeedLastBytes = 0
    private var currentPhaseStartDate: Date?
    /// Progress is published at most this often. Every update redraws the Run
    /// screen, and thousands of small files finish faster than it can redraw,
    /// which left the screen minutes behind the copy (chronoframe-planning#87).
    private static let progressPublishInterval: Duration = .milliseconds(100)
    private var lastProgressPublish: ContinuousClock.Instant?
    /// The newest progress not shown yet. Counts are running totals, so an
    /// older one is safe to drop.
    private var pendingProgress: RunEvent?
    /// Errors logged since the last publish, not yet in `metrics`.
    private var pendingErrorCount = 0
    private var progressFlushTask: Task<Void, Never>?
    /// Monotonic token used to drop events from cancelled or replaced
    /// stream tasks. A long-running engine task may yield one more event
    /// after `cancel()` is called but before its `for try await` loop
    /// reaches the next checkpoint, and that yield can race with a new
    /// run the user has just started. Each `streamTask` captures the
    /// epoch value at start; `consumeIfCurrent` drops events whose epoch
    /// no longer matches.
    private var currentRunEpoch: UInt64 = 0
    /// Surfaces a one-time warning when the destination is on a network volume,
    /// where the cross-process lock can't guarantee single-machine access.
    /// Internal so tests can inject a stubbed advisory + scratch defaults.
    var networkAdvisory = NetworkDestinationAdvisory()

    public init(engine: any OrganizerEngine, logStore: RunLogStore, historyStore: HistoryStore) {
        self.engine = engine
        self.logStore = logStore
        self.historyStore = historyStore
        self.status = .idle
        self.currentMode = nil
        self.currentTaskTitle = CoreL10n.text("Idle")
        self.currentPhase = nil
        self.progress = 0
        self.metrics = RunMetrics()
        self.artifacts = RunArtifactPaths()
        self.summary = nil
        self.prompt = nil
        self.lastPreflight = nil
        self.lastErrorMessage = nil
        self.lastRefusal = nil
        self.latestPreviewReviewPath = nil
    }

    public var isRunning: Bool {
        // Finding #7: preflight is part of an in-flight operation. Excluding it
        // let a second run (or a dedupe operation) start during the preflight
        // window. Callers that gate "can another operation begin?" must see the
        // app as busy from the moment a run is requested.
        status == .running || status == .preflighting
    }

    /// Resets a finished preview back to `.idle` when the user changes source,
    /// destination, or profile in Setup so a stale plan for different folders
    /// cannot remain shown or be copied (CF-30).
    public func invalidateFinishedPreview() {
        guard status == .dryRunFinished else { return }
        resetSessionState(mode: nil)
        status = .idle
        currentTaskTitle = CoreL10n.text("Idle")
    }

    public var logLines: [String] {
        logStore.lines
    }

    public var issueCount: Int {
        max(metrics.errorCount, metrics.hashErrorCount + metrics.failedCount)
    }

    /// - Parameter batch: a confirmed free test batch (T15). When present the
    ///   run copies only those files, and the generic "Start Transfer?" prompt
    ///   is skipped — the batch sheet the customer just confirmed showed them
    ///   the exact reduced plan, and asking again would be asking twice about
    ///   the same run.
    public func requestRun(
        mode: RunMode,
        configuration: RunConfiguration,
        securityScope: SecurityScopedFolderAccess? = nil,
        batch: FreeTestBatchSelection? = nil
    ) async {
        // INV-19: never tear down an active or preflighting run's destination
        // lock or security scope while workers or preflight are in flight.
        guard !isRunning, !isCancelling else {
            securityScope?.close()
            return
        }
        let finishedPreview = (status == .dryRunFinished && mode == .transfer) ? finishedPreviewSnapshot() : nil
        resetSessionState(mode: mode)
        previewBeforeCopyRequest = finishedPreview
        requestedConfiguration = configuration
        requestedSourceFolders = Self.stagedSourceFolders(at: configuration.sourcePath)
        // Finding #7: capture the epoch AFTER resetSessionState bumps it. If a
        // newer run starts (or the user cancels) while we await preflight, the
        // epoch advances and this completion is stale — its security scope has
        // already been closed and its UI state replaced. Discarding it prevents
        // a stale preflight from overwriting the newer request's prompt or
        // running against an access scope that is no longer held.
        let epoch = currentRunEpoch
        self.securityScope = securityScope
        status = .preflighting
        currentTaskTitle = CoreL10n.text("Getting ready…")

        do {
            let preparedRun = try await engine.prepare(configuration)
            guard currentRunEpoch == epoch else { return }
            self.preparedRun = preparedRun
            let preflight = preparedRun.preflight
            lastPreflight = preflight

            // A batch must never start on top of a queue somebody else left
            // behind. `TransferExecutor.executeQueuedJobs` selects pending rows
            // by status alone — there is no run_id filter — so a batch run
            // would copy the stale jobs too: without confirmation, and past the
            // count that was just authorized. The resume/start-fresh prompt is
            // the existing decision for that queue, and it has to happen first.
            if batch != nil, preflight.pendingJobCount > 0 {
                prompt = RunPrompt(
                    kind: .blockingError,
                    title: CoreL10n.text("Finish the interrupted copy first"),
                    message: Self.pendingCopyMessage(count: preflight.pendingJobCount, forFreeTestBatch: true),
                    preflight: preflight
                )
                return
            }

            if mode == .transfer, batch == nil {
                let promptKind: RunPromptKind = preflight.pendingJobCount > 0 ? .resumePendingJobs : .confirmTransfer
                let message: String
                if preflight.pendingJobCount > 0 {
                    message = Self.pendingCopyMessage(count: preflight.pendingJobCount, forFreeTestBatch: false)
                } else {
                    message = CoreL10n.text("Chronoframe will copy into \(preflight.resolvedDestinationPath). Your originals stay exactly where they are.")
                }

                prompt = RunPrompt(
                    kind: promptKind,
                    title: preflight.pendingJobCount > 0 ? CoreL10n.text("Finish the earlier copy?") : CoreL10n.text("Start copying?"),
                    message: message,
                    preflight: preflight
                )
                return
            }

            beginStream(using: preflight, resumePendingJobs: false, batch: batch)
        } catch {
            guard currentRunEpoch == epoch else { return }
            handleFailure(error: error)
        }
    }

    /// Run a revert against the audit receipt at `receiptURL`. Streams the
    /// engine's `RunEvent`s into this store so the standard Run workspace
    /// renders progress, issues, and the final summary.
    public func requestRevert(
        receiptURL: URL,
        destinationRoot: String,
        securityScope: SecurityScopedFolderAccess? = nil
    ) {
        guard !isRunning, !isCancelling else {
            securityScope?.close()
            return
        }
        resetSessionState(mode: .revert)
        self.securityScope = securityScope
        // Kept for a refusal: the Run screen still says which folder it was.
        requestedConfiguration = RunConfiguration(mode: .revert, sourcePath: "", destinationPath: destinationRoot)
        do {
            try UndoDestinationUnreachableError.check(destinationRoot: destinationRoot, operation: .removeCopies)
            let root = URL(fileURLWithPath: destinationRoot, isDirectory: true)
            directOperationLease = try DestinationOperationLock.acquire(
                destinationRoot: root,
                surface: "app",
                operation: "revert"
            )
            _ = DestinationRecovery.recoverAndReconcile(destinationRoot: root)
        } catch {
            handleUndoStartFailure(error, destinationRoot: destinationRoot)
            return
        }
        status = .running
        currentTaskTitle = CoreL10n.text("Undoing…")
        artifacts = RunArtifactPaths(
            destinationRoot: destinationRoot,
            reportPath: receiptURL.path,
            logFilePath: nil,
            logsDirectoryPath: URL(fileURLWithPath: destinationRoot)
                .appendingPathComponent(".organize_logs", isDirectory: true).path
        )
        emitNetworkDestinationWarningIfNeeded(forDestinationPath: destinationRoot)

        let epoch = currentRunEpoch
        streamTask = Task { @MainActor [weak self] in
            guard let self else { return }
            guard self.shouldStartStream(epoch: epoch) else { return }
            do {
                let stream = try engine.revert(receiptURL: receiptURL, destinationRoot: destinationRoot)
                for try await event in stream {
                    guard self.currentRunEpoch == epoch else { return }
                    self.consume(event)
                }
                guard self.currentRunEpoch == epoch else { return }
                self.finishCancelledStreamIfNeeded()
                self.preparedRun?.lease.release()
                self.preparedRun = nil
                self.directOperationLease?.release()
                self.directOperationLease = nil
            } catch {
                guard self.currentRunEpoch == epoch else { return }
                self.handleFailure(error: error)
            }
        }
    }

    /// Reorganize the destination layout to match `targetStructure`. Streams
    /// engine events into this store identically to `requestRun` so the same
    /// UI surface renders progress.
    public func requestReorganize(
        destinationRoot: String,
        targetStructure: FolderStructure,
        securityScope: SecurityScopedFolderAccess? = nil
    ) {
        guard !isRunning, !isCancelling else {
            securityScope?.close()
            return
        }
        resetSessionState(mode: .reorganize)
        self.securityScope = securityScope
        requestedConfiguration = RunConfiguration(mode: .reorganize, sourcePath: "", destinationPath: destinationRoot)
        do {
            let root = URL(fileURLWithPath: destinationRoot, isDirectory: true)
            directOperationLease = try DestinationOperationLock.acquire(
                destinationRoot: root,
                surface: "app",
                operation: "reorganize"
            )
            _ = DestinationRecovery.recoverAndReconcile(destinationRoot: root)
            // Reorganize moves files inside the destination, so a network folder must prove it
            // can install without replacing before anything moves (INV-28). The lease is held
            // (INV-19); a refusal releases it through handleFailure.
            try engine.copyDestinationQualifier.check(destinationRoot: root)
        } catch {
            handleFailure(error: error)
            return
        }
        status = .running
        currentTaskTitle = CoreL10n.text("Reorganizing…")
        artifacts = RunArtifactPaths(destinationRoot: destinationRoot)
        emitNetworkDestinationWarningIfNeeded(forDestinationPath: destinationRoot)

        let epoch = currentRunEpoch
        streamTask = Task { @MainActor [weak self] in
            guard let self else { return }
            guard self.shouldStartStream(epoch: epoch) else { return }
            do {
                let stream = try engine.reorganize(
                    destinationRoot: destinationRoot,
                    targetStructure: targetStructure
                )
                for try await event in stream {
                    guard self.currentRunEpoch == epoch else { return }
                    self.consume(event)
                }
                guard self.currentRunEpoch == epoch else { return }
                self.finishCancelledStreamIfNeeded()
                self.directOperationLease?.release()
                self.directOperationLease = nil
            } catch {
                guard self.currentRunEpoch == epoch else { return }
                self.handleFailure(error: error)
            }
        }
    }

    public func requestReorganizeRevert(
        receiptURL: URL,
        destinationRoot: String,
        securityScope: SecurityScopedFolderAccess? = nil
    ) {
        guard !isRunning, !isCancelling else {
            securityScope?.close()
            return
        }
        resetSessionState(mode: .reorganize)
        self.securityScope = securityScope
        requestedConfiguration = RunConfiguration(mode: .reorganize, sourcePath: "", destinationPath: destinationRoot)
        runUndoesLayoutChange = true
        do {
            try UndoDestinationUnreachableError.check(destinationRoot: destinationRoot, operation: .undoLayoutChange)
            let root = URL(fileURLWithPath: destinationRoot, isDirectory: true)
            directOperationLease = try DestinationOperationLock.acquire(
                destinationRoot: root,
                surface: "app",
                operation: "reorganize revert"
            )
            _ = DestinationRecovery.recoverAndReconcile(destinationRoot: root)
            // Reorganize moves files inside the destination, so a network folder must prove it
            // can install without replacing before anything moves (INV-28). The lease is held
            // (INV-19); a refusal releases it through handleFailure.
            try engine.copyDestinationQualifier.check(destinationRoot: root)
        } catch {
            handleUndoStartFailure(error, destinationRoot: destinationRoot)
            return
        }
        status = .running
        currentTaskTitle = CoreL10n.text("Undoing the layout change…")
        artifacts = RunArtifactPaths(
            destinationRoot: destinationRoot,
            reportPath: receiptURL.path,
            logFilePath: nil,
            logsDirectoryPath: URL(fileURLWithPath: destinationRoot)
                .appendingPathComponent(".organize_logs", isDirectory: true).path
        )
        emitNetworkDestinationWarningIfNeeded(forDestinationPath: destinationRoot)

        // Undo Reorganize runs directly, outside the engine's active task.
        // Give this operation its own flag before scheduling any work.
        let cancellation = TaskCancellationCheck()
        directOperationCancellation = cancellation
        let executor = reorganizeRevertExecutor
        let boundaryURL = URL(fileURLWithPath: destinationRoot, isDirectory: true)
        let epoch = currentRunEpoch
        streamTask = Task { @MainActor [weak self] in
            guard let self else { return }
            guard self.shouldStartStream(epoch: epoch) else { return }
            let observer = self.makeReorganizeRevertObserver(epoch: epoch)
            // Suspend the main actor during heavy file hashing and moves so the
            // UI stays responsive. The @MainActor Task resumes here after the
            // DispatchQueue work completes.
            let outcome: Result<ReorganizeExecutionResult, Error> = await withCheckedContinuation { cont in
                DispatchQueue.global(qos: .userInitiated).async {
                    cont.resume(returning: Result {
                        try executor.revert(
                            receiptURL: receiptURL,
                            destinationBoundary: boundaryURL,
                            observer: observer,
                            isCancelled: { cancellation.isCancelled }
                        )
                    })
                }
            }
            guard self.currentRunEpoch == epoch else { return }
            // CF-48: Advance the epoch BEFORE consuming completion/failure so
            // any late unstructured `Task { @MainActor }` callbacks queued by
            // `observer` are dropped instead of overwriting finished UI state,
            // while `consume(.complete)` still captures the post-advance epoch
            // for its History refresh / security-scope cleanup.
            self.currentRunEpoch &+= 1
            switch outcome {
            case let .success(result):
                let stoppedEarly = cancellation.isCancelled
                    && result.movedCount + result.skippedCount + result.failedCount < result.totalMoves
                self.consume(.phaseCompleted(
                    phase: .reorganize,
                    result: RunPhaseResult(
                        failedCount: result.failedCount,
                        skippedCount: result.skippedCount,
                        movedCount: result.movedCount
                    )
                ))
                self.consume(.complete(ReorganizeRunSummary.make(
                    result: result,
                    cancelled: stoppedEarly,
                    completeTitle: CoreL10n.text("Reorganize undone"),
                    metrics: RunMetrics(
                        plannedCount: result.totalMoves,
                        failedCount: result.failedCount,
                        skippedCount: result.skippedCount,
                        movedCount: result.movedCount
                    ),
                    artifacts: self.artifacts
                )))
            case let .failure(error):
                self.handleFailure(error: error)
            }
        }
    }

    func makeReorganizeRevertObserver(epoch: UInt64) -> ReorganizeExecutionObserver {
        ReorganizeExecutionObserver(
            onTaskStart: { [weak self] total in
                Task { @MainActor [weak self] in
                    guard let self, self.currentRunEpoch == epoch, self.status == .running else { return }
                    self.consume(.phaseStarted(phase: .reorganize, total: total))
                }
            },
            onTaskProgress: { [weak self] completed, total in
                Task { @MainActor [weak self] in
                    guard let self, self.currentRunEpoch == epoch, self.status == .running else { return }
                    self.consume(.phaseProgress(
                        phase: .reorganize,
                        completed: completed,
                        total: total,
                        copiedCount: nil,
                        bytesCopied: nil,
                        bytesTotal: nil,
                        currentFilePath: nil
                    ))
                }
            },
            onIssue: { [weak self] issue in
                Task { @MainActor [weak self] in
                    guard let self, self.currentRunEpoch == epoch, self.status == .running else { return }
                    self.consume(.issue(issue))
                }
            }
        )
    }

    public func confirmPrompt() {
        guard let prompt else { return }

        switch prompt.kind {
        case .blockingError:
            dismissPrompt()
        case .confirmTransfer:
            guard let preflight = prompt.preflight else {
                dismissPrompt()
                return
            }
            beginStream(using: preflight, resumePendingJobs: false)
        case .resumePendingJobs:
            guard let preflight = prompt.preflight else {
                dismissPrompt()
                return
            }
            beginStream(using: preflight, resumePendingJobs: true)
        }
    }

    /// Discards the stale pending queue at the destination and starts a full
    /// re-plan + transfer, identical to a first-time transfer run.
    public func confirmPromptStartFresh() {
        guard let prompt, let preflight = prompt.preflight else {
            dismissPrompt()
            return
        }
        do {
            try clearAllJobs(at: preflight.resolvedDestinationPath)
        } catch {
            handleFailure(error: error)
            return
        }
        beginStream(using: preflight, resumePendingJobs: false)
    }

    public func dismissPrompt() {
        prompt = nil
        if status == .preflighting {
            preparedRun?.lease.release()
            preparedRun = nil
            status = .idle
            currentTaskTitle = CoreL10n.text("Idle")
            closeSecurityScope()
        }
    }

    public func cancelCurrentRun() {
        guard !isCancelling else { return }
        if status == .running {
            isCancelling = true
            currentTaskTitle = CoreL10n.text("Stopping…")
            prompt = nil
            directOperationCancellation?.cancel()
            engine.cancelCurrentRun()
            // Do not cancel the consumer, advance its epoch, or release access:
            // progress may be buffered, and workers are still stopping. The
            // engine's final summary supplies the actual committed counts.
            return
        }
        engine.cancelCurrentRun()
        directOperationCancellation?.cancel()
        directOperationCancellation = nil
        streamTask?.cancel()
        streamTask = nil
        discardPendingProgress()
        lastProgressPublish = nil
        currentRunEpoch &+= 1

        // Phase 1: a pending confirm-prompt was previously left in
        // place when the user cancelled from the Run workspace, so the
        // confirm dialog would stay modal over an already-cancelled
        // run. Clear it so the UI resets cleanly. Also drop the
        // preflight status if we were sitting on it — the prior path
        // only cleared status when `isRunning` was already true.
        prompt = nil
        preparedRun?.lease.release()
        preparedRun = nil
        directOperationLease?.release()
        directOperationLease = nil
        if status == .preflighting {
            status = .idle
            currentTaskTitle = ""
        }
        closeSecurityScope()
    }

    private func resetSessionState(mode: RunMode?) {
        isCancelling = false
        directOperationCancellation?.cancel()
        directOperationCancellation = nil
        if streamTask != nil || status == .running {
            engine.cancelCurrentRun()
        }
        streamTask?.cancel()
        streamTask = nil
        discardPendingProgress()
        lastProgressPublish = nil
        currentRunEpoch &+= 1
        currentRunToken = UUID()
        preparedRun?.lease.release()
        preparedRun = nil
        directOperationLease?.release()
        directOperationLease = nil
        closeSecurityScope()
        currentMode = mode
        previewBeforeCopyRequest = nil
        currentRunUsedFreeTestBatch = false
        runUndoesLayoutChange = false
        currentRunBatchSourcePaths = nil
        currentRunResumedPendingJobs = false
        currentPhase = nil
        currentTaskTitle = CoreL10n.text("Idle")
        progress = 0
        metrics = RunMetrics()
        artifacts = RunArtifactPaths()
        summary = nil
        prompt = nil
        lastPreflight = nil
        requestedConfiguration = nil
        requestedSourceFolders = []
        lastErrorMessage = nil
        lastRefusal = nil
        latestPreviewReviewPath = nil
        currentFileURL = nil
        logStore.clear()
        copySpeedLastSampleDate = Date()
        copySpeedLastBytes = 0
        currentPhaseStartDate = nil
    }

    /// Discards the interrupted run's queue, settling its trial reservation
    /// from that queue's own evidence first — see
    /// `DestinationRecovery.settleAndDiscardQueue`, which is where the ordering
    /// that makes the charge honest lives.
    private func clearAllJobs(at destinationPath: String) throws {
        try DestinationRecovery.settleAndDiscardQueue(
            destinationRoot: URL(fileURLWithPath: destinationPath, isDirectory: true)
        )
    }

    private func beginStream(
        using preflight: RunPreflight,
        resumePendingJobs: Bool,
        batch: FreeTestBatchSelection? = nil
    ) {
        // Read back when the run completes: a zero-copy outcome means something
        // different for a batch than for a full transfer, and the completion
        // notification has to say which.
        currentRunUsedFreeTestBatch = batch != nil
        // Conservative until the completion summary says otherwise: an empty
        // set acknowledges nothing rather than the full confirmed selection,
        // in case the run ends without ever reporting what it actually
        // retained (see the property doc above).
        currentRunBatchSourcePaths = batch.map { _ in [] }
        currentRunResumedPendingJobs = resumePendingJobs
        prompt = nil
        status = .running
        currentMode = preflight.configuration.mode
        currentTaskTitle = resumePendingJobs ? CoreL10n.text("Resuming the copy…") : CoreL10n.text("Starting the \(preflight.configuration.mode.displayTitle.lowercased())…")
        artifacts = RunArtifactPaths(
            destinationRoot: preflight.resolvedDestinationPath,
            reportPath: nil,
            logFilePath: URL(fileURLWithPath: preflight.resolvedDestinationPath).appendingPathComponent(".organize_log.txt").path,
            logsDirectoryPath: URL(fileURLWithPath: preflight.resolvedDestinationPath).appendingPathComponent(".organize_logs", isDirectory: true).path
        )

        emitNetworkDestinationWarningIfNeeded(forDestinationPath: preflight.resolvedDestinationPath)

        let epoch = currentRunEpoch
        streamTask = Task { @MainActor [weak self] in
            guard let self else { return }
            guard self.shouldStartStream(epoch: epoch) else { return }

            do {
                let stream: AsyncThrowingStream<RunEvent, Error>
                if let batch {
                    stream = try engine.start(preflight.configuration, batch: batch)
                } else if resumePendingJobs {
                    stream = try engine.resume(preflight.configuration)
                } else {
                    stream = try engine.start(preflight.configuration)
                }

                for try await event in stream {
                    guard self.currentRunEpoch == epoch else { return }
                    self.consume(event)
                }
                guard self.currentRunEpoch == epoch else { return }
                self.finishCancelledStreamIfNeeded()
                self.preparedRun?.lease.release()
                self.preparedRun = nil
            } catch {
                guard self.currentRunEpoch == epoch else { return }
                self.handleFailure(error: error)
            }
        }
    }

    /// Emit a one-time warning issue when the run targets a network volume.
    /// Best-effort and advisory only — it never blocks the run.
    private func emitNetworkDestinationWarningIfNeeded(forDestinationPath path: String) {
        let root = URL(fileURLWithPath: path, isDirectory: true)
        guard let message = networkAdvisory.warningIfNeeded(for: root) else { return }
        consume(.issue(RunIssue(severity: .warning, message: message)))
    }

    /// Merges bursts of progress and of issues; every other event is applied at
    /// once and in order, after what came before it. An undo that keeps every
    /// file reports both for each one, so an issue must not force the progress
    /// before it onto the screen (chronoframe-planning#95).
    private func consume(_ event: RunEvent) {
        switch event {
        case .phaseProgress:
            pendingProgress = event
            publishPendingSoon()
        case let .issue(issue):
            logStore.append(issue: issue)
            guard issue.severity == .error else { return }
            pendingErrorCount += 1
            publishPendingSoon()
        default:
            flushPendingProgress()
            if case .phaseStarted = event { lastProgressPublish = nil }
            apply(event)
        }
    }

    private func publishPendingSoon() {
        guard progressFlushTask == nil else { return }
        guard let lastProgressPublish else {
            flushPendingProgress()
            return
        }
        let nextPublish = lastProgressPublish + Self.progressPublishInterval
        guard nextPublish > .now else {
            flushPendingProgress()
            return
        }
        progressFlushTask = Task { @MainActor [weak self] in
            try? await Task.sleep(until: nextPublish, clock: .continuous)
            guard !Task.isCancelled else { return }
            self?.flushPendingProgress()
        }
    }

    private func flushPendingProgress() {
        let event = pendingProgress
        let errors = pendingErrorCount
        guard event != nil || errors > 0 else { return }
        discardPendingProgress()
        lastProgressPublish = .now
        if errors > 0 { metrics.errorCount += errors }
        if let event { apply(event) }
    }

    private func discardPendingProgress() {
        progressFlushTask?.cancel()
        progressFlushTask = nil
        pendingProgress = nil
        pendingErrorCount = 0
    }

    private func apply(_ event: RunEvent) {
        // Buffered progress still updates counts while stopping, but must not
        // replace the stopping title with an apparently active phase.
        defer {
            if isCancelling { currentTaskTitle = CoreL10n.text("Stopping…") }
        }
        switch event {
        case .startup:
            currentTaskTitle = CoreL10n.text("Initializing...")
            logStore.append("Engine started.")

        case let .phaseStarted(phase, total):
            currentPhase = phase
            currentPhaseStartDate = Date()
            if Self.usesFileCountETA(phase), let total, total > 0 {
                currentTaskTitle = Self.formattedFileProgressTitle(
                    phase: phase,
                    completed: 0,
                    total: total,
                    etaSeconds: nil
                )
            } else {
                currentTaskTitle = phase.displayRunningTitle
            }
            progress = 0
            metrics.speedMBps = 0
            metrics.etaSeconds = nil
            if phase == .copy {
                if let total {
                    metrics.plannedCount = max(metrics.plannedCount, total)
                }
                metrics.bytesCopied = 0
                metrics.bytesTotal = 0
                copySpeedLastBytes = 0
                copySpeedLastSampleDate = Date()
            }

        case let .phaseProgress(phase, completed, total, copiedCount, bytesCopied, bytesTotal, currentFilePath):
            if phase == .copy {
                if let path = currentFilePath, !path.isEmpty {
                    currentFileURL = URL(fileURLWithPath: path)
                }
            } else {
                currentFileURL = nil
            }
            if total > 0 {
                progress = Double(completed) / Double(total)
                if phase == .copy {
                    // Not `phase.runningTitle` — it already ends in "files...",
                    // which read as "Copying files... 6 of 10 files…". And the
                    // count is the job being worked through, not a tally of
                    // files that landed, so this names a position in the queue
                    // rather than claiming that many copies: the Copied card is
                    // the one place that reports successes. Progress is emitted
                    // after a job finishes, so `completed` names the last
                    // finished file; the one in flight is the next, capped at
                    // `total` once everything has been attempted.
                    currentTaskTitle = CoreL10n.text("Copying file \(min(completed + 1, total).formatted()) of \(total.formatted())…")
                } else if Self.usesFileCountETA(phase) {
                    let etaSeconds = estimatedFileETA(completed: completed, total: total)
                    metrics.etaSeconds = etaSeconds
                    currentTaskTitle = Self.formattedFileProgressTitle(
                        phase: phase,
                        completed: completed,
                        total: total,
                        etaSeconds: etaSeconds
                    )
                }
            } else {
                // total == 0 means indeterminate (count is known, total is not).
                // Show the running count in the title so the user sees forward progress.
                currentTaskTitle = CorePlurals.runningFileCount(phaseTitle: phase.displayRunningTitle, completed: completed)
                if Self.usesFileCountETA(phase) {
                    metrics.etaSeconds = nil
                }
            }

            // Keep the Copied metric card updated live during the copy phase
            // so the user sees forward progress rather than "0" the whole time.
            // `completed` counts attempted jobs, failures and skips included, so
            // only the executor's own running copied count is shown here — the
            // card must never credit a file that did not land.
            if phase == .copy, let copiedCount {
                metrics.copiedCount = copiedCount
            }

            guard phase == .copy, let bytesCopied, let bytesTotal, bytesTotal > 0 else { return }
            metrics.bytesCopied = Int64(bytesCopied)
            metrics.bytesTotal = Int64(bytesTotal)
            let now = Date()
            let elapsed = now.timeIntervalSince(copySpeedLastSampleDate)
            if elapsed >= 0.5 {
                let delta = bytesCopied - copySpeedLastBytes
                metrics.speedMBps = Double(delta) / elapsed / 1_000_000
                if metrics.speedMBps > 0 {
                    metrics.etaSeconds = Double(bytesTotal - bytesCopied) / (metrics.speedMBps * 1_000_000)
                }
                copySpeedLastBytes = bytesCopied
                copySpeedLastSampleDate = now
            }

        case let .phaseCompleted(phase, result):
            progress = 1
            metrics.speedMBps = 0
            metrics.etaSeconds = nil

            switch phase {
            case .discovery:
                metrics.discoveredCount = result.found ?? metrics.discoveredCount
            case .classification:
                metrics.alreadyInDestinationCount = result.alreadyInDestinationCount ?? metrics.alreadyInDestinationCount
                metrics.duplicateCount = result.duplicateCount ?? metrics.duplicateCount
                metrics.hashErrorCount = result.hashErrorCount ?? metrics.hashErrorCount
                logStore.append("Classification complete:")
                logStore.append("  New files:        \(result.newCount ?? 0)")
                logStore.append("  Already in dest:  \(result.alreadyInDestinationCount ?? 0)")
                logStore.append("  Duplicates:       \(result.duplicateCount ?? 0)")
                if let hashErrors = result.hashErrorCount, hashErrors > 0 {
                    logStore.append("  Hash errors:      \(hashErrors)")
                }
            case .copy:
                metrics.copiedCount = result.copiedCount ?? metrics.copiedCount
                metrics.failedCount = result.failedCount ?? metrics.failedCount
                currentFileURL = nil
                logStore.append("Copy complete: \(result.copiedCount ?? 0) succeeded, \(result.failedCount ?? 0) failed.")
            case .sourceHashing:
                // The planner carries the final discovered count in the sourceHashing
                // phaseCompleted. Propagate it so the Discovered metric card updates
                // as soon as the walk finishes (before the discovery summary fires).
                if let found = result.found {
                    metrics.discoveredCount = found
                }
            case .destinationIndexing:
                break
            case .revert:
                metrics.revertedCount = result.revertedCount ?? metrics.revertedCount
                metrics.skippedCount = result.skippedCount ?? metrics.skippedCount
                metrics.missingCount = result.missingCount ?? metrics.missingCount
                metrics.unavailableCount = result.unavailableCount ?? metrics.unavailableCount
                logStore.append(
                    "Undo complete: \(result.revertedCount ?? 0) removed, \(result.skippedCount ?? 0) kept, \(result.missingCount ?? 0) already missing\((result.unavailableCount ?? 0) > 0 ? ", \(result.unavailableCount ?? 0) couldn't be checked" : "")."
                )
            case .reorganize:
                metrics.movedCount = result.movedCount ?? metrics.movedCount
                metrics.skippedCount = result.skippedCount ?? metrics.skippedCount
                metrics.failedCount = result.failedCount ?? metrics.failedCount
                logStore.append(
                    "Reorganize complete: \(result.movedCount ?? 0) moved, \(result.skippedCount ?? 0) skipped, \(result.failedCount ?? 0) failed."
                )
            }

        case let .copyPlanReady(count, companionCount):
            metrics.plannedCount = count
            metrics.plannedCompanionCount = companionCount
            logStore.append(count == 1 ? "Plan ready: 1 file queued for copy." : "Plan ready: \(count) files queued for copy.")

        case let .dateHistogram(buckets):
            metrics.dateHistogram = buckets

        case .issue:
            break // Logged and counted in `consume`.

        case let .prompt(message):
            prompt = RunPrompt(
                kind: .blockingError,
                title: CoreL10n.text("Organizer Needs Attention"),
                message: UserFacingErrorMessage.backendPrompt(message)
            )

        case let .complete(summary):
            isCancelling = false
            directOperationCancellation = nil
            currentFileURL = nil
            // Narrow to what the run actually retained, not the originally
            // confirmed selection — see the property doc on
            // `currentRunBatchSourcePaths`.
            if currentRunUsedFreeTestBatch {
                currentRunBatchSourcePaths = summary.copiedBatchSourcePaths ?? []
            }
            status = summary.status
            currentTaskTitle = summary.title
            var finalMetrics = summary.metrics
            finalMetrics.speedMBps = 0
            finalMetrics.etaSeconds = nil
            if summary.status == .cancelled, finalMetrics.plannedCount > 0, currentMode == .transfer {
                progress = Double(finalMetrics.copiedCount) / Double(finalMetrics.plannedCount)
            }
            if finalMetrics.dateHistogram.isEmpty, !metrics.dateHistogram.isEmpty {
                finalMetrics.dateHistogram = metrics.dateHistogram
            }
            let finalSummary = RunSummary(
                status: summary.status,
                title: summary.title,
                metrics: finalMetrics,
                artifacts: summary.artifacts,
                failureMessage: summary.failureMessage,
                copiedBatchSourcePaths: summary.copiedBatchSourcePaths,
                stopReason: summary.stopReason
            )
            metrics = finalMetrics
            artifacts = summary.artifacts
            self.summary = finalSummary
            if finalSummary.status == .failed {
                lastErrorMessage = finalSummary.failureMessage
                    ?? CoreL10n.text("Chronoframe could not finish. Originals were left untouched.")
            }
            preparedRun?.lease.release()
            preparedRun = nil
            directOperationLease?.release()
            directOperationLease = nil
            if finalSummary.status == .dryRunFinished {
                latestPreviewReviewPath = finalSummary.artifacts.previewReviewPath
            }
            // Record this source path in the per-destination "completed sources" log
            // before refreshing, so the refresh re-reads the updated file.
            var stagedSources: [String]?
            if finalSummary.status == .finished || finalSummary.status == .nothingToCopy {
                let sourcePath = lastPreflight?.resolvedSourcePath
                    ?? lastPreflight?.configuration.sourcePath
                    ?? ""
                // Don't record staging dirs (drag-and-drop, Photos import):
                // they are deleted afterwards, so "Use as source again" would
                // be broken and the entry would look like gibberish. Several
                // folders are staged together, so the folders behind the
                // staging one are recorded instead (below); a Photos import has
                // none, and its copies are only counted.
                let isPhotosImport = requestedConfiguration?.sourceAssetIdentifiers.isEmpty == false
                if isPhotosImport || DroppedItemStager.isStagingPath(sourcePath) {
                    stagedSources = requestedSourceFolders
                } else {
                    historyStore.recordSuccessfulTransfer(
                        sourcePath: sourcePath,
                        destinationRoot: finalSummary.artifacts.destinationRoot,
                        copiedCount: finalSummary.metrics.copiedCount
                    )
                }
            }
            let refreshRoot = finalSummary.artifacts.destinationRoot
            historyStore.setDestinationRoot(refreshRoot)
            let completionEpoch = currentRunEpoch
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let stagedSources {
                    await self.historyStore.recordStagedTransfer(
                        chosenItems: stagedSources,
                        outcomeRecordPath: finalSummary.artifacts.outcomeRecordPath,
                        destinationRoot: refreshRoot,
                        copiedCount: finalSummary.metrics.copiedCount
                    )
                }
                await self.historyStore.loadEntries()
                guard self.currentRunEpoch == completionEpoch else { return }
                self.closeSecurityScope()
            }
            logStore.append("Finished: \(finalSummary.title)")
            publishRunCompletion(status: finalSummary.status)
            postRunCompletionNotification(summary: finalSummary)
        }
    }

    /// Planning can stop before there is an execution result or receipt. Only
    /// synthesize its cancellation once the engine has actually ended; a copy
    /// run supplies an authoritative `.complete` before finishing the stream.
    /// If the stream ends without `.complete` while nobody cancelled, fail
    /// closed rather than hanging in `.running` with an open security scope.
    private func finishCancelledStreamIfNeeded() {
        guard status == .running else { return }
        flushPendingProgress()
        if isCancelling {
            consume(.complete(RunSummary(
                status: .cancelled,
                title: CoreL10n.text("Cancelled"),
                metrics: metrics,
                artifacts: artifacts
            )))
        } else {
            // A blocking prompt the engine raised before ending is the real
            // reason the run stopped: fail with its message and keep it up.
            let blockingPrompt = prompt?.kind == .blockingError ? prompt : nil
            handleFailure(
                message: blockingPrompt?.message
                    ?? CoreL10n.text("The operation stopped unexpectedly before finishing. Your source files were untouched.")
            )
            if let blockingPrompt {
                prompt = blockingPrompt
            }
        }
    }

    /// A click can arrive before the consumer task calls engine.start(), so
    /// cancelling the engine alone would otherwise miss that not-yet-started run.
    private func shouldStartStream(epoch: UInt64) -> Bool {
        guard currentRunEpoch == epoch else { return false }
        guard !isCancelling else {
            finishCancelledStreamIfNeeded()
            return false
        }
        return true
    }

    /// Reading `lastPreflight` here is safe (unlike external consumers
    /// correlating it with `$summary` over time): `consume` and
    /// `handleFailure` are epoch-guarded, so the preflight on hand
    /// belongs to exactly the run that is terminating.
    private func publishRunCompletion(status: RunStatus) {
        let destinationRoot = artifacts.destinationRoot
        lastRunCompletion = RunCompletionRecord(
            runToken: currentRunToken,
            mode: currentMode,
            status: status,
            configuration: lastPreflight?.configuration,
            resolvedSourcePath: lastPreflight?.resolvedSourcePath,
            resolvedDestinationPath: lastPreflight?.resolvedDestinationPath
                ?? (destinationRoot.isEmpty ? nil : destinationRoot),
            finishedAt: Date(),
            batchSourcePaths: currentRunBatchSourcePaths,
            resumedPendingJobs: currentRunResumedPendingJobs
        )
    }

    // MARK: - Run completion notifications

    /// Requests permission to display macOS notifications. Call once during app startup.
    ///
    /// `nonisolated` so the completion handler does not inherit `@MainActor` isolation on
    /// Swift 6.1 (macOS 15 SDK): `UNUserNotificationCenter` invokes it on its own background
    /// call-out queue, which otherwise traps in `swift_task_isCurrentExecutorWithFlagsImpl`.
    nonisolated public static func requestNotificationPermission() {
        guard isRunningInAppBundle, !notificationsDisabledForUITest else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    /// `UNUserNotificationCenter.current()` raises an NSException when the host
    /// process isn't a proper `.app` bundle (xctest runners, CLI tools), so skip
    /// the call in those contexts.
    nonisolated private static var isRunningInAppBundle: Bool {
        Bundle.main.bundleURL.pathExtension == "app"
    }

    nonisolated private static var notificationsDisabledForUITest: Bool {
        #if DEBUG || CHRONOFRAME_UI_FIXTURES
        ProcessInfo.processInfo.environment["CHRONOFRAME_UI_TEST_DISABLE_NOTIFICATIONS"] == "1"
        #else
        false
        #endif
    }

    /// What the completion notification says, or nil when a run warrants none.
    ///
    /// Pure and separated from posting so the wording is unit-tested. It has to
    /// be: a notification is often the only part of a finished run anyone
    /// reads, so a sentence that contradicts the in-app result is worse than no
    /// notification at all.
    ///
    /// `nonisolated` because it touches nothing but its arguments. The store is
    /// `@MainActor`, which its statics inherit, and this one has no reason to.
    nonisolated static func completionNotificationText(
        summary: RunSummary,
        usedFreeTestBatch: Bool,
        mode: RunMode? = nil
    ) -> (title: String, body: String)? {
        switch summary.status {
        case .finished where summary.metrics.failedCount > 0
            || summary.metrics.errorCount > 0 || summary.metrics.hashErrorCount > 0:
            return (
                CoreL10n.text("Copy finished with problems"),
                summary.metrics.failedCount > 0
                    ? CoreL10n.text("\(summary.metrics.copiedCount) copied, \(summary.metrics.failedCount) could not be copied.")
                    : CoreL10n.text("\(summary.metrics.copiedCount) copied, but Chronoframe reported problems.")
            )
        case .finished:
            return (
                CoreL10n.text("Copy complete"),
                summary.metrics.copiedCount == 1
                    ? CoreL10n.text("\(summary.metrics.copiedCount) file copied")
                    : CoreL10n.text("\(summary.metrics.copiedCount) files copied")
            )
        case .dryRunFinished:
            return (
                CoreL10n.text("Preview complete"),
                summary.metrics.plannedCount == 1
                    ? CoreL10n.text("\(summary.metrics.plannedCount) file planned")
                    : CoreL10n.text("\(summary.metrics.plannedCount) files planned")
            )
        case .nothingToCopy:
            // Not "already up to date" when a batch matched nothing: every file
            // the customer confirmed has since moved or changed, and telling
            // them their photos are safely in the destination would be a false
            // assurance — the same one the in-app branch exists to avoid.
            guard !usedFreeTestBatch else {
                return (
                    CoreL10n.text("Nothing left to copy"),
                    CoreL10n.text("The files in that batch have moved or changed, so nothing was copied.")
                )
            }
            // "Already up to date" says something about the destination, so it
            // needs files actually found there and nothing that went wrong. An
            // empty source, a resumed run with nothing pending, or unreadable
            // files end here too.
            let metrics = summary.metrics
            let hadProblems = summary.failureMessage != nil || metrics.hashErrorCount > 0
                || metrics.errorCount > 0 || metrics.failedCount > 0
            if hadProblems {
                return (
                    CoreL10n.text("Nothing was copied"),
                    CoreL10n.text("Chronoframe copied nothing. Your originals were not changed. Open Chronoframe to see why.")
                )
            }
            guard metrics.alreadyInDestinationCount > 0 else {
                return (
                    CoreL10n.text("Nothing was copied"),
                    CoreL10n.text("Chronoframe found nothing to copy. Your originals were not changed.")
                )
            }
            return (CoreL10n.text("Already up to date"), CoreL10n.text("Everything in your folders is already in the destination."))
        case .failed:
            // Only a copy (or its preview) is a "Copy"; a failed Reorganize or
            // Undo must not be announced as one.
            let title = mode == .reorganize || mode == .revert
                ? CoreL10n.text("Failed")
                : CoreL10n.text("Copy failed")
            return (title, summary.failureMessage ?? summary.title)
        case .cancelled:
            return nil  // user-initiated, no notification needed
        default:
            return nil
        }
    }

    private func postRunCompletionNotification(summary: RunSummary) {
        guard Self.isRunningInAppBundle, !Self.notificationsDisabledForUITest else { return }
        guard let text = Self.completionNotificationText(
            summary: summary,
            usedFreeTestBatch: currentRunUsedFreeTestBatch,
            mode: currentMode
        ) else { return }
        let content = UNMutableNotificationContent()
        content.title = text.title
        content.body = text.body

        // Attach the app icon as the notification's hero image so it visibly
        // matches what the user sees in the Dock and the in-app brand mark.
        // macOS also uses this to pick the small badge icon in Notification
        // Center when the cached Launch Services icon is stale.
        if let iconURL = Self.notificationAppIconURL(),
           let attachment = try? UNNotificationAttachment(
                identifier: "chronoframe.app-icon",
                url: iconURL,
                options: [UNNotificationAttachmentOptionsThumbnailHiddenKey: false]
           ) {
            content.attachments = [attachment]
        }

        let request = UNNotificationRequest(
            identifier: UUID().uuidString,
            content: content,
            trigger: nil  // deliver immediately
        )
        UNUserNotificationCenter.current().add(request)
    }

    /// Returns a stable file URL pointing at a PNG of the app icon, suitable
    /// for `UNNotificationAttachment`. Written once per launch to the caches
    /// directory; cached in memory afterward.
    private static var cachedNotificationIconURL: URL?
    private static func notificationAppIconURL() -> URL? {
        #if canImport(AppKit)
        if let cached = cachedNotificationIconURL,
           FileManager.default.fileExists(atPath: cached.path) {
            return cached
        }
        guard let caches = try? FileManager.default.url(
            for: .cachesDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        ) else { return nil }
        let url = caches.appendingPathComponent("Chronoframe-NotificationIcon.png")

        guard let icon = NSImage(named: NSImage.applicationIconName) else { return nil }
        // Render at a fixed point size so the attachment always looks crisp;
        // the bundle icon itself is multi-resolution and `tiffRepresentation`
        // picks a representation based on current size.
        icon.size = NSSize(width: 512, height: 512)
        guard let tiff = icon.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else {
            return nil
        }
        do {
            try png.write(to: url, options: .atomic)
            cachedNotificationIconURL = url
            return url
        } catch {
            return nil
        }
        #else
        return nil
        #endif
    }

    /// An undo whose folder can't be reached is explained on its own, and its
    /// result still names that folder (chronoframe-planning#93).
    private func handleUndoStartFailure(_ error: Error, destinationRoot: String) {
        guard let unreachable = error as? UndoDestinationUnreachableError else {
            handleFailure(error: error)
            return
        }
        artifacts = RunArtifactPaths(destinationRoot: destinationRoot)
        handleFailure(message: unreachable.localizedDescription, stopReason: .undoDestinationUnreachable)
    }

    private func handleFailure(error: Error) {
        let message = UserFacingErrorMessage.message(for: error, context: .run)
        if let trialError = error as? TrialAuthorizationError {
            handleRefusal(
                trialError.refusal,
                offeredBatch: trialError.offeredBatch,
                message: message
            )
            return
        }
        // Reorganize works on an existing library, so "choose a destination, then
        // preview again" would not help there; it keeps the plain failure.
        if error is NASCopyDestinationRefusal, currentMode != .reorganize {
            // The hero shows the whole message; the log only points to it (#81).
            handleFailure(
                message: message,
                logMessage: CoreL10n.text("Nothing was copied. The reason is at the top of this screen."),
                stopReason: .destinationRefused
            )
            return
        }
        handleFailure(message: message)
    }

    /// A refused run did not run, and must not be recorded as one that failed.
    ///
    /// Nothing broke and nothing was written: T8–T10 guarantee a refusal
    /// enqueues nothing, writes no receipt, and moves no file. So there is no
    /// Run History entry to make — that list is built from receipts on disk —
    /// and nothing to notify about. Publishing a `.failed` completion would
    /// additionally tell watched-source bookkeeping that a run finished when
    /// none did.
    ///
    /// Status returns to `.idle` rather than gaining a `RunStatus` case.
    /// `RunStatus` is `String, Codable` and is persisted into receipts and
    /// history; a refusal is not a run outcome and must not become one.
    /// `lastRefusal` is what the UI branches on.
    private func handleRefusal(
        _ refusal: TrialAuthorizationRefusal,
        offeredBatch: FreeTestBatch? = nil,
        message: String
    ) {
        isCancelling = false
        status = .idle
        currentTaskTitle = CoreL10n.text("Idle")
        metrics.speedMBps = 0
        metrics.etaSeconds = nil
        lastRefusal = refusal
        lastOfferedBatch = offeredBatch
        lastErrorMessage = message
        logStore.append(message)
        // Released here, before the unlock sheet is presented. An App Store
        // sheet can sit open indefinitely, and holding the destination lock for
        // that whole time would block every other Chronoframe operation on that
        // folder — including the retry this sheet exists to enable.
        preparedRun?.lease.release()
        preparedRun = nil
        directOperationLease?.release()
        directOperationLease = nil
        closeSecurityScope()
    }

    /// Clear the refusal without starting anything.
    ///
    /// For a customer who closes the unlock sheet. The run stays un-run; there
    /// is nothing to clean up because `handleRefusal` already released
    /// everything it held.
    ///
    /// If the refused request was a copy asked for from a finished preview,
    /// that preview comes back exactly as it was: closing the sheet changes
    /// nothing (FRX H-FRX-2). Nothing is restored while a run is in flight or
    /// after any other outcome, and the restored preview is subject to the same
    /// staleness checks as before the request (they live outside this store).
    public func dismissRefusal() {
        let wasRefused = lastRefusal != nil
        lastRefusal = nil
        lastOfferedBatch = nil
        let snapshot = previewBeforeCopyRequest
        previewBeforeCopyRequest = nil
        guard wasRefused, status == .idle, let snapshot else { return }
        restoreFinishedPreview(snapshot)
    }

    private static func stagedSourceFolders(at sourcePath: String) -> [String] {
        guard DroppedItemStager.isStagingPath(sourcePath),
              case let .items(paths) = MediaDiscovery.dropManifestLookup(inSourceRoot: sourcePath)
        else { return [] }
        return paths
    }

    private func finishedPreviewSnapshot() -> FinishedPreviewSnapshot {
        FinishedPreviewSnapshot(
            currentMode: currentMode,
            currentTaskTitle: currentTaskTitle,
            currentPhase: currentPhase,
            progress: progress,
            metrics: metrics,
            artifacts: artifacts,
            summary: summary,
            prompt: prompt,
            lastPreflight: lastPreflight,
            requestedSourceFolders: requestedSourceFolders,
            lastErrorMessage: lastErrorMessage,
            latestPreviewReviewPath: latestPreviewReviewPath,
            currentFileURL: currentFileURL,
            logLines: logStore.lines
        )
    }

    private func restoreFinishedPreview(_ snapshot: FinishedPreviewSnapshot) {
        status = .dryRunFinished
        currentMode = snapshot.currentMode
        currentTaskTitle = snapshot.currentTaskTitle
        currentPhase = snapshot.currentPhase
        progress = snapshot.progress
        metrics = snapshot.metrics
        artifacts = snapshot.artifacts
        summary = snapshot.summary
        prompt = snapshot.prompt
        lastPreflight = snapshot.lastPreflight
        requestedSourceFolders = snapshot.requestedSourceFolders
        lastErrorMessage = snapshot.lastErrorMessage
        latestPreviewReviewPath = snapshot.latestPreviewReviewPath
        currentFileURL = snapshot.currentFileURL
        logStore.clear()
        for line in snapshot.logLines {
            logStore.append(line)
        }
    }

    private func handleFailure(message: String, logMessage: String? = nil, stopReason: RunStopReason? = nil) {
        flushPendingProgress()
        isCancelling = false
        prompt = nil
        directOperationCancellation = nil
        status = .failed
        currentTaskTitle = CoreL10n.text("Failed")
        metrics.speedMBps = 0
        metrics.etaSeconds = nil
        lastErrorMessage = message
        logStore.append("ERROR: \(logMessage ?? message)")
        summary = RunSummary(
            status: .failed,
            title: CoreL10n.text("Failed"),
            metrics: metrics,
            artifacts: artifacts,
            failureMessage: message,
            stopReason: stopReason
        )
        publishRunCompletion(status: .failed)
        preparedRun?.lease.release()
        preparedRun = nil
        directOperationLease?.release()
        directOperationLease = nil
        closeSecurityScope()
    }

    private func closeSecurityScope() {
        securityScope?.close()
        securityScope = nil
    }

    private func estimatedFileETA(completed: Int, total: Int) -> Double? {
        guard completed > 0, total > completed, let currentPhaseStartDate else {
            return nil
        }

        let elapsed = max(Date().timeIntervalSince(currentPhaseStartDate), 0.001)
        let averageSecondsPerFile = elapsed / Double(completed)
        return averageSecondsPerFile * Double(total - completed)
    }

    private static func usesFileCountETA(_ phase: RunPhase) -> Bool {
        phase == .sourceHashing || phase == .destinationIndexing
    }

    private static func formattedFileProgressTitle(
        phase: RunPhase,
        completed: Int,
        total: Int,
        etaSeconds: Double?
    ) -> String {
        let progress = CorePlurals.fileProgress(completed: completed, total: total)
        guard let etaSeconds, etaSeconds > 0 else {
            return CoreL10n.text("\(phase.displayRunningTitle) \(progress)")
        }
        return CoreL10n.text("\(phase.displayRunningTitle) \(progress) · \(formattedRemainingTime(etaSeconds))")
    }

    private static func formattedRemainingTime(_ seconds: Double) -> String {
        let totalSeconds = max(1, Int(seconds.rounded()))
        if totalSeconds < 60 {
            return CoreL10n.text("less than 1m remaining")
        }
        if totalSeconds < 3_600 {
            return CoreL10n.text("\(totalSeconds / 60)m remaining")
        }
        return CoreL10n.text("\(totalSeconds / 3_600)h \((totalSeconds % 3_600) / 60)m remaining")
    }

    nonisolated static func pendingCopyMessage(
        count: Int,
        forFreeTestBatch: Bool,
        bundle: Bundle = .module
    ) -> String {
        if forFreeTestBatch {
            return count == 1
                ? CoreL10n.text("\(count.formatted()) file from an earlier copy that was interrupted is still waiting. Start copying to resume or discard them, then try the free test batch. Nothing was copied and your originals were not changed.", bundle: bundle)
                : CoreL10n.text("\(count.formatted()) files from an earlier copy that was interrupted are still waiting. Start copying to resume or discard them, then try the free test batch. Nothing was copied and your originals were not changed.", bundle: bundle)
        }
        return count == 1
            ? CoreL10n.text("\(count.formatted()) file from an earlier copy is still waiting. Resume to finish them, or start over with the current plan.", bundle: bundle)
            : CoreL10n.text("\(count.formatted()) files from an earlier copy are still waiting. Resume to finish them, or start over with the current plan.", bundle: bundle)
    }
}
