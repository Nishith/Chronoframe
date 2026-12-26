import Foundation
import XCTest
@testable import ChronoframeAppCore
@testable import ChronoframeCore

final class RunSessionReorganizeRevertTests: XCTestCase {
    @MainActor
    func testCancelStopsUndoBetweenMovesAndRetainsAccessUntilCompletion() async throws {
        let fixture = try makeFixture(fileCount: 3)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let gate = GatedReorganizeFileOperations()
        defer { gate.resume() }
        let tracker = SecurityScopeCloseTracker()
        let store = makeStore(root: fixture.root)
        store.reorganizeRevertExecutor = ReorganizeExecutor(fileOperations: gate)
        store.requestReorganizeRevert(
            receiptURL: fixture.receipt,
            destinationRoot: fixture.root.path,
            securityScope: tracker.makeScope()
        )
        let paused = await waitForCondition { gate.isPaused }
        XCTAssertTrue(paused)
        store.cancelCurrentRun()
        store.cancelCurrentRun()
        XCTAssertTrue(store.isRunning)
        XCTAssertTrue(store.isCancelling)
        XCTAssertEqual(store.currentTaskTitle, "Stopping…")
        XCTAssertNil(store.lastRunCompletion)
        XCTAssertEqual(tracker.closeCount, 0)
        XCTAssertThrowsError(try DestinationOperationLock.acquire(
            destinationRoot: fixture.root, surface: "test", operation: "during undo"
        ))
        let token = store.currentRunToken
        store.requestReorganizeRevert(receiptURL: fixture.receipt, destinationRoot: fixture.root.path)
        XCTAssertEqual(store.currentRunToken, token, "A stopping undo cannot be replaced")

        gate.resume()
        let finished = await waitForCondition { store.lastRunCompletion != nil }
        XCTAssertTrue(finished)
        XCTAssertEqual(store.status, .cancelled)
        XCTAssertEqual(store.summary?.title, "Cancelled")
        XCTAssertEqual(store.lastRunCompletion?.status, .cancelled)
        XCTAssertEqual(store.metrics.plannedCount, 3)
        XCTAssertEqual(store.metrics.movedCount, 1)
        XCTAssertEqual(store.summary?.metrics.movedCount, 1)
        XCTAssertEqual(store.summary?.artifacts.reportPath, fixture.receipt.path)
        XCTAssertFalse(store.isRunning)
        XCTAssertFalse(store.isCancelling)
        try assertFileLocations(fixture, restoredCount: 1)
        let lease = try DestinationOperationLock.acquire(
            destinationRoot: fixture.root, surface: "test", operation: "after undo"
        )
        lease.release()
        let closed = await waitForCondition { tracker.closeCount == 1 }
        XCTAssertTrue(closed)

        // A fresh token must let a subsequent undo finish the remaining moves.
        store.requestReorganizeRevert(receiptURL: fixture.receipt, destinationRoot: fixture.root.path)
        let retried = await waitForCondition { store.lastRunCompletion?.runToken != token }
        XCTAssertTrue(retried)
        XCTAssertEqual(store.status, .reorganized)
        XCTAssertEqual(store.metrics.movedCount, 2)
        XCTAssertEqual(store.metrics.skippedCount, 1)
        try assertFileLocations(fixture, restoredCount: 3)
    }

    @MainActor
    func testCancelDuringLastUndoMovePreservesCompletedOutcome() async throws {
        let fixture = try makeFixture(fileCount: 1)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let gate = GatedReorganizeFileOperations()
        defer { gate.resume() }
        let store = makeStore(root: fixture.root)
        store.reorganizeRevertExecutor = ReorganizeExecutor(fileOperations: gate)
        store.requestReorganizeRevert(receiptURL: fixture.receipt, destinationRoot: fixture.root.path)
        let paused = await waitForCondition { gate.isPaused }
        XCTAssertTrue(paused)
        store.cancelCurrentRun()
        gate.resume()
        let finished = await waitForCondition { store.lastRunCompletion != nil }
        XCTAssertTrue(finished)
        XCTAssertEqual(store.status, .reorganized)
        XCTAssertEqual(store.summary?.title, "Reorganize undone")
        XCTAssertEqual(store.metrics.movedCount, 1)
        try assertFileLocations(fixture, restoredCount: 1)
    }

    @MainActor
    func testCancelBeforeUndoStartsMovesNothingAndReleasesAccess() async throws {
        let fixture = try makeFixture(fileCount: 2)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let tracker = SecurityScopeCloseTracker()
        let store = makeStore(root: fixture.root)
        store.requestReorganizeRevert(
            receiptURL: fixture.receipt,
            destinationRoot: fixture.root.path,
            securityScope: tracker.makeScope()
        )
        store.cancelCurrentRun()
        XCTAssertTrue(store.isRunning)
        let finished = await waitForCondition { store.lastRunCompletion != nil }
        XCTAssertTrue(finished)
        XCTAssertEqual(store.status, .cancelled)
        XCTAssertEqual(store.metrics.movedCount, 0)
        try assertFileLocations(fixture, restoredCount: 0)
        let lease = try DestinationOperationLock.acquire(
            destinationRoot: fixture.root, surface: "test", operation: "after early cancel"
        )
        lease.release()
        let closed = await waitForCondition { tracker.closeCount == 1 }
        XCTAssertTrue(closed)
    }

    // AGENTS-INVARIANT: 8
    @MainActor
    func testRequestReorganizeRevertEnforcesLockedDestinationRootBoundaryAgainstTamperedReceipt() async throws {
        let libraryRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("ReorgStoreLib-\(UUID().uuidString)", isDirectory: true)
        let outsideRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("ReorgStoreOutside-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: libraryRoot.appendingPathComponent(".organize_logs", isDirectory: true), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outsideRoot, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: libraryRoot)
            try? FileManager.default.removeItem(at: outsideRoot)
        }

        let movedOutside = outsideRoot.appendingPathComponent("moved.jpg")
        let restoredOutside = outsideRoot.appendingPathComponent("restored.jpg")
        try Data("outside".utf8).write(to: movedOutside)
        let hash = try FileIdentityHasher().hashIdentity(at: movedOutside).rawValue

        // Tampered receipt placed inside outsideRoot/.organize_logs (or with tampered destinationRoot)
        // passed to requestReorganizeRevert for `libraryRoot`: `libraryRoot` must be enforced as boundary.
        let tamperedReceiptURL = outsideRoot.appendingPathComponent("tampered-reorg.json")
        let receipt = ReorganizeAuditReceipt(
            schemaVersion: 2,
            runID: UUID(),
            operation: "reorganize",
            status: "COMPLETED",
            startedAt: Date(),
            finishedAt: Date(),
            destinationRoot: outsideRoot.standardizedFileURL.path,
            items: [
                ReorganizeAuditReceipt.Item(
                    sourcePath: restoredOutside.path,
                    destinationPath: movedOutside.path,
                    hash: hash,
                    completed: true
                ),
            ],
            abortReason: nil
        )
        try JSONEncoder().encode(receipt).write(to: tamperedReceiptURL)

        let store = makeStore(root: libraryRoot)
        store.requestReorganizeRevert(receiptURL: tamperedReceiptURL, destinationRoot: libraryRoot.path)

        let finished = await waitForCondition { store.lastRunCompletion != nil }
        XCTAssertTrue(finished)
        XCTAssertEqual(store.metrics.movedCount, 0)
        XCTAssertEqual(store.metrics.skippedCount, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: movedOutside.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: restoredOutside.path))
    }

    // MARK: - Network destinations (INV-28)

    private static let remoteClassifier = NASVolumeClassifier { _ in
        NASStatfsSnapshot(
            fileSystemType: "smbfs",
            mountedOn: "/Volumes/Share",
            mountedFrom: "//user@nas.local/Share",
            flags: 0,
            fileSystemID: 1
        )
    }

    private func remoteQualifier(
        rename: @escaping @Sendable (String, String) -> Int32
    ) -> NASCopyDestinationQualifier {
        NASCopyDestinationQualifier(classifier: Self.remoteClassifier, exclusiveRename: rename)
    }

    private func assertLeaseReleased(_ root: URL, file: StaticString = #filePath, line: UInt = #line) {
        do {
            let lease = try DestinationOperationLock.acquire(destinationRoot: root, surface: "test", operation: "after refusal")
            lease.release()
        } catch {
            XCTFail("A refused run must release its lease, got \(error)", file: file, line: line)
        }
    }

    // AGENTS-INVARIANT: 28
    @MainActor
    func testReorganizeIntoNetworkFolderWithoutAtomicRenameIsRefusedBeforeAnyMove() async throws {
        let fixture = try makeFixture(fileCount: 2)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        // The fixture has already been reorganized once; a refusal must leave every file where it is.
        let (store, engine) = makeStoreAndEngine(root: fixture.root, qualifier: remoteQualifier { _, _ in ENOTSUP })

        store.requestReorganize(destinationRoot: fixture.root.path, targetStructure: .yyyyMMDD)

        XCTAssertEqual(store.status, .failed)
        XCTAssertTrue(engine.reorganizeRequests.isEmpty, "The engine must never be asked to move anything")
        XCTAssertEqual(
            store.lastErrorMessage,
            NASCopyDestinationRefusal.noAtomicNoReplace(path: fixture.root.path, errorCode: ENOTSUP).errorDescription
        )
        XCTAssertNil(store.summary?.stopReason, "The organize advice does not fit a reorganize")
        XCTAssertEqual(store.requestedConfiguration?.destinationPath, fixture.root.path)
        try assertFileLocations(fixture, restoredCount: 0)
        assertLeaseReleased(fixture.root)
    }

    // AGENTS-INVARIANT: 28
    @MainActor
    func testUndoReorganizeIntoNetworkFolderWithoutAtomicRenameIsRefusedBeforeAnyMove() async throws {
        let fixture = try makeFixture(fileCount: 2)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let (store, _) = makeStoreAndEngine(root: fixture.root, qualifier: remoteQualifier { _, _ in ENOTSUP })

        store.requestReorganizeRevert(receiptURL: fixture.receipt, destinationRoot: fixture.root.path)

        XCTAssertEqual(store.status, .failed)
        XCTAssertEqual(
            store.lastErrorMessage,
            NASCopyDestinationRefusal.noAtomicNoReplace(path: fixture.root.path, errorCode: ENOTSUP).errorDescription
        )
        XCTAssertNil(store.summary?.stopReason, "The organize advice does not fit a reorganize")
        XCTAssertEqual(store.requestedConfiguration?.destinationPath, fixture.root.path)
        try assertFileLocations(fixture, restoredCount: 0)
        assertLeaseReleased(fixture.root)
    }

    @MainActor
    func testReorganizeIntoQualifiedNetworkFolderStillRuns() async throws {
        let fixture = try makeFixture(fileCount: 1)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let (store, engine) = makeStoreAndEngine(root: fixture.root, qualifier: remoteQualifier { from, to in TransferExecutor.systemExclusiveRename(from: from, to: to) == 0 ? 0 : errno })
        engine.reorganizeMode = .pending

        store.requestReorganize(destinationRoot: fixture.root.path, targetStructure: .yyyyMMDD)
        let engineAsked = await waitForCondition { engine.reorganizeRequests.count == 1 }
        XCTAssertTrue(engineAsked)
        XCTAssertNotEqual(store.status, .failed)
    }

    @MainActor
    func testOrganizeRevertIsNotGatedBecauseItNeverRenamesIntoTheDestination() async throws {
        let fixture = try makeFixture(fileCount: 1)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let (store, engine) = makeStoreAndEngine(
            root: fixture.root,
            qualifier: remoteQualifier { _, _ in
                XCTFail("Organize revert only deletes hash-matched files; it must not probe for rename support")
                return ENOTSUP
            }
        )

        store.requestRevert(receiptURL: fixture.receipt, destinationRoot: fixture.root.path)
        let engineAsked = await waitForCondition { engine.revertRequests.count == 1 }
        XCTAssertTrue(engineAsked)
    }

    // CF-48: Late unstructured Task callbacks from requestReorganizeRevert's
    // observer must not overwrite finished title, progress, or errorCount once
    // completion has been consumed.
    @MainActor
    func testLateReorganizeRevertObserverCallbacksDoNotOverwriteCompletedState() async throws {
        let fixture = try makeFixture(fileCount: 2)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let tracker = SecurityScopeCloseTracker()
        let store = makeStore(root: fixture.root)

        store.requestReorganizeRevert(
            receiptURL: fixture.receipt,
            destinationRoot: fixture.root.path,
            securityScope: tracker.makeScope()
        )
        // Capture an observer tagged with the run's starting epoch while it is running.
        // Epoch starts at 1 after the first resetSessionState(mode: .revert).
        let staleObserver = store.makeReorganizeRevertObserver(epoch: 1)

        let finished = await waitForCondition { store.lastRunCompletion != nil }
        XCTAssertTrue(finished)
        XCTAssertEqual(store.status, .reorganized)
        XCTAssertEqual(store.currentTaskTitle, "Reorganize undone")
        XCTAssertEqual(store.metrics.errorCount, 0)
        let scopeClosed = await waitForCondition { tracker.closeCount == 1 }
        XCTAssertTrue(scopeClosed, "Security scope must still close after completion advances epoch")

        // Simulate late main-actor callbacks arriving after `.complete`.
        staleObserver.onTaskStart(2)
        staleObserver.onTaskProgress(1, 2)
        staleObserver.onIssue(RunIssue(severity: .error, message: "late error"))
        try await Task.sleep(nanoseconds: 50_000_000)

        XCTAssertEqual(store.status, .reorganized)
        XCTAssertEqual(store.currentTaskTitle, "Reorganize undone", "Late progress must not overwrite completed title")
        XCTAssertEqual(store.metrics.errorCount, 0, "Late issue must not increment errorCount after completion")
    }

    // CF-48 positive + failure negative: active-epoch callbacks update running
    // state normally, while late callbacks after a failed revert are ignored.
    @MainActor
    func testReorganizeRevertObserverUpdatesWhileRunningAndIgnoresLateCallbacksAfterFailure() async throws {
        let fixture = try makeFixture(fileCount: 2)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let gate = GatedReorganizeFileOperations()
        defer { gate.resume() }
        let store = makeStore(root: fixture.root)
        store.reorganizeRevertExecutor = ReorganizeExecutor(fileOperations: gate)

        store.requestReorganizeRevert(receiptURL: fixture.receipt, destinationRoot: fixture.root.path)
        let paused = await waitForCondition { gate.isPaused }
        XCTAssertTrue(paused)

        // Positive: active epoch + status == .running accepts observer progress & issues.
        let activeObserver = store.makeReorganizeRevertObserver(epoch: 1)
        activeObserver.onIssue(RunIssue(severity: .error, message: "in-flight issue"))
        let sawIssue = await waitForCondition { store.metrics.errorCount == 1 }
        XCTAssertTrue(sawIssue, "Observer callbacks during an active run must still update store state")

        gate.resume()
        let done = await waitForCondition { store.lastRunCompletion != nil }
        XCTAssertTrue(done)

        // Negative: late callbacks after a failed reorganize revert must not overwrite `.failed`.
        let missingReceipt = fixture.root.appendingPathComponent(".organize_logs/missing_reorg.json")
        store.requestReorganizeRevert(receiptURL: missingReceipt, destinationRoot: fixture.root.path)
        let failed = await waitForCondition { store.status == .failed }
        XCTAssertTrue(failed)
        let errorCountAtFailure = store.metrics.errorCount
        let titleAtFailure = store.currentTaskTitle

        // Fire observer tagged with the pre-failure epoch (and any older epoch).
        let postFailureObserver = store.makeReorganizeRevertObserver(epoch: 2)
        postFailureObserver.onTaskProgress(1, 5)
        postFailureObserver.onIssue(RunIssue(severity: .error, message: "late post-failure error"))
        try await Task.sleep(nanoseconds: 50_000_000)

        XCTAssertEqual(store.status, .failed)
        XCTAssertEqual(store.currentTaskTitle, titleAtFailure)
        XCTAssertEqual(store.metrics.errorCount, errorCountAtFailure)
    }

    @MainActor
    private func makeStoreAndEngine(
        root: URL,
        qualifier: NASCopyDestinationQualifier = .live
    ) -> (RunSessionStore, MockOrganizerEngine) {
        let configuration = RunConfiguration(mode: .preview, sourcePath: "", destinationPath: root.path)
        let engine = MockOrganizerEngine(preflightResult: .success(RunPreflight(
            configuration: configuration, resolvedSourcePath: "", resolvedDestinationPath: root.path
        )))
        engine.copyDestinationQualifier = qualifier
        return (RunSessionStore(engine: engine, logStore: RunLogStore(), historyStore: HistoryStore()), engine)
    }

    @MainActor
    private func makeStore(root: URL) -> RunSessionStore {
        makeStoreAndEngine(root: root).0
    }

    private struct Fixture {
        let root: URL
        let receipt: URL
        let plan: ReorganizePlan
    }

    private func makeFixture(fileCount: Int) throws -> Fixture {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("RunSessionReorganizeRevertTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for index in 1...fileCount {
            try Data("photo-\(index)".utf8).write(to: root.appendingPathComponent("2026-04-08_00\(index).jpg"))
        }
        let executor = ReorganizeExecutor()
        let plan = try executor.plan(destinationRoot: root, targetStructure: .yyyyMMDD)
        let result = try executor.execute(plan: plan)
        return Fixture(root: root, receipt: URL(fileURLWithPath: try XCTUnwrap(result.receiptPath)), plan: plan)
    }

    private func assertFileLocations(_ fixture: Fixture, restoredCount: Int) throws {
        // Undo visits the receipt in reverse order. Every photo stays at exactly
        // one of its two paths and keeps its original bytes.
        for (index, move) in fixture.plan.moves.reversed().enumerated() {
            let restored = index < restoredCount
            XCTAssertEqual(FileManager.default.fileExists(atPath: move.sourcePath), restored)
            XCTAssertEqual(FileManager.default.fileExists(atPath: move.destinationPath), !restored)
            let currentURL = URL(fileURLWithPath: restored ? move.sourcePath : move.destinationPath)
            let fileIndex = URL(fileURLWithPath: move.sourcePath).deletingPathExtension().lastPathComponent.suffix(1)
            XCTAssertEqual(try Data(contentsOf: currentURL), Data("photo-\(fileIndex)".utf8))
        }
    }
}

/// Performs real filesystem operations, pausing after the first undo move so
/// the main actor can request cancellation before the executor's next poll.
private final class GatedReorganizeFileOperations: ReorganizeFileOperations, @unchecked Sendable {
    private let lock = NSLock()
    private let gate = DispatchSemaphore(value: 0)
    private var paused = false
    var isPaused: Bool { lock.withLock { paused } }
    func resume() { gate.signal() }

    func fileExists(atPath path: String) -> Bool { FileManager.default.fileExists(atPath: path) }
    func fileExists(atPath path: String, isDirectory: UnsafeMutablePointer<ObjCBool>?) -> Bool {
        FileManager.default.fileExists(atPath: path, isDirectory: isDirectory)
    }
    func createDirectory(at url: URL, withIntermediateDirectories createIntermediates: Bool) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: createIntermediates)
    }
    func moveItem(at sourceURL: URL, to destinationURL: URL) throws {
        try FileManager.default.moveItem(at: sourceURL, to: destinationURL)
    }
    func exclusiveRename(from sourcePath: String, to destinationPath: String) -> Int32 {
        guard TransferExecutor.systemExclusiveRename(from: sourcePath, to: destinationPath) == 0 else { return errno }
        let shouldPause = lock.withLock {
            if paused { return false }
            paused = true
            return true
        }
        if shouldPause { _ = gate.wait(timeout: .now() + 10) }
        return 0
    }
    func contentsOfDirectory(atPath path: String) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: path)
    }
    func removeItem(at url: URL) throws { try FileManager.default.removeItem(at: url) }
    func enumerator(
        at url: URL,
        includingPropertiesForKeys keys: [URLResourceKey]?,
        options mask: FileManager.DirectoryEnumerationOptions
    ) -> FileManager.DirectoryEnumerator? {
        FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys, options: mask)
    }
}
