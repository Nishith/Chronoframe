import Combine
import Foundation
import XCTest
@testable import ChronoframeAppCore

final class RunSessionStoreTests: XCTestCase {
    // `nonisolated(unsafe)` lets the test's storage be observed from
    // both nonisolated setUp/tearDown and the @MainActor test bodies.
    // XCTest invokes these methods serially on the main thread, so
    // there's no concurrent access in practice.
    private nonisolated(unsafe) var historyStore: HistoryStore!
    private nonisolated(unsafe) var logStore: RunLogStore!
    private nonisolated(unsafe) var tempDestinationURL: URL!

    // Use the async `setUp()` / `tearDown()` overrides rather than
    // `setUpWithError() throws` so the body has an async context that
    // can call the @MainActor-isolated initializers.
    override func setUp() async throws {
        try await super.setUp()
        historyStore = await HistoryStore()
        logStore = await RunLogStore(capacity: 500)
        tempDestinationURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("RunSessionStoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDestinationURL, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        if let tempDestinationURL {
            try? FileManager.default.removeItem(at: tempDestinationURL)
        }
        tempDestinationURL = nil
        historyStore = nil
        logStore = nil
        try await super.tearDown()
    }

    @MainActor
    func testPreviewRunCompletesAndUpdatesSessionState() async throws {
        let configuration = RunConfiguration(mode: .preview, sourcePath: "/tmp/source", destinationPath: tempDestinationURL.path)
        let preflight = RunPreflight(
            configuration: configuration,
            resolvedSourcePath: configuration.sourcePath,
            resolvedDestinationPath: configuration.destinationPath
        )
        let summary = RunSummary(
            status: .dryRunFinished,
            title: "Preview complete",
            metrics: RunMetrics(discoveredCount: 3, plannedCount: 2, errorCount: 1),
            artifacts: RunArtifactPaths(
                destinationRoot: tempDestinationURL.path,
                reportPath: tempDestinationURL.appendingPathComponent(".organize_logs/report.csv").path,
                logFilePath: tempDestinationURL.appendingPathComponent(".organize_log.txt").path,
                logsDirectoryPath: tempDestinationURL.appendingPathComponent(".organize_logs", isDirectory: true).path
            )
        )
        let histogram = [DateHistogramBucket(key: "2026-04", plannedCount: 2)]
        let engine = MockOrganizerEngine(
            preflightResult: .success(preflight),
            startMode: .events([
                .startup,
                .phaseStarted(phase: .discovery, total: 3),
                .phaseCompleted(phase: .discovery, result: RunPhaseResult(found: 3)),
                .copyPlanReady(count: 2),
                .dateHistogram(buckets: histogram),
                .issue(RunIssue(severity: .error, message: "Checksum mismatch")),
                .complete(summary),
            ])
        )
        let store = RunSessionStore(engine: engine, logStore: logStore, historyStore: historyStore)

        await store.requestRun(mode: .preview, configuration: configuration)
        let finished = await waitForCondition { store.summary != nil }
        XCTAssertTrue(finished)

        XCTAssertEqual(store.status, .dryRunFinished)
        XCTAssertEqual(store.currentMode, .preview)
        XCTAssertEqual(store.metrics.discoveredCount, 3)
        XCTAssertEqual(store.metrics.plannedCount, 2)
        XCTAssertEqual(store.metrics.errorCount, 1)
        XCTAssertEqual(store.metrics.dateHistogram, histogram)
        XCTAssertEqual(store.summary?.title, "Preview complete")
        XCTAssertEqual(store.summary?.metrics.dateHistogram, histogram)
        XCTAssertEqual(engine.startConfigurations.count, 1)
        XCTAssertTrue(store.logLines.contains("Engine started."))
        XCTAssertTrue(store.logLines.contains("Plan ready: 2 files queued for copy."))
        XCTAssertTrue(store.logLines.contains("ERROR: Checksum mismatch"))
        XCTAssertTrue(store.logLines.contains("Finished: Preview complete"))
    }

    /// The "incl. N sidecar files" note needs the companion count while the
    /// copy runs and after one that ends in an error, not only in the final
    /// summary (#135).
    @MainActor
    func testSidecarCountIsKnownWhileCopyingAndAfterAFailedCopy() async {
        let configuration = RunConfiguration(mode: .transfer, sourcePath: "/tmp/source", destinationPath: tempDestinationURL.path)
        let preflight = RunPreflight(
            configuration: configuration,
            resolvedSourcePath: configuration.sourcePath,
            resolvedDestinationPath: configuration.destinationPath
        )
        let engine = MockOrganizerEngine(preflightResult: .success(preflight), startMode: .pending)
        let store = RunSessionStore(engine: engine, logStore: logStore, historyStore: historyStore)

        await store.requestRun(mode: .transfer, configuration: configuration)
        if store.prompt != nil {
            await store.confirmPrompt()
        }
        let started = await waitForCondition { engine.pendingContinuation != nil }
        XCTAssertTrue(started)

        engine.pendingContinuation?.yield(.copyPlanReady(count: 4, companionCount: 2))
        engine.pendingContinuation?.yield(.phaseStarted(phase: .copy, total: 4))
        let copying = await waitForCondition { store.currentPhase == .copy }
        XCTAssertTrue(copying)
        XCTAssertTrue(store.isRunning)
        XCTAssertEqual(store.metrics.plannedCount, 4)
        XCTAssertEqual(store.metrics.plannedCompanionCount, 2)

        engine.pendingContinuation?.finish(throwing: CocoaError(.fileWriteOutOfSpace))
        let failed = await waitForCondition { store.status == .failed }
        XCTAssertTrue(failed)
        XCTAssertEqual(store.metrics.plannedCompanionCount, 2)
        XCTAssertEqual(store.summary?.metrics.plannedCompanionCount, 2)
    }

    @MainActor
    func testIsRunningIsTrueDuringPreflight() async {
        // Finding #7: preflight must count as "running" so a second operation
        // cannot slip in during the preflight window.
        let config = RunConfiguration(mode: .preview, sourcePath: "/tmp/s", destinationPath: tempDestinationURL.path)
        let preflight = RunPreflight(
            configuration: config,
            resolvedSourcePath: config.sourcePath,
            resolvedDestinationPath: config.destinationPath
        )
        let engine = MockOrganizerEngine(preflightResult: .success(preflight))
        let store = RunSessionStore(engine: engine, logStore: logStore, historyStore: historyStore)

        let observed = MutableFlagBox()
        engine.preflightHook = { [weak store] in
            observed.value = store?.isRunning ?? false
        }

        await store.requestRun(mode: .preview, configuration: config)
        XCTAssertTrue(observed.value)
    }

    @MainActor
    func testStalePreflightCompletionIsDiscardedWhenNewerRunStarts() async {
        // Finding #7: if a newer run begins while an earlier run's preflight is
        // still in flight, the earlier (stale) completion must not run — its
        // security scope is already closed and its state replaced.
        let configA = RunConfiguration(mode: .preview, sourcePath: "/tmp/a", destinationPath: tempDestinationURL.appendingPathComponent("A").path)
        let configB = RunConfiguration(mode: .preview, sourcePath: "/tmp/b", destinationPath: tempDestinationURL.appendingPathComponent("B").path)
        let preflightA = RunPreflight(configuration: configA, resolvedSourcePath: configA.sourcePath, resolvedDestinationPath: configA.destinationPath)
        let preflightB = RunPreflight(configuration: configB, resolvedSourcePath: configB.sourcePath, resolvedDestinationPath: configB.destinationPath)
        let engine = MockOrganizerEngine(preflightResult: .success(preflightA))
        let store = RunSessionStore(engine: engine, logStore: logStore, historyStore: historyStore)

        let scopeA = SecurityScopeCloseTracker()
        let scopeB = SecurityScopeCloseTracker()

        // While A's preflight is in flight, cancel A and start B — which advances the epoch.
        engine.preflightHook = { [weak engine, weak store] in
            engine?.preflightHook = nil
            engine?.preflightResult = .success(preflightB)
            store?.cancelCurrentRun()
            await store?.requestRun(mode: .preview, configuration: configB, securityScope: scopeB.makeScope())
        }

        await store.requestRun(mode: .preview, configuration: configA, securityScope: scopeA.makeScope())

        // Only the latest run (B) reached the engine; A's stale completion was
        // discarded instead of launching a second stream.
        let started = await waitForCondition { engine.startConfigurations == [configB] }
        XCTAssertTrue(started, "Expected only the latest run to start, got \(engine.startConfigurations)")
        // A's security scope was released when B reset the session.
        XCTAssertEqual(scopeA.closeCount, 1)
    }

    @MainActor
    func testSecurityScopeClosesAfterRunCompletionAndPromptDismissal() async throws {
        let configuration = RunConfiguration(mode: .preview, sourcePath: "/tmp/source", destinationPath: tempDestinationURL.path)
        let preflight = RunPreflight(
            configuration: configuration,
            resolvedSourcePath: configuration.sourcePath,
            resolvedDestinationPath: configuration.destinationPath
        )
        let summary = RunSummary(
            status: .dryRunFinished,
            title: "Preview complete",
            metrics: RunMetrics(),
            artifacts: RunArtifactPaths(destinationRoot: tempDestinationURL.path)
        )
        let completionTracker = SecurityScopeCloseTracker()
        let completingStore = RunSessionStore(
            engine: MockOrganizerEngine(
                preflightResult: .success(preflight),
                startMode: .events([.complete(summary)])
            ),
            logStore: logStore,
            historyStore: historyStore
        )

        await completingStore.requestRun(
            mode: .preview,
            configuration: configuration,
            securityScope: completionTracker.makeScope()
        )
        let completed = await waitForCondition { completingStore.summary != nil }
        XCTAssertTrue(completed)
        // The store publishes the summary first and closes the scope only after
        // Run History reloads (the reload still needs folder access), so wait
        // for the close rather than asserting it the moment the summary lands.
        let closed = await waitForCondition(timeoutNanoseconds: 5_000_000_000) { completionTracker.closeCount == 1 }
        XCTAssertTrue(closed, "The security scope should close once the completed run's history reload finishes")
        XCTAssertEqual(completionTracker.closeCount, 1)
        completingStore.cancelCurrentRun()
        XCTAssertEqual(completionTracker.closeCount, 1, "Closing the session again must not double-close the security scope")

        let promptTracker = SecurityScopeCloseTracker()
        let promptStore = RunSessionStore(
            engine: MockOrganizerEngine(
                preflightResult: .success(RunPreflight(
                    configuration: configuration,
                    resolvedSourcePath: configuration.sourcePath,
                    resolvedDestinationPath: configuration.destinationPath,
                    pendingJobCount: 1
                ))
            ),
            logStore: RunLogStore(capacity: 10),
            historyStore: HistoryStore()
        )

        await promptStore.requestRun(
            mode: .transfer,
            configuration: configuration,
            securityScope: promptTracker.makeScope()
        )
        XCTAssertEqual(promptStore.status, .preflighting)
        XCTAssertEqual(promptTracker.closeCount, 0)
        promptStore.dismissPrompt()
        XCTAssertEqual(promptTracker.closeCount, 1)
    }

    @MainActor
    func testTransferRunShowsResumePromptAndConfirmUsesResumeStream() async throws {
        let configuration = RunConfiguration(mode: .transfer, sourcePath: "/tmp/source", destinationPath: tempDestinationURL.path)
        let preflight = RunPreflight(
            configuration: configuration,
            resolvedSourcePath: configuration.sourcePath,
            resolvedDestinationPath: configuration.destinationPath,
            pendingJobCount: 4
        )
        let engine = MockOrganizerEngine(
            preflightResult: .success(preflight),
            resumeMode: .events([
                .complete(
                    RunSummary(
                        status: .finished,
                        title: "Done",
                        metrics: RunMetrics(copiedCount: 4),
                        artifacts: RunArtifactPaths(destinationRoot: tempDestinationURL.path)
                    )
                )
            ])
        )
        let store = RunSessionStore(engine: engine, logStore: logStore, historyStore: historyStore)

        await store.requestRun(mode: .transfer, configuration: configuration)

        XCTAssertEqual(store.prompt?.kind, .resumePendingJobs)
        XCTAssertEqual(store.prompt?.title, "Finish the earlier copy?")
        XCTAssertEqual(engine.resumeConfigurations.count, 0)

        store.confirmPrompt()
        let resumed = await waitForCondition { store.summary?.status == .finished }
        XCTAssertTrue(resumed)

        XCTAssertEqual(engine.resumeConfigurations.count, 1)
        XCTAssertEqual(store.status, .finished)
        XCTAssertNil(store.prompt)
    }

    @MainActor
    func testCancelCurrentRunMarksCancelled() async {
        let configuration = RunConfiguration(mode: .preview, sourcePath: "/tmp/source", destinationPath: tempDestinationURL.path)
        let preflight = RunPreflight(
            configuration: configuration,
            resolvedSourcePath: configuration.sourcePath,
            resolvedDestinationPath: configuration.destinationPath
        )
        let engine = MockOrganizerEngine(preflightResult: .success(preflight), startMode: .pending)
        let store = RunSessionStore(engine: engine, logStore: logStore, historyStore: historyStore)

        await store.requestRun(mode: .preview, configuration: configuration)
        let running = await waitForCondition { store.isRunning }
        XCTAssertTrue(running)

        store.cancelCurrentRun()
        let cancelled = await waitForCondition { store.status == .cancelled }
        XCTAssertTrue(cancelled)

        XCTAssertEqual(engine.cancelCallCount, 1)
        XCTAssertEqual(store.summary?.status, .cancelled)
        XCTAssertEqual(store.currentTaskTitle, "Cancelled")
    }

    @MainActor
    func testLateEventsFromCancelledStreamAreDroppedSilently() async {
        let configuration = RunConfiguration(mode: .preview, sourcePath: "/tmp/source", destinationPath: tempDestinationURL.path)
        let preflight = RunPreflight(
            configuration: configuration,
            resolvedSourcePath: configuration.sourcePath,
            resolvedDestinationPath: configuration.destinationPath
        )
        let engine = MockOrganizerEngine(preflightResult: .success(preflight), startMode: .pending)
        let store = RunSessionStore(engine: engine, logStore: logStore, historyStore: historyStore)

        await store.requestRun(mode: .preview, configuration: configuration)
        _ = await waitForCondition { engine.pendingContinuation != nil }
        XCTAssertTrue(store.isRunning)
        XCTAssertEqual(store.metrics.discoveredCount, 0)

        // Capture the continuation BEFORE cancelling so the cancel path doesn't
        // null it out before we can simulate the late yield.
        let continuation = engine.pendingContinuation
        store.cancelCurrentRun()
        _ = await waitForCondition { store.status == .cancelled }

        // Simulate an in-flight event that the engine yields after cancel but
        // before its stream loop reaches the next checkpoint. Without the
        // runEpoch gate this would still race in via `consume` and update the
        // metrics on a cancelled session.
        continuation?.yield(.phaseCompleted(phase: .discovery, result: RunPhaseResult(found: 999)))
        continuation?.finish()

        // Give MainActor a chance to process the late event.
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(store.metrics.discoveredCount, 0, "Late events from a cancelled stream must not mutate the new session state")
        XCTAssertEqual(store.status, .cancelled)
    }

    // AGENTS-INVARIANT: 19
    @MainActor
    func testStartingSecondRunWhileRunningIsIgnoredWithoutCancellingActiveRun() async {
        let configuration = RunConfiguration(mode: .preview, sourcePath: "/tmp/source", destinationPath: tempDestinationURL.path)
        let preflight = RunPreflight(
            configuration: configuration,
            resolvedSourcePath: configuration.sourcePath,
            resolvedDestinationPath: configuration.destinationPath
        )
        let engine = MockOrganizerEngine(preflightResult: .success(preflight), startMode: .pending)
        let store = RunSessionStore(engine: engine, logStore: logStore, historyStore: historyStore)

        await store.requestRun(mode: .preview, configuration: configuration)
        let firstRunStarted = await waitForCondition { engine.pendingContinuation != nil }
        XCTAssertTrue(firstRunStarted)

        await store.requestRun(mode: .preview, configuration: configuration)

        XCTAssertEqual(engine.startConfigurations.count, 1)
        XCTAssertEqual(engine.cancelCallCount, 0)
        XCTAssertEqual(store.status, .running)
    }

    // AGENTS-INVARIANT: 19
    @MainActor
    func testRequestRunWhileTransferIsRunningPreservesLockAndSecurityScope() async throws {
        let transferConfig = RunConfiguration(
            mode: .transfer,
            sourcePath: "/tmp/source",
            destinationPath: tempDestinationURL.path
        )
        let previewConfig = RunConfiguration(
            mode: .preview,
            sourcePath: "/tmp/source",
            destinationPath: tempDestinationURL.path
        )
        let preflight = RunPreflight(
            configuration: transferConfig,
            resolvedSourcePath: transferConfig.sourcePath,
            resolvedDestinationPath: transferConfig.destinationPath
        )
        let engine = MockOrganizerEngine(preflightResult: .success(preflight), startMode: .pending)
        let store = RunSessionStore(engine: engine, logStore: logStore, historyStore: historyStore)

        let transferScope = SecurityScopeCloseTracker()
        await store.requestRun(mode: .transfer, configuration: transferConfig, securityScope: transferScope.makeScope())
        store.confirmPrompt()
        let transferStarted = await waitForCondition { engine.pendingContinuation != nil }
        XCTAssertTrue(transferStarted)
        XCTAssertEqual(store.status, .running)

        // Starting a preview while the transfer is actively running must be rejected
        // without releasing the transfer's destination lock or security scope.
        let previewScope = SecurityScopeCloseTracker()
        await store.requestRun(mode: .preview, configuration: previewConfig, securityScope: previewScope.makeScope())

        XCTAssertEqual(engine.cancelCallCount, 0, "Active transfer must not be cancelled by a concurrent preview request")
        XCTAssertEqual(engine.startConfigurations, [transferConfig], "Preview must not launch during an active transfer")
        XCTAssertEqual(store.status, .running)
        XCTAssertEqual(store.currentMode, .transfer)
        XCTAssertEqual(transferScope.closeCount, 0, "Active transfer's security scope must stay open")
        XCTAssertEqual(previewScope.closeCount, 1, "Rejected request's unused security scope must be closed")
        XCTAssertThrowsError(
            try DestinationOperationLock.acquire(
                destinationRoot: engine.lockRoot,
                surface: "test",
                operation: "concurrent-check"
            ),
            "Active transfer's destination lock must still be held"
        )
    }

    @MainActor
    func testStartFailureMarksSessionFailed() async {
        let configuration = RunConfiguration(mode: .preview, sourcePath: "/tmp/source", destinationPath: tempDestinationURL.path)
        let preflight = RunPreflight(
            configuration: configuration,
            resolvedSourcePath: configuration.sourcePath,
            resolvedDestinationPath: configuration.destinationPath
        )
        let engine = MockOrganizerEngine(
            preflightResult: .success(preflight),
            startMode: .fails(TestFailure.expectedFailure("backend launch failed"))
        )
        let store = RunSessionStore(engine: engine, logStore: logStore, historyStore: historyStore)

        await store.requestRun(mode: .preview, configuration: configuration)
        let failed = await waitForCondition { store.status == .failed }
        XCTAssertTrue(failed)

        XCTAssertEqual(
            store.lastErrorMessage,
            "Chronoframe could not finish this run. Your source files were left untouched. Check that both folders are available, then try again. Details: backend launch failed"
        )
        XCTAssertEqual(store.summary?.status, .failed)
        XCTAssertTrue(
            store.logLines.contains(
                "ERROR: Chronoframe could not finish this run. Your source files were left untouched. Check that both folders are available, then try again. Details: backend launch failed"
            )
        )
    }

    @MainActor
    func testPrepareRefusalSurfacesPlainMessage() async {
        let configuration = RunConfiguration(mode: .transfer, sourcePath: "/tmp/source", destinationPath: tempDestinationURL.path)
        let refusal = NASCopyDestinationRefusal.noAtomicNoReplace(path: tempDestinationURL.path, errorCode: ENOTSUP)
        let engine = MockOrganizerEngine(preflightResult: .failure(refusal))
        let store = RunSessionStore(engine: engine, logStore: logStore, historyStore: historyStore)

        await store.requestRun(mode: .transfer, configuration: configuration)
        let failed = await waitForCondition { store.status == .failed }
        XCTAssertTrue(failed)

        let expected = "This network folder can't guarantee that a copy never replaces an existing file, so Chronoframe won't organize into it. Choose a folder on this Mac or an attached drive. Nothing was copied, and your originals were untouched."
        XCTAssertEqual(store.lastErrorMessage, expected)
        XCTAssertEqual(store.summary?.failureMessage, expected)
        XCTAssertEqual(store.summary?.stopReason, .destinationRefused)
        XCTAssertEqual(store.requestedConfiguration, configuration)
        XCTAssertEqual(
            store.logLines,
            ["ERROR: Nothing was copied. The reason is at the top of this screen."],
            "The hero shows the message; the log points to it"
        )
        XCTAssertTrue(engine.startConfigurations.isEmpty, "A refused prepare must never start the engine")
        XCTAssertTrue(engine.resumeConfigurations.isEmpty)
    }

    // MARK: - Trial refusals (free-trial step 4, T11)

    /// A refused run must be distinguishable from a broken one, as a value
    /// rather than by reading the English in `lastErrorMessage`.
    ///
    /// The App Intent branches on it to send an unattended automation to the
    /// app instead of failing it as a transfer problem, and the unlock sheet
    /// (T13) branches on WHICH refusal — `allowanceSpent` may offer the
    /// purchase, `purchaseUnconfirmed` must not.
    @MainActor
    func testRefusedRunSurfacesTheTypedRefusalAlongsideTheMessage() async {
        let configuration = RunConfiguration(mode: .transfer, sourcePath: "/tmp/source", destinationPath: tempDestinationURL.path)
        let preflight = RunPreflight(
            configuration: configuration,
            resolvedSourcePath: configuration.sourcePath,
            resolvedDestinationPath: configuration.destinationPath
        )
        let refusal = TrialRefusal(meter: .organize, requested: 40, remaining: 12)
        let engine = MockOrganizerEngine(
            preflightResult: .success(preflight),
            startMode: .fails(TrialAuthorizationError(refusal: .allowanceSpent(refusal)))
        )
        let store = RunSessionStore(engine: engine, logStore: logStore, historyStore: historyStore)

        await store.requestRun(mode: .transfer, configuration: configuration)
        let prompted = await waitForCondition { store.prompt != nil }
        XCTAssertTrue(prompted)
        store.confirmPrompt()

        let refused = await waitForCondition { store.lastRefusal != nil }
        XCTAssertTrue(refused)

        XCTAssertEqual(store.lastRefusal, .allowanceSpent(refusal))
        // The formatted copy still reaches the Run workspace.
        XCTAssertEqual(
            store.lastErrorMessage,
            TrialAuthorizationError(refusal: .allowanceSpent(refusal)).errorDescription
        )
    }

    /// A refused run did not run, so it must not be recorded as one that
    /// failed. There is no receipt, so nothing appears in Run History; a
    /// `.failed` completion record would additionally tell watched-source
    /// bookkeeping a run finished when none did.
    @MainActor
    func testRefusedRunIsNotRecordedAsAFailedRun() async {
        let configuration = RunConfiguration(mode: .preview, sourcePath: "/tmp/source", destinationPath: tempDestinationURL.path)
        let preflight = RunPreflight(
            configuration: configuration,
            resolvedSourcePath: configuration.sourcePath,
            resolvedDestinationPath: configuration.destinationPath
        )
        let engine = MockOrganizerEngine(
            preflightResult: .success(preflight),
            startMode: .fails(TrialAuthorizationError(refusal: .requiresUnlock))
        )
        let store = RunSessionStore(engine: engine, logStore: logStore, historyStore: historyStore)

        await store.requestRun(mode: .preview, configuration: configuration)
        let refused = await waitForCondition { store.lastRefusal != nil }
        XCTAssertTrue(refused)

        XCTAssertEqual(store.status, .idle, "Nothing ran, so the session is idle rather than failed")
        XCTAssertNil(store.summary, "A refusal produces no run summary")
        XCTAssertNil(
            store.lastRunCompletion,
            "No run completed, so nothing may be published as a completion"
        )
        XCTAssertFalse(
            store.logLines.contains { $0.hasPrefix("ERROR:") },
            "A refusal is not an error: \(store.logLines)"
        )
    }

    /// The customer closes the unlock sheet. Nothing to unwind — the refusal
    /// released everything when it happened — so this only clears the flag.
    @MainActor
    func testDismissingTheRefusalClearsItWithoutStartingAnything() async {
        let configuration = RunConfiguration(mode: .preview, sourcePath: "/tmp/source", destinationPath: tempDestinationURL.path)
        let preflight = RunPreflight(
            configuration: configuration,
            resolvedSourcePath: configuration.sourcePath,
            resolvedDestinationPath: configuration.destinationPath
        )
        let engine = MockOrganizerEngine(
            preflightResult: .success(preflight),
            startMode: .fails(TrialAuthorizationError(refusal: .requiresUnlock))
        )
        let store = RunSessionStore(engine: engine, logStore: logStore, historyStore: historyStore)

        await store.requestRun(mode: .preview, configuration: configuration)
        let refused = await waitForCondition { store.lastRefusal != nil }
        XCTAssertTrue(refused)

        store.dismissRefusal()

        XCTAssertNil(store.lastRefusal)
        XCTAssertEqual(store.status, .idle)
        XCTAssertEqual(engine.startConfigurations.count, 1, "Dismissing must not start a run")
    }

    /// An ordinary failure leaves `lastRefusal` nil, so the App Intent's
    /// purchase branch cannot swallow a real transfer problem.
    @MainActor
    func testOrdinaryFailureLeavesNoRefusal() async {
        let configuration = RunConfiguration(mode: .preview, sourcePath: "/tmp/source", destinationPath: tempDestinationURL.path)
        let preflight = RunPreflight(
            configuration: configuration,
            resolvedSourcePath: configuration.sourcePath,
            resolvedDestinationPath: configuration.destinationPath
        )
        let engine = MockOrganizerEngine(
            preflightResult: .success(preflight),
            startMode: .fails(TestFailure.expectedFailure("backend launch failed"))
        )
        let store = RunSessionStore(engine: engine, logStore: logStore, historyStore: historyStore)

        await store.requestRun(mode: .preview, configuration: configuration)
        let failed = await waitForCondition { store.status == .failed }
        XCTAssertTrue(failed)

        XCTAssertNil(store.lastRefusal)
    }

    /// A refusal must not outlive its run: starting another one clears it, or
    /// the next failure would be misreported as a paywall.
    @MainActor
    func testStartingAnotherRunClearsTheRefusal() async {
        let configuration = RunConfiguration(mode: .preview, sourcePath: "/tmp/source", destinationPath: tempDestinationURL.path)
        let preflight = RunPreflight(
            configuration: configuration,
            resolvedSourcePath: configuration.sourcePath,
            resolvedDestinationPath: configuration.destinationPath
        )
        let engine = MockOrganizerEngine(
            preflightResult: .success(preflight),
            startMode: .fails(TrialAuthorizationError(refusal: .requiresUnlock))
        )
        let store = RunSessionStore(engine: engine, logStore: logStore, historyStore: historyStore)

        await store.requestRun(mode: .preview, configuration: configuration)
        let refused = await waitForCondition { store.lastRefusal != nil }
        XCTAssertTrue(refused)
        XCTAssertEqual(store.lastRefusal, .requiresUnlock)

        engine.startMode = .events([])
        await store.requestRun(mode: .preview, configuration: configuration)

        XCTAssertNil(store.lastRefusal, "A stale refusal would make the next failure look like a paywall")
    }

    // MARK: - Not Now leaves a finished preview alone (FRX H-FRX-2)

    private struct SessionPicture: Equatable {
        var status: RunStatus
        var currentMode: RunMode?
        var currentTaskTitle: String
        var currentPhase: RunPhase?
        var progress: Double
        var metrics: RunMetrics
        var artifacts: RunArtifactPaths
        var summary: RunSummary?
        var promptTitle: String?
        var lastPreflight: RunPreflight?
        var lastErrorMessage: String?
        var latestPreviewReviewPath: String?
        var logLines: [String]
    }

    @MainActor
    private func picture(of store: RunSessionStore) -> SessionPicture {
        SessionPicture(
            status: store.status,
            currentMode: store.currentMode,
            currentTaskTitle: store.currentTaskTitle,
            currentPhase: store.currentPhase,
            progress: store.progress,
            metrics: store.metrics,
            artifacts: store.artifacts,
            summary: store.summary,
            promptTitle: store.prompt?.title,
            lastPreflight: store.lastPreflight,
            lastErrorMessage: store.lastErrorMessage,
            latestPreviewReviewPath: store.latestPreviewReviewPath,
            logLines: store.logLines
        )
    }

    private func configuration(_ mode: RunMode) -> RunConfiguration {
        RunConfiguration(mode: mode, sourcePath: "/tmp/source", destinationPath: tempDestinationURL.path)
    }

    private func preflight(_ mode: RunMode) -> RunPreflight {
        let configuration = configuration(mode)
        return RunPreflight(
            configuration: configuration,
            resolvedSourcePath: configuration.sourcePath,
            resolvedDestinationPath: configuration.destinationPath
        )
    }

    private func monthRefusal() -> TrialAuthorizationError {
        let transfer = PlannedTransfer(
            sourcePath: "/tmp/source/a.jpg",
            destinationPath: tempDestinationURL.appendingPathComponent("2026/03/a.jpg").path,
            identity: FileIdentity(size: 1, digest: "a"),
            dateBucket: "2026-03",
            isDuplicate: false
        )
        return TrialAuthorizationError(
            refusal: .allowanceSpent(TrialRefusal(meter: .organize, requested: 40, remaining: 12)),
            offeredBatch: FreeTestBatch(included: [transfer], deferredCount: 39, monthKey: "2026-03", wasRequested: true)
        )
    }

    private func monthRequest() -> FreeTestBatchSelection {
        FreeTestBatchSelection(requestingMonth: FreeMonthRequest(key: "2026-03", limit: 12))
    }

    /// A ready preview with distinctive values in every field a new request resets.
    @MainActor
    private func makeFinishedPreview(engine: MockOrganizerEngine) async -> RunSessionStore {
        let reviewPath = tempDestinationURL.appendingPathComponent(".organize_logs/preview_review_1.jsonl").path
        let summary = RunSummary(
            status: .dryRunFinished,
            title: "Preview complete",
            metrics: RunMetrics(
                discoveredCount: 55,
                plannedCount: 40,
                errorCount: 1,
                newFilesByMonth: ["2026-03": 25, "2026-04": 15]
            ),
            artifacts: RunArtifactPaths(
                destinationRoot: tempDestinationURL.path,
                reportPath: tempDestinationURL.appendingPathComponent(".organize_logs/report.csv").path,
                previewReviewPath: reviewPath,
                logFilePath: tempDestinationURL.appendingPathComponent(".organize_log.txt").path,
                logsDirectoryPath: tempDestinationURL.appendingPathComponent(".organize_logs", isDirectory: true).path
            )
        )
        engine.preflightResult = .success(preflight(.preview))
        engine.startMode = .events([
            .startup,
            .issue(RunIssue(severity: .warning, message: "Two files have no date")),
            .complete(summary),
        ])
        let store = RunSessionStore(engine: engine, logStore: logStore, historyStore: historyStore)
        await store.requestRun(mode: .preview, configuration: configuration(.preview))
        let ready = await waitForCondition { store.status == .dryRunFinished && store.latestPreviewReviewPath != nil }
        XCTAssertTrue(ready)
        return store
    }

    /// FRX H-FRX-2: "Not Now changes nothing". The month request clears the
    /// session before the engine refuses it, so closing the sheet has to put the
    /// finished preview back exactly as it was.
    @MainActor
    func testNotNowOnAMonthProposalRestoresTheFinishedPreview() async throws {
        let engine = MockOrganizerEngine(preflightResult: .success(preflight(.preview)))
        let store = await makeFinishedPreview(engine: engine)
        let before = picture(of: store)
        XCTAssertEqual(before.metrics.newFilesByMonth, ["2026-03": 25, "2026-04": 15])

        engine.preflightResult = .success(preflight(.transfer))
        engine.startMode = .fails(monthRefusal())
        await store.requestRun(mode: .transfer, configuration: configuration(.transfer), batch: monthRequest())
        let refused = await waitForCondition { store.lastRefusal != nil }
        XCTAssertTrue(refused)
        XCTAssertEqual(store.status, .idle, "While the sheet is open nothing is running")
        XCTAssertNotNil(store.lastOfferedBatch)

        // The destination lock is never held while the sheet is open.
        let lease = try DestinationOperationLock.acquire(
            destinationRoot: engine.lockRoot,
            surface: "test",
            operation: "while-sheet-open"
        )
        lease.release()

        store.dismissRefusal()

        XCTAssertNil(store.lastRefusal)
        XCTAssertNil(store.lastOfferedBatch)
        XCTAssertEqual(picture(of: store), before, "Not Now must leave the preview exactly as it was")
        XCTAssertEqual(engine.startBatches.count, 1, "Dismissing must not start a run")
    }

    /// The person confirms the month instead: the run proceeds as it always did
    /// and nothing of the old preview is brought back.
    @MainActor
    func testConfirmingTheMonthProposalRunsAndRestoresNothing() async throws {
        let engine = MockOrganizerEngine(preflightResult: .success(preflight(.preview)))
        let store = await makeFinishedPreview(engine: engine)

        engine.preflightResult = .success(preflight(.transfer))
        engine.startMode = .fails(monthRefusal())
        await store.requestRun(mode: .transfer, configuration: configuration(.transfer), batch: monthRequest())
        let refused = await waitForCondition { store.lastRefusal != nil }
        XCTAssertTrue(refused)

        let finished = RunSummary(
            status: .finished,
            title: "Copy complete",
            metrics: RunMetrics(plannedCount: 12, copiedCount: 12),
            artifacts: RunArtifactPaths(destinationRoot: tempDestinationURL.path)
        )
        engine.startMode = .events([.startup, .complete(finished)])

        // What `AppState.runOfferedFreeTestBatch` does: close the refusal, then restart.
        store.dismissRefusal()
        await store.requestRun(mode: .transfer, configuration: configuration(.transfer), batch: monthRequest())
        let done = await waitForCondition { store.status == .finished }
        XCTAssertTrue(done)

        XCTAssertEqual(store.summary?.status, .finished)
        XCTAssertEqual(store.metrics.copiedCount, 12)
        XCTAssertEqual(store.metrics.newFilesByMonth, [:])
        XCTAssertNil(store.latestPreviewReviewPath)
        XCTAssertEqual(store.currentMode, .transfer)

        // Nothing is left to restore later.
        let afterRun = picture(of: store)
        store.dismissRefusal()
        XCTAssertEqual(picture(of: store), afterRun)
    }

    /// Unlock-and-retry restarts without going through the batch sheet.
    @MainActor
    func testRetryingAfterARefusedRunNeverBringsTheOldPreviewBack() async throws {
        let engine = MockOrganizerEngine(preflightResult: .success(preflight(.preview)))
        let store = await makeFinishedPreview(engine: engine)

        engine.preflightResult = .success(preflight(.transfer))
        engine.startMode = .fails(TrialAuthorizationError(refusal: .requiresUnlock))
        await store.requestRun(mode: .transfer, configuration: configuration(.transfer))
        let prompted = await waitForCondition { store.prompt != nil }
        XCTAssertTrue(prompted)
        store.confirmPrompt()
        let refused = await waitForCondition { store.lastRefusal != nil }
        XCTAssertTrue(refused)

        engine.startMode = .events([.startup, .complete(RunSummary(
            status: .finished,
            title: "Copy complete",
            metrics: RunMetrics(plannedCount: 40, copiedCount: 40),
            artifacts: RunArtifactPaths(destinationRoot: tempDestinationURL.path)
        ))])
        store.dismissRefusal()
        await store.requestRun(mode: .transfer, configuration: configuration(.transfer))
        let prompted2 = await waitForCondition { store.prompt != nil }
        XCTAssertTrue(prompted2)
        store.confirmPrompt()
        let done = await waitForCondition { store.status == .finished }
        XCTAssertTrue(done)

        XCTAssertEqual(store.summary?.metrics.copiedCount, 40)
        XCTAssertNil(store.latestPreviewReviewPath)
    }

    /// With no finished preview behind the request there is nothing to put back:
    /// dismissing only clears the refusal, as before.
    @MainActor
    func testNotNowWithoutAFinishedPreviewRestoresNothing() async throws {
        let engine = MockOrganizerEngine(
            preflightResult: .success(preflight(.transfer)),
            startMode: .fails(monthRefusal())
        )
        let store = RunSessionStore(engine: engine, logStore: logStore, historyStore: historyStore)

        await store.requestRun(mode: .transfer, configuration: configuration(.transfer), batch: monthRequest())
        let refused = await waitForCondition { store.lastRefusal != nil }
        XCTAssertTrue(refused)
        let whileOpen = picture(of: store)

        store.dismissRefusal()

        XCTAssertNil(store.lastRefusal)
        XCTAssertEqual(picture(of: store), whileOpen)
        XCTAssertEqual(store.status, .idle)
        XCTAssertNil(store.summary)
        XCTAssertEqual(store.metrics, RunMetrics())
    }

    /// Only a copy request made from a ready preview restores it. A refused
    /// request to build a new preview, or a request made after a finished copy,
    /// keeps today's behaviour.
    @MainActor
    func testNotNowAfterOtherRequestsStillRestoresNothing() async throws {
        let engine = MockOrganizerEngine(preflightResult: .success(preflight(.preview)))
        let store = await makeFinishedPreview(engine: engine)

        // A new preview being refused: the old one was replaced by that request.
        engine.startMode = .fails(TrialAuthorizationError(refusal: .requiresUnlock))
        await store.requestRun(mode: .preview, configuration: configuration(.preview))
        var refused = await waitForCondition { store.lastRefusal != nil }
        XCTAssertTrue(refused)
        var whileOpen = picture(of: store)
        store.dismissRefusal()
        XCTAssertEqual(picture(of: store), whileOpen)
        XCTAssertNil(store.summary)

        // A request made after a finished copy.
        engine.preflightResult = .success(preflight(.transfer))
        engine.startMode = .events([.startup, .complete(RunSummary(
            status: .finished,
            title: "Copy complete",
            metrics: RunMetrics(plannedCount: 3, copiedCount: 3),
            artifacts: RunArtifactPaths(destinationRoot: tempDestinationURL.path)
        ))])
        await store.requestRun(mode: .transfer, configuration: configuration(.transfer), batch: monthRequest())
        let finished = await waitForCondition { store.status == .finished }
        XCTAssertTrue(finished)
        engine.startMode = .fails(monthRefusal())
        await store.requestRun(mode: .transfer, configuration: configuration(.transfer), batch: monthRequest())
        refused = await waitForCondition { store.lastRefusal != nil }
        XCTAssertTrue(refused)
        whileOpen = picture(of: store)
        store.dismissRefusal()
        XCTAssertEqual(picture(of: store), whileOpen)
        XCTAssertNil(store.summary)
    }

    /// The Copied card must report files that actually landed. Copy progress
    /// carries both the attempted-job count (which drives the progress fraction)
    /// and the executor's running copied count; crediting attempts used to show
    /// failures and skips as copies until the run finished and corrected itself.
    @MainActor
    func testCopyProgressShowsSuccessfulCopiesNotAttemptedJobs() async throws {
        let configuration = RunConfiguration(mode: .transfer, sourcePath: "/tmp/source", destinationPath: tempDestinationURL.path)
        let preflight = RunPreflight(configuration: configuration, resolvedSourcePath: configuration.sourcePath, resolvedDestinationPath: configuration.destinationPath)
        let engine = MockOrganizerEngine(preflightResult: .success(preflight), startMode: .pending)
        let store = RunSessionStore(engine: engine, logStore: logStore, historyStore: historyStore)
        await store.requestRun(mode: .transfer, configuration: configuration)
        store.confirmPrompt()
        let started = await waitForCondition { engine.pendingContinuation != nil }
        XCTAssertTrue(started)
        let continuation = try XCTUnwrap(engine.pendingContinuation)

        continuation.yield(.phaseStarted(phase: .copy, total: 10))
        // Six jobs attempted, four landed: one failed and one was skipped.
        continuation.yield(.phaseProgress(
            phase: .copy,
            completed: 6,
            total: 10,
            copiedCount: 4,
            bytesCopied: 4_000,
            bytesTotal: 10_000,
            currentFilePath: "/tmp/source/photo6.jpg"
        ))

        let progressed = await waitForCondition { store.metrics.copiedCount == 4 }
        XCTAssertTrue(progressed, "The Copied card must follow the executor's copied count")
        XCTAssertEqual(store.metrics.copiedCount, 4)
        XCTAssertEqual(store.progress, 0.6, accuracy: 0.0001, "The fraction still tracks attempted jobs")
        XCTAssertEqual(
            store.currentTaskTitle,
            "Copying file 7 of 10…",
            "Six jobs are finished, so the title names the seventh in flight; it must not read as copied files"
        )

        // Once every job has been attempted the position stays at the total
        // rather than running past it.
        continuation.yield(.phaseProgress(
            phase: .copy,
            completed: 10,
            total: 10,
            copiedCount: 8,
            bytesCopied: 8_000,
            bytesTotal: 10_000,
            currentFilePath: nil
        ))
        let finishedAttempts = await waitForCondition { store.metrics.copiedCount == 8 }
        XCTAssertTrue(finishedAttempts)
        XCTAssertEqual(store.currentTaskTitle, "Copying file 10 of 10…")

        continuation.finish()
    }

    // MARK: - Progress bursts (chronoframe-planning#87)

    @MainActor
    private func startedCopy() async throws -> (RunSessionStore, MockOrganizerEngine, AsyncThrowingStream<RunEvent, Error>.Continuation) {
        let configuration = RunConfiguration(mode: .transfer, sourcePath: "/tmp/source", destinationPath: tempDestinationURL.path)
        let preflight = RunPreflight(configuration: configuration, resolvedSourcePath: configuration.sourcePath, resolvedDestinationPath: configuration.destinationPath)
        let engine = MockOrganizerEngine(preflightResult: .success(preflight), startMode: .pending)
        let store = RunSessionStore(engine: engine, logStore: logStore, historyStore: historyStore)
        await store.requestRun(mode: .transfer, configuration: configuration)
        store.confirmPrompt()
        let started = await waitForCondition { engine.pendingContinuation != nil }
        XCTAssertTrue(started)
        return (store, engine, try XCTUnwrap(engine.pendingContinuation))
    }

    private func copied(_ count: Int, of total: Int) -> RunEvent {
        .phaseProgress(phase: .copy, completed: count, total: total, copiedCount: count, bytesCopied: count * 1_000, bytesTotal: total * 1_000, currentFilePath: "/tmp/source/\(count).jpg")
    }

    /// Thousands of small files finish faster than the screen can redraw, so
    /// their progress is merged instead of redrawn one file at a time.
    @MainActor
    func testABurstOfCopyProgressIsMergedAndTheRunStillFinishes() async throws {
        let (store, _, continuation) = try await startedCopy()
        var updates = 0
        let observation = store.$progress.dropFirst().sink { _ in updates += 1 }
        defer { observation.cancel() }

        let total = 5_000
        continuation.yield(.phaseStarted(phase: .copy, total: total))
        for count in 1...total { continuation.yield(copied(count, of: total)) }
        continuation.yield(.complete(RunSummary(status: .finished, title: "Done", metrics: RunMetrics(plannedCount: total, copiedCount: total), artifacts: RunArtifactPaths(destinationRoot: tempDestinationURL.path))))
        continuation.finish()

        let finished = await waitForCondition(timeoutNanoseconds: 20_000_000_000) { store.status == .finished }
        XCTAssertTrue(finished)
        XCTAssertEqual(store.metrics.copiedCount, total)
        XCTAssertLessThan(updates, 500, "Progress must not be published once per file")
    }

    /// An undo of a renamed folder reports a warning and a progress step for each
    /// file it keeps. The warnings must not force each step onto the screen
    /// (chronoframe-planning#95).
    @MainActor
    func testWarningsBetweenProgressStepsAreMergedToo() async throws {
        let (store, _, continuation) = try await startedCopy()
        var updates = 0
        let observation = store.objectWillChange.sink { _ in updates += 1 }
        defer { observation.cancel() }

        let total = 2_000
        continuation.yield(.phaseStarted(phase: .revert, total: total))
        for count in 1...total {
            continuation.yield(.issue(RunIssue(severity: count.isMultiple(of: 2) ? .warning : .error, message: "Kept file \(count)")))
            continuation.yield(.phaseProgress(phase: .revert, completed: count, total: total, copiedCount: nil, bytesCopied: nil, bytesTotal: nil, currentFilePath: nil))
        }
        continuation.yield(.phaseCompleted(phase: .revert, result: RunPhaseResult(revertedCount: 0, skippedCount: total)))

        let finished = await waitForCondition(timeoutNanoseconds: 20_000_000_000) { store.metrics.skippedCount == total }
        XCTAssertTrue(finished)
        XCTAssertEqual(store.metrics.errorCount, total / 2)
        XCTAssertLessThan(updates, 500, "Warnings must not publish once per file")
        continuation.finish()
    }

    @MainActor
    func testAFailureRightAfterABurstOfErrorsCountsThemAll() async throws {
        let (store, _, continuation) = try await startedCopy()
        for count in 1...40 { continuation.yield(.issue(RunIssue(severity: .error, message: "Problem \(count)"))) }
        continuation.finish(throwing: CocoaError(.fileWriteUnknown))

        let failed = await waitForCondition { store.status == .failed }
        XCTAssertTrue(failed)
        XCTAssertEqual(store.summary?.metrics.errorCount, 40)
    }

    /// A long pause after a burst (one large video) must not leave the count behind.
    @MainActor
    func testTheLastProgressOfABurstIsShownWithoutAnotherEvent() async throws {
        let (store, _, continuation) = try await startedCopy()
        continuation.yield(.phaseStarted(phase: .copy, total: 100))
        for count in 1...40 { continuation.yield(copied(count, of: 100)) }

        let caughtUp = await waitForCondition { store.metrics.copiedCount == 40 }
        XCTAssertTrue(caughtUp)
        XCTAssertEqual(store.currentTaskTitle, "Copying file 41 of 100…")
        continuation.finish()
    }

    @MainActor
    func testStoppingRightAfterABurstReportsTheLatestCount() async throws {
        let (store, engine, continuation) = try await startedCopy()
        engine.finishPendingStreamOnCancel = false
        continuation.yield(.phaseStarted(phase: .copy, total: 100))
        for count in 1...40 { continuation.yield(copied(count, of: 100)) }
        store.cancelCurrentRun()
        continuation.finish()

        let cancelled = await waitForCondition { store.status == .cancelled }
        XCTAssertTrue(cancelled)
        XCTAssertEqual(store.summary?.metrics.copiedCount, 40)
    }

    @MainActor
    func testAFailureRightAfterABurstReportsTheLatestCount() async throws {
        let (store, _, continuation) = try await startedCopy()
        continuation.yield(.phaseStarted(phase: .copy, total: 100))
        for count in 1...40 { continuation.yield(copied(count, of: 100)) }
        continuation.finish(throwing: CocoaError(.fileWriteUnknown))

        let failed = await waitForCondition { store.status == .failed }
        XCTAssertTrue(failed)
        XCTAssertEqual(store.summary?.metrics.copiedCount, 40)
    }

    // MARK: - Cancellation timing variants

    @MainActor
    func testCancellationWaitsForFinalCopyCountAndKeepsFolderAccess() async throws {
        let configuration = RunConfiguration(mode: .transfer, sourcePath: "/tmp/source", destinationPath: tempDestinationURL.path)
        let preflight = RunPreflight(configuration: configuration, resolvedSourcePath: configuration.sourcePath, resolvedDestinationPath: configuration.destinationPath)
        let engine = MockOrganizerEngine(preflightResult: .success(preflight), startMode: .pending)
        engine.finishPendingStreamOnCancel = false
        let tracker = SecurityScopeCloseTracker()
        let store = RunSessionStore(engine: engine, logStore: logStore, historyStore: historyStore)
        await store.requestRun(mode: .transfer, configuration: configuration, securityScope: tracker.makeScope())
        store.confirmPrompt()
        let started = await waitForCondition { engine.pendingContinuation != nil }
        XCTAssertTrue(started)
        let continuation = try XCTUnwrap(engine.pendingContinuation)
        continuation.yield(.phaseStarted(phase: .copy, total: 10_000))
        continuation.yield(.phaseProgress(phase: .copy, completed: 108, total: 10_000, copiedCount: 108, bytesCopied: 108_000, bytesTotal: 10_000_000, currentFilePath: "/tmp/source/photo.jpg"))
        let progressed = await waitForCondition { store.metrics.copiedCount == 108 }
        XCTAssertTrue(progressed)

        store.cancelCurrentRun()
        XCTAssertTrue(store.isRunning, "The executor is still finalizing its receipt")
        XCTAssertEqual(store.currentTaskTitle, "Stopping…")
        XCTAssertNil(store.lastRunCompletion, "Don't publish a terminal result from stale progress")
        XCTAssertEqual(tracker.closeCount, 0, "Keep folder access until finalization and history reload")
        XCTAssertThrowsError(try DestinationOperationLock.acquire(destinationRoot: engine.lockRoot, surface: "test", operation: "concurrent transfer"))
        store.cancelCurrentRun()
        XCTAssertEqual(engine.cancelCallCount, 1, "Repeated cancel requests must be idempotent")
        await store.requestRun(mode: .preview, configuration: configuration)
        XCTAssertEqual(engine.startConfigurations.count, 1, "Don't replace a run while it is stopping")

        let receiptPath = tempDestinationURL.appendingPathComponent(".organize_logs/cancelled.json").path
        continuation.yield(.complete(RunSummary(status: .cancelled, title: "Cancelled", metrics: RunMetrics(discoveredCount: 10_000, plannedCount: 10_000, copiedCount: 844, bytesCopied: 844_000, bytesTotal: 10_000_000), artifacts: RunArtifactPaths(destinationRoot: tempDestinationURL.path, reportPath: receiptPath))))
        continuation.finish()
        let completed = await waitForCondition { store.lastRunCompletion != nil }
        XCTAssertTrue(completed)
        XCTAssertEqual(store.status, .cancelled)
        XCTAssertEqual(store.metrics.copiedCount, 844)
        XCTAssertEqual(store.summary?.metrics.copiedCount, 844)
        XCTAssertEqual(store.metrics.bytesCopied, 844_000)
        XCTAssertEqual(store.progress, 0.0844, accuracy: 0.00001)
        XCTAssertEqual(store.summary?.artifacts.reportPath, receiptPath)
        XCTAssertNil(store.currentFileURL)
        XCTAssertFalse(store.isRunning)
        let nextLease = try DestinationOperationLock.acquire(destinationRoot: engine.lockRoot, surface: "test", operation: "after cancellation")
        nextLease.release()
        let closed = await waitForCondition { tracker.closeCount == 1 }
        XCTAssertTrue(closed)
    }

    @MainActor
    func testCancellationAfterEngineCompletionKeepsSuccessfulOutcome() async throws {
        let configuration = RunConfiguration(mode: .preview, sourcePath: "/tmp/source", destinationPath: tempDestinationURL.path)
        let preflight = RunPreflight(configuration: configuration, resolvedSourcePath: configuration.sourcePath, resolvedDestinationPath: configuration.destinationPath)
        let engine = MockOrganizerEngine(preflightResult: .success(preflight), startMode: .pending)
        engine.finishPendingStreamOnCancel = false
        let store = RunSessionStore(engine: engine, logStore: logStore, historyStore: historyStore)
        await store.requestRun(mode: .preview, configuration: configuration)
        let started = await waitForCondition { engine.pendingContinuation != nil }
        XCTAssertTrue(started)
        // The engine has finished, but its final result is still buffered on the main actor.
        engine.pendingContinuation?.yield(.complete(RunSummary(status: .dryRunFinished, title: "Preview complete", metrics: RunMetrics(plannedCount: 10), artifacts: RunArtifactPaths(destinationRoot: tempDestinationURL.path))))
        store.cancelCurrentRun()
        engine.pendingContinuation?.finish()
        let completed = await waitForCondition { store.lastRunCompletion != nil }
        XCTAssertTrue(completed)
        XCTAssertEqual(store.status, .dryRunFinished)
        XCTAssertEqual(store.lastRunCompletion?.status, .dryRunFinished)
        XCTAssertEqual(store.metrics.plannedCount, 10)
    }

    @MainActor
    func testCancelDuringDiscoveryPhaseRecordsPhaseBeforeCancellation() async throws {
        let configuration = RunConfiguration(mode: .preview, sourcePath: "/tmp/source", destinationPath: tempDestinationURL.path)
        let preflight = RunPreflight(
            configuration: configuration,
            resolvedSourcePath: configuration.sourcePath,
            resolvedDestinationPath: configuration.destinationPath
        )
        // Stream yields a discovery-started event and then hangs, simulating a long scan.
        let engine = MockOrganizerEngine(preflightResult: .success(preflight), startMode: .pending)
        let store = RunSessionStore(engine: engine, logStore: logStore, historyStore: historyStore)

        await store.requestRun(mode: .preview, configuration: configuration)
        let running = await waitForCondition { store.isRunning }
        XCTAssertTrue(running)

        // Wait until the stream task has actually called engine.start() and the
        // continuation is live. status == .running only means beginStream() has
        // set the flag synchronously; the Task body (which calls engine.start())
        // is scheduled separately and may not have run yet.
        let continuationReady = await waitForCondition { engine.pendingContinuation != nil }
        XCTAssertTrue(continuationReady, "Engine continuation should be available before yielding events")

        // Inject a discovery phase event via the pending continuation before cancelling.
        engine.pendingContinuation?.yield(.phaseStarted(phase: .discovery, total: 50))
        let phaseSet = await waitForCondition { store.currentPhase == .discovery }
        XCTAssertTrue(phaseSet, "Phase should be set before cancellation")

        store.cancelCurrentRun()
        let cancelled = await waitForCondition { store.status == .cancelled }
        XCTAssertTrue(cancelled)
        XCTAssertEqual(store.summary?.status, .cancelled)
    }

    @MainActor
    func testCancelDuringCopyPhaseProducesCancelledSummary() async throws {
        let configuration = RunConfiguration(mode: .transfer, sourcePath: "/tmp/source", destinationPath: tempDestinationURL.path)
        let preflight = RunPreflight(
            configuration: configuration,
            resolvedSourcePath: configuration.sourcePath,
            resolvedDestinationPath: configuration.destinationPath,
            pendingJobCount: 0
        )
        let engine = MockOrganizerEngine(preflightResult: .success(preflight), startMode: .pending)
        let store = RunSessionStore(engine: engine, logStore: logStore, historyStore: historyStore)

        await store.requestRun(mode: .transfer, configuration: configuration)
        // Confirm the transfer prompt.
        store.confirmPrompt()
        let running = await waitForCondition { store.isRunning }
        XCTAssertTrue(running)

        // Wait until the stream task has actually called engine.start().
        let continuationReady = await waitForCondition { engine.pendingContinuation != nil }
        XCTAssertTrue(continuationReady, "Engine continuation should be available before yielding events")

        // Simulate copy phase in progress before cancellation.
        engine.pendingContinuation?.yield(.phaseStarted(phase: .copy, total: 100))
        engine.pendingContinuation?.yield(.phaseProgress(phase: .copy, completed: 30, total: 100, copiedCount: 30, bytesCopied: 30_000, bytesTotal: 100_000, currentFilePath: "/tmp/source/photo30.jpg"))
        let progressSet = await waitForCondition { store.progress > 0 }
        XCTAssertTrue(progressSet)
        XCTAssertEqual(store.currentTaskTitle, "Copying file 31 of 100…")
        XCTAssertEqual(store.metrics.plannedCount, 100)
        XCTAssertEqual(store.metrics.copiedCount, 30)
        XCTAssertEqual(store.metrics.bytesCopied, 30_000)
        XCTAssertEqual(store.metrics.bytesTotal, 100_000)

        store.cancelCurrentRun()
        let cancelled = await waitForCondition { store.status == .cancelled }
        XCTAssertTrue(cancelled)
        XCTAssertEqual(store.summary?.status, .cancelled)
        // Speed metrics should be cleared on cancellation.
        XCTAssertEqual(store.metrics.speedMBps, 0)
        XCTAssertNil(store.metrics.etaSeconds)
    }

    // MARK: - Status propagation from complete event

    @MainActor
    func testNothingToCopyStatusPropagatesFromCompleteEvent() async throws {
        let configuration = RunConfiguration(mode: .preview, sourcePath: "/tmp/source", destinationPath: tempDestinationURL.path)
        let preflight = RunPreflight(
            configuration: configuration,
            resolvedSourcePath: configuration.sourcePath,
            resolvedDestinationPath: configuration.destinationPath
        )
        let summary = RunSummary(
            status: .nothingToCopy,
            title: "Nothing to copy",
            metrics: RunMetrics(discoveredCount: 5, plannedCount: 0),
            artifacts: RunArtifactPaths(destinationRoot: tempDestinationURL.path)
        )
        let engine = MockOrganizerEngine(
            preflightResult: .success(preflight),
            startMode: .events([.complete(summary)])
        )
        let store = RunSessionStore(engine: engine, logStore: logStore, historyStore: historyStore)

        await store.requestRun(mode: .preview, configuration: configuration)
        let done = await waitForCondition { store.status == .nothingToCopy }
        XCTAssertTrue(done)
        XCTAssertEqual(store.summary?.title, "Nothing to copy")
        XCTAssertEqual(store.metrics.plannedCount, 0)
    }

    /// `consume(.complete)` rebuilds the published `RunSummary` field by
    /// field (to splice in the carried-forward date histogram) instead of
    /// mutating a copy of the engine's summary. `copiedBatchSourcePaths` must
    /// be carried into that rebuild too, or `store.summary` — and anything
    /// that reads it, such as `postRunCompletionNotification` — always sees
    /// nil regardless of what the engine reported.
    @MainActor
    func testPublishedSummaryCarriesCopiedBatchSourcePathsFromTheEngine() async throws {
        let configuration = RunConfiguration(mode: .transfer, sourcePath: "/tmp/watched-source", destinationPath: tempDestinationURL.path)
        let preflight = RunPreflight(
            configuration: configuration,
            resolvedSourcePath: configuration.sourcePath,
            resolvedDestinationPath: configuration.destinationPath
        )
        let confirmedPath = "/tmp/watched-source/a.jpg"
        let summary = RunSummary(
            status: .finished,
            title: "Done",
            metrics: RunMetrics(copiedCount: 1),
            artifacts: RunArtifactPaths(destinationRoot: tempDestinationURL.path),
            copiedBatchSourcePaths: [confirmedPath]
        )
        let engine = MockOrganizerEngine(
            preflightResult: .success(preflight),
            startMode: .events([.complete(summary)])
        )
        let store = RunSessionStore(engine: engine, logStore: logStore, historyStore: historyStore)
        let batch = FreeTestBatchSelection(confirmedIdentities: [
            confirmedPath: FileIdentity(size: 1, digest: "a"),
        ])

        await store.requestRun(mode: .transfer, configuration: configuration, batch: batch)
        let finished = await waitForCondition { store.summary != nil }
        XCTAssertTrue(finished)

        XCTAssertEqual(
            store.summary?.copiedBatchSourcePaths, [confirmedPath],
            "The published summary must carry the engine's retained-paths report, not drop it during the rebuild"
        )
    }

    // MARK: - Accumulated issue/error counting

    @MainActor
    func testMultipleErrorIssuesAccumulateErrorCount() async throws {
        let configuration = RunConfiguration(mode: .preview, sourcePath: "/tmp/source", destinationPath: tempDestinationURL.path)
        let preflight = RunPreflight(
            configuration: configuration,
            resolvedSourcePath: configuration.sourcePath,
            resolvedDestinationPath: configuration.destinationPath
        )
        let summary = RunSummary(
            status: .dryRunFinished,
            title: "Preview complete",
            metrics: RunMetrics(errorCount: 3),
            artifacts: RunArtifactPaths(destinationRoot: tempDestinationURL.path)
        )
        let engine = MockOrganizerEngine(
            preflightResult: .success(preflight),
            startMode: .events([
                .issue(RunIssue(severity: .error, message: "Error 1")),
                .issue(RunIssue(severity: .warning, message: "Warning")),
                .issue(RunIssue(severity: .error, message: "Error 2")),
                .issue(RunIssue(severity: .error, message: "Error 3")),
                .complete(summary),
            ])
        )
        let store = RunSessionStore(engine: engine, logStore: logStore, historyStore: historyStore)

        await store.requestRun(mode: .preview, configuration: configuration)
        let done = await waitForCondition { store.summary != nil }
        XCTAssertTrue(done)

        // Final metrics come from the complete event (engine's authoritative count).
        XCTAssertEqual(store.metrics.errorCount, 3)
        // Log lines should contain all issues. Warnings use "⚠ " prefix per RunIssue.renderedLine.
        XCTAssertTrue(store.logLines.contains("ERROR: Error 1"))
        XCTAssertTrue(store.logLines.contains("⚠ Warning"))
        XCTAssertTrue(store.logLines.contains("ERROR: Error 2"))
    }

    // MARK: - Prompt copy (CLP WP-07, C-08)

    @MainActor
    func testConfirmPromptCopyMatchesContract() async {
        let configuration = RunConfiguration(mode: .transfer, sourcePath: "/tmp/source", destinationPath: tempDestinationURL.path)
        let preflight = RunPreflight(
            configuration: configuration,
            resolvedSourcePath: configuration.sourcePath,
            resolvedDestinationPath: configuration.destinationPath,
            pendingJobCount: 0
        )
        let engine = MockOrganizerEngine(preflightResult: .success(preflight))
        let store = RunSessionStore(engine: engine, logStore: logStore, historyStore: historyStore)

        await store.requestRun(mode: .transfer, configuration: configuration)

        XCTAssertEqual(store.prompt?.kind, .confirmTransfer)
        XCTAssertEqual(store.prompt?.title, "Start copying?")
        XCTAssertEqual(
            store.prompt?.message,
            "Chronoframe will copy into \(tempDestinationURL.path). Your originals stay exactly where they are."
        )
        XCTAssertFalse(
            "\(store.prompt?.title ?? "") \(store.prompt?.message ?? "")".localizedCaseInsensitiveContains("transfer")
        )
    }

    @MainActor
    func testResumePromptCopyMatchesContract() async {
        for (count, expected) in [
            (1, "1 file from an earlier copy is still waiting. Resume to finish them, or start over with the current plan."),
            (4, "4 files from an earlier copy are still waiting. Resume to finish them, or start over with the current plan."),
        ] {
            let configuration = RunConfiguration(mode: .transfer, sourcePath: "/tmp/source", destinationPath: tempDestinationURL.path)
            let preflight = RunPreflight(
                configuration: configuration,
                resolvedSourcePath: configuration.sourcePath,
                resolvedDestinationPath: configuration.destinationPath,
                pendingJobCount: count
            )
            let engine = MockOrganizerEngine(preflightResult: .success(preflight))
            let store = RunSessionStore(engine: engine, logStore: logStore, historyStore: historyStore)

            await store.requestRun(mode: .transfer, configuration: configuration)

            XCTAssertEqual(store.prompt?.kind, .resumePendingJobs)
            XCTAssertEqual(store.prompt?.title, "Finish the earlier copy?")
            XCTAssertEqual(store.prompt?.message, expected)
            XCTAssertFalse(
                "\(store.prompt?.title ?? "") \(store.prompt?.message ?? "")".localizedCaseInsensitiveContains("transfer")
            )
        }
    }

    // AGENTS-INVARIANT: 10
    @MainActor
    func testBlockingBatchPromptSaysOriginalsNotChanged() async {
        let configuration = RunConfiguration(mode: .transfer, sourcePath: "/tmp/watched-source", destinationPath: tempDestinationURL.path)
        let batch = FreeTestBatchSelection(confirmedIdentities: [
            "/tmp/watched-source/a.jpg": FileIdentity(size: 1, digest: "a"),
        ])

        for (count, expected) in [
            (1, "1 file from an earlier copy that was interrupted is still waiting. Start copying to resume or discard them, then try the free test batch. Nothing was copied and your originals were not changed."),
            (3, "3 files from an earlier copy that was interrupted are still waiting. Start copying to resume or discard them, then try the free test batch. Nothing was copied and your originals were not changed."),
        ] {
            let preflight = RunPreflight(
                configuration: configuration,
                resolvedSourcePath: configuration.sourcePath,
                resolvedDestinationPath: configuration.destinationPath,
                pendingJobCount: count
            )
            let engine = MockOrganizerEngine(preflightResult: .success(preflight))
            let store = RunSessionStore(engine: engine, logStore: logStore, historyStore: historyStore)

            await store.requestRun(mode: .transfer, configuration: configuration, batch: batch)

            XCTAssertEqual(store.prompt?.kind, .blockingError)
            XCTAssertEqual(store.prompt?.title, "Finish the interrupted copy first")
            XCTAssertEqual(store.prompt?.message, expected)
            XCTAssertTrue(store.prompt?.message.contains("your originals were not changed") ?? false)
            XCTAssertEqual(engine.startConfigurations.count, 0)
        }
    }

    // MARK: - Confirm-transfer prompt path

    @MainActor
    func testConfirmTransferPromptStartsFreshTransferStream() async throws {
        let configuration = RunConfiguration(mode: .transfer, sourcePath: "/tmp/source", destinationPath: tempDestinationURL.path)
        let preflight = RunPreflight(
            configuration: configuration,
            resolvedSourcePath: configuration.sourcePath,
            resolvedDestinationPath: configuration.destinationPath,
            pendingJobCount: 0  // fresh transfer (not resume)
        )
        let summary = RunSummary(
            status: .finished,
            title: "Done",
            metrics: RunMetrics(copiedCount: 2),
            artifacts: RunArtifactPaths(destinationRoot: tempDestinationURL.path)
        )
        let engine = MockOrganizerEngine(
            preflightResult: .success(preflight),
            startMode: .events([.complete(summary)])
        )
        let store = RunSessionStore(engine: engine, logStore: logStore, historyStore: historyStore)

        await store.requestRun(mode: .transfer, configuration: configuration)
        XCTAssertEqual(store.prompt?.kind, .confirmTransfer)
        XCTAssertEqual(engine.startConfigurations.count, 0, "Stream should not start until confirmed")

        store.confirmPrompt()
        let finished = await waitForCondition { store.status == .finished }
        XCTAssertTrue(finished)
        XCTAssertEqual(engine.startConfigurations.count, 1)
        XCTAssertEqual(engine.resumeConfigurations.count, 0, "Fresh transfer should use start, not resume")
    }

    @MainActor
    func testBackendPromptEventSurfacesBlockingPrompt() async {
        let configuration = RunConfiguration(mode: .preview, sourcePath: "/tmp/source", destinationPath: tempDestinationURL.path)
        let preflight = RunPreflight(
            configuration: configuration,
            resolvedSourcePath: configuration.sourcePath,
            resolvedDestinationPath: configuration.destinationPath
        )
        let engine = MockOrganizerEngine(
            preflightResult: .success(preflight),
            startMode: .events([.prompt(message: "Need confirmation")])
        )
        let store = RunSessionStore(engine: engine, logStore: logStore, historyStore: historyStore)

        await store.requestRun(mode: .preview, configuration: configuration)
        let prompted = await waitForCondition { store.prompt != nil }
        XCTAssertTrue(prompted)

        XCTAssertEqual(store.prompt?.kind, .blockingError)
        XCTAssertEqual(store.prompt?.title, "Organizer Needs Attention")
        XCTAssertEqual(
            store.prompt?.message,
            "Chronoframe needs attention before it can continue. Review the message below, then try again. Details: Need confirmation"
        )

        // The stream then ends without `.complete`: the run fails with the
        // prompt's own message, and the prompt stays up for the person.
        let failed = await waitForCondition { store.status == .failed }
        XCTAssertTrue(failed)
        XCTAssertEqual(store.prompt?.kind, .blockingError)
        XCTAssertEqual(store.summary?.failureMessage, store.prompt?.message)
    }

    @MainActor
    func testStreamEndingUnexpectedlyWithoutCompleteFailsAndClosesScope() async {
        let configuration = RunConfiguration(mode: .preview, sourcePath: "/tmp/source", destinationPath: tempDestinationURL.path)
        let preflight = RunPreflight(
            configuration: configuration,
            resolvedSourcePath: configuration.sourcePath,
            resolvedDestinationPath: configuration.destinationPath
        )
        let scopeTracker = SecurityScopeCloseTracker()
        let engine = MockOrganizerEngine(
            preflightResult: .success(preflight),
            startMode: .events([.startup])
        )
        let store = RunSessionStore(engine: engine, logStore: logStore, historyStore: historyStore)

        await store.requestRun(mode: .preview, configuration: configuration, securityScope: scopeTracker.makeScope())
        let settled = await waitForCondition { store.status == .failed }

        XCTAssertTrue(settled, "Expected unexpected stream end without .complete to fail instead of hanging in .running (status=\(store.status))")
        XCTAssertEqual(store.summary?.status, .failed)
        XCTAssertEqual(scopeTracker.closeCount, 1)
    }

    @MainActor
    func testRevertStreamUpdatesMetricsArtifactsAndCompletionCopy() async throws {
        let receiptURL = tempDestinationURL
            .appendingPathComponent(".organize_logs", isDirectory: true)
            .appendingPathComponent("audit_receipt.json")
        let summary = RunSummary(
            status: .reverted,
            title: "Undo complete",
            metrics: RunMetrics(revertedCount: 2, skippedCount: 1, missingCount: 3),
            artifacts: RunArtifactPaths(destinationRoot: tempDestinationURL.path, reportPath: receiptURL.path)
        )
        let engine = MockOrganizerEngine(
            preflightResult: .success(
                RunPreflight(
                    configuration: RunConfiguration(mode: .preview, sourcePath: "", destinationPath: tempDestinationURL.path),
                    resolvedSourcePath: "",
                    resolvedDestinationPath: tempDestinationURL.path
                )
            ),
            revertMode: .events([
                .phaseStarted(phase: .revert, total: 6),
                .phaseCompleted(
                    phase: .revert,
                    result: RunPhaseResult(revertedCount: 2, skippedCount: 1, missingCount: 3)
                ),
                .complete(summary),
            ])
        )
        let store = RunSessionStore(engine: engine, logStore: logStore, historyStore: historyStore)

        store.requestRevert(receiptURL: receiptURL, destinationRoot: tempDestinationURL.path)
        let finished = await waitForCondition { store.status == .reverted }
        XCTAssertTrue(finished)

        XCTAssertEqual(engine.revertRequests.count, 1)
        XCTAssertEqual(engine.revertRequests.first?.receiptURL, receiptURL)
        XCTAssertEqual(store.currentMode, .revert)
        XCTAssertEqual(store.metrics.revertedCount, 2)
        XCTAssertEqual(store.metrics.skippedCount, 1)
        XCTAssertEqual(store.metrics.missingCount, 3)
        XCTAssertEqual(store.artifacts.reportPath, receiptURL.path)
        XCTAssertTrue(store.logLines.contains("Undo complete: 2 removed, 1 kept, 3 already missing."))
        XCTAssertTrue(store.logLines.contains("Finished: Undo complete"))
    }

    @MainActor
    func testRevertLogLineIncludesUnavailableCountOnlyWhenNonZero() async throws {
        func logLines(unavailable: Int) async throws -> [String] {
            let receiptURL = tempDestinationURL
                .appendingPathComponent(".organize_logs", isDirectory: true)
                .appendingPathComponent("audit_receipt.json")
            let summary = RunSummary(
                status: .reverted,
                title: "Undo complete",
                metrics: RunMetrics(revertedCount: 2, skippedCount: 1, missingCount: 3, unavailableCount: unavailable),
                artifacts: RunArtifactPaths(destinationRoot: tempDestinationURL.path, reportPath: receiptURL.path)
            )
            let engine = MockOrganizerEngine(
                preflightResult: .success(
                    RunPreflight(
                        configuration: RunConfiguration(mode: .preview, sourcePath: "", destinationPath: tempDestinationURL.path),
                        resolvedSourcePath: "",
                        resolvedDestinationPath: tempDestinationURL.path
                    )
                ),
                revertMode: .events([
                    .phaseStarted(phase: .revert, total: 6 + unavailable),
                    .phaseCompleted(
                        phase: .revert,
                        result: RunPhaseResult(revertedCount: 2, skippedCount: 1, missingCount: 3, unavailableCount: unavailable)
                    ),
                    .complete(summary),
                ])
            )
            let store = RunSessionStore(engine: engine, logStore: logStore, historyStore: historyStore)
            store.requestRevert(receiptURL: receiptURL, destinationRoot: tempDestinationURL.path)
            let finished = await waitForCondition { store.status == .reverted }
            XCTAssertTrue(finished)
            XCTAssertEqual(store.metrics.unavailableCount, unavailable)
            return store.logLines
        }

        let none = try await logLines(unavailable: 0)
        XCTAssertTrue(none.contains("Undo complete: 2 removed, 1 kept, 3 already missing."))
        XCTAssertFalse(none.contains { $0.contains("couldn't be checked") })

        let some = try await logLines(unavailable: 2)
        XCTAssertTrue(some.contains("Undo complete: 2 removed, 1 kept, 3 already missing, 2 couldn't be checked."))
    }

    /// A direct destination mutation (here: revert) on a network volume must
    /// surface the same one-time network-drive advisory the organize stream
    /// emits — the cross-host `flock` limitation applies to these paths too.
    @MainActor
    func testRevertOnRemoteDestinationEmitsNetworkWarning() async throws {
        let suite = temporaryDefaultsSuiteName("RunSessionStoreNetworkWarn")
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: suite) }

        let receiptURL = tempDestinationURL
            .appendingPathComponent(".organize_logs", isDirectory: true)
            .appendingPathComponent("audit_receipt.json")
        let summary = RunSummary(
            status: .reverted,
            title: "Undo complete",
            metrics: RunMetrics(revertedCount: 1, skippedCount: 0, missingCount: 0),
            artifacts: RunArtifactPaths(destinationRoot: tempDestinationURL.path, reportPath: receiptURL.path)
        )
        let engine = MockOrganizerEngine(
            preflightResult: .success(
                RunPreflight(
                    configuration: RunConfiguration(mode: .preview, sourcePath: "", destinationPath: tempDestinationURL.path),
                    resolvedSourcePath: "",
                    resolvedDestinationPath: tempDestinationURL.path
                )
            ),
            revertMode: .events([.complete(summary)])
        )
        let store = RunSessionStore(engine: engine, logStore: logStore, historyStore: historyStore)
        store.networkAdvisory = NetworkDestinationAdvisory(defaults: defaults, isRemote: { _ in true })

        store.requestRevert(receiptURL: receiptURL, destinationRoot: tempDestinationURL.path)
        let finished = await waitForCondition { store.status == .reverted }
        XCTAssertTrue(finished)

        XCTAssertTrue(
            store.logLines.contains { $0.contains(NetworkDestinationAdvisory.warningMessage) },
            "revert on a network destination must emit the advisory; log was: \(store.logLines)"
        )
    }

    @MainActor
    func testReorganizeStreamUpdatesMetricsAndCompletionCopy() async throws {
        let summary = RunSummary(
            status: .reorganized,
            title: "Reorganize complete",
            metrics: RunMetrics(failedCount: 1, skippedCount: 2, movedCount: 4),
            artifacts: RunArtifactPaths(destinationRoot: tempDestinationURL.path)
        )
        let engine = MockOrganizerEngine(
            preflightResult: .success(
                RunPreflight(
                    configuration: RunConfiguration(mode: .preview, sourcePath: "", destinationPath: tempDestinationURL.path),
                    resolvedSourcePath: "",
                    resolvedDestinationPath: tempDestinationURL.path
                )
            ),
            reorganizeMode: .events([
                .phaseStarted(phase: .reorganize, total: 7),
                .phaseCompleted(
                    phase: .reorganize,
                    result: RunPhaseResult(failedCount: 1, skippedCount: 2, movedCount: 4)
                ),
                .complete(summary),
            ])
        )
        let store = RunSessionStore(engine: engine, logStore: logStore, historyStore: historyStore)

        store.requestReorganize(destinationRoot: tempDestinationURL.path, targetStructure: .yyyyMM)
        let finished = await waitForCondition { store.status == .reorganized }
        XCTAssertTrue(finished)

        XCTAssertEqual(engine.reorganizeRequests.count, 1)
        XCTAssertEqual(engine.reorganizeRequests.first?.destinationRoot, tempDestinationURL.path)
        XCTAssertEqual(engine.reorganizeRequests.first?.targetStructure, .yyyyMM)
        XCTAssertEqual(store.currentMode, .reorganize)
        XCTAssertEqual(store.metrics.movedCount, 4)
        XCTAssertEqual(store.metrics.skippedCount, 2)
        XCTAssertEqual(store.metrics.failedCount, 1)
        XCTAssertTrue(store.logLines.contains("Reorganize complete: 4 moved, 2 skipped, 1 failed."))
    }

    @MainActor
    func testConfirmPromptStartFreshClearsStaleQueueBeforeTransfer() async throws {
        let dbURL = tempDestinationURL.appendingPathComponent(".organize_cache.db")
        let database = try OrganizerDatabase(url: dbURL)
        try database.enqueueJobs([
            CopyJobRecord(
                sourcePath: "/src/stale-a.jpg",
                destinationPath: "/dst/stale-a.jpg",
                identity: FileIdentity(size: 1, digest: "a"),
                status: .pending
            ),
            CopyJobRecord(
                sourcePath: "/src/stale-b.jpg",
                destinationPath: "/dst/stale-b.jpg",
                identity: FileIdentity(size: 2, digest: "b"),
                status: .copied
            ),
        ])
        database.close()

        let configuration = RunConfiguration(mode: .transfer, sourcePath: "/tmp/source", destinationPath: tempDestinationURL.path)
        let preflight = RunPreflight(
            configuration: configuration,
            resolvedSourcePath: configuration.sourcePath,
            resolvedDestinationPath: configuration.destinationPath,
            pendingJobCount: 1
        )
        let engine = MockOrganizerEngine(
            preflightResult: .success(preflight),
            startMode: .events([
                .complete(
                    RunSummary(
                        status: .finished,
                        title: "Done",
                        metrics: RunMetrics(copiedCount: 0),
                        artifacts: RunArtifactPaths(destinationRoot: tempDestinationURL.path)
                    )
                ),
            ])
        )
        let store = RunSessionStore(engine: engine, logStore: logStore, historyStore: historyStore)

        await store.requestRun(mode: .transfer, configuration: configuration)
        XCTAssertEqual(store.prompt?.kind, .resumePendingJobs)

        store.confirmPromptStartFresh()
        let finished = await waitForCondition { store.status == .finished }
        XCTAssertTrue(finished)
        XCTAssertEqual(engine.startConfigurations.count, 1)
        XCTAssertEqual(engine.resumeConfigurations.count, 0)

        let reopened = try OrganizerDatabase(url: dbURL)
        defer { reopened.close() }
        XCTAssertEqual(try reopened.queuedJobCount(), 0)
    }

    @MainActor
    func testHashingProgressShowsTotalAndEstimatedRemainingTime() async throws {
        let configuration = RunConfiguration(mode: .preview, sourcePath: "/tmp/source", destinationPath: tempDestinationURL.path)
        let preflight = RunPreflight(
            configuration: configuration,
            resolvedSourcePath: configuration.sourcePath,
            resolvedDestinationPath: configuration.destinationPath
        )
        let engine = MockOrganizerEngine(preflightResult: .success(preflight), startMode: .pending)
        let store = RunSessionStore(engine: engine, logStore: logStore, historyStore: historyStore)

        await store.requestRun(mode: .preview, configuration: configuration)
        let continuationReady = await waitForCondition { engine.pendingContinuation != nil }
        XCTAssertTrue(continuationReady)
        engine.pendingContinuation?.yield(.phaseStarted(phase: .sourceHashing, total: 100))
        engine.pendingContinuation?.yield(.phaseProgress(phase: .sourceHashing, completed: 42, total: 100, copiedCount: nil, bytesCopied: nil, bytesTotal: nil, currentFilePath: nil))
        let updated = await waitForCondition { store.currentTaskTitle.contains("42 of 100 files") }
        XCTAssertTrue(updated)

        XCTAssertEqual(store.progress, 0.42, accuracy: 0.000_1)
        XCTAssertTrue(store.currentTaskTitle.hasPrefix("Reading your originals… 42 of 100 files"))
        XCTAssertTrue(store.currentTaskTitle.contains("remaining"))
        XCTAssertNotNil(store.metrics.etaSeconds)
    }

    @MainActor
    func testIndeterminateProgressStillShowsCompletedFileCountWithoutJumpingProgress() async throws {
        let configuration = RunConfiguration(mode: .preview, sourcePath: "/tmp/source", destinationPath: tempDestinationURL.path)
        let preflight = RunPreflight(
            configuration: configuration,
            resolvedSourcePath: configuration.sourcePath,
            resolvedDestinationPath: configuration.destinationPath
        )
        let engine = MockOrganizerEngine(preflightResult: .success(preflight), startMode: .pending)
        let store = RunSessionStore(engine: engine, logStore: logStore, historyStore: historyStore)

        await store.requestRun(mode: .preview, configuration: configuration)
        let continuationReady = await waitForCondition { engine.pendingContinuation != nil }
        XCTAssertTrue(continuationReady)
        engine.pendingContinuation?.yield(.phaseStarted(phase: .sourceHashing, total: nil))
        engine.pendingContinuation?.yield(.phaseProgress(phase: .sourceHashing, completed: 42, total: 0, copiedCount: nil, bytesCopied: nil, bytesTotal: nil, currentFilePath: nil))
        let updated = await waitForCondition { store.currentTaskTitle.contains("42 files") }
        XCTAssertTrue(updated)

        XCTAssertEqual(store.progress, 0)
        XCTAssertEqual(store.currentTaskTitle, "Reading your originals… 42 files…")
        XCTAssertNil(store.metrics.etaSeconds)
    }

    // MARK: - Plain wording (CLP WP-11b, D-CLP-113)

    private static let engineVocabulary = ["transfer", "source", "revert", "reverting", "hash", "index"]

    private func assertAvoidsEngineVocabulary(_ title: String, file: StaticString = #filePath, line: UInt = #line) {
        let words = title.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init)
        for banned in Self.engineVocabulary {
            XCTAssertFalse(words.contains(banned), "\"\(title)\" contains \"\(banned)\"", file: file, line: line)
        }
    }

    @MainActor
    func testCurrentTaskTitlesAvoidEngineVocabulary() async throws {
        // Preflight: observed from inside the mock engine's preflight.
        let transferConfig = RunConfiguration(mode: .transfer, sourcePath: "/tmp/source", destinationPath: tempDestinationURL.path)
        let preflight = RunPreflight(
            configuration: transferConfig,
            resolvedSourcePath: transferConfig.sourcePath,
            resolvedDestinationPath: transferConfig.destinationPath
        )
        let engine = MockOrganizerEngine(preflightResult: .success(preflight), startMode: .pending)
        let store = RunSessionStore(engine: engine, logStore: logStore, historyStore: historyStore)
        let preflightTitle = MutableStringBox()
        engine.preflightHook = { [weak store] in
            preflightTitle.value = store?.currentTaskTitle ?? ""
        }

        // Starting the copy: the title set before the first engine event.
        await store.requestRun(mode: .transfer, configuration: transferConfig)
        XCTAssertEqual(preflightTitle.value, "Getting ready…")
        assertAvoidsEngineVocabulary(preflightTitle.value)
        store.confirmPrompt()
        let started = await waitForCondition { engine.pendingContinuation != nil }
        XCTAssertTrue(started)
        XCTAssertEqual(store.currentTaskTitle, "Starting the copy…")
        assertAvoidsEngineVocabulary(store.currentTaskTitle)
        store.cancelCurrentRun()

        // Starting the preview.
        let previewConfig = RunConfiguration(mode: .preview, sourcePath: "/tmp/source", destinationPath: tempDestinationURL.path)
        let previewEngine = MockOrganizerEngine(
            preflightResult: .success(RunPreflight(
                configuration: previewConfig,
                resolvedSourcePath: previewConfig.sourcePath,
                resolvedDestinationPath: previewConfig.destinationPath
            )),
            startMode: .pending
        )
        let previewStore = RunSessionStore(engine: previewEngine, logStore: logStore, historyStore: historyStore)
        await previewStore.requestRun(mode: .preview, configuration: previewConfig)
        let previewStarted = await waitForCondition { previewEngine.pendingContinuation != nil }
        XCTAssertTrue(previewStarted)
        XCTAssertEqual(previewStore.currentTaskTitle, "Starting the preview…")
        assertAvoidsEngineVocabulary(previewStore.currentTaskTitle)
        previewStore.cancelCurrentRun()

        // Undo and undoing a layout change.
        let undoEngine = MockOrganizerEngine(preflightResult: .success(preflight), revertMode: .pending, reorganizeMode: .pending)
        let undoStore = RunSessionStore(engine: undoEngine, logStore: logStore, historyStore: historyStore)
        let receiptURL = tempDestinationURL.appendingPathComponent("receipt.json")
        undoStore.requestRevert(receiptURL: receiptURL, destinationRoot: tempDestinationURL.path)
        XCTAssertEqual(undoStore.currentTaskTitle, "Undoing…")
        assertAvoidsEngineVocabulary(undoStore.currentTaskTitle)
        undoStore.cancelCurrentRun()
        _ = await waitForCondition { !undoStore.isRunning }

        let layoutEngine = MockOrganizerEngine(preflightResult: .success(preflight), reorganizeMode: .pending)
        let layoutStore = RunSessionStore(engine: layoutEngine, logStore: logStore, historyStore: historyStore)
        layoutStore.requestReorganizeRevert(receiptURL: receiptURL, destinationRoot: tempDestinationURL.path)
        XCTAssertEqual(layoutStore.currentTaskTitle, "Undoing the layout change…")
        assertAvoidsEngineVocabulary(layoutStore.currentTaskTitle)
        layoutStore.cancelCurrentRun()
    }

    /// C-16 item 3: the completion notification says "copy", not "transfer", and
    /// calls the folders "your folders", not "source".
    func testNotificationCopyMatchesContract() {
        func summary(_ status: RunStatus, alreadyInDestination: Int = 0) -> RunSummary {
            RunSummary(
                status: status,
                title: "Title",
                metrics: RunMetrics(discoveredCount: 4, plannedCount: 0, alreadyInDestinationCount: alreadyInDestination, copiedCount: 2),
                artifacts: RunArtifactPaths()
            )
        }

        XCTAssertEqual(
            RunSessionStore.completionNotificationText(summary: summary(.finished), usedFreeTestBatch: false)?.title,
            "Copy complete"
        )
        XCTAssertEqual(
            RunSessionStore.completionNotificationText(summary: summary(.nothingToCopy, alreadyInDestination: 4), usedFreeTestBatch: false)?.body,
            "Everything in your folders is already in the destination."
        )
        XCTAssertEqual(
            RunSessionStore.completionNotificationText(summary: summary(.failed), usedFreeTestBatch: false)?.title,
            "Copy failed"
        )
        // A failed Reorganize or Undo is never announced as a failed copy.
        for mode in [RunMode.reorganize, .revert] {
            XCTAssertEqual(
                RunSessionStore.completionNotificationText(summary: summary(.failed), usedFreeTestBatch: false, mode: mode)?.title,
                "Failed"
            )
        }
    }

    /// "Already up to date" is a claim about the destination, so it needs
    /// files actually found there and no problems. An empty source, a resumed
    /// run with nothing pending, or a run that could not read files says so.
    func testNothingToCopyNotificationOnlyClaimsUpToDateWhenFilesWereFoundThere() {
        func text(_ metrics: RunMetrics, failure: String? = nil) -> (title: String, body: String)? {
            RunSessionStore.completionNotificationText(
                summary: RunSummary(
                    status: .nothingToCopy,
                    title: "Title",
                    metrics: metrics,
                    artifacts: RunArtifactPaths(),
                    failureMessage: failure
                ),
                usedFreeTestBatch: false
            )
        }

        XCTAssertEqual(text(RunMetrics(alreadyInDestinationCount: 3))?.title, "Already up to date")

        let empty = text(RunMetrics())
        XCTAssertEqual(empty?.title, "Nothing was copied")
        XCTAssertEqual(empty?.body, "Chronoframe found nothing to copy. Your originals were not changed.")

        let unreadable = text(RunMetrics(alreadyInDestinationCount: 3, hashErrorCount: 2))
        XCTAssertEqual(unreadable?.title, "Nothing was copied")
        XCTAssertEqual(unreadable?.body, "Chronoframe copied nothing. Your originals were not changed. Open Chronoframe to see why.")

        XCTAssertEqual(text(RunMetrics(alreadyInDestinationCount: 3), failure: "Could not read files")?.title, "Nothing was copied")
    }

    func testFinishedNotificationDoesNotSayCompleteWhenFilesFailed() {
        let text = RunSessionStore.completionNotificationText(
            summary: RunSummary(
                status: .finished,
                title: "Title",
                metrics: RunMetrics(copiedCount: 5, failedCount: 2),
                artifacts: RunArtifactPaths()
            ),
            usedFreeTestBatch: false
        )
        XCTAssertEqual(text?.title, "Copy finished with problems")
        XCTAssertEqual(text?.body, "5 copied, 2 could not be copied.")
    }

    // AGENTS-INVARIANT: 9
    @MainActor
    func testStartFreshFailsInsteadOfStartingWhenQueueClearFails() async throws {
        let sentinel = FileManager.default.temporaryDirectory
            .appendingPathComponent("sentinel-\(UUID().uuidString).db")
        try Data("sentinel".utf8).write(to: sentinel)
        addTeardownBlock { try? FileManager.default.removeItem(at: sentinel) }
        let dbURL = tempDestinationURL.appendingPathComponent(".organize_cache.db")
        try FileManager.default.createSymbolicLink(at: dbURL, withDestinationURL: sentinel)

        let configuration = RunConfiguration(
            mode: .transfer,
            sourcePath: "/tmp/source",
            destinationPath: tempDestinationURL.path
        )
        let preflight = RunPreflight(
            configuration: configuration,
            resolvedSourcePath: configuration.sourcePath,
            resolvedDestinationPath: configuration.destinationPath,
            pendingJobCount: 2
        )
        let engine = MockOrganizerEngine(
            preflightResult: .success(preflight),
            startMode: .events([
                .complete(
                    RunSummary(
                        status: .finished,
                        title: "Done",
                        metrics: RunMetrics(copiedCount: 0),
                        artifacts: RunArtifactPaths(destinationRoot: tempDestinationURL.path)
                    )
                ),
            ])
        )
        let store = RunSessionStore(engine: engine, logStore: logStore, historyStore: historyStore)
        var scopeClosed = false
        let scope = SecurityScopedFolderAccess(accessedURLs: [tempDestinationURL]) { _ in
            scopeClosed = true
        }

        await store.requestRun(mode: .transfer, configuration: configuration, securityScope: scope)
        XCTAssertEqual(store.prompt?.kind, .resumePendingJobs)

        store.confirmPromptStartFresh()

        XCTAssertEqual(store.status, .failed, "Queue-clear failure must abort Start Fresh rather than starting on a dirty queue")
        XCTAssertTrue(engine.startConfigurations.isEmpty, "Transfer must never start when Start Fresh failed to clear old CopyJobs")
        XCTAssertNil(store.prompt)
        XCTAssertTrue(scopeClosed, "Security scope must close on failure")
    }

    /// `requestNotificationPermission` must be `nonisolated` so its completion handler does not
    /// inherit `@MainActor` isolation on Swift 6.1 (macOS 15 SDK), where `UNUserNotificationCenter`
    /// invokes it on a background queue and would otherwise trap with `EXC_BREAKPOINT`.
    func testRequestNotificationPermissionIsCallableOffMainActor() async {
        await Task.detached {
            RunSessionStore.requestNotificationPermission()
        }.value
    }
}

/// Reference holder so a `@MainActor` preflight hook can record an observation
/// without capturing and mutating a local `var` (which strict concurrency would
/// reject). All access happens on the main actor in these tests.
private final class MutableFlagBox: @unchecked Sendable {
    var value = false
}

private final class MutableStringBox: @unchecked Sendable {
    var value = ""
}
