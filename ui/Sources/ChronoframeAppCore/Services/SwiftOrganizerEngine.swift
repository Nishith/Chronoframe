#if canImport(ChronoframeCore)
import ChronoframeCore
#endif
import Foundation

@MainActor
public final class SwiftOrganizerEngine: OrganizerEngine {
    /// Asked before any transfer enqueues, copies, or writes anything.
    /// Reorganize's gate is T10.
    private let authorizer: any TrialAuthorizing
    /// Told what a revert undid, so the allowance comes back.
    ///
    /// Deliberately a different type from `authorizer`: `TrialRefunding` has no
    /// way to refuse anything, so having it in scope on the revert path cannot
    /// turn into a gate there.
    private let refunder: any TrialRefunding
    private let profilesRepository: any ProfilesRepositorying
    private let planner: DryRunPlanner
    private let transferExecutor: TransferExecutor
    private let revertExecutor: RevertExecutor
    private let reorganizeExecutor: ReorganizeExecutor
    public let copyDestinationQualifier: NASCopyDestinationQualifier
    /// Writes the per-file outcome record (find-and-account C-03). Internal so a
    /// test can make the write fail; production always uses `RunOutcomeRecordIO`.
    typealias OutcomeRecordWriter = @Sendable (RunOutcomeRecord, URL, String) throws -> URL
    var outcomeRecordWriter: OutcomeRecordWriter = { record, destinationRoot, stem in
        try RunOutcomeRecordIO.write(record, destinationRoot: destinationRoot, stem: stem)
    }
    private var activeTask: Task<Void, Never>?
    private var activeRunID: UUID?
    /// Per-run cancellation flag the executors poll inside synchronous
    /// hot paths. Held here so `cancelCurrentRun()` can flip it
    /// alongside `activeTask.cancel()`.
    private var activeCancellationRef: TaskCancellationCheck?

    /// - Parameter authorizer: who may do metered work. **Required on purpose.**
    ///   A default would make every forgotten or future constructor a silent
    ///   licensing bypass — and silent is the operative word, because a missing
    ///   gate does not crash, log, or fail a test. It just gives the product
    ///   away. Requiring it turns that into a compile error and forces each
    ///   composition root to state its policy out loud.
    ///
    ///   Revert deliberately takes no authorizer anywhere: a paywall must never
    ///   be able to strand a library mid-migration.
    /// - Parameter refunder: told what a revert undid. Defaulted, unlike
    ///   `authorizer`: forgetting it leaves a customer over-charged, which is
    ///   visible in their balance and correctable, whereas forgetting the
    ///   authorizer gives the product away silently and permanently.
    public init(
        authorizer: any TrialAuthorizing,
        refunder: any TrialRefunding = NoOpTrialRefunder(),
        profilesRepository: any ProfilesRepositorying = ProfilesRepository(),
        planner: DryRunPlanner = DryRunPlanner(),
        transferExecutor: TransferExecutor = TransferExecutor(),
        revertExecutor: RevertExecutor = RevertExecutor(),
        reorganizeExecutor: ReorganizeExecutor = ReorganizeExecutor(),
        copyDestinationQualifier: NASCopyDestinationQualifier = .live
    ) {
        self.authorizer = authorizer
        self.refunder = refunder
        self.profilesRepository = profilesRepository
        self.planner = planner
        self.transferExecutor = transferExecutor
        self.revertExecutor = revertExecutor
        self.reorganizeExecutor = reorganizeExecutor
        self.copyDestinationQualifier = copyDestinationQualifier
    }

    public func preflight(_ configuration: RunConfiguration) async throws -> RunPreflight {
        let resolvedConfiguration = try resolvedConfiguration(for: configuration)
        let pendingJobs = pendingJobCount(destinationRoot: resolvedConfiguration.destinationPath)

        return RunPreflight(
            configuration: resolvedConfiguration,
            resolvedSourcePath: resolvedConfiguration.sourcePath,
            resolvedDestinationPath: resolvedConfiguration.destinationPath,
            pendingJobCount: pendingJobs,
            profilesFilePath: profilesRepository.profilesFileURL().path
        )
    }

    public func start(_ configuration: RunConfiguration) throws -> AsyncThrowingStream<RunEvent, Error> {
        let resolvedConfiguration = try resolvedConfiguration(for: configuration)

        switch resolvedConfiguration.mode {
        case .preview:
            return makePreviewStream(configuration: resolvedConfiguration)
        case .transfer:
            return makeTransferStream(configuration: resolvedConfiguration, resumePendingJobs: false)
        case .revert, .reorganize:
            // Revert + reorganize are surfaced via dedicated entry points
            // (SwiftOrganizerEngine.revert / .reorganize). They cannot be invoked
            // through the generic start() pipeline because they take additional
            // arguments (a receipt path or a target FolderStructure).
            throw OrganizerEngineError.failedToLaunch(
                "\(resolvedConfiguration.mode.title) runs must be started from their matching app action."
            )
        }
    }

    public func start(
        _ configuration: RunConfiguration,
        batch: FreeTestBatchSelection
    ) throws -> AsyncThrowingStream<RunEvent, Error> {
        let resolvedConfiguration = try resolvedConfiguration(for: configuration)

        guard resolvedConfiguration.mode == .transfer else {
            throw OrganizerEngineError.failedToLaunch(
                "Only a transfer can run as a free test batch."
            )
        }

        return makeTransferStream(
            configuration: resolvedConfiguration,
            resumePendingJobs: false,
            batch: batch
        )
    }

    public func resume(_ configuration: RunConfiguration) throws -> AsyncThrowingStream<RunEvent, Error> {
        let resolvedConfiguration = try resolvedConfiguration(for: configuration)

        switch resolvedConfiguration.mode {
        case .preview:
            return makePreviewStream(configuration: resolvedConfiguration)
        case .transfer:
            return makeTransferStream(configuration: resolvedConfiguration, resumePendingJobs: true)
        case .revert, .reorganize:
            throw OrganizerEngineError.failedToLaunch(
                "\(resolvedConfiguration.mode.title) runs cannot be resumed. Start the action again."
            )
        }
    }

    public func cancelCurrentRun() {
        activeTask?.cancel()
        // Phase 1 finding: also flip the per-run cancellation flag the
        // executors poll. `activeTask.cancel()` only marks the Swift
        // Task; long-running synchronous bodies inside the executor
        // poll `isCancelledRef.isCancelled` and would otherwise not
        // observe the cancel until they reach a Task-cancellation
        // checkpoint (which doesn't exist on the SQLite / file-walk
        // paths).
        activeCancellationRef?.cancel()
        activeCancellationRef = nil
        activeTask = nil
        activeRunID = nil
    }

    /// Returns a thread-safe closure that cancels the currently active run
    /// without clearing `activeTask`, so callers (such as the CLI) can await
    /// `waitForActiveRunToFinish()` before releasing `DestinationOperationLock`
    /// (INV-19).
    public func makeCancellationTrigger() -> @Sendable () -> Void {
        let task = activeTask
        let cancellationRef = activeCancellationRef
        return {
            cancellationRef?.cancel()
            task?.cancel()
        }
    }

    /// Suspends until the active run's detached worker task finishes (including
    /// any in-flight file mutation and receipt finalization), even when the
    /// caller's own `Task` has already been cancelled (INV-19).
    public func waitForActiveRunToFinish() async {
        guard let task = activeTask else { return }
        await task.value
    }

    private func setActiveTask(
        _ task: Task<Void, Never>,
        id: UUID,
        cancellationRef: TaskCancellationCheck? = nil
    ) {
        activeRunID = id
        activeTask = task
        activeCancellationRef = cancellationRef
    }

    private func clearActiveTask(id: UUID) {
        guard activeRunID == id else { return }
        activeTask = nil
        activeRunID = nil
        activeCancellationRef = nil
    }

    // MARK: - Revert

    public func revert(receiptURL: URL, destinationRoot: String) throws -> AsyncThrowingStream<RunEvent, Error> {
        // Validate the receipt up front so we can throw synchronously and let
        // the caller surface a clean error before kicking off any async work.
        let receipt: RevertReceipt
        do {
            receipt = try revertExecutor.loadReceipt(at: receiptURL)
        } catch let error as RevertExecutorError {
            // A malformed receipt blocks this revert action and would keep
            // surfacing if we left the file in place. Quarantine only decoded
            // JSON failures; unreadable receipts may be valid and retryable.
            if case .invalidReceipt = error {
                revertExecutor.quarantineCorruptReceipt(at: receiptURL)
            }
            throw error
        }
        return makeRevertStream(
            receipt: receipt,
            destinationRoot: destinationRoot,
            receiptURL: receiptURL
        )
    }

    private func makeRevertStream(
        receipt: RevertReceipt,
        destinationRoot: String,
        receiptURL: URL
    ) -> AsyncThrowingStream<RunEvent, Error> {
        AsyncThrowingStream { continuation in
            let revertExecutor = self.revertExecutor
            let refunder = self.refunder
            let isCancelledRef = TaskCancellationCheck()
            let runID = UUID()

            let task = Task.detached(priority: .userInitiated) {
                defer {
                    Task { @MainActor in
                        self.clearActiveTask(id: runID)
                    }
                }
                continuation.yield(.startup)
                continuation.yield(.phaseStarted(phase: .revert, total: receipt.transfers.count))

                let observer = RevertExecutionObserver(
                    onTaskProgress: { completed, total in
                        continuation.yield(
                            .phaseProgress(
                                phase: .revert,
                                completed: completed,
                                total: total,
                                copiedCount: nil,
                                bytesCopied: nil,
                                bytesTotal: nil,
                                currentFilePath: nil
                            )
                        )
                    },
                    onIssue: { issue in
                        continuation.yield(.issue(issue))
                    }
                )

                let result = revertExecutor.revert(
                    receipt: receipt,
                    observer: observer,
                    destinationBoundary: URL(fileURLWithPath: destinationRoot, isDirectory: true),
                    isCancelled: { isCancelledRef.isCancelled }
                )

                // Give back the allowance for what this pass actually removed,
                // before the cancellation check: a cancel does not un-remove the
                // files already deleted, and leaving them charged would bill the
                // customer for work that is undone on disk.
                //
                // `reservationRunID` is nil for a receipt that cannot supply a
                // trustworthy key, and the refunder does nothing with nil rather
                // than guessing one.
                await refunder.refundUndoneWork(
                    receiptRunID: receipt.reservationRunID,
                    meter: .organize,
                    itemPaths: result.revertedPaths
                )

                continuation.yield(
                    .phaseCompleted(
                        phase: .revert,
                        result: RunPhaseResult(
                            revertedCount: result.revertedCount,
                            skippedCount: result.skippedCount,
                            missingCount: result.missingCount,
                            unavailableCount: result.unavailableCount
                        )
                    )
                )

                let metrics = RunMetrics(
                    revertedCount: result.revertedCount,
                    skippedCount: result.skippedCount,
                    missingCount: result.missingCount,
                    unavailableCount: result.unavailableCount
                )

                let artifacts = RunArtifactPaths(
                    destinationRoot: destinationRoot,
                    reportPath: receiptURL.path,
                    logFilePath: nil,
                    logsDirectoryPath: URL(fileURLWithPath: destinationRoot)
                        .appendingPathComponent(EngineArtifactLayout.chronoframeDefault.logsDirectoryName, isDirectory: true)
                        .path
                )

                let stoppedEarly = isCancelledRef.isCancelled
                    && result.revertedCount + result.skippedCount + result.missingCount + result.unavailableCount < result.totalTransfers
                let status: RunStatus = stoppedEarly ? .cancelled : (result.totalTransfers == 0 ? .revertEmpty : .reverted)
                let title = stoppedEarly ? CoreL10n.text("Cancelled") : (status == .revertEmpty ? CoreL10n.text("Nothing to revert") : CoreL10n.text("Revert complete"))

                continuation.yield(
                    .complete(
                        RunSummary(
                            status: status,
                            title: title,
                            metrics: metrics,
                            artifacts: artifacts
                        )
                    )
                )
                continuation.finish()
            }

            self.setActiveTask(task, id: runID, cancellationRef: isCancelledRef)
            continuation.onTermination = { @Sendable _ in
                isCancelledRef.cancel()
                task.cancel()
            }
        }
    }

    // MARK: - Reorganize

    public func reorganize(
        destinationRoot: String,
        targetStructure: FolderStructure
    ) throws -> AsyncThrowingStream<RunEvent, Error> {
        let destinationURL = URL(fileURLWithPath: destinationRoot, isDirectory: true)
        // Build the plan synchronously so any walk error throws cleanly.
        let plan = try reorganizeExecutor.plan(
            destinationRoot: destinationURL,
            targetStructure: targetStructure
        )
        return makeReorganizeStream(plan: plan)
    }

    private func makeReorganizeStream(plan: ReorganizePlan) -> AsyncThrowingStream<RunEvent, Error> {
        AsyncThrowingStream { continuation in
            let reorganizeExecutor = self.reorganizeExecutor
            let authorizer = self.authorizer
            let isCancelledRef = TaskCancellationCheck()
            let runID = UUID()

            let task = Task.detached(priority: .userInitiated) {
                defer {
                    Task { @MainActor in
                        self.clearActiveTask(id: runID)
                    }
                }
                continuation.yield(.startup)

                if plan.isEmpty {
                    let metrics = RunMetrics(skippedCount: plan.unchangedCount)
                    let artifacts = RunArtifactPaths(destinationRoot: plan.destinationRoot)
                    continuation.yield(
                        .complete(
                            RunSummary(
                                status: .nothingToReorganize,
                                title: CoreL10n.text("Layout already correct"),
                                metrics: metrics,
                                artifacts: artifacts
                            )
                        )
                    )
                    continuation.finish()
                    return
                }

                // The gate. Reorganize is unlock-only, not metered: it takes no
                // reservation and consumes no allowance, so there is nothing to
                // settle afterwards and nothing to give back on failure.
                //
                // It sits after the empty-plan branch on purpose. A library
                // whose layout is already correct is told so for free —
                // refusing there would be a paywall in front of the word "no",
                // which is the same reason an empty organize run is permitted.
                //
                // Planning stays free too: it only reads, and the plan is
                // already built by the time this stream starts.
                let authorization = await authorizer.authorizeUnlockOnlyWork()
                if let refusal = authorization.refusal {
                    continuation.finish(throwing: TrialAuthorizationError(refusal: refusal))
                    return
                }

                // A cancel can land inside that await, and reorganize MOVES
                // files in place rather than copying them, so starting after a
                // cancel is the worst of the three surfaces to get wrong.
                if isCancelledRef.isCancelled || Task.isCancelled {
                    continuation.finish()
                    return
                }

                continuation.yield(.copyPlanReady(count: plan.moves.count))
                continuation.yield(.phaseStarted(phase: .reorganize, total: plan.moves.count))

                let observer = ReorganizeExecutionObserver(
                    onTaskProgress: { completed, total in
                        continuation.yield(
                            .phaseProgress(
                                phase: .reorganize,
                                completed: completed,
                                total: total,
                                copiedCount: nil,
                                bytesCopied: nil,
                                bytesTotal: nil,
                                currentFilePath: nil
                            )
                        )
                    },
                    onIssue: { issue in
                        continuation.yield(.issue(issue))
                    }
                )

                let result: ReorganizeExecutionResult
                do {
                    result = try reorganizeExecutor.execute(
                        plan: plan,
                        observer: observer,
                        isCancelled: { isCancelledRef.isCancelled }
                    )
                } catch {
                    continuation.finish(throwing: error)
                    return
                }

                continuation.yield(
                    .phaseCompleted(
                        phase: .reorganize,
                        result: RunPhaseResult(
                            failedCount: result.failedCount,
                            skippedCount: result.skippedCount,
                            movedCount: result.movedCount
                        )
                    )
                )

                let metrics = RunMetrics(
                    plannedCount: plan.moves.count,
                    failedCount: result.failedCount,
                    skippedCount: result.skippedCount,
                    movedCount: result.movedCount
                )
                let artifacts = RunArtifactPaths(
                    destinationRoot: plan.destinationRoot,
                    reportPath: result.receiptPath
                )
                let stoppedEarly = isCancelledRef.isCancelled
                    && result.movedCount + result.skippedCount + result.failedCount < result.totalMoves

                continuation.yield(
                    .complete(
                        ReorganizeRunSummary.make(
                            result: result,
                            cancelled: stoppedEarly,
                            completeTitle: CoreL10n.text("Reorganize complete"),
                            metrics: metrics,
                            artifacts: artifacts
                        )
                    )
                )
                continuation.finish()
            }

            self.setActiveTask(task, id: runID, cancellationRef: isCancelledRef)
            continuation.onTermination = { @Sendable _ in
                isCancelledRef.cancel()
                task.cancel()
            }
        }
    }

    private func resolvedConfiguration(for configuration: RunConfiguration) throws -> RunConfiguration {
        let profiles = try profilesRepository.loadProfiles()
        let resolvedConfiguration: RunConfiguration

        if let profileName = configuration.profileName, !profileName.isEmpty {
            guard let profile = profiles.first(where: { $0.name == profileName }) else {
                throw OrganizerEngineError.profileNotFound(profileName)
            }

            resolvedConfiguration = configuration.resolving(profile: profile)
        } else {
            resolvedConfiguration = configuration
        }

        guard FileManager.default.fileExists(atPath: resolvedConfiguration.sourcePath) else {
            throw OrganizerEngineError.sourceDoesNotExist(resolvedConfiguration.sourcePath)
        }

        guard !resolvedConfiguration.destinationPath.isEmpty else {
            throw OrganizerEngineError.destinationMissing
        }

        // Overlapping roots are rejected at every entry point (preflight,
        // start, resume) rather than only at selection time, so a
        // destination that changed between choosing folders and running
        // cannot slip an overlapping pair through (TOCTOU).
        if let conflict = SourceDestinationDisjointness.conflict(
            sourcePath: resolvedConfiguration.sourcePath,
            destinationPath: resolvedConfiguration.destinationPath
        ) {
            throw OrganizerEngineError.sourceOverlapsDestination(conflict)
        }

        switch MediaDiscovery.dropManifestLookup(inSourceRoot: resolvedConfiguration.sourcePath) {
        case let .items(paths):
            if let conflict = SourceDestinationDisjointness.conflict(
                sourceItemPaths: paths,
                destinationPath: resolvedConfiguration.destinationPath
            ) {
                throw OrganizerEngineError.sourceOverlapsDestination(conflict)
            }
        case .unreadable:
            // The listed folders cannot be checked against the destination.
            throw OrganizerEngineError.sourceListUnreadable
        case .absent:
            break
        }

        return resolvedConfiguration
    }

    private func makePreviewStream(configuration: RunConfiguration) -> AsyncThrowingStream<RunEvent, Error> {
        AsyncThrowingStream { continuation in
            let planner = self.planner
            let isCancelledRef = TaskCancellationCheck()
            let runID = UUID()
            let task = Task.detached(priority: .userInitiated) {
                defer {
                    Task { @MainActor in
                        self.clearActiveTask(id: runID)
                    }
                }
                do {
                    // Yield startup immediately so the UI transitions out of "Preparing…"
                    // before the (potentially long) planning walk begins.
                    continuation.yield(.startup)

                    let result = try await planner.planAsync(
                        sourceRoot: URL(fileURLWithPath: configuration.sourcePath, isDirectory: true),
                        destinationRoot: URL(fileURLWithPath: configuration.destinationPath, isDirectory: true),
                        workerCount: max(1, configuration.workerCount),
                        folderStructure: configuration.folderStructure,
                        eventSuggestionMode: configuration.eventSuggestionMode,
                        sourceDateHints: configuration.sourceDateHints,
                        isCancelled: { isCancelledRef.isCancelled || Task.isCancelled },
                        onEvent: { continuation.yield($0) }
                    )

                    if isCancelledRef.isCancelled || Task.isCancelled {
                        continuation.finish()
                        return
                    }

                    let artifacts = try Self.writeDryRunArtifacts(
                        result: result,
                        destinationRoot: configuration.destinationPath
                    )
                    let metrics = RunMetrics(
                        discoveredCount: result.discoveredSourceCount,
                        plannedCount: result.transferCount,
                        alreadyInDestinationCount: result.counts.alreadyInDestinationCount,
                        duplicateCount: result.counts.duplicateCount,
                        hashErrorCount: result.counts.hashErrorCount,
                        dateHistogram: result.dateHistogram,
                        plannedCompanionCount: result.companionOwners.count,
                        unresolvedCompanionCount: result.copyPlan.warnedCompanions.count,
                        newFilesByMonth: FreeMonthBatchPlanner.newFilesByMonth(for: result)
                    )

                    Self.emitPostPlanningEvents(for: result, into: continuation)
                    continuation.yield(
                        .complete(
                            RunSummary(
                                status: .dryRunFinished,
                                title: CoreL10n.text("Preview complete"),
                                metrics: metrics,
                                artifacts: artifacts
                            )
                        )
                    )
                    continuation.finish()
                } catch is CancellationError {
                    if isCancelledRef.isCancelled || Task.isCancelled {
                        continuation.finish()
                    } else {
                        continuation.finish(throwing: CancellationError())
                    }
                } catch {
                    continuation.finish(throwing: error)
                }
            }

            self.setActiveTask(task, id: runID, cancellationRef: isCancelledRef)
            continuation.onTermination = { @Sendable _ in
                isCancelledRef.cancel()
                task.cancel()
            }
        }
    }

    private func makeTransferStream(
        configuration: RunConfiguration,
        resumePendingJobs: Bool,
        batch: FreeTestBatchSelection? = nil
    ) -> AsyncThrowingStream<RunEvent, Error> {
        AsyncThrowingStream { continuation in
            let planner = self.planner
            let transferExecutor = self.transferExecutor
            let authorizer = self.authorizer
            let outcomeRecordWriter = self.outcomeRecordWriter
            let runID = UUID()
            // Finding #3: the transfer's parallel copy/hash work runs on GCD
            // queues where `Task.isCancelled` is always false (there is no
            // current Task). Without a shared flag the workers never observe a
            // cancel and can keep mutating after the UI reported the run
            // stopped. Use the same `TaskCancellationCheck` the preview, revert,
            // and reorganize streams already plumb through.
            let isCancelledRef = TaskCancellationCheck()
            let task = Task.detached(priority: .userInitiated) {
                defer {
                    Task { @MainActor in
                        self.clearActiveTask(id: runID)
                    }
                }
                let destinationURL = URL(fileURLWithPath: configuration.destinationPath, isDirectory: true)
                let databaseURL = destinationURL.appendingPathComponent(EngineArtifactLayout.chronoframeDefault.queueDatabaseFilename)
                let logURL = destinationURL.appendingPathComponent(EngineArtifactLayout.chronoframeDefault.runLogFilename)
                let runLogger = PersistentRunLogger(logURL: logURL)

                do {
                    try runLogger.open()

                    let database = try OrganizerDatabase(url: databaseURL)
                    defer {
                        database.close()
                        runLogger.close()
                    }

                    runLogger.log(
                        "=== Run started: src=\(configuration.sourcePath) dst=\(configuration.destinationPath) dry_run=False workers=\(max(1, configuration.workerCount)) ==="
                    )

                    let cleanedTemporaryFiles = transferExecutor.cleanupTemporaryFiles(at: destinationURL)
                    if cleanedTemporaryFiles > 0 {
                        runLogger.warn("Cleaned up \(cleanedTemporaryFiles) orphaned .tmp files from previous interrupted run")
                        continuation.yield(
                            .issue(
                                RunIssue(
                                    severity: .info,
                                    message: CorePlurals.cleanedTemporaryFiles(cleanedTemporaryFiles)
                                )
                            )
                        )
                    }

                    // Phase 1 finding #3: consolidate any PENDING
                    // receipts left by a crashed previous run, so the
                    // files it copied before the crash become
                    // revertable from Run History instead of being
                    // orphaned in the destination.
                    let recovered = transferExecutor.recoverInterruptedRuns(at: destinationURL)
                    if recovered > 0 {
                        runLogger.warn("Recovered \(recovered) interrupted run receipt(s) from prior session(s)")
                        continuation.yield(
                            .issue(
                                RunIssue(
                                    severity: .info,
                                    message: recovered == 1
                                        ? CoreL10n.text("Recovered \(recovered) interrupted copy from an earlier session. It appears in History and can be undone.")
                                        : CoreL10n.text("Recovered \(recovered) interrupted copies from an earlier session. They appear in History and can be undone.")
                                )
                            )
                        )
                    }

                    let recoveredDedupe = DeduplicateExecutor.recoverInterruptedRuns(at: destinationURL)
                    if recoveredDedupe > 0 {
                        runLogger.warn("Recovered \(recoveredDedupe) interrupted deduplicate receipt(s) from prior session(s)")
                        continuation.yield(
                            .issue(
                                RunIssue(
                                    severity: .info,
                                    message: recoveredDedupe == 1
                                        ? CoreL10n.text("Recovered \(recoveredDedupe) interrupted duplicate cleanup from an earlier session. It appears in History and can be undone.")
                                        : CoreL10n.text("Recovered \(recoveredDedupe) interrupted duplicate cleanups from an earlier session. They appear in History and can be undone.")
                                )
                            )
                        )
                    }

                    continuation.yield(.startup)

                    if resumePendingJobs {
                        try await Self.resumeTransfer(
                            configuration: configuration,
                            database: database,
                            destinationURL: destinationURL,
                            transferExecutor: transferExecutor,
                            authorizer: authorizer,
                            outcomeRecordWriter: outcomeRecordWriter,
                            runLogger: runLogger,
                            isCancelled: { isCancelledRef.isCancelled || Task.isCancelled },
                            continuation: continuation
                        )
                    } else {
                        try await Self.startTransfer(
                            configuration: configuration,
                            planner: planner,
                            database: database,
                            destinationURL: destinationURL,
                            transferExecutor: transferExecutor,
                            authorizer: authorizer,
                            batch: batch,
                            outcomeRecordWriter: outcomeRecordWriter,
                            runLogger: runLogger,
                            isCancelled: { isCancelledRef.isCancelled || Task.isCancelled },
                            continuation: continuation
                        )
                    }
                } catch {
                    if isCancelledRef.isCancelled || Task.isCancelled {
                        continuation.finish()
                    } else {
                        continuation.finish(throwing: error)
                    }
                }
            }

            // Register the shared flag so `cancelCurrentRun()` flips it (the GCD
            // workers poll it) in addition to cancelling the Swift Task.
            self.setActiveTask(task, id: runID, cancellationRef: isCancelledRef)
            continuation.onTermination = { @Sendable _ in
                task.cancel()
                isCancelledRef.cancel()
            }
        }
    }

    private func pendingJobCount(destinationRoot: String) -> Int {
        let dbURL = URL(fileURLWithPath: destinationRoot).appendingPathComponent(".organize_cache.db")
        guard FileManager.default.fileExists(atPath: dbURL.path) else { return 0 }

        do {
            let database = try OrganizerDatabase(url: dbURL, readOnly: true)
            defer { database.close() }
            return try database.pendingJobCount()
        } catch {
            return 0
        }
    }

    private nonisolated static func startTransfer(
        configuration: RunConfiguration,
        planner: DryRunPlanner,
        database: OrganizerDatabase,
        destinationURL: URL,
        transferExecutor: TransferExecutor,
        authorizer: any TrialAuthorizing,
        batch: FreeTestBatchSelection?,
        outcomeRecordWriter: OutcomeRecordWriter,
        runLogger: PersistentRunLogger,
        isCancelled: @escaping @Sendable () -> Bool,
        continuation: AsyncThrowingStream<RunEvent, Error>.Continuation
    ) async throws {
        let startedAt = Date()
        let plan = try await planner.planAsync(
            sourceRoot: URL(fileURLWithPath: configuration.sourcePath, isDirectory: true),
            destinationRoot: destinationURL,
            workerCount: max(1, configuration.workerCount),
            folderStructure: configuration.folderStructure,
            eventSuggestionMode: configuration.eventSuggestionMode,
            sourceDateHints: configuration.sourceDateHints,
            isCancelled: isCancelled,
            onEvent: { continuation.yield($0) }
        )

        if isCancelled() {
            continuation.finish()
            return
        }

        // A request to see one free month is a question, not a run (FRX C-06).
        // Answer it with the proposal and stop: nothing below this point is
        // reached, so nothing is reserved, queued, copied or receipted. A plan
        // with nothing in it falls through, where the request (which confirms
        // no file) reduces to nothing and takes the no-copy branch below.
        if let request = batch?.monthRequest, plan.transferCount > 0 {
            throw TrialAuthorizationError.proposingFreeMonth(request, result: plan)
        }

        // A confirmed free test batch narrows the plan before anything else
        // sees it (T15), so the events, the log line, the gate, and the queue
        // all describe the run that is actually about to happen. Reducing after
        // any of those would report work this run is not going to do.
        //
        // Subtractive by construction: the selection names source paths and the
        // identity each had when it was confirmed, so a re-plan that turned up
        // new or altered files cannot smuggle them in here.
        let result = batch.map { plan.reduced(to: $0) } ?? plan

        // The narrowed selection's own source paths, not the originally
        // confirmed ones: `plan.reduced(to:)` already drops any confirmed
        // path whose identity changed or vanished before this re-plan, and a
        // consumer deciding what to acknowledge (e.g. a watched-source
        // checkpoint) must see that same subset, not what was merely offered.
        let retainedBatchSourcePaths: Set<String>? = batch != nil ? Set(result.transfers.map(\.sourcePath)) : nil

        // One ID for the whole run, minted here and threaded down through the
        // trial reservation, the queued rows, the executor, and the audit
        // receipt — which is what lets crash recovery and refunds match a
        // reservation to the work that actually happened. Minted before the
        // endings that copy nothing so their Copy Summary carries the ID this
        // copy would have used (find-and-account C-13); nothing else reads it
        // before the gate below, so a real transfer's ID is unchanged.
        let runID = UUID()

        // The three endings below never reach the executor. Each writes the
        // Copy Summary record through the same path as a real transfer, inside
        // the lease taken in `prepare`, with no job rows and no receipts, and
        // returns the artifacts for its summary (C-13, D-FAA-213). A failed
        // write is one warning, emitted just before `.complete`.
        func noCopyArtifacts(status: RunStatus) -> RunArtifactPaths {
            var artifacts = transferExecutor.artifactPaths(destinationRoot: destinationURL)
            let outcomeRecord = writeOutcomeRecord(
                runID: runID,
                scope: batch != nil ? .freeBatch : .full,
                sourceRoot: configuration.sourcePath,
                destinationURL: destinationURL,
                startedAt: startedAt,
                runStatus: status,
                previewItems: result.previewReviewItems,
                // The unreduced plan's: a sidecar whose owner is outside a free
                // test batch is still a file found, listed as waiting (INV-30).
                companionOwners: plan.companionOwners,
                unresolvedCompanions: result.copyPlan.unresolvedCompanions,
                batchSourcePaths: retainedBatchSourcePaths,
                exclusions: result.exclusions,
                photosAssetIdentifiers: configuration.sourceAssetIdentifiers,
                database: database,
                logsDirectoryPath: artifacts.logsDirectoryPath,
                writer: outcomeRecordWriter,
                runLogger: runLogger
            )
            artifacts.outcomeRecordPath = outcomeRecord.path
            if let warning = outcomeRecord.warning {
                continuation.yield(.issue(warning))
            }
            // Only the newest no-copy Copy Summary per source folder is kept (C-16).
            // After a successful write only; nothing is shown, the names go to the log.
            if let writtenPath = outcomeRecord.path,
               let written = try? RunOutcomeRecordIO.read(at: URL(fileURLWithPath: writtenPath)) {
                let removed = RunOutcomeRecordIO.removeSupersededNoCopyRecords(
                    keeping: URL(fileURLWithPath: writtenPath),
                    record: written,
                    destinationRoot: destinationURL
                )
                if !removed.isEmpty {
                    runLogger.log("Removed older no-copy Copy Summary file(s): \(removed.map(\.lastPathComponent).joined(separator: ", "))")
                }
            }
            return artifacts
        }

        emitPostPlanningEvents(for: result, into: continuation)
        runLogger.log(
            "Classification: \(result.counts.alreadyInDestinationCount) already in dest, \(result.counts.newCount) new, \(result.counts.duplicateCount) internal dups, \(result.counts.hashErrorCount) hash errors"
        )

        for info in result.infoMessages {
            runLogger.log(info)
        }
        for warning in result.warningMessages {
            runLogger.warn(warning)
        }

        // A batch that came back smaller than the customer confirmed. The
        // selection guarantees this is a subset of what the sheet listed, so
        // nothing unseen is copied — but saying nothing about the difference
        // would be a quiet truncation of a plan they explicitly agreed to.
        if let batch,
           let shortfall = FreeTestBatchPlanner.shortfallMessage(
               confirmed: batch.count,
               copying: result.transferCount
           ) {
            runLogger.warn(shortfall)
            for path in batch.missingSourcePaths(after: result.transfers) {
                runLogger.log("Not copied, no longer available: \(path)")
            }
            continuation.yield(.issue(RunIssue(severity: .warning, message: shortfall)))
        }

        // A batch that reduced to nothing is not an up-to-date library: every
        // file the customer confirmed has since been moved, deleted, or edited.
        // Falling through to the branch below would tell them their photos are
        // already safely copied, which is the opposite of what happened. No new
        // `RunStatus` for it — `.nothingToCopy` is accurate, and the warning
        // says why.
        if batch != nil, result.transferCount == 0 {
            let message = CoreL10n.text("None of the files in that batch are still where they were when you confirmed it, so nothing was copied. Your originals were left untouched. Run a preview to see what is there now.")
            runLogger.warn("Free test batch matched no planned transfers; nothing was enqueued or copied.")
            continuation.yield(.issue(RunIssue(severity: .warning, message: message)))
            let artifacts = noCopyArtifacts(status: .nothingToCopy)
            continuation.yield(
                .complete(
                    RunSummary(
                        status: .nothingToCopy,
                        title: CoreL10n.text("Nothing left to copy"),
                        metrics: RunMetrics(
                            discoveredCount: result.discoveredSourceCount,
                            plannedCount: 0,
                            alreadyInDestinationCount: result.counts.alreadyInDestinationCount,
                            duplicateCount: result.counts.duplicateCount,
                            hashErrorCount: result.counts.hashErrorCount,
                            dateHistogram: result.dateHistogram
                        ),
                        artifacts: artifacts,
                        copiedBatchSourcePaths: retainedBatchSourcePaths
                    )
                )
            )
            continuation.finish()
            return
        }

        if result.transferCount == 0 {
            // Finding #4: zero planned copies is only genuinely "up to date"
            // when every discovered file was accounted for. If some sources
            // could not be hashed, files are missing from the destination and
            // reporting success would be a lie.
            if result.counts.hashErrorCount > 0 {
                runLogger.warn("Nothing planned to copy, but \(result.counts.hashErrorCount) source file(s) could not be read")
                let artifacts = noCopyArtifacts(status: .failed)
                continuation.yield(
                    .complete(
                        RunSummary(
                            status: .failed,
                            title: CoreL10n.text("Some files couldn't be read"),
                            metrics: RunMetrics(
                                discoveredCount: result.discoveredSourceCount,
                                plannedCount: 0,
                                alreadyInDestinationCount: result.counts.alreadyInDestinationCount,
                                duplicateCount: result.counts.duplicateCount,
                                hashErrorCount: result.counts.hashErrorCount,
                                dateHistogram: result.dateHistogram
                            ),
                            artifacts: artifacts,
                            failureMessage: CorePlurals.unreadableSourceFiles(result.counts.hashErrorCount)
                        )
                    )
                )
                continuation.finish()
                return
            }
            runLogger.log("Nothing to copy — all files already in destination")
            let artifacts = noCopyArtifacts(status: .nothingToCopy)
            continuation.yield(
                .complete(
                    RunSummary(
                        status: .nothingToCopy,
                        title: CoreL10n.text("Already up to date"),
                        metrics: RunMetrics(
                            discoveredCount: result.discoveredSourceCount,
                            plannedCount: 0,
                            alreadyInDestinationCount: result.counts.alreadyInDestinationCount,
                            duplicateCount: result.counts.duplicateCount,
                            hashErrorCount: result.counts.hashErrorCount,
                            dateHistogram: result.dateHistogram
                        ),
                        artifacts: artifacts
                    )
                )
            )
            continuation.finish()
            return
        }

        // The gate. It sits after planning and after the zero-transfer branches
        // — planning and preview are free and must stay free — and before the
        // first thing that persists an intention to mutate. A refusal therefore
        // leaves no queued rows, no receipt, and no copied file.
        do {
            try await authorizeTransfer(
                runID: runID,
                fileCount: result.transferCount,
                destinationURL: destinationURL,
                authorizer: authorizer,
                runLogger: runLogger
            )
        } catch let error as TrialAuthorizationError {
            // The plan is still in hand here, and this is the only place it is.
            // A refusal that leaves allowance on the table carries the smaller
            // run that would fit, so the UI can offer it instead of sending
            // someone to Finder to build a smaller folder by hand (T15).
            throw TrialAuthorizationError.offeringFreeMonthBatch(
                error,
                result: result
            )
        }

        // The gate is the only suspension point between the last cancellation
        // check and the first mutation, and it can be a slow one — resolving
        // entitlement may wait on the App Store. Recheck cancellation before
        // enqueuing or copying; the UI retains its destination lease while the
        // engine stops, but a cancelled authorization must not begin mutation.
        //
        // Releasing is safe here, and only here: the reservation was taken
        // moments ago and provably nothing has been enqueued, copied, or
        // written under it. That is the one condition `releaseMeteredWork`
        // allows; an ambiguous outcome anywhere later stays charged.
        if isCancelled() {
            await authorizer.releaseMeteredWork(runID: runID)
            continuation.finish()
            return
        }

        do {
            try database.enqueuePlannedTransfers(result.transfers, runID: runID)
        } catch {
            // CF-49: Nothing was enqueued or copied under `runID`; release the
            // reservation immediately so a failed enqueue never leaks allowance.
            await authorizer.releaseMeteredWork(runID: runID)
            throw error
        }

        let errorCounter = IssueCounter()
        let executionResult: TransferExecutionResult
        do {
            executionResult = try transferExecutor.executeQueuedJobs(
                database: database,
                destinationRoot: destinationURL,
                verifyCopies: configuration.verifyCopies,
                runLogger: runLogger,
                status: .pending,
                filterRunID: runID,
                orderByInsertion: true,
                maxConcurrentCopies: Self.maxConcurrentCopies(for: configuration),
                observer: TransferExecutionObserver(
                    onPhaseStarted: { total, _ in
                        continuation.yield(.phaseStarted(phase: .copy, total: total))
                    },
                    onPhaseProgress: { attempted, total, copiedCount, bytesCopied, bytesTotal, currentSourcePath in
                        continuation.yield(
                            .phaseProgress(
                                phase: .copy,
                                completed: attempted,
                                total: total,
                                copiedCount: copiedCount,
                                bytesCopied: Int(bytesCopied),
                                bytesTotal: Int(bytesTotal),
                                currentFilePath: currentSourcePath
                            )
                        )
                    },
                    onIssue: { issue in
                        if issue.severity == .error {
                            errorCounter.increment()
                        }
                        continuation.yield(.issue(issue))
                    }
                ),
                isCancelled: isCancelled,
                runID: runID
            )
        } catch {
            // CF-49: If execution threw before it began mutating any job, remove
            // the unexecuted pending jobs for `runID` and release the reservation
            // (only once zero pending jobs remain, so a future resume can never
            // inherit a released runID). A job with a recorded mutation state
            // may have a file in the destination and is the recovery record for
            // it, so that outcome is ambiguous: keep the rows and settle instead.
            if let started = try? database.mutationStartedJobCount(runID: runID), started == 0 {
                try? database.clearPendingJobs(runID: runID)
                if let remaining = try? database.resumableJobCount(runID: runID), remaining == 0 {
                    await authorizer.releaseMeteredWork(runID: runID)
                }
            } else {
                await settleReservation(runID: runID, database: database, authorizer: authorizer)
            }
            throw error
        }

        // Before the cancellation check, not after: a cancel that arrives once
        // the last job has already landed leaves a settleable run, and skipping
        // the settle would keep it charged at the full reserved amount until a
        // later recovery pass happened to visit this destination.
        await settleReservation(runID: runID, database: database, authorizer: authorizer)

        continuation.yield(
            .phaseCompleted(
                phase: .copy,
                result: RunPhaseResult(
                    copiedCount: executionResult.copiedCount,
                    failedCount: executionResult.failedCount
                )
            )
        )
        runLogger.log("Run complete")
        // Finding #4: a run that finished without hitting the abort threshold is
        // not necessarily a success. If any planned file failed to copy, was
        // skipped (source changed or unreadable), or could not be hashed during
        // planning, files are missing from the destination — report it honestly
        // rather than as "Done".
        let leftUnprocessed = executionResult.failedCount > 0
            || executionResult.skippedCount > 0
            || result.counts.hashErrorCount > 0
        let completedStatus: RunStatus
        let completedTitle: String
        if executionResult.abortReason == "Transfer was cancelled before all queued files were processed." {
            completedStatus = .cancelled
            completedTitle = CoreL10n.text("Cancelled")
        } else if executionResult.status != "COMPLETED" {
            completedStatus = .failed
            completedTitle = CoreL10n.text("Transfer stopped")
        } else if leftUnprocessed {
            completedStatus = .failed
            completedTitle = CoreL10n.text("Transfer incomplete")
        } else {
            completedStatus = .finished
            completedTitle = CoreL10n.text("Done")
        }
        var summaryArtifacts = executionResult.artifacts
        summaryArtifacts.receiptPath = receiptURL(
            runID: runID,
            logsDirectoryPath: summaryArtifacts.logsDirectoryPath
        )?.path
        // Still inside the copy's destination lease (taken in `prepare`, released
        // by `RunSessionStore` once it has consumed the `.complete` below).
        let outcomeRecord = writeOutcomeRecord(
            runID: runID,
            scope: batch != nil ? .freeBatch : .full,
            sourceRoot: configuration.sourcePath,
            destinationURL: destinationURL,
            startedAt: startedAt,
            runStatus: completedStatus,
            previewItems: result.previewReviewItems,
            // The unreduced plan's: see `noCopyArtifacts` above.
            companionOwners: plan.companionOwners,
            unresolvedCompanions: result.copyPlan.unresolvedCompanions,
            batchSourcePaths: retainedBatchSourcePaths,
            exclusions: result.exclusions,
            photosAssetIdentifiers: configuration.sourceAssetIdentifiers,
            database: database,
            logsDirectoryPath: summaryArtifacts.logsDirectoryPath,
            writer: outcomeRecordWriter,
            runLogger: runLogger
        )
        summaryArtifacts.outcomeRecordPath = outcomeRecord.path
        if let warning = outcomeRecord.warning {
            continuation.yield(.issue(warning))
        }
        continuation.yield(
            .complete(
                RunSummary(
                    status: completedStatus,
                    title: completedTitle,
                    metrics: RunMetrics(
                        discoveredCount: result.discoveredSourceCount,
                        plannedCount: result.transferCount,
                        alreadyInDestinationCount: result.counts.alreadyInDestinationCount,
                        duplicateCount: result.counts.duplicateCount,
                        hashErrorCount: result.counts.hashErrorCount,
                        copiedCount: executionResult.copiedCount,
                        failedCount: executionResult.failedCount,
                        errorCount: errorCounter.value,
                        bytesCopied: executionResult.bytesCopied,
                        bytesTotal: executionResult.bytesTotal,
                        skippedCount: executionResult.skippedCount,
                        dateHistogram: result.dateHistogram,
                        plannedCompanionCount: result.companionOwners.count,
                        copiedCompanionCount: copiedCompanionCount(
                            plannedCompanionCount: result.companionOwners.count,
                            executionResult: executionResult,
                            plannedTransferCount: result.transferCount,
                            runID: runID
                        ),
                        unresolvedCompanionCount: result.copyPlan.warnedCompanions.count
                    ),
                    artifacts: summaryArtifacts,
                    failureMessage: completedStatus == .failed
                        ? Self.copyFailureMessage(
                            for: executionResult, unreadable: result.counts.hashErrorCount, resumed: false
                        )
                        : nil,
                    // Only report retained batch paths on an actual finish:
                    // `retainedBatchSourcePaths` is the set the re-plan
                    // enqueued, not the set that necessarily copied, and a
                    // consumer keying off "retained" for acknowledgment must
                    // never see it for a run that left files unprocessed.
                    copiedBatchSourcePaths: completedStatus == .finished ? retainedBatchSourcePaths : nil,
                    stopReason: executionResult.stopReason
                )
            )
        )
        continuation.finish()
    }

    private nonisolated static func resumeTransfer(
        configuration: RunConfiguration,
        database: OrganizerDatabase,
        destinationURL: URL,
        transferExecutor: TransferExecutor,
        authorizer: any TrialAuthorizing,
        outcomeRecordWriter: OutcomeRecordWriter,
        runLogger: PersistentRunLogger,
        isCancelled: @escaping @Sendable () -> Bool,
        continuation: AsyncThrowingStream<RunEvent, Error>.Continuation
    ) async throws {
        let startedAt = Date()
        let pendingJobCount = try database.pendingJobCount()
        runLogger.log("Found \(pendingJobCount) pending jobs from interrupted session")

        if pendingJobCount == 0 {
            continuation.yield(
                .complete(
                    RunSummary(
                        status: .nothingToCopy,
                        title: CoreL10n.text("Already up to date"),
                        metrics: RunMetrics(),
                        artifacts: transferExecutor.artifactPaths(destinationRoot: destinationURL)
                    )
                )
            )
            continuation.finish()
            return
        }

        // The Run screen's Timeline reads buckets from `metrics.dateHistogram`,
        // which is populated by this event. The fresh-transfer path emits it
        // from the planner result; on resume there's no planner run, so we
        // reconstruct it from the persisted job queue.
        let (resumedHistogram, pendingCompanions) = try resumePlan(database: database, destinationURL: destinationURL)
        continuation.yield(.copyPlanReady(count: pendingJobCount, companionCount: pendingCompanions.count))
        if !resumedHistogram.isEmpty {
            continuation.yield(.dateHistogram(buckets: resumedHistogram))
        }

        // Continue the run being resumed rather than minting a new identity: the
        // queued rows, the receipt, and the trial reservation are all keyed by
        // this ID, and a resume must not look like a second run. Jobs enqueued
        // before run IDs were threaded carry none, so fall back to a fresh ID
        // rather than leaving the rows unattributable.
        let inheritedRunID = try database.queuedRunID(status: .pending)
        let resumeRunID = inheritedRunID ?? UUID()
        // Files this run failed or skipped before it stopped. Only waiting jobs are resumed, so
        // these are still missing at the end and the result has to say so.
        let failedEarlier = try inheritedRunID.map { try database.queuedJobCount(status: .failed, runID: $0) } ?? 0
        let skippedEarlier = try inheritedRunID.map { try database.queuedJobCount(status: .skipped, runID: $0) } ?? 0

        // Resuming does not double-charge, and does not need a special case to
        // avoid doing so: re-reserving a run ID that already has a reservation
        // row returns the stored decision and writes nothing (`TrialLedger`).
        //
        // The gate is still asked, because the fallback ID above is minted
        // exactly when the queue cannot be attributed to one run — legacy rows
        // predating run IDs, or a queue holding more than one run's leftovers.
        // No reservation covers that work, so it is metered here rather than
        // becoming a way to copy for free by resuming instead of starting.
        try await authorizeTransfer(
            runID: resumeRunID,
            fileCount: pendingJobCount,
            destinationURL: destinationURL,
            authorizer: authorizer,
            runLogger: runLogger
        )

        // Same window as the fresh path: the gate can suspend, and a cancel
        // inside it must prevent any new mutation.
        //
        // Only a run ID minted moments ago is released. An INHERITED
        // reservation may already cover files the interrupted run copied, and
        // `release` zeroes a reservation outright — giving that charge back
        // would make work that is sitting in the destination free.
        if isCancelled() {
            if inheritedRunID == nil {
                await authorizer.releaseMeteredWork(runID: resumeRunID)
            }
            continuation.finish()
            return
        }

        let errorCounter = IssueCounter()
        let executionResult: TransferExecutionResult
        do {
            executionResult = try transferExecutor.executeQueuedJobs(
                database: database,
                destinationRoot: destinationURL,
                verifyCopies: configuration.verifyCopies,
                runLogger: runLogger,
                status: .pending,
                orderByInsertion: true,
                maxConcurrentCopies: Self.maxConcurrentCopies(for: configuration),
                observer: TransferExecutionObserver(
                    onPhaseStarted: { total, _ in
                        continuation.yield(.phaseStarted(phase: .copy, total: total))
                    },
                    onPhaseProgress: { attempted, total, copiedCount, bytesCopied, bytesTotal, currentSourcePath in
                        continuation.yield(
                            .phaseProgress(
                                phase: .copy,
                                completed: attempted,
                                total: total,
                                copiedCount: copiedCount,
                                bytesCopied: Int(bytesCopied),
                                bytesTotal: Int(bytesTotal),
                                currentFilePath: currentSourcePath
                            )
                        )
                    },
                    onIssue: { issue in
                        if issue.severity == .error {
                            errorCounter.increment()
                        }
                        continuation.yield(.issue(issue))
                    }
                ),
                isCancelled: isCancelled,
                runID: resumeRunID
            )
        } catch {
            // CF-49: For a freshly minted fallback runID (not inherited from an
            // earlier run's queue), release only if no job was stamped with it,
            // which happens when the executor begins mutating that job; a
            // stamped row could let a later resume inherit a released runID.
            // Otherwise settle.
            if inheritedRunID == nil,
               let started = try? database.mutationStartedJobCount(runID: resumeRunID),
               started == 0 {
                await authorizer.releaseMeteredWork(runID: resumeRunID)
            } else {
                await settleReservation(runID: resumeRunID, database: database, authorizer: authorizer)
            }
            throw error
        }

        await settleReservation(runID: resumeRunID, database: database, authorizer: authorizer)

        let failedCount = failedEarlier + executionResult.failedCount
        let skippedCount = skippedEarlier + executionResult.skippedCount
        continuation.yield(
            .phaseCompleted(
                phase: .copy,
                result: RunPhaseResult(
                    copiedCount: executionResult.copiedCount,
                    failedCount: failedCount
                )
            )
        )
        runLogger.log("Resumed session complete")
        // Finding #4: mirror the fresh-transfer honesty — a resumed run that
        // failed or skipped any pending job did not finish the job queue.
        let leftUnprocessed = failedCount > 0 || skippedCount > 0
        let completedStatus: RunStatus
        let completedTitle: String
        if executionResult.abortReason == "Transfer was cancelled before all queued files were processed." {
            completedStatus = .cancelled
            completedTitle = CoreL10n.text("Cancelled")
        } else if executionResult.status != "COMPLETED" {
            completedStatus = .failed
            completedTitle = CoreL10n.text("Transfer stopped")
        } else if leftUnprocessed {
            completedStatus = .failed
            completedTitle = CoreL10n.text("Transfer incomplete")
        } else {
            completedStatus = .finished
            completedTitle = CoreL10n.text("Done")
        }
        var summaryArtifacts = executionResult.artifacts
        // D-FAA-144 (revises D-FAA-109): a continued copy exposes its receipt only
        // when the run ID has exactly one. With two or more the files are split
        // across receipts, and Undo for just one of them would be misleading.
        let resumeReceipts = receiptURLs(
            runID: resumeRunID,
            logsDirectoryPath: summaryArtifacts.logsDirectoryPath
        )
        if resumeReceipts.count == 1 {
            summaryArtifacts.receiptPath = resumeReceipts[0].path
        }
        // Still inside the copy's destination lease (see `startTransfer`).
        let outcomeRecord = writeOutcomeRecord(
            runID: resumeRunID,
            scope: .resumed,
            sourceRoot: configuration.sourcePath,
            destinationURL: destinationURL,
            startedAt: startedAt,
            runStatus: completedStatus,
            previewItems: [],
            companionOwners: [:],
            unresolvedCompanions: [],
            batchSourcePaths: nil,
            exclusions: RunDiscoveryExclusions(),
            photosAssetIdentifiers: configuration.sourceAssetIdentifiers,
            database: database,
            logsDirectoryPath: summaryArtifacts.logsDirectoryPath,
            writer: outcomeRecordWriter,
            runLogger: runLogger
        )
        summaryArtifacts.outcomeRecordPath = outcomeRecord.path
        if let warning = outcomeRecord.warning {
            continuation.yield(.issue(warning))
        }
        continuation.yield(
            .complete(
                RunSummary(
                    status: completedStatus,
                    title: completedTitle,
                    metrics: RunMetrics(
                        plannedCount: pendingJobCount + failedEarlier + skippedEarlier,
                        copiedCount: executionResult.copiedCount,
                        failedCount: failedCount,
                        errorCount: errorCounter.value,
                        bytesCopied: executionResult.bytesCopied,
                        bytesTotal: executionResult.bytesTotal,
                        skippedCount: skippedCount,
                        dateHistogram: resumedHistogram,
                        plannedCompanionCount: pendingCompanions.count,
                        copiedCompanionCount: resumedCompanionCount(
                            pendingCompanions: pendingCompanions, database: database
                        )
                    ),
                    artifacts: summaryArtifacts,
                    failureMessage: completedStatus == .failed
                        ? Self.copyFailureMessage(
                            for: executionResult, failed: failedCount, skipped: skippedCount, resumed: true
                        )
                        : nil,
                    stopReason: executionResult.stopReason
                )
            )
        )
        continuation.finish()
    }

    // MARK: - Trial gate (free-trial step 4, T8)

    /// Reserve trial allowance for `fileCount` files, or refuse the run.
    ///
    /// Throws rather than returning, so a caller cannot forget to check: every
    /// path that reaches a mutation has to have gone through a `try`.
    private nonisolated static func authorizeTransfer(
        runID: UUID,
        fileCount: Int,
        destinationURL: URL,
        authorizer: any TrialAuthorizing,
        runLogger: PersistentRunLogger
    ) async throws {
        let authorization = await authorizer.authorizeMeteredWork(
            runID: runID,
            meter: .organize,
            count: fileCount,
            // Standardized because reconciliation matches an open reservation
            // to a destination by path. It resolves symlinks on both sides, so
            // this only has to avoid gratuitous `.`/`..` differences.
            destinationRoot: destinationURL.standardizedFileURL.path
        )
        guard let refusal = authorization.refusal else { return }

        // Deliberately says nothing about why. The log lives inside the
        // destination the customer can hand to anyone; the reason belongs in
        // the message they see, not in a file on disk.
        runLogger.warn(
            "Transfer not started: \(fileCount) file(s) were not authorized. Nothing was enqueued or copied."
        )
        throw TrialAuthorizationError(refusal: refusal)
    }

    /// Settle the run's reservation with the number of files that actually
    /// landed.
    ///
    /// This is `FileSystemTrialReconciliationEvidence`'s rule for organize,
    /// applied in-process while the database is already open, and it is
    /// deliberately the same rule rather than a shortcut:
    ///
    /// - **Jobs still pending means the run is not over.** A crashed or aborted
    ///   run keeps its unfinished jobs `PENDING` so the user can resume. Settling
    ///   now would charge the partial count, and because `finalize` only ever
    ///   acts on an open reservation, everything the resume then copies would be
    ///   free.
    /// - **A count that cannot be read settles nothing.** `finalize` is one-way,
    ///   so a wrong number can never be corrected; an open reservation stays
    ///   charged in full and is retried by reconciliation, which is the
    ///   recoverable direction to be wrong in.
    ///
    /// Nothing here releases. A run whose outcome is ambiguous stays charged
    /// until evidence — not an assumption — says otherwise.
    private nonisolated static func settleReservation(
        runID: UUID,
        database: OrganizerDatabase,
        authorizer: any TrialAuthorizing
    ) async {
        guard let resumable = try? database.resumableJobCount(runID: runID), resumable == 0,
              let landed = try? database.completedJobCount(runID: runID)
        else { return }
        await authorizer.finalizeMeteredWork(runID: runID, actualCount: landed)
    }

    /// The timeline of the queued files and the queued sidecars' source paths.
    private nonisolated static func resumePlan(
        database: OrganizerDatabase, destinationURL: URL
    ) throws -> (histogram: [DateHistogramBucket], companionSourcePaths: Set<String>) {
        let pendingJobs = try database.loadQueuedJobs(status: .pending, orderByInsertion: true)
        // Check the whole queue before reserving any allowance or running its first job.
        let destination = try TransferDestination(rootURL: destinationURL)
        guard pendingJobs.allSatisfy(destination.permits) else {
            throw OrganizerEngineError.invalidPreflight(CoreL10n.text(
                "The earlier copy points outside this destination or a folder can’t be opened safely. Check the destination and choose Start Over to rebuild the plan. Your originals are unchanged."
            ))
        }
        let histogram = CopyPlanBuilder.dateHistogram(
            fromDestinationPaths: pendingJobs.lazy.map { $0.destinationPath },
            namingRules: .chronoframeDefault
        )
        let companions = pendingJobs.lazy.map(\.sourcePath).filter(MediaLibraryRules.isCopiedCompanionFile(path:))
        return (histogram, Set(companions))
    }

    /// How many of the sidecars this resume found waiting were copied. The queue
    /// says so; the run's receipts also list what the interrupted part copied.
    private nonisolated static func resumedCompanionCount(
        pendingCompanions: Set<String>, database: OrganizerDatabase
    ) -> Int {
        guard !pendingCompanions.isEmpty,
              let copied = try? database.loadQueuedJobs(status: .copied)
        else { return 0 }
        return copied.lazy.filter { pendingCompanions.contains($0.sourcePath) }.count
    }

    private nonisolated static func maxConcurrentCopies(for configuration: RunConfiguration) -> Int {
        guard configuration.parallelTransferEnabled else {
            return 1
        }
        return min(max(1, configuration.workerCount), 4)
    }

    /// Emits the summary events that follow the planner walk.
    /// `destinationIndexing` and `sourceHashing` are already streamed live by the
    /// planner via `onEvent`; this method emits the classification summary and the
    /// final `copyPlanReady` event after `plan()` returns.
    private nonisolated static func emitPostPlanningEvents(
        for result: DryRunPlanningResult,
        into continuation: AsyncThrowingStream<RunEvent, Error>.Continuation
    ) {
        continuation.yield(.phaseStarted(phase: .classification, total: result.counts.newCount))
        continuation.yield(
            .phaseCompleted(
                phase: .classification,
                result: RunPhaseResult(
                    newCount: result.counts.newCount,
                    alreadyInDestinationCount: result.counts.alreadyInDestinationCount,
                    duplicateCount: result.counts.duplicateCount,
                    hashErrorCount: result.counts.hashErrorCount
                )
            )
        )

        continuation.yield(.dateHistogram(buckets: result.dateHistogram))

        for info in result.infoMessages {
            continuation.yield(.issue(RunIssue(severity: .info, message: info)))
        }
        for warning in result.warningMessages {
            continuation.yield(.issue(RunIssue(severity: .warning, message: warning)))
        }
        // Listed by name: the count alone leaves Problems with nothing to show.
        for item in result.previewReviewItems where item.status == .hashError {
            let message = TransferExecutor.unreadableSourceMessage(path: item.sourcePath)
            continuation.yield(.issue(RunIssue(severity: .error, message: message)))
        }
        for companion in result.copyPlan.warnedCompanions {
            continuation.yield(.issue(RunIssue(severity: .warning, message: unresolvedCompanionMessage(companion))))
        }
        continuation.yield(.copyPlanReady(count: result.transferCount, companionCount: result.companionOwners.count))
    }

    /// The summary's one-line reason when a copy didn't finish. A source that
    /// disconnected gets its own message (#80): the failure and skip counts
    /// say nothing useful there ("0 failed and 0 were skipped"). `unreadable`
    /// counts the files left out of the plan because they couldn't be read.
    nonisolated static func copyFailureMessage(
        for executionResult: TransferExecutionResult,
        failed: Int? = nil,
        skipped: Int? = nil,
        unreadable: Int = 0,
        resumed: Bool,
        bundle: Bundle = .module
    ) -> String {
        if executionResult.stopReason == .sourceUnreachable {
            return CoreL10n.text("Chronoframe stopped copying because it can't reach the source folder. Reconnect the NAS or drive, then preview again to copy the rest. Copies made so far are kept, and your originals were left untouched.", bundle: bundle)
        }
        let failed = failed ?? executionResult.failedCount
        let skipped = skipped ?? executionResult.skippedCount
        if failed == 0, skipped == 0, unreadable > 0 {
            return CorePlurals.unreadableFilesNotCopied(unreadable, bundle: bundle)
        }
        return CorePlurals.transferDidNotFinish(
            failed: failed,
            skipped: skipped + unreadable,
            resumed: resumed,
            bundle: bundle
        )
    }

    /// `Not copied: <file name> (<reason>)`. The template is looked up first and
    /// the file name filled in afterwards, so the catalog key never contains a
    /// user's file name.
    nonisolated static func unresolvedCompanionMessage(_ companion: UnresolvedCompanion) -> String {
        let template: String
        switch companion.reason {
        case .multipleOwners:
            template = CoreL10n.text(String.LocalizationValue("Not copied: %@ (matches more than one photo)"))
        case .noOwner:
            template = CoreL10n.text(String.LocalizationValue("Not copied: %@ (no matching photo)"))
        case .nameTaken:
            template = CoreL10n.text(String.LocalizationValue("Not copied: %@ (that name is already taken in the destination)"))
        case .unreadable:
            template = CoreL10n.text(String.LocalizationValue("Not copied: %@ (could not be read)"))
        case .ownerNotCopied:
            template = CoreL10n.text(String.LocalizationValue("Not copied: %@ (its photo is not being copied)"))
        }
        let fileName = URL(fileURLWithPath: companion.sourcePath).lastPathComponent
        return String(format: template, fileName)
    }

    /// How many of this run's copied files are sidecar companions, read from the
    /// run's finalized audit receipt (the record of what actually landed). When
    /// the receipt cannot be matched, a run that copied everything it planned
    /// (no failed or skipped file, copied count equal to the plan) counts every
    /// planned companion, and any other run leaves the split off.
    private nonisolated static func copiedCompanionCount(
        plannedCompanionCount: Int,
        executionResult: TransferExecutionResult,
        plannedTransferCount: Int,
        runID: UUID
    ) -> Int {
        guard plannedCompanionCount > 0 else { return 0 }

        if let url = receiptURL(
            runID: runID,
            logsDirectoryPath: executionResult.artifacts.logsDirectoryPath
        ),
           let receipt = try? RevertExecutor().loadReceipt(at: url) {
            return receipt.transfers.filter { MediaLibraryRules.isCopiedCompanionFile(path: $0.dest) }.count
        }

        return executionResult.failedCount == 0
            && executionResult.skippedCount == 0
            && executionResult.copiedCount == plannedTransferCount ? plannedCompanionCount : 0
    }

    /// The run's audit receipt in `logsDirectoryPath`: a name with the
    /// audit-receipt prefix, ending `.json`, containing the run ID; the last
    /// when sorted (FRX C-03).
    nonisolated static func receiptURL(runID: UUID, logsDirectoryPath: String?) -> URL? {
        guard let logsPath = logsDirectoryPath else { return nil }
        let logsURL = URL(fileURLWithPath: logsPath, isDirectory: true)
        let prefix = EngineArtifactLayout.chronoframeDefault.auditReceiptPrefix
        let names = (try? FileManager.default.contentsOfDirectory(atPath: logsURL.path)) ?? []
        guard let name = names.sorted().last(where: {
            $0.hasPrefix(prefix) && $0.hasSuffix(".json") && $0.contains(runID.uuidString)
        }) else { return nil }
        return logsURL.appendingPathComponent(name)
    }

    /// Every audit receipt of `runID` in `logsDirectoryPath`: the same names
    /// `receiptURL` considers, all of them, sorted by name (find-and-account C-03).
    nonisolated static func receiptURLs(runID: UUID, logsDirectoryPath: String?) -> [URL] {
        guard let logsPath = logsDirectoryPath else { return [] }
        let logsURL = URL(fileURLWithPath: logsPath, isDirectory: true)
        let prefix = EngineArtifactLayout.chronoframeDefault.auditReceiptPrefix
        let names = (try? FileManager.default.contentsOfDirectory(atPath: logsURL.path)) ?? []
        return names.sorted().filter {
            $0.hasPrefix(prefix) && $0.hasSuffix(".json") && $0.contains(runID.uuidString)
        }.map { logsURL.appendingPathComponent($0) }
    }

    /// Builds and writes the per-file outcome record for a copy that reached the
    /// executor (find-and-account C-03, D-FAA-04). Best effort: any failure is
    /// logged and returned as a single warning; the run's status is never touched.
    /// Must be called while the copy's destination lease is held.
    private nonisolated static func writeOutcomeRecord(
        runID: UUID,
        scope: RunOutcomeScope,
        sourceRoot: String,
        destinationURL: URL,
        startedAt: Date,
        runStatus: RunStatus,
        previewItems: [PreviewReviewItem],
        companionOwners: [String: String],
        unresolvedCompanions: [UnresolvedCompanion],
        batchSourcePaths: Set<String>?,
        exclusions: RunDiscoveryExclusions,
        photosAssetIdentifiers: [String: String],
        database: OrganizerDatabase,
        logsDirectoryPath: String?,
        writer: OutcomeRecordWriter,
        runLogger: PersistentRunLogger
    ) -> (path: String?, warning: RunIssue?) {
        var failed = false
        var receiptRelativePaths: [String] = []
        var receiptTransfers: [RevertReceiptTransfer] = []
        var firstReceiptName: String?
        for url in receiptURLs(runID: runID, logsDirectoryPath: logsDirectoryPath) {
            do {
                let receipt = try RevertExecutor().loadReceipt(at: url)
                receiptTransfers.append(contentsOf: receipt.transfers)
                receiptRelativePaths.append(".organize_logs/\(url.lastPathComponent)")
                if firstReceiptName == nil { firstReceiptName = url.lastPathComponent }
            } catch {
                // An unreadable receipt proves nothing: its files stay "not confirmed".
                failed = true
                runLogger.warn("Outcome record: could not read receipt \(url.lastPathComponent): \(error)")
            }
        }

        do {
            let jobs = try database.loadCopyJobs(status: nil).filter { $0.runID == runID }
            let record = RunOutcomeRecordBuilder.build(
                RunOutcomeRecordBuilder.Input(
                    runID: runID,
                    scope: scope,
                    sourceRoot: sourceRoot,
                    destinationRoot: destinationURL.path,
                    startedAt: startedAt,
                    finishedAt: Date(),
                    runStatus: runStatus.rawValue,
                    previewItems: previewItems,
                    companionOwners: companionOwners,
                    unresolvedCompanions: unresolvedCompanions,
                    batchSourcePaths: batchSourcePaths,
                    jobs: jobs,
                    receiptRelativePaths: receiptRelativePaths,
                    receiptTransfers: receiptTransfers,
                    exclusions: exclusions,
                    photosAssetIdentifiers: photosAssetIdentifiers
                )
            )
            // The plain stem: `RunOutcomeRecordIO.write` adds `_resumed` itself (D-FAA-132).
            let prefix = EngineArtifactLayout.chronoframeDefault.auditReceiptPrefix
            let stem: String
            if let name = firstReceiptName {
                stem = String(name.dropFirst(prefix.count).dropLast(".json".count))
            } else {
                stem = "\(timestampFormatter.string(from: startedAt))_\(runID.uuidString)"
            }
            let url = try writer(record, destinationURL, stem)
            return (url.path, failed ? outcomeRecordWarning : nil)
        } catch {
            runLogger.warn("Outcome record was not saved: \(error)")
            return (nil, outcomeRecordWarning)
        }
    }

    private nonisolated static var outcomeRecordWarning: RunIssue {
        RunIssue(
            severity: .warning,
            message: CoreL10n.text("Chronoframe couldn't save the list of every file for this copy. Your copies and the receipt are not affected.")
        )
    }

    nonisolated private static func writeDryRunArtifacts(
        result: DryRunPlanningResult,
        destinationRoot: String
    ) throws -> RunArtifactPaths {
        let destinationURL = URL(fileURLWithPath: destinationRoot, isDirectory: true)
        let logsDirectoryURL = destinationURL.appendingPathComponent(".organize_logs", isDirectory: true)
        try FileManager.default.createDirectory(at: logsDirectoryURL, withIntermediateDirectories: true)

        let timestamp = Self.timestampFormatter.string(from: Date())
        let reportURL = logsDirectoryURL.appendingPathComponent("dry_run_report_\(timestamp).csv")
        let previewReviewURL = logsDirectoryURL.appendingPathComponent("preview_review_\(timestamp).jsonl")
        let logURL = destinationURL.appendingPathComponent(".organize_log.txt")

        // Create the log without following links, before any other artifact is
        // written, so a link planted at its fixed name is refused with nothing changed.
        try DestinationMetadataFile.openForAppending(at: logURL).close()

        try writeReport(result.transfers, to: reportURL)
        try writePreviewReview(result.previewReviewItems, to: previewReviewURL)

        return RunArtifactPaths(
            destinationRoot: destinationRoot,
            reportPath: reportURL.path,
            previewReviewPath: previewReviewURL.path,
            logFilePath: logURL.path,
            logsDirectoryPath: logsDirectoryURL.path
        )
    }

    nonisolated static func writeReport(_ transfers: [PlannedTransfer], to reportURL: URL) throws {
        try DestinationMetadataFile.replaceFile(at: reportURL) { handle in
            try handle.write(contentsOf: Data("Source,Destination,Hash,Status\n".utf8))
            for transfer in transfers {
                let row = [
                    csvField(transfer.sourcePath),
                    csvField(transfer.destinationPath),
                    csvField(transfer.identity.rawValue),
                    csvField(CopyJobStatus.pending.rawValue),
                ]
                .joined(separator: ",") + "\n"
                try handle.write(contentsOf: Data(row.utf8))
            }
        }
    }

    nonisolated private static func csvField(_ value: String) -> String {
        "\"\(value.replacingOccurrences(of: "\"", with: "\"\""))\""
    }

    nonisolated static func writePreviewReview(
        _ items: [PreviewReviewItem],
        to url: URL
    ) throws {
        let encoder = JSONEncoder()
        try DestinationMetadataFile.replaceFile(at: url) { handle in
            for item in items {
                let data = try encoder.encode(item)
                try handle.write(contentsOf: data)
                try handle.write(contentsOf: Data("\n".utf8))
            }
        }
    }

    nonisolated private static let timestampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        return formatter
    }()
}

private final class IssueCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var _value = 0

    var value: Int {
        lock.withLock { _value }
    }

    func increment() {
        lock.withLock { _value += 1 }
    }
}

/// Sendable cancel-flag shared between the main-actor owner and background
/// revert/reorganize work. The executor polls `isCancelled` between items.
final class TaskCancellationCheck: @unchecked Sendable {
    private let lock = NSLock()
    private var _cancelled = false
    var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return _cancelled
    }
    func cancel() {
        lock.lock(); defer { lock.unlock() }
        _cancelled = true
    }
}
