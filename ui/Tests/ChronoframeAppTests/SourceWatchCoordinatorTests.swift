#if canImport(ChronoframeAppCore)
import ChronoframeAppCore
#endif
import Foundation
import XCTest
@testable import ChronoframeApp

final class SourceWatchCoordinatorTests: XCTestCase {
    // `nonisolated(unsafe)` per the RunSessionStoreTests precedent:
    // XCTest runs setUp/tearDown and the @MainActor test bodies
    // serially, so there is no concurrent access in practice.
    private nonisolated(unsafe) var temporaryDirectoryURL: URL!

    override func setUp() async throws {
        try await super.setUp()
        temporaryDirectoryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("SourceWatchCoordinatorTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporaryDirectoryURL, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        if let temporaryDirectoryURL {
            try? FileManager.default.removeItem(at: temporaryDirectoryURL)
        }
        temporaryDirectoryURL = nil
        try await super.tearDown()
    }

    // MARK: - Test doubles

    /// Thread-safe ordered event log shared between MainActor code and
    /// the detached scan closure.
    private final class LogBox: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [String] = []
        func append(_ entry: String) {
            lock.lock(); defer { lock.unlock() }
            entries.append(entry)
        }
        var log: [String] {
            lock.lock(); defer { lock.unlock() }
            return entries
        }
    }

    private final class ScriptedMonitor: FileSystemMonitoring, @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: AsyncStream<FileSystemMonitorOutput>.Continuation?
        private var startCountStorage = 0
        private var stoppedStorage = false
        var isDegraded = false
        let logBox: LogBox?

        init(logBox: LogBox? = nil) {
            self.logBox = logBox
        }

        func start() -> AsyncStream<FileSystemMonitorOutput> {
            lock.lock(); startCountStorage += 1; stoppedStorage = false; lock.unlock()
            logBox?.append("monitor-start")
            return AsyncStream { continuation in
                self.lock.lock()
                self.continuation = continuation
                self.lock.unlock()
            }
        }

        func stop() {
            lock.lock()
            stoppedStorage = true
            let continuation = self.continuation
            self.continuation = nil
            lock.unlock()
            continuation?.finish()
        }

        func send(_ output: FileSystemMonitorOutput) {
            lock.lock(); let continuation = self.continuation; lock.unlock()
            continuation?.yield(output)
        }

        var startCount: Int {
            lock.lock(); defer { lock.unlock() }
            return startCountStorage
        }
        var stopped: Bool {
            lock.lock(); defer { lock.unlock() }
            return stoppedStorage
        }
    }

    private final class InMemoryWatchedSourcesRepository: WatchedSourcesRepositorying {
        var sources: [WatchedSource] = []
        var checkpoints: [UUID: [String: WatchedFileStamp]] = [:]
        var didQuarantineCorruptStore = false
        var addFailure: Error?

        func loadSources() throws -> [WatchedSource] { sources }

        func addSource(_ source: WatchedSource, initialCheckpoint: [String: WatchedFileStamp]) throws {
            if let addFailure { throw addFailure }
            sources.append(source)
            checkpoints[source.id] = initialCheckpoint
        }

        func removeSource(id: UUID) throws {
            sources.removeAll { $0.id == id }
            checkpoints[id] = nil
        }

        var replacePathFailure: Error?

        func replaceSourcePath(id: UUID, newPath: String, clearCheckpoint: Bool) throws {
            if let replacePathFailure { throw replacePathFailure }
            guard let index = sources.firstIndex(where: { $0.id == id }) else {
                throw WatchedSourceDatabaseError.sourceNotFound(id)
            }
            sources[index].path = newPath
            if clearCheckpoint { checkpoints[id] = [:] }
        }

        func checkpoint(for id: UUID) throws -> [String: WatchedFileStamp] {
            checkpoints[id] ?? [:]
        }

        func replaceCheckpoint(for id: UUID, entries: [String: WatchedFileStamp]) throws {
            checkpoints[id] = entries
        }

        @discardableResult
        func bumpChangeGeneration(id: UUID) throws -> Int64 {
            guard let index = sources.firstIndex(where: { $0.id == id }) else {
                throw WatchedSourceDatabaseError.sourceNotFound(id)
            }
            sources[index].changeGeneration += 1
            return sources[index].changeGeneration
        }
    }

    /// FIFO-scripted scan results; the last result repeats. Optionally
    /// blocks each scan on a semaphore so tests can interleave events.
    private final class ScanScript: @unchecked Sendable {
        private let lock = NSLock()
        private var queue: [WatchedScanResult]
        private var startedStorage = 0
        var gate: DispatchSemaphore?
        let logBox: LogBox?

        init(results: [WatchedScanResult], logBox: LogBox? = nil) {
            self.queue = results
            self.logBox = logBox
        }

        func run(url: URL, now: Date) throws -> WatchedScanResult {
            lock.lock()
            startedStorage += 1
            let result = queue.count > 1 ? queue.removeFirst() : queue[0]
            let gate = self.gate
            lock.unlock()
            logBox?.append("scan")
            gate?.wait()
            return result
        }

        var started: Int {
            lock.lock(); defer { lock.unlock() }
            return startedStorage
        }
    }

    /// Old-enough stamp: mtime far in the past so the settling-window
    /// holdout never interferes with assertions.
    private func settledStamp(_ marker: Int64 = 1) -> WatchedFileStamp {
        WatchedFileStamp(sizeBytes: marker, mtimeNanoseconds: marker * 1_000, ctimeNanoseconds: marker * 1_000)
    }

    private func completeScan(_ entries: [String: WatchedFileStamp]) -> WatchedScanResult {
        WatchedScanResult(entries: entries, issues: [], completeness: .complete, capturedAt: Date())
    }

    private func partialScan(_ entries: [String: WatchedFileStamp]) -> WatchedScanResult {
        WatchedScanResult(
            entries: entries,
            issues: [MediaDiscovery.DirectoryIssue(path: "/locked", message: "unreadable")],
            completeness: .partial(unreadableSubtrees: 1),
            capturedAt: Date()
        )
    }

    // MARK: - Harness

    @MainActor
    private final class Harness {
        let appHarness: AppStateHarness
        let store: WatchedSourcesStore
        let repository: InMemoryWatchedSourcesRepository
        let monitor: ScriptedMonitor
        let logBox: LogBox
        let reportedErrors: ErrorLog
        let importedContexts: ContextLog
        let coordinator: SourceWatchCoordinator
        let sourceURL: URL
        let source: WatchedSource
        let workspaceCenter: NotificationCenter

        @MainActor final class ErrorLog {
            var messages: [String] = []
        }
        @MainActor final class ContextLog {
            var contexts: [WatchedImportContext] = []
            var invalidations = 0
        }

        init(
            testDirectory: URL,
            scanScript: ScanScript,
            registerSource: Bool = true,
            destinationPath: String = "",
            dedupeDestinationPath: String = "",
            logBox: LogBox = LogBox()
        ) {
            let appHarness = AppStateHarness()
            let store = WatchedSourcesStore()
            let repository = InMemoryWatchedSourcesRepository()
            let monitor = ScriptedMonitor(logBox: logBox)
            let errors = ErrorLog()
            let contexts = ContextLog()
            let workspaceCenter = NotificationCenter()

            let sourceURL = testDirectory.appendingPathComponent("watched-src", isDirectory: true)
            try? FileManager.default.createDirectory(at: sourceURL, withIntermediateDirectories: true)
            let source = WatchedSource(path: sourceURL.path, label: "watched-src")

            appHarness.setupStore.destinationPath = destinationPath
            appHarness.preferencesStore.lastDeduplicateDestinationPath = dedupeDestinationPath
            if registerSource {
                repository.sources = [source]
                repository.checkpoints[source.id] = [:]
                let key = SourceWatchCoordinator.bookmarkKey(for: source.id)
                appHarness.preferencesStore.storeBookmark(
                    FolderBookmark(key: key, path: sourceURL.path, data: Data(sourceURL.path.utf8))
                )
            }

            self.appHarness = appHarness
            self.store = store
            self.repository = repository
            self.logBox = logBox
            self.monitor = monitor
            self.reportedErrors = errors
            self.importedContexts = contexts
            self.workspaceCenter = workspaceCenter
            self.sourceURL = sourceURL
            self.source = source

            // Closures as separate locals: Swift 6.0.3 SILGen crashes on
            // one giant call expression with this many inline closures
            // (same workaround as AppState.makeSourceWatchCoordinator).
            let scheduler = WatchedScanScheduler(
                configuration: .init(maxConcurrent: 1, debounce: 0, backoffSteps: []),
                sleeper: { _ in }
            )
            let preferencesStore = appHarness.preferencesStore
            let makeMonitor: @MainActor (String) -> any FileSystemMonitoring = { _ in monitor }
            let runScan: @Sendable (URL, Date) throws -> WatchedScanResult = { url, now in
                try scanScript.run(url: url, now: now)
            }
            let deduplicateDestinationPath: @MainActor () -> String = {
                preferencesStore.lastDeduplicateDestinationPath
            }
            let activeDestinationBookmarkKeys: @MainActor () -> [String] = { ["manual.destination"] }
            let startImportPreview: @MainActor (WatchedImportContext) async -> Void = { context in
                contexts.contexts.append(context)
            }
            let invalidateImportContext: @MainActor () -> Void = {
                contexts.invalidations += 1
            }
            let reportTransientError: @MainActor (String) -> Void = { message in
                errors.messages.append(message)
            }

            self.coordinator = SourceWatchCoordinator(
                store: store,
                preferencesStore: appHarness.preferencesStore,
                setupStore: appHarness.setupStore,
                runSessionStore: appHarness.runSessionStore,
                folderAccessService: appHarness.folderAccessService,
                repository: repository,
                scheduler: scheduler,
                makeMonitor: makeMonitor,
                runScan: runScan,
                deduplicateDestinationPath: deduplicateDestinationPath,
                activeDestinationBookmarkKeys: activeDestinationBookmarkKeys,
                startImportPreview: startImportPreview,
                invalidateImportContext: invalidateImportContext,
                reportTransientError: reportTransientError,
                workspaceNotificationCenter: workspaceCenter
            )
        }
    }

    // MARK: - Activation and catch-up

    @MainActor
    func testStartActivatesSourceStartsMonitorBeforeCatchUpScan() async {
        let orderLog = LogBox()
        let script = ScanScript(results: [completeScan(["a.jpg": settledStamp()])], logBox: orderLog)
        let harness = Harness(testDirectory: temporaryDirectoryURL, scanScript: script, logBox: orderLog)

        await harness.coordinator.start()

        let counted = await waitForCondition { harness.store.state(for: harness.source.id)?.pendingEstimate == 1 }
        XCTAssertTrue(counted, "Catch-up scan must produce the arrived-while-closed estimate")
        XCTAssertEqual(harness.store.state(for: harness.source.id)?.availability, .available)

        // Ordering contract: the monitor was live before the scan ran.
        let log = harness.logBox.log
        XCTAssertEqual(log.first, "monitor-start")
        XCTAssertTrue(log.contains("scan"))
        XCTAssertLessThan(
            log.firstIndex(of: "monitor-start") ?? .max,
            log.firstIndex(of: "scan") ?? .min,
            "Monitor must start BEFORE the catch-up scan (SinceNow semantics)"
        )
        harness.coordinator.stop()
    }

    @MainActor
    func testStartWithoutBookmarkMarksAccessLost() async {
        let script = ScanScript(results: [completeScan([:])])
        let harness = Harness(testDirectory: temporaryDirectoryURL, scanScript: script)
        harness.appHarness.preferencesStore.removeBookmark(
            for: SourceWatchCoordinator.bookmarkKey(for: harness.source.id)
        )

        await harness.coordinator.start()

        XCTAssertEqual(harness.store.state(for: harness.source.id)?.availability, .accessLost)
        XCTAssertEqual(harness.monitor.startCount, 0)
        harness.coordinator.stop()
    }

    /// Bookmark resolution failure with the path absent is an ejected
    /// volume, not lost access — the registry entry is kept and the
    /// state is retryable.
    @MainActor
    func testUnresolvableBookmarkWithMissingPathIsUnavailableNotAccessLost() async {
        let script = ScanScript(results: [completeScan([:])])
        let harness = Harness(testDirectory: temporaryDirectoryURL, scanScript: script)
        let key = SourceWatchCoordinator.bookmarkKey(for: harness.source.id)
        harness.appHarness.folderAccessService.bookmarkResolutionFailures.insert(key)
        try? FileManager.default.removeItem(at: harness.sourceURL)

        await harness.coordinator.start()

        XCTAssertEqual(harness.store.state(for: harness.source.id)?.availability, .unavailable)
        XCTAssertEqual(harness.repository.sources.count, 1, "Registry entry must be kept — an absent SD card is normal")
        harness.coordinator.stop()
    }

    @MainActor
    func testUnresolvableBookmarkWithPresentPathIsAccessLost() async {
        let script = ScanScript(results: [completeScan([:])])
        let harness = Harness(testDirectory: temporaryDirectoryURL, scanScript: script)
        let key = SourceWatchCoordinator.bookmarkKey(for: harness.source.id)
        harness.appHarness.folderAccessService.bookmarkResolutionFailures.insert(key)

        await harness.coordinator.start()

        XCTAssertEqual(harness.store.state(for: harness.source.id)?.availability, .accessLost)
        harness.coordinator.stop()
    }

    @MainActor
    func testScopeStartFailureWithPresentPathIsAccessLost() async {
        let script = ScanScript(results: [completeScan([:])])
        let harness = Harness(testDirectory: temporaryDirectoryURL, scanScript: script)
        let key = SourceWatchCoordinator.bookmarkKey(for: harness.source.id)
        harness.appHarness.folderAccessService.scopeStartFailures.insert(key)

        await harness.coordinator.start()

        XCTAssertEqual(harness.store.state(for: harness.source.id)?.availability, .accessLost)
        harness.coordinator.stop()
    }

    @MainActor
    func testQuarantinedStoreSurfacesNotice() async {
        let script = ScanScript(results: [completeScan([:])])
        let harness = Harness(testDirectory: temporaryDirectoryURL, scanScript: script)
        harness.repository.didQuarantineCorruptStore = true

        await harness.coordinator.start()

        XCTAssertNotNil(harness.store.storeNotice)
        XCTAssertTrue(harness.store.storeNotice?.contains("No photos were touched") == true)
        harness.coordinator.stop()
    }

    /// The banner shows the notice as a plain `String`, so the coordinator looks it up, which
    /// only works while the sentence is a catalog key. An English test process cannot tell a
    /// looked-up sentence from the key itself, so this guards the key, not the lookup.
    @MainActor
    func testRebuiltRecordsNoticeIsACatalogKeyWithGerman() async throws {
        let key = SourceWatchCoordinator.rebuiltRecordsNotice
        let german = AppLocalization.string(key, bundle: try germanAppBundle())
        XCTAssertNotEqual(german, key)
        XCTAssertTrue(german.contains("Keine Fotos wurden angetastet"), german)

        let harness = Harness(testDirectory: temporaryDirectoryURL, scanScript: ScanScript(results: [completeScan([:])]))
        harness.repository.didQuarantineCorruptStore = true
        await harness.coordinator.start()
        XCTAssertEqual(harness.store.storeNotice, AppLocalization.string(key))
        harness.coordinator.stop()
    }

    @MainActor
    func testOrphanedWatchedBookmarksAreSweptAtStart() async {
        let script = ScanScript(results: [completeScan([:])])
        let harness = Harness(testDirectory: temporaryDirectoryURL, scanScript: script)
        let orphanID = UUID()
        let orphanKey = SourceWatchCoordinator.bookmarkKey(for: orphanID)
        harness.appHarness.preferencesStore.storeBookmark(
            FolderBookmark(key: orphanKey, path: "/gone", data: Data())
        )

        await harness.coordinator.start()

        XCTAssertNil(harness.appHarness.preferencesStore.bookmark(for: orphanKey),
                     "Bookmarks whose registry row is gone must be swept")
        XCTAssertNotNil(
            harness.appHarness.preferencesStore.bookmark(
                for: SourceWatchCoordinator.bookmarkKey(for: harness.source.id)
            ),
            "Live bookmarks stay"
        )
        harness.coordinator.stop()
    }

    // MARK: - Events

    @MainActor
    func testRootRemovalMarksUnavailableAndMountNotificationRecovers() async {
        let script = ScanScript(results: [completeScan([:])])
        let harness = Harness(testDirectory: temporaryDirectoryURL, scanScript: script)

        await harness.coordinator.start()
        _ = await waitForCondition { harness.store.state(for: harness.source.id)?.pendingEstimate != nil }

        harness.monitor.send(.events([
            FileSystemEvent(path: harness.sourceURL.path, isRemoved: true)
        ]))

        let offline = await waitForCondition {
            harness.store.state(for: harness.source.id)?.availability == .unavailable
        }
        XCTAssertTrue(offline)
        XCTAssertTrue(harness.monitor.stopped)

        harness.workspaceCenter.post(name: NSWorkspace.didMountNotification, object: nil)
        let recovered = await waitForCondition {
            harness.store.state(for: harness.source.id)?.availability == .available
        }
        XCTAssertTrue(recovered, "Mount notifications retry unavailable sources")
        harness.coordinator.stop()
    }

    @MainActor
    func testIncrementalFileEventUpdatesEstimateWithoutFullScan() async throws {
        let script = ScanScript(results: [completeScan([:])])
        let harness = Harness(testDirectory: temporaryDirectoryURL, scanScript: script)

        await harness.coordinator.start()
        _ = await waitForCondition { harness.store.state(for: harness.source.id)?.pendingEstimate == 0 }
        let scansAfterCatchUp = script.started

        // A real file so the incremental lstat path works; mtime pushed
        // outside the settling window.
        let fileURL = harness.sourceURL.appendingPathComponent("IMG_0001.jpg")
        try Data("jpg".utf8).write(to: fileURL)
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-60)],
            ofItemAtPath: fileURL.path
        )

        harness.monitor.send(.events([
            FileSystemEvent(path: fileURL.path, isFile: true, isCreated: true)
        ]))

        let counted = await waitForCondition {
            harness.store.state(for: harness.source.id)?.pendingEstimate == 1
        }
        XCTAssertTrue(counted)
        XCTAssertEqual(script.started, scansAfterCatchUp,
                       "A small file batch takes the incremental path — no tree walk")
        harness.coordinator.stop()
    }

    @MainActor
    func testIrrelevantEventsDoNotTriggerWork() async throws {
        let script = ScanScript(results: [completeScan([:])])
        let harness = Harness(testDirectory: temporaryDirectoryURL, scanScript: script)

        await harness.coordinator.start()
        _ = await waitForCondition { harness.store.state(for: harness.source.id)?.pendingEstimate == 0 }
        let scansAfterCatchUp = script.started
        let estimateBefore = harness.store.state(for: harness.source.id)?.pendingEstimate

        harness.monitor.send(.events([
            FileSystemEvent(path: harness.sourceURL.appendingPathComponent(".DS_Store").path, isFile: true, isModified: true),
            FileSystemEvent(path: harness.sourceURL.appendingPathComponent("notes.txt").path, isFile: true, isCreated: true),
            FileSystemEvent(path: harness.sourceURL.appendingPathComponent(".hidden/IMG.jpg").path, isFile: true, isCreated: true),
            FileSystemEvent(path: "/outside/IMG.jpg", isFile: true, isCreated: true)
        ]))

        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(script.started, scansAfterCatchUp)
        XCTAssertEqual(harness.store.state(for: harness.source.id)?.pendingEstimate, estimateBefore)
        harness.coordinator.stop()
    }

    @MainActor
    func testDirectoryEventTriggersFullScan() async {
        let script = ScanScript(results: [
            completeScan([:]),
            completeScan(["new-dir/IMG_0002.jpg": settledStamp(2)])
        ])
        let harness = Harness(testDirectory: temporaryDirectoryURL, scanScript: script)

        await harness.coordinator.start()
        _ = await waitForCondition { harness.store.state(for: harness.source.id)?.pendingEstimate == 0 }

        harness.monitor.send(.events([
            FileSystemEvent(path: harness.sourceURL.appendingPathComponent("new-dir").path, isFile: false, isCreated: true)
        ]))

        let counted = await waitForCondition {
            harness.store.state(for: harness.source.id)?.pendingEstimate == 1
        }
        XCTAssertTrue(counted, "Directory events reconcile with a full scan")
        harness.coordinator.stop()
    }

    @MainActor
    func testReconcileSignalForcesFullScan() async {
        let script = ScanScript(results: [
            completeScan([:]),
            completeScan(["dropped/IMG_0003.jpg": settledStamp(3)])
        ])
        let harness = Harness(testDirectory: temporaryDirectoryURL, scanScript: script)

        await harness.coordinator.start()
        _ = await waitForCondition { harness.store.state(for: harness.source.id)?.pendingEstimate == 0 }

        harness.monitor.send(.reconcileRequired(.droppedEvents))

        let counted = await waitForCondition {
            harness.store.state(for: harness.source.id)?.pendingEstimate == 1
        }
        XCTAssertTrue(counted, "Dropped-events signals must force reconciliation")
        harness.coordinator.stop()
    }

    /// Partial scans never update counts or checkpoints: the previous
    /// complete estimate stays, and the state is flagged.
    @MainActor
    func testPartialScanPreservesPreviousEstimate() async {
        let script = ScanScript(results: [
            completeScan(["a.jpg": settledStamp()]),
            partialScan([:])
        ])
        let harness = Harness(testDirectory: temporaryDirectoryURL, scanScript: script)

        await harness.coordinator.start()
        _ = await waitForCondition { harness.store.state(for: harness.source.id)?.pendingEstimate == 1 }

        harness.monitor.send(.reconcileRequired(.mustScanSubDirs))

        let flagged = await waitForCondition {
            harness.store.state(for: harness.source.id)?.lastScanWasPartial == true
        }
        XCTAssertTrue(flagged)
        XCTAssertEqual(harness.store.state(for: harness.source.id)?.pendingEstimate, 1,
                       "An unreadable scan must not pretend to be caught up")
        harness.coordinator.stop()
    }

    /// Generation guard: a scan whose tree changed while it ran is
    /// discarded — an older scan can never overwrite a newer result.
    @MainActor
    func testStaleScanResultIsDiscardedAndRescanWins() async {
        let script = ScanScript(results: [
            completeScan(["stale.jpg": settledStamp(1)]),
            completeScan(["fresh-dir/a.jpg": settledStamp(2), "fresh-dir/b.jpg": settledStamp(3)])
        ])
        let gate = DispatchSemaphore(value: 0)
        script.gate = gate
        let harness = Harness(testDirectory: temporaryDirectoryURL, scanScript: script)

        await harness.coordinator.start()
        let firstScanStarted = await waitForCondition { script.started == 1 }
        XCTAssertTrue(firstScanStarted)

        // The tree changes while the first scan is still walking.
        harness.monitor.send(.events([
            FileSystemEvent(path: harness.sourceURL.appendingPathComponent("fresh-dir").path, isFile: false, isCreated: true)
        ]))
        try? await Task.sleep(nanoseconds: 100_000_000)

        gate.signal()  // first (now stale) scan returns
        let secondScanStarted = await waitForCondition(timeoutNanoseconds: 3_000_000_000) { script.started == 2 }
        XCTAssertTrue(secondScanStarted, "The stale result must trigger a rescan")
        XCTAssertNotEqual(harness.store.state(for: harness.source.id)?.pendingEstimate, 1,
                          "The stale scan's count must never be shown")

        gate.signal()  // second scan returns
        let counted = await waitForCondition(timeoutNanoseconds: 3_000_000_000) {
            harness.store.state(for: harness.source.id)?.pendingEstimate == 2
        }
        XCTAssertTrue(counted)
        harness.coordinator.stop()
    }

    // MARK: - Checkpoint advancement

    @MainActor
    func testSuccessfulWatchedTransferAcknowledgesOnlyFrozenStampsSoMidRunArrivalsStayPending() async throws {
        // Second scripted result mirrors the live tree after the mid-run
        // arrival, so the post-merge reconciliation scan agrees with the
        // incremental overlay instead of overwriting it.
        let script = ScanScript(results: [
            completeScan(["a.jpg": settledStamp(1)]),
            completeScan(["a.jpg": settledStamp(1), "mid-run.jpg": settledStamp(2)])
        ])
        let harness = Harness(testDirectory: temporaryDirectoryURL, scanScript: script, destinationPath: "/tmp/library")

        await harness.coordinator.start()
        _ = await waitForCondition { harness.store.state(for: harness.source.id)?.pendingEstimate == 1 }

        // Engine canned preflight resolves to the watched source path.
        harness.appHarness.engine.preflightResult = .success(RunPreflight(
            configuration: RunConfiguration(mode: .transfer, sourcePath: harness.sourceURL.path, destinationPath: "/tmp/library"),
            resolvedSourcePath: harness.sourceURL.path,
            resolvedDestinationPath: "/tmp/library"
        ))
        harness.appHarness.engine.startMode = .events([
            .complete(RunSummary(
                status: .finished,
                title: "Transfer complete",
                metrics: RunMetrics(copiedCount: 1),
                artifacts: RunArtifactPaths(destinationRoot: "/tmp/library")
            ))
        ])

        // Request the transfer; the freeze happens at request time.
        await harness.appHarness.runSessionStore.requestRun(
            mode: .transfer,
            configuration: RunConfiguration(mode: .transfer, sourcePath: harness.sourceURL.path, destinationPath: "/tmp/library")
        )
        let promptShown = await waitForCondition { harness.appHarness.runSessionStore.prompt != nil }
        XCTAssertTrue(promptShown)

        // A file lands MID-RUN (after the freeze) — a real file so the
        // incremental path stamps it.
        let midRunFile = harness.sourceURL.appendingPathComponent("mid-run.jpg")
        try Data("late".utf8).write(to: midRunFile)
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-60)],
            ofItemAtPath: midRunFile.path
        )
        harness.monitor.send(.events([
            FileSystemEvent(path: midRunFile.path, isFile: true, isCreated: true)
        ]))
        _ = await waitForCondition { harness.store.state(for: harness.source.id)?.pendingEstimate == 2 }

        harness.appHarness.runSessionStore.confirmPrompt()
        let finished = await waitForCondition {
            harness.appHarness.runSessionStore.summary?.status == .finished
        }
        XCTAssertTrue(finished)

        let acknowledged = await waitForCondition {
            (try? harness.repository.checkpoint(for: harness.source.id))?.keys.contains("a.jpg") == true
        }
        XCTAssertTrue(acknowledged, "Frozen stamps merge on success")
        let stillPending = await waitForCondition {
            harness.store.state(for: harness.source.id)?.pendingEstimate == 1
        }
        XCTAssertTrue(stillPending, "The mid-run arrival was never reviewed — it must stay pending")
        XCTAssertNil(try harness.repository.checkpoint(for: harness.source.id)["mid-run.jpg"],
                     "Mid-run arrivals are never acknowledged")
        harness.coordinator.stop()
    }

    @MainActor
    func testFailedTransferAcknowledgesNothing() async {
        struct TestError: Error {}
        let script = ScanScript(results: [completeScan(["a.jpg": settledStamp(1)])])
        let harness = Harness(testDirectory: temporaryDirectoryURL, scanScript: script, destinationPath: "/tmp/library")

        await harness.coordinator.start()
        _ = await waitForCondition { harness.store.state(for: harness.source.id)?.pendingEstimate == 1 }

        harness.appHarness.engine.preflightResult = .success(RunPreflight(
            configuration: RunConfiguration(mode: .transfer, sourcePath: harness.sourceURL.path, destinationPath: "/tmp/library"),
            resolvedSourcePath: harness.sourceURL.path,
            resolvedDestinationPath: "/tmp/library"
        ))
        harness.appHarness.engine.startMode = .fails(TestError())

        await harness.appHarness.runSessionStore.requestRun(
            mode: .transfer,
            configuration: RunConfiguration(mode: .transfer, sourcePath: harness.sourceURL.path, destinationPath: "/tmp/library")
        )
        harness.appHarness.runSessionStore.confirmPrompt()
        let failed = await waitForCondition {
            harness.appHarness.runSessionStore.status == .failed
        }
        XCTAssertTrue(failed)

        try? await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(try? harness.repository.checkpoint(for: harness.source.id), [:],
                       "Failure acknowledges nothing — overcounting over hiding")
        XCTAssertEqual(harness.store.state(for: harness.source.id)?.pendingEstimate, 1)
        harness.coordinator.stop()
    }

    /// BASH-03: a free test batch copies only the confirmed files, so a
    /// successful batch may acknowledge only those. Before the fix every
    /// frozen stamp was acknowledged and the uncopied file left the estimate.
    @MainActor
    func testSuccessfulBatchAcknowledgesOnlyBatchFilesSoTheRestStayPending() async throws {
        let entries = ["a.jpg": settledStamp(1), "b.jpg": settledStamp(2)]
        let script = ScanScript(results: [completeScan(entries), completeScan(entries)])
        let harness = Harness(testDirectory: temporaryDirectoryURL, scanScript: script, destinationPath: "/tmp/library")

        await harness.coordinator.start()
        _ = await waitForCondition { harness.store.state(for: harness.source.id)?.pendingEstimate == 2 }

        let configuration = RunConfiguration(mode: .transfer, sourcePath: harness.sourceURL.path, destinationPath: "/tmp/library")
        harness.appHarness.engine.preflightResult = .success(RunPreflight(
            configuration: configuration,
            resolvedSourcePath: harness.sourceURL.path,
            resolvedDestinationPath: "/tmp/library"
        ))
        let confirmedAPath = harness.sourceURL.appendingPathComponent("a.jpg").path
        harness.appHarness.engine.startMode = .events([
            .complete(RunSummary(
                status: .finished,
                title: "Done",
                metrics: RunMetrics(copiedCount: 1),
                artifacts: RunArtifactPaths(destinationRoot: "/tmp/library"),
                copiedBatchSourcePaths: [confirmedAPath]
            ))
        ])
        let batch = FreeTestBatchSelection(confirmedIdentities: [
            confirmedAPath: FileIdentity(size: 1, digest: "a")
        ])

        await harness.appHarness.runSessionStore.requestRun(mode: .transfer, configuration: configuration, batch: batch)
        let finished = await waitForCondition {
            harness.appHarness.runSessionStore.summary?.status == .finished
        }
        XCTAssertTrue(finished)

        let acknowledged = await waitForCondition {
            (try? harness.repository.checkpoint(for: harness.source.id))?.keys.contains("a.jpg") == true
        }
        XCTAssertTrue(acknowledged, "The copied batch file is acknowledged")
        XCTAssertNil(try harness.repository.checkpoint(for: harness.source.id)["b.jpg"],
                     "A file outside the batch was never copied — it must not be acknowledged")
        let stillPending = await waitForCondition {
            harness.store.state(for: harness.source.id)?.pendingEstimate == 1
        }
        XCTAssertTrue(stillPending, "The uncopied file stays in the estimate")
        harness.coordinator.stop()
    }

    /// BASH-03 follow-up: a confirmed batch file whose identity changed
    /// between confirmation and the execution re-plan drops out of
    /// `FreeTestBatchSelection.apply` and is never copied, even though it was
    /// confirmed. The coordinator must key acknowledgment off what the run
    /// reports it actually retained (`RunSummary.copiedBatchSourcePaths`),
    /// not the originally confirmed selection, or the changed file's stamp
    /// would be checkpointed for a copy that never happened.
    @MainActor
    func testBatchAcknowledgesOnlyWhatTheReplanRetainedNotEveryConfirmedFile() async throws {
        let entries = ["a.jpg": settledStamp(1), "b.jpg": settledStamp(2)]
        let script = ScanScript(results: [completeScan(entries), completeScan(entries)])
        let harness = Harness(testDirectory: temporaryDirectoryURL, scanScript: script, destinationPath: "/tmp/library")

        await harness.coordinator.start()
        _ = await waitForCondition { harness.store.state(for: harness.source.id)?.pendingEstimate == 2 }

        let configuration = RunConfiguration(mode: .transfer, sourcePath: harness.sourceURL.path, destinationPath: "/tmp/library")
        harness.appHarness.engine.preflightResult = .success(RunPreflight(
            configuration: configuration,
            resolvedSourcePath: harness.sourceURL.path,
            resolvedDestinationPath: "/tmp/library"
        ))
        let confirmedAPath = harness.sourceURL.appendingPathComponent("a.jpg").path
        let confirmedBPath = harness.sourceURL.appendingPathComponent("b.jpg").path
        // Both a.jpg and b.jpg were confirmed, but the engine reports it only
        // retained a.jpg — simulating b.jpg's content changing before the
        // transfer re-planned, so b.jpg was never actually copied.
        harness.appHarness.engine.startMode = .events([
            .complete(RunSummary(
                status: .finished,
                title: "Done",
                metrics: RunMetrics(copiedCount: 1),
                artifacts: RunArtifactPaths(destinationRoot: "/tmp/library"),
                copiedBatchSourcePaths: [confirmedAPath]
            ))
        ])
        let batch = FreeTestBatchSelection(confirmedIdentities: [
            confirmedAPath: FileIdentity(size: 1, digest: "a"),
            confirmedBPath: FileIdentity(size: 2, digest: "b")
        ])

        await harness.appHarness.runSessionStore.requestRun(mode: .transfer, configuration: configuration, batch: batch)
        let finished = await waitForCondition {
            harness.appHarness.runSessionStore.summary?.status == .finished
        }
        XCTAssertTrue(finished)

        let acknowledged = await waitForCondition {
            (try? harness.repository.checkpoint(for: harness.source.id))?.keys.contains("a.jpg") == true
        }
        XCTAssertTrue(acknowledged, "The file the re-plan actually retained is acknowledged")
        XCTAssertNil(try harness.repository.checkpoint(for: harness.source.id)["b.jpg"],
                     "b.jpg was confirmed but dropped by the re-plan — it was never copied, so it must stay pending")
        let stillPending = await waitForCondition {
            harness.store.state(for: harness.source.id)?.pendingEstimate == 1
        }
        XCTAssertTrue(stillPending, "The file dropped by the re-plan stays in the estimate")
        harness.coordinator.stop()
    }

    /// BASH-03: resuming an interrupted queue copies that queue only — no plan
    /// covers the watched files discovered now, and the queue may belong to a
    /// different source entirely — so a resumed run acknowledges nothing.
    @MainActor
    func testResumedPendingQueueAcknowledgesNothing() async throws {
        let entries = ["a.jpg": settledStamp(1), "b.jpg": settledStamp(2)]
        let script = ScanScript(results: [completeScan(entries), completeScan(entries)])
        let harness = Harness(testDirectory: temporaryDirectoryURL, scanScript: script, destinationPath: "/tmp/library")

        await harness.coordinator.start()
        _ = await waitForCondition { harness.store.state(for: harness.source.id)?.pendingEstimate == 2 }

        let configuration = RunConfiguration(mode: .transfer, sourcePath: harness.sourceURL.path, destinationPath: "/tmp/library")
        harness.appHarness.engine.preflightResult = .success(RunPreflight(
            configuration: configuration,
            resolvedSourcePath: harness.sourceURL.path,
            resolvedDestinationPath: "/tmp/library",
            pendingJobCount: 3
        ))
        harness.appHarness.engine.resumeMode = .events([
            .complete(RunSummary(
                status: .finished,
                title: "Done",
                metrics: RunMetrics(copiedCount: 3),
                artifacts: RunArtifactPaths(destinationRoot: "/tmp/library")
            ))
        ])

        await harness.appHarness.runSessionStore.requestRun(mode: .transfer, configuration: configuration)
        XCTAssertEqual(harness.appHarness.runSessionStore.prompt?.kind, .resumePendingJobs)
        harness.appHarness.runSessionStore.confirmPrompt()
        let finished = await waitForCondition {
            harness.appHarness.runSessionStore.summary?.status == .finished
        }
        XCTAssertTrue(finished)

        try? await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(try? harness.repository.checkpoint(for: harness.source.id), [:],
                       "A resumed queue proves nothing about the watched files discovered now")
        XCTAssertEqual(harness.store.state(for: harness.source.id)?.pendingEstimate, 2)
        harness.coordinator.stop()
    }

    // MARK: - Conflicts

    @MainActor
    func testDestinationChangeSuspendsConflictingSourceAndRestores() async {
        let script = ScanScript(results: [completeScan([:])])
        let harness = Harness(testDirectory: temporaryDirectoryURL, scanScript: script)

        await harness.coordinator.start()
        _ = await waitForCondition { harness.store.state(for: harness.source.id)?.availability == .available }

        // The destination moves INSIDE the watched folder.
        harness.appHarness.setupStore.destinationPath = harness.sourceURL.appendingPathComponent("organized").path
        let paused = await waitForCondition {
            harness.store.state(for: harness.source.id)?.availability == .pausedConflict
        }
        XCTAssertTrue(paused)
        XCTAssertTrue(harness.monitor.stopped)

        // Conflict clears.
        harness.appHarness.setupStore.destinationPath = temporaryDirectoryURL.appendingPathComponent("library").path
        let restored = await waitForCondition {
            harness.store.state(for: harness.source.id)?.availability == .available
        }
        XCTAssertTrue(restored)
        harness.coordinator.stop()
    }

    // MARK: - User actions

    @MainActor
    func testIgnoreCurrentItemsAcknowledgesLiveEntries() async {
        let script = ScanScript(results: [completeScan(["a.jpg": settledStamp(1), "b.jpg": settledStamp(2)])])
        let harness = Harness(testDirectory: temporaryDirectoryURL, scanScript: script)

        await harness.coordinator.start()
        _ = await waitForCondition { harness.store.state(for: harness.source.id)?.pendingEstimate == 2 }

        await harness.coordinator.ignoreCurrentItems(id: harness.source.id)

        XCTAssertEqual(harness.store.state(for: harness.source.id)?.pendingEstimate, 0)
        XCTAssertEqual((try? harness.repository.checkpoint(for: harness.source.id))?.count, 2)
        harness.coordinator.stop()
    }

    @MainActor
    func testReviewAndImportBuildsPinnedContext() async {
        let script = ScanScript(results: [completeScan(["a.jpg": settledStamp(1)])])
        let harness = Harness(
            testDirectory: temporaryDirectoryURL,
            scanScript: script,
            destinationPath: "/tmp/library"
        )

        await harness.coordinator.start()
        _ = await waitForCondition { harness.store.state(for: harness.source.id)?.pendingEstimate == 1 }

        await harness.coordinator.reviewAndImport(id: harness.source.id)

        XCTAssertEqual(harness.importedContexts.contexts.count, 1)
        let context = harness.importedContexts.contexts[0]
        XCTAssertEqual(context.sourceID, harness.source.id)
        XCTAssertEqual(context.sourceURL.path, harness.sourceURL.path)
        XCTAssertEqual(context.destinationPath, "/tmp/library")
        XCTAssertEqual(context.destinationBookmarkKeys, ["manual.destination"])
        XCTAssertEqual(context.sourceBookmark.key, SourceWatchCoordinator.bookmarkKey(for: harness.source.id))
        XCTAssertEqual(context.capturedStamps.keys.sorted(), ["a.jpg"])
        harness.coordinator.stop()
    }

    @MainActor
    func testReviewAndImportRequiresDestinationAndAvailability() async {
        let script = ScanScript(results: [completeScan([:])])
        let harness = Harness(testDirectory: temporaryDirectoryURL, scanScript: script, destinationPath: "")

        await harness.coordinator.start()
        _ = await waitForCondition { harness.store.state(for: harness.source.id)?.availability == .available }

        await harness.coordinator.reviewAndImport(id: harness.source.id)
        XCTAssertTrue(harness.importedContexts.contexts.isEmpty)
        XCTAssertEqual(harness.reportedErrors.messages.count, 1)
        XCTAssertTrue(harness.reportedErrors.messages[0].contains("destination"))

        harness.store.setAvailability(id: harness.source.id, .unavailable)
        await harness.coordinator.reviewAndImport(id: harness.source.id)
        XCTAssertTrue(harness.importedContexts.contexts.isEmpty)
        XCTAssertEqual(harness.reportedErrors.messages.count, 2)
        harness.coordinator.stop()
    }

    @MainActor
    func testAddSourceRejectsOverlapAndRollsBackBookmarkOnRepositoryFailure() async {
        let script = ScanScript(results: [completeScan([:])])
        let harness = Harness(
            testDirectory: temporaryDirectoryURL,
            scanScript: script,
            registerSource: false,
            destinationPath: temporaryDirectoryURL.appendingPathComponent("library").path
        )

        // Overlap: candidate inside the destination.
        let insideDestination = temporaryDirectoryURL.appendingPathComponent("library/incoming", isDirectory: true)
        try? FileManager.default.createDirectory(at: insideDestination, withIntermediateDirectories: true)
        await harness.coordinator.addSource(url: insideDestination)
        XCTAssertTrue(harness.repository.sources.isEmpty)
        XCTAssertEqual(harness.reportedErrors.messages.count, 1)

        // Repository failure: the just-stored bookmark rolls back.
        struct DBError: Error {}
        harness.repository.addFailure = DBError()
        let goodFolder = temporaryDirectoryURL.appendingPathComponent("inbox", isDirectory: true)
        try? FileManager.default.createDirectory(at: goodFolder, withIntermediateDirectories: true)
        await harness.coordinator.addSource(url: goodFolder)

        XCTAssertTrue(harness.repository.sources.isEmpty)
        XCTAssertEqual(harness.appHarness.preferencesStore.bookmarkKeys(withPrefix: "watched."), [],
                       "A failed registry write must roll the bookmark back")
        harness.coordinator.stop()
    }

    /// Re-alert semantics: a pending set that regains an entry after
    /// being acknowledged bumps the persisted generation, so the sidebar
    /// token differs even though the count (1) repeats.
    @MainActor
    func testRegainedPendingItemBumpsGenerationForNewAttention() async {
        let script = ScanScript(results: [
            completeScan(["first.jpg": settledStamp(1)]),
            completeScan(["first.jpg": settledStamp(1), "second.jpg": settledStamp(2)])
        ])
        let harness = Harness(testDirectory: temporaryDirectoryURL, scanScript: script)

        await harness.coordinator.start()
        _ = await waitForCondition { harness.store.state(for: harness.source.id)?.pendingEstimate == 1 }
        let firstToken = harness.store.attentionToken
        XCTAssertFalse(firstToken.isEmpty)

        await harness.coordinator.ignoreCurrentItems(id: harness.source.id)
        XCTAssertEqual(harness.store.state(for: harness.source.id)?.pendingEstimate, 0)
        XCTAssertTrue(harness.store.attentionToken.isEmpty)

        harness.monitor.send(.reconcileRequired(.mustScanSubDirs))
        let regained = await waitForCondition {
            harness.store.state(for: harness.source.id)?.pendingEstimate == 1
        }
        XCTAssertTrue(regained)
        XCTAssertNotEqual(harness.store.attentionToken, firstToken,
                          "1 → 0 → 1 must produce NEW attention")
        harness.coordinator.stop()
    }

    /// A quarantined (corrupt) store must not lose the user's watched
    /// folders: registry rows are rebuilt from the surviving bookmarks,
    /// and the orphan sweep must not delete them.
    @MainActor
    func testQuarantineRebuildsRegistryFromBookmarksInsteadOfSweepingThem() async {
        let script = ScanScript(results: [completeScan([:])])
        let harness = Harness(testDirectory: temporaryDirectoryURL, scanScript: script)
        // Simulate the post-quarantine state: bookmarks survive, the
        // replacement database is empty.
        harness.repository.didQuarantineCorruptStore = true
        harness.repository.sources = []
        harness.repository.checkpoints = [:]

        await harness.coordinator.start()

        let key = SourceWatchCoordinator.bookmarkKey(for: harness.source.id)
        XCTAssertNotNil(harness.appHarness.preferencesStore.bookmark(for: key),
                        "The surviving bookmark must not be swept as an orphan")
        XCTAssertEqual(harness.repository.sources.map(\.id), [harness.source.id],
                       "The registry row is rebuilt from the bookmark")
        XCTAssertEqual(harness.store.states.map(\.id), [harness.source.id])
        let watching = await waitForCondition {
            harness.store.state(for: harness.source.id)?.availability == .available
        }
        XCTAssertTrue(watching, "The rebuilt source resumes watching")
        harness.coordinator.stop()
    }

    /// A WatchRoot root-change whose path no longer exists is an eject
    /// or delete — the source must go .unavailable (retryable), not stay
    /// .available behind a "couldn't fully check" flag.
    @MainActor
    func testRootChangedWithMissingPathMarksUnavailable() async {
        let script = ScanScript(results: [completeScan([:])])
        let harness = Harness(testDirectory: temporaryDirectoryURL, scanScript: script)

        await harness.coordinator.start()
        _ = await waitForCondition { harness.store.state(for: harness.source.id)?.pendingEstimate == 0 }

        try? FileManager.default.removeItem(at: harness.sourceURL)
        harness.monitor.send(.reconcileRequired(.rootChanged))

        let offline = await waitForCondition {
            harness.store.state(for: harness.source.id)?.availability == .unavailable
        }
        XCTAssertTrue(offline)
        XCTAssertTrue(harness.monitor.stopped)
        harness.coordinator.stop()
    }

    /// If the registry update fails during re-pick, the just-stored
    /// bookmark must roll back so bookmark and registry never diverge.
    @MainActor
    func testRepickRollsBackBookmarkWhenRegistryUpdateFails() async {
        struct DBError: Error {}
        let script = ScanScript(results: [completeScan([:])])
        let harness = Harness(testDirectory: temporaryDirectoryURL, scanScript: script)

        await harness.coordinator.start()
        _ = await waitForCondition { harness.store.state(for: harness.source.id)?.availability == .available }

        let newFolder = temporaryDirectoryURL.appendingPathComponent("repicked", isDirectory: true)
        try? FileManager.default.createDirectory(at: newFolder, withIntermediateDirectories: true)
        harness.appHarness.folderAccessService.nextChosenFolder = newFolder
        harness.repository.replacePathFailure = DBError()

        await harness.coordinator.repickSource(id: harness.source.id)

        let key = SourceWatchCoordinator.bookmarkKey(for: harness.source.id)
        XCTAssertEqual(
            harness.appHarness.preferencesStore.bookmark(for: key)?.path,
            harness.sourceURL.path,
            "The old bookmark must be restored when the registry write fails"
        )
        XCTAssertEqual(harness.repository.sources.first?.path, harness.sourceURL.path)
        XCTAssertEqual(harness.reportedErrors.messages.count, 1)
        harness.coordinator.stop()
    }

    /// Choosing a dedicated Deduplicate folder that overlaps a watched
    /// source must pause it, exactly like an Organize destination change.
    @MainActor
    func testDedupeDestinationChangeSuspendsConflictingSource() async {
        let script = ScanScript(results: [completeScan([:])])
        let harness = Harness(testDirectory: temporaryDirectoryURL, scanScript: script)

        await harness.coordinator.start()
        _ = await waitForCondition { harness.store.state(for: harness.source.id)?.availability == .available }

        harness.appHarness.preferencesStore.lastDeduplicateDestinationPath =
            harness.sourceURL.appendingPathComponent("dedupe-workspace").path

        let paused = await waitForCondition {
            harness.store.state(for: harness.source.id)?.availability == .pausedConflict
        }
        XCTAssertTrue(paused)

        harness.appHarness.preferencesStore.lastDeduplicateDestinationPath = ""
        let restored = await waitForCondition {
            harness.store.state(for: harness.source.id)?.availability == .available
        }
        XCTAssertTrue(restored)
        harness.coordinator.stop()
    }

    /// Locked behavior: the standing watch/catch-up cycle must never
    /// touch the destination — no cache database, no logs directory, no
    /// lock file, byte-identical listing.
    @MainActor
    func testWatchCycleNeverTouchesDestination() async throws {
        let destination = temporaryDirectoryURL.appendingPathComponent("library", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        try Data("existing".utf8).write(to: destination.appendingPathComponent("existing.jpg"))

        // Real scans (default pipeline) against a real source tree.
        let script = ScanScript(results: [completeScan(["real.jpg": settledStamp(1)])])
        let harness = Harness(
            testDirectory: temporaryDirectoryURL,
            scanScript: script,
            destinationPath: destination.path
        )
        try Data("real".utf8).write(to: harness.sourceURL.appendingPathComponent("real.jpg"))

        let listingBefore = try FileManager.default
            .contentsOfDirectory(atPath: destination.path).sorted()

        await harness.coordinator.start()
        _ = await waitForCondition { harness.store.state(for: harness.source.id)?.pendingEstimate != nil }
        harness.monitor.send(.reconcileRequired(.droppedEvents))
        _ = await waitForCondition { script.started >= 2 }
        await harness.coordinator.ignoreCurrentItems(id: harness.source.id)

        let listingAfter = try FileManager.default
            .contentsOfDirectory(atPath: destination.path).sorted()
        XCTAssertEqual(listingAfter, listingBefore, "The standing path must never write to the destination")
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: destination.appendingPathComponent(".organize_cache.db").path
        ))
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: destination.appendingPathComponent(".organize_logs").path
        ), "No lock or logs directory may appear — the watch path never takes the destination lock")
        harness.coordinator.stop()
    }

    // CF-32: A newly arrived file held out by the 5s settling window must become
    // visible in pendingEstimate once the settling window elapses, without needing
    // another FSEvents trigger or manual refresh.
    @MainActor
    func testUnsettledArrivalBecomesPendingOnceSettlingWindowElapses() async throws {
        let script = ScanScript(results: [completeScan([:])])
        let harness = Harness(testDirectory: temporaryDirectoryURL, scanScript: script)

        await harness.coordinator.start()
        let initialReady = await waitForCondition {
            harness.store.state(for: harness.source.id)?.pendingEstimate == 0
        }
        XCTAssertTrue(initialReady)

        // Create a file whose mtime is 4.7s ago — still inside the 5.0s settling window,
        // so the immediate incremental check holds it back, and it settles ~0.3s later.
        let fileURL = harness.sourceURL.appendingPathComponent("fresh.jpg")
        try Data("fresh-photo".utf8).write(to: fileURL)
        let recentDate = Date().addingTimeInterval(-4.7)
        try FileManager.default.setAttributes([.modificationDate: recentDate], ofItemAtPath: fileURL.path)

        harness.monitor.send(.events([
            FileSystemEvent(path: fileURL.path, isFile: true, isCreated: true)
        ]))

        // Give the incremental check a moment to run while still unsettled.
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(
            harness.store.state(for: harness.source.id)?.pendingEstimate,
            0,
            "File inside the 5s settling window should be held back initially"
        )

        // Without any further FS events, the follow-up settling timer must reveal it.
        let settled = await waitForCondition(timeoutNanoseconds: 2_000_000_000) {
            harness.store.state(for: harness.source.id)?.pendingEstimate == 1
        }
        XCTAssertTrue(settled, "Unsettled file must appear in pendingEstimate once settlingWindow elapses")
        harness.coordinator.stop()
    }

    // CF-32 / PR #339 review: a settling follow-up that fires after a later scan
    // came back partial may refresh the count, but it is not a complete check.
    // "Couldn't fully check this folder" must stay until a complete scan succeeds.
    @MainActor
    func testSettlingFollowUpAfterPartialScanKeepsPartialWarning() async throws {
        // Inside the 5s settling window now, settled ~0.6s later.
        let unsettledNs = Int64((Date().timeIntervalSince1970 - 4.4) * 1_000_000_000)
        let fresh = WatchedFileStamp(sizeBytes: 7, mtimeNanoseconds: unsettledNs, ctimeNanoseconds: unsettledNs)
        let script = ScanScript(results: [
            completeScan(["fresh.jpg": fresh]),
            partialScan([:])
        ])
        let harness = Harness(testDirectory: temporaryDirectoryURL, scanScript: script)

        await harness.coordinator.start()
        let initial = await waitForCondition {
            harness.store.state(for: harness.source.id)?.lastCompleteScanAt != nil
        }
        XCTAssertTrue(initial)
        XCTAssertEqual(harness.store.state(for: harness.source.id)?.pendingEstimate, 0,
                       "The unsettled file is held back by the first complete scan")

        harness.monitor.send(.reconcileRequired(.mustScanSubDirs))
        let flagged = await waitForCondition {
            harness.store.state(for: harness.source.id)?.lastScanWasPartial == true
        }
        XCTAssertTrue(flagged)

        // The settling follow-up fires and recounts from the last complete scan.
        let recounted = await waitForCondition(timeoutNanoseconds: 3_000_000_000) {
            harness.store.state(for: harness.source.id)?.pendingEstimate == 1
        }
        XCTAssertTrue(recounted, "The settled arrival still surfaces")
        XCTAssertEqual(
            harness.store.state(for: harness.source.id)?.lastScanWasPartial,
            true,
            "An incremental recount must not clear the partial-check warning"
        )
        harness.coordinator.stop()
    }

    // CF-34: When a watched folder is moved/renamed in Finder and its bookmark
    // resolves to the new path, activate() must persist and use the resolved path
    // instead of scanning the old missing path and getting stuck .unavailable.
    @MainActor
    func testMovedWatchedFolderUpdatesStoredPathAndStaysAvailable() async throws {
        let oldURL = temporaryDirectoryURL.appendingPathComponent("old-watched-folder", isDirectory: true)
        let movedURL = temporaryDirectoryURL.appendingPathComponent("renamed-watched-folder", isDirectory: true)
        try FileManager.default.createDirectory(at: movedURL, withIntermediateDirectories: true)
        let photoURL = movedURL.appendingPathComponent("moved.jpg")
        try Data("photo".utf8).write(to: photoURL)
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-60)],
            ofItemAtPath: photoURL.path
        )

        let appHarness = AppStateHarness()
        let store = WatchedSourcesStore()
        let repository = InMemoryWatchedSourcesRepository()
        let source = WatchedSource(path: oldURL.path, label: "old-watched-folder")
        repository.sources = [source]
        repository.checkpoints[source.id] = [:]
        let key = SourceWatchCoordinator.bookmarkKey(for: source.id)
        appHarness.preferencesStore.storeBookmark(
            FolderBookmark(key: key, path: oldURL.path, data: Data(oldURL.path.utf8))
        )
        appHarness.folderAccessService.resolvedBookmarks[key] = ResolvedFolderBookmark(
            url: movedURL,
            refreshedBookmark: FolderBookmark(key: key, path: movedURL.path, data: Data(movedURL.path.utf8))
        )

        let scheduler = WatchedScanScheduler(
            configuration: .init(maxConcurrent: 1, debounce: 0, backoffSteps: []),
            sleeper: { _ in }
        )
        let monitor = ScriptedMonitor(logBox: LogBox())
        let coordinator = SourceWatchCoordinator(
            store: store,
            preferencesStore: appHarness.preferencesStore,
            setupStore: appHarness.setupStore,
            runSessionStore: appHarness.runSessionStore,
            folderAccessService: appHarness.folderAccessService,
            repository: repository,
            scheduler: scheduler,
            makeMonitor: { _ in monitor }
        )

        await coordinator.start()

        let scanned = await waitForCondition(timeoutNanoseconds: 2_000_000_000) {
            store.state(for: source.id)?.pendingEstimate == 1
        }
        XCTAssertTrue(scanned, "Moved watched folder should scan at its resolved bookmark path")
        XCTAssertEqual(store.state(for: source.id)?.availability, .available)
        XCTAssertEqual(store.state(for: source.id)?.source.path, movedURL.path)
        XCTAssertEqual(repository.sources.first?.path, movedURL.path)
        coordinator.stop()
    }

    // CF-34 positive + negative: moving a watched folder preserves its acknowledged
    // checkpoint (already-imported files stay acknowledged), while moving it onto the
    // Organize destination pauses it with `.pausedConflict` without overwriting path.
    @MainActor
    func testMovedWatchedFolderPreservesCheckpointAndPausesOnDestinationConflict() async throws {
        let oldURL = temporaryDirectoryURL.appendingPathComponent("old-ckpt", isDirectory: true)
        let movedURL = temporaryDirectoryURL.appendingPathComponent("moved-ckpt", isDirectory: true)
        try FileManager.default.createDirectory(at: movedURL, withIntermediateDirectories: true)
        let knownPhoto = movedURL.appendingPathComponent("already_imported.jpg")
        try Data("known".utf8).write(to: knownPhoto)
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-60)],
            ofItemAtPath: knownPhoto.path
        )
        let knownStamp = try XCTUnwrap(WatchedSourceFreshness.stamp(forPath: knownPhoto.path))

        let appHarness = AppStateHarness()
        let store = WatchedSourcesStore()
        let repository = InMemoryWatchedSourcesRepository()
        let source = WatchedSource(path: oldURL.path, label: "old-ckpt")
        repository.sources = [source]
        repository.checkpoints[source.id] = ["already_imported.jpg": knownStamp]
        let key = SourceWatchCoordinator.bookmarkKey(for: source.id)
        appHarness.preferencesStore.storeBookmark(
            FolderBookmark(key: key, path: oldURL.path, data: Data(oldURL.path.utf8))
        )
        appHarness.folderAccessService.resolvedBookmarks[key] = ResolvedFolderBookmark(url: movedURL)

        let scheduler = WatchedScanScheduler(
            configuration: .init(maxConcurrent: 1, debounce: 0, backoffSteps: []),
            sleeper: { _ in }
        )
        let coordinator = SourceWatchCoordinator(
            store: store,
            preferencesStore: appHarness.preferencesStore,
            setupStore: appHarness.setupStore,
            runSessionStore: appHarness.runSessionStore,
            folderAccessService: appHarness.folderAccessService,
            repository: repository,
            scheduler: scheduler,
            makeMonitor: { _ in ScriptedMonitor(logBox: LogBox()) }
        )

        await coordinator.start()
        let checked = await waitForCondition(timeoutNanoseconds: 2_000_000_000) {
            store.state(for: source.id)?.lastCompleteScanAt != nil
        }
        XCTAssertTrue(checked)
        XCTAssertEqual(store.state(for: source.id)?.pendingEstimate, 0, "Checkpoint must survive folder move")
        XCTAssertEqual(store.state(for: source.id)?.source.path, movedURL.path)
        coordinator.stop()

        // Negative: if the resolved moved path overlaps the Organize destination,
        // activate() pauses with `.pausedConflict` and does not overwrite stored path.
        let conflictDest = temporaryDirectoryURL.appendingPathComponent("conflict-dest", isDirectory: true)
        try FileManager.default.createDirectory(at: conflictDest, withIntermediateDirectories: true)
        let appHarness2 = AppStateHarness()
        appHarness2.setupStore.destinationPath = conflictDest.path
        let store2 = WatchedSourcesStore()
        let repo2 = InMemoryWatchedSourcesRepository()
        let source2 = WatchedSource(path: oldURL.path, label: "old-conflict")
        repo2.sources = [source2]
        repo2.checkpoints[source2.id] = [:]
        let key2 = SourceWatchCoordinator.bookmarkKey(for: source2.id)
        appHarness2.preferencesStore.storeBookmark(
            FolderBookmark(key: key2, path: oldURL.path, data: Data(oldURL.path.utf8))
        )
        appHarness2.folderAccessService.resolvedBookmarks[key2] = ResolvedFolderBookmark(url: conflictDest)

        let coordinator2 = SourceWatchCoordinator(
            store: store2,
            preferencesStore: appHarness2.preferencesStore,
            setupStore: appHarness2.setupStore,
            runSessionStore: appHarness2.runSessionStore,
            folderAccessService: appHarness2.folderAccessService,
            repository: repo2,
            scheduler: WatchedScanScheduler(
                configuration: .init(maxConcurrent: 1, debounce: 0, backoffSteps: []),
                sleeper: { _ in }
            ),
            makeMonitor: { _ in ScriptedMonitor(logBox: LogBox()) }
        )
        await coordinator2.start()
        XCTAssertEqual(store2.state(for: source2.id)?.availability, .pausedConflict)
        XCTAssertEqual(repo2.sources.first?.path, oldURL.path)
        coordinator2.stop()
    }
}
