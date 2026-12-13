import Foundation
import XCTest
@testable import ChronoframeAppCore
@testable import ChronoframeCore

/// Covers the dedupe gate (free-trial step 4, T9).
///
/// The gate lives on `NativeDeduplicateEngine`, not `DeduplicateSessionStore`,
/// because the store is a UI path a caller can route around. These tests go
/// through the engine for the same reason.
final class DeduplicateEngineTrialGateTests: XCTestCase {
    private var temporaryDirectoryURL: URL!
    private let account = "app-txn-1"

    override func setUpWithError() throws {
        try super.setUpWithError()
        temporaryDirectoryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("DeduplicateEngineTrialGateTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporaryDirectoryURL, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let temporaryDirectoryURL {
            try? FileManager.default.removeItem(at: temporaryDirectoryURL)
        }
        temporaryDirectoryURL = nil
        try super.tearDownWithError()
    }

    // MARK: - Fixtures

    /// `count` real files in a fresh destination, and a plan that would trash
    /// every one of them.
    private func destinationWithPlan(fileCount: Int) throws -> (root: URL, plan: DeduplicationPlan, files: [URL]) {
        let root = temporaryDirectoryURL.appendingPathComponent("dest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        var files: [URL] = []
        var items: [DeduplicationPlan.Item] = []
        for index in 0..<fileCount {
            let fileURL = root.appendingPathComponent("duplicate-\(index).jpg")
            try Data(repeating: UInt8(0xA0 + index), count: 16 + index).write(to: fileURL)
            files.append(fileURL)
            items.append(
                DeduplicationPlan.Item(
                    path: fileURL.path,
                    sizeBytes: Int64(16 + index),
                    owningClusterID: UUID(),
                    owningClusterKind: .exactDuplicate,
                    pairOrigin: nil,
                    expectedIdentity: testFileIdentity(at: fileURL)
                )
            )
        }
        return (root, DeduplicationPlan(items: items), files)
    }

    /// A locked customer metered against a real ledger, using the production
    /// authorizer so the tests exercise the actual policy.
    @MainActor
    private func meteredEngine(
        ledger: any TrialLedger,
        evidence: any TrialReconciliationEvidence = FileSystemTrialReconciliationEvidence(),
        trashRoot: URL? = nil
    ) -> NativeDeduplicateEngine {
        NativeDeduplicateEngine(
            authorizer: EntitlementTrialAuthorizer(ledger: ledger) { [account] in
                TrialEntitlementSnapshot(state: .locked, accountKey: account)
            },
            executor: DeduplicateExecutor(
                fileOperations: StubTrashOperations(trashRoot: trashRoot ?? FileManager.default.temporaryDirectory
                    .appendingPathComponent("StubTrash-\(UUID().uuidString)", isDirectory: true))
            ),
            reconciliationEvidence: evidence
        )
    }

    private func logsContents(of root: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(
            at: root.appendingPathComponent(".organize_logs", isDirectory: true),
            includingPropertiesForKeys: nil
        )) ?? []
    }

    private static func drain(
        _ stream: AsyncThrowingStream<DeduplicateCommitEvent, Error>
    ) async throws -> [DeduplicateCommitEvent] {
        var events: [DeduplicateCommitEvent] = []
        for try await event in stream { events.append(event) }
        return events
    }

    // MARK: - Refusal

    /// The T9 acceptance criterion: a refused commit moves nothing to the Trash
    /// and writes no receipt or spool journal.
    ///
    /// The receipt matters as much as the Trash here. `DeduplicateExecutor.commit`
    /// starts a detached task the moment it is CALLED, so it writes the PENDING
    /// receipt and creates the spool whether or not anyone consumes its stream.
    /// A gate placed after that call would leave both artifacts behind for a run
    /// that never had permission to happen.
    @MainActor
    func testRefusedCommitTrashesNothingAndWritesNoReceiptOrSpool() async throws {
        let fixture = try destinationWithPlan(fileCount: 3)

        // Two of allowance against a three-file plan.
        let ledger = InMemoryTrialLedger(caps: TrialAllowanceCaps(organizeFiles: 10, dedupeFiles: 2))
        let engine = meteredEngine(ledger: ledger)

        let stream = try engine.commit(
            plan: fixture.plan,
            configuration: DeduplicateConfiguration(destinationPath: fixture.root.path)
        )

        do {
            _ = try await Self.drain(stream)
            XCTFail("A refused commit must not run")
        } catch let error as TrialAuthorizationError {
            guard case let .allowanceSpent(refusal) = error.refusal else {
                return XCTFail("A resolved locked customer is told the allowance is spent, got \(error.refusal)")
            }
            XCTAssertEqual(refusal.meter, .dedupe)
            XCTAssertEqual(refusal.requested, 3)
            XCTAssertEqual(refusal.remaining, 2)
        }

        for fileURL in fixture.files {
            XCTAssertTrue(
                FileManager.default.fileExists(atPath: fileURL.path),
                "A refused commit must move nothing to the Trash: \(fileURL.lastPathComponent) is gone"
            )
        }

        let logs = logsContents(of: fixture.root)
        XCTAssertTrue(
            logs.filter { $0.lastPathComponent.hasPrefix("dedupe_audit_receipt_") }.isEmpty,
            "A refused commit must write no receipt, got \(logs)"
        )
        XCTAssertTrue(
            logs.filter { $0.pathExtension == "spool" }.isEmpty,
            "A refused commit must write no spool journal, got \(logs)"
        )

        // A refusal writes nothing to the ledger, so the balance is unchanged.
        XCTAssertEqual(try ledger.balance(accountKey: account).usage.dedupeUsed, 0)
        XCTAssertTrue(try ledger.openReservations().isEmpty)
    }

    /// An unwritable destination fails at the destination lock, which `commit`
    /// takes before the gate — so no reservation is taken at all.
    ///
    /// This is why the gate needs no release branch for a pre-mutation failure:
    /// the lock and the receipt preflight both write `.organize_logs`, so the
    /// lock is the one that fails first, and it fails before anything is
    /// charged.
    @MainActor
    func testUnwritableDestinationFailsBeforeAnythingIsCharged() async throws {
        let fixture = try destinationWithPlan(fileCount: 2)
        // `.organize_logs` as a FILE, so neither the lock nor the receipt
        // directory can be created.
        try Data().write(to: fixture.root.appendingPathComponent(".organize_logs"))

        let ledger = InMemoryTrialLedger(caps: TrialAllowanceCaps(organizeFiles: 10, dedupeFiles: 10))
        let engine = meteredEngine(ledger: ledger)

        XCTAssertThrowsError(
            try engine.commit(
                plan: fixture.plan,
                configuration: DeduplicateConfiguration(destinationPath: fixture.root.path)
            ),
            "An unwritable destination must abort before the gate"
        )

        for fileURL in fixture.files {
            XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path), "Zero files touched")
        }
        XCTAssertEqual(try ledger.balance(accountKey: account).usage.dedupeUsed, 0)
        XCTAssertTrue(try ledger.openReservations().isEmpty)
    }

    // MARK: - Settling

    /// The reservation settles at what the evidence proves reached the Trash,
    /// not at the size of the plan that was authorized.
    @MainActor
    func testCommitSettlesAtTheCountTheEvidenceProves() async throws {
        let fixture = try destinationWithPlan(fileCount: 2)
        let ledger = InMemoryTrialLedger(caps: TrialAllowanceCaps(organizeFiles: 10, dedupeFiles: 10))
        let engine = meteredEngine(ledger: ledger, evidence: StubEvidence(result: .completed(count: 1)))

        let stream = try engine.commit(
            plan: fixture.plan,
            configuration: DeduplicateConfiguration(destinationPath: fixture.root.path)
        )
        _ = try await Self.drain(stream)

        XCTAssertEqual(
            try ledger.balance(accountKey: account).usage.dedupeUsed, 1,
            "One duplicate is proven trashed, so one is charged — not the two the plan reserved"
        )
        XCTAssertTrue(try ledger.openReservations().isEmpty)
    }

    /// Evidence that is not final settles nothing. A commit whose receipt is
    /// still `PENDING` can have more moves proven from its journal later, and
    /// `finalize` is one-way — so settling now would lock in a count that no
    /// later pass could correct.
    @MainActor
    func testCommitWithUnsettledEvidenceStaysFullyCharged() async throws {
        let fixture = try destinationWithPlan(fileCount: 2)
        let ledger = InMemoryTrialLedger(caps: TrialAllowanceCaps(organizeFiles: 10, dedupeFiles: 10))
        let engine = meteredEngine(ledger: ledger, evidence: StubEvidence(result: .unsettled))

        let stream = try engine.commit(
            plan: fixture.plan,
            configuration: DeduplicateConfiguration(destinationPath: fixture.root.path)
        )
        _ = try await Self.drain(stream)

        XCTAssertEqual(
            try ledger.balance(accountKey: account).usage.dedupeUsed, 2,
            "An open reservation stays charged in full until evidence settles it"
        )
        XCTAssertEqual(try ledger.openReservations().map(\.runID).count, 1)
    }

    /// End-to-end against the real filesystem evidence: a commit that trashes
    /// both planned files is charged for exactly those two.
    @MainActor
    func testCommitSettlesFromTheReceiptItActuallyWrote() async throws {
        let fixture = try destinationWithPlan(fileCount: 2)
        let ledger = InMemoryTrialLedger(caps: TrialAllowanceCaps(organizeFiles: 10, dedupeFiles: 10))

        // Bound to a local on purpose: the commit stream holds the engine
        // weakly, so a temporary engine is deallocated before the stream runs
        // and the commit finishes silently without doing anything.
        let engine = meteredEngine(ledger: ledger)
        let stream = try engine.commit(
            plan: fixture.plan,
            configuration: DeduplicateConfiguration(destinationPath: fixture.root.path)
        )
        let events = try await Self.drain(stream)

        let summary = events.compactMap { event -> DeduplicateCommitSummary? in
            if case let .complete(summary) = event { return summary }
            return nil
        }.last
        XCTAssertEqual(summary?.deletedCount, 2)

        XCTAssertEqual(try ledger.balance(accountKey: account).usage.dedupeUsed, 2)
        XCTAssertTrue(try ledger.openReservations().isEmpty)
    }

    // MARK: - The gate's suspension window

    /// A cancel plus a new operation on the SAME folder installs a different
    /// lease for the same path. The stale commit must not run under it.
    ///
    /// This is why the post-gate check compares lease IDENTITY rather than the
    /// destination path: a path check passes here, and the stale plan would
    /// mutate files while the revert that now holds the lock believes it has
    /// exclusive access.
    @MainActor
    func testCommitAbandonedWhenAnotherOperationTakesOverTheDestination() async throws {
        let fixture = try destinationWithPlan(fileCount: 2)
        let ledger = InMemoryTrialLedger(caps: TrialAllowanceCaps(organizeFiles: 10, dedupeFiles: 10))

        let hooked = HookedAuthorizer(
            wrapping: EntitlementTrialAuthorizer(ledger: ledger) { [account] in
                TrialEntitlementSnapshot(state: .locked, accountKey: account)
            }
        )
        let engine = NativeDeduplicateEngine(
            authorizer: hooked,
            executor: DeduplicateExecutor(
                fileOperations: StubTrashOperations(
                    trashRoot: temporaryDirectoryURL.appendingPathComponent("trash", isDirectory: true)
                )
            )
        )

        // Cancel, then install a DIFFERENT lease for the SAME folder — exactly
        // the state a cancel followed by a new scan or revert leaves behind.
        // Done directly rather than by driving a real second operation so the
        // swap is deterministic instead of racing the gate.
        let root = fixture.root
        hooked.whileAuthorizing = { [weak engine] in
            await MainActor.run {
                guard let engine else { return }
                engine.cancelCurrentScan()
                engine.activeLease = try? DestinationOperationLock.acquire(
                    destinationRoot: root,
                    surface: "test",
                    operation: "competing operation"
                )
                engine.activeLeaseDestination = root.standardizedFileURL.path
                XCTAssertNotNil(engine.activeLease, "The competing operation must actually hold the lock")
            }
        }

        let stream = try engine.commit(
            plan: fixture.plan,
            configuration: DeduplicateConfiguration(destinationPath: fixture.root.path)
        )
        let events = try await Self.drain(stream)

        XCTAssertTrue(events.isEmpty, "A commit that lost its lease must not run, got \(events)")
        for fileURL in fixture.files {
            XCTAssertTrue(
                FileManager.default.fileExists(atPath: fileURL.path),
                "A commit that lost its lease must trash nothing"
            )
        }
        XCTAssertEqual(
            try ledger.balance(accountKey: account).usage.dedupeUsed, 0,
            "Nothing was written, so the reservation goes back"
        )
        XCTAssertTrue(try ledger.openReservations().isEmpty)

        // The competing operation keeps its lock: the abandoned commit must not
        // release a lease it no longer owns.
        XCTAssertNotNil(
            engine.activeLease,
            "Cleaning up an abandoned commit must not strip the lock from the operation that took over"
        )
        engine.cancelCurrentScan()
    }

    /// A destination that becomes unwritable while the gate is suspended aborts
    /// with `ReceiptPreflightError` and zero files touched (invariant 13), so
    /// the reservation must be given back.
    ///
    /// It cannot be left open: no receipt is written, so reconciliation finds
    /// nothing to read, reports `unreachable`, and the charge would stand
    /// forever for a cleanup that never moved a file.
    @MainActor
    func testReceiptPreflightFailureGivesTheReservationBack() async throws {
        let fixture = try destinationWithPlan(fileCount: 2)
        let ledger = InMemoryTrialLedger(caps: TrialAllowanceCaps(organizeFiles: 10, dedupeFiles: 10))
        let logsDirectory = fixture.root.appendingPathComponent(".organize_logs", isDirectory: true)
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: NSNumber(value: 0o755)], ofItemAtPath: logsDirectory.path
            )
        }

        let hooked = HookedAuthorizer(
            wrapping: EntitlementTrialAuthorizer(ledger: ledger) { [account] in
                TrialEntitlementSnapshot(state: .locked, accountKey: account)
            }
        )
        let engine = NativeDeduplicateEngine(
            authorizer: hooked,
            executor: DeduplicateExecutor(
                fileOperations: StubTrashOperations(
                    trashRoot: temporaryDirectoryURL.appendingPathComponent("trash", isDirectory: true)
                )
            )
        )

        // The lock has already created `.organize_logs` by the time the gate
        // runs, so making it read-only here fails the receipt preflight without
        // having failed the lock — the window a scan-then-commit really opens.
        hooked.whileAuthorizing = {
            try? FileManager.default.setAttributes(
                [.posixPermissions: NSNumber(value: 0o500)], ofItemAtPath: logsDirectory.path
            )
        }

        let stream = try engine.commit(
            plan: fixture.plan,
            configuration: DeduplicateConfiguration(destinationPath: fixture.root.path)
        )

        do {
            _ = try await Self.drain(stream)
            XCTFail("An unwritable receipt directory must abort the commit")
        } catch is ReceiptPreflightError {
            // Expected.
        }

        for fileURL in fixture.files {
            XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path), "Zero files touched")
        }
        XCTAssertEqual(
            try ledger.balance(accountKey: account).usage.dedupeUsed, 0,
            "Nothing was trashed and no receipt exists for reconciliation to read, so the charge is returned"
        )
        XCTAssertTrue(try ledger.openReservations().isEmpty)
    }

    /// An unrestricted authorizer is the CLI and Developer ID channel, and must
    /// commit exactly as it did before the gate existed.
    @MainActor
    func testUnrestrictedAuthorizerCommitsWithoutMetering() async throws {
        let fixture = try destinationWithPlan(fileCount: 2)
        let engine = NativeDeduplicateEngine(
            authorizer: UnrestrictedTrialAuthorizer(),
            executor: DeduplicateExecutor(
                fileOperations: StubTrashOperations(
                    trashRoot: temporaryDirectoryURL.appendingPathComponent("trash", isDirectory: true)
                )
            )
        )

        let stream = try engine.commit(
            plan: fixture.plan,
            configuration: DeduplicateConfiguration(destinationPath: fixture.root.path)
        )
        let events = try await Self.drain(stream)

        let summary = events.compactMap { event -> DeduplicateCommitSummary? in
            if case let .complete(summary) = event { return summary }
            return nil
        }.last
        XCTAssertEqual(summary?.deletedCount, 2)
        for fileURL in fixture.files {
            XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))
        }
    }

    // AGENTS-INVARIANT: 19
    @MainActor
    func testCancelDuringActiveCommitHoldsDestinationLockUntilExecutorFinishes() async throws {
        let fixture = try destinationWithPlan(fileCount: 2)
        let enteredTrash = DispatchSemaphore(value: 0)
        let allowTrashToFinish = DispatchSemaphore(value: 0)
        let blockingOps = BlockingTrashOperations(
            trashRoot: temporaryDirectoryURL.appendingPathComponent("trash", isDirectory: true),
            onFirstTrashEnter: {
                enteredTrash.signal()
                allowTrashToFinish.wait()
            }
        )
        let engine = NativeDeduplicateEngine(
            authorizer: UnrestrictedTrialAuthorizer(),
            executor: DeduplicateExecutor(fileOperations: blockingOps)
        )

        let stream = try engine.commit(
            plan: fixture.plan,
            configuration: DeduplicateConfiguration(destinationPath: fixture.root.path)
        )
        let drainTask = Task { try await Self.drain(stream) }

        let entered: Bool = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: enteredTrash.wait(timeout: .now() + 5) == .success)
            }
        }
        XCTAssertTrue(entered, "Executor should have entered trashItem")

        // Cancel while Trash move is still in flight.
        engine.cancelCurrentScan()

        // INV-19: The destination lock MUST remain held while the executor is still
        // finishing its in-flight Trash move and finalizing its ABORTED receipt.
        XCTAssertThrowsError(
            try DestinationOperationLock.acquire(
                destinationRoot: fixture.root,
                surface: "test",
                operation: "competing operation"
            ),
            "Lock must remain held until the cancelled commit executor finishes"
        )

        allowTrashToFinish.signal()
        _ = try await drainTask.value

        // Once the commit stream finishes, the lock must be released cleanly.
        let leaseAfter = try DestinationOperationLock.acquire(
            destinationRoot: fixture.root,
            surface: "test",
            operation: "after commit"
        )
        leaseAfter.release()
    }

    // AGENTS-INVARIANT: 19
    @MainActor
    func testCancelDuringActiveRevertHoldsDestinationLockUntilExecutorFinishes() async throws {
        let fixture = try destinationWithPlan(fileCount: 1)
        let trashDir = temporaryDirectoryURL.appendingPathComponent("revert-trash", isDirectory: true)
        try FileManager.default.createDirectory(at: trashDir, withIntermediateDirectories: true)
        let file = try XCTUnwrap(fixture.files.first)
        let identity = try FileIdentityHasher().hashIdentity(at: file)
        let trashedFile = trashDir.appendingPathComponent(file.lastPathComponent)
        try FileManager.default.moveItem(at: file, to: trashedFile)

        let logsDir = fixture.root.appendingPathComponent(".organize_logs", isDirectory: true)
        try FileManager.default.createDirectory(at: logsDir, withIntermediateDirectories: true)
        let receiptURL = logsDir.appendingPathComponent("dedupe_audit_receipt_revert_cancel.json")
        let receipt = DeduplicateAuditReceipt(
            status: "COMPLETED",
            createdAt: Date(),
            finishedAt: Date(),
            destinationRoot: fixture.root.path,
            items: [
                DeduplicateAuditReceipt.Item(
                    originalPath: file.path,
                    sizeBytes: identity.size,
                    trashURL: trashedFile.absoluteString,
                    method: .trash,
                    clusterID: UUID(),
                    clusterKind: .exactDuplicate,
                    expectedIdentity: identity
                ),
            ],
            bytesReclaimed: identity.size
        )
        try ReceiptDurability.durablyWrite(data: try JSONEncoder.dedupe.encode(receipt), to: receiptURL)

        let enteredMove = DispatchSemaphore(value: 0)
        let allowMoveToFinish = DispatchSemaphore(value: 0)
        let blockingOps = BlockingMoveOperations(onFirstMoveEnter: {
            enteredMove.signal()
            allowMoveToFinish.wait()
        })
        let engine = NativeDeduplicateEngine(
            authorizer: UnrestrictedTrialAuthorizer(),
            executor: DeduplicateExecutor(fileOperations: blockingOps)
        )

        let stream = try engine.revert(receiptURL: receiptURL, destinationRoot: fixture.root.path)
        let drainTask = Task { try await Self.drain(stream) }

        let entered: Bool = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: enteredMove.wait(timeout: .now() + 5) == .success)
            }
        }
        XCTAssertTrue(entered, "Revert executor should have entered moveItem")

        engine.cancelCurrentScan()

        XCTAssertThrowsError(
            try DestinationOperationLock.acquire(
                destinationRoot: fixture.root,
                surface: "test",
                operation: "competing revert"
            ),
            "Lock must remain held until the cancelled revert executor finishes"
        )

        allowMoveToFinish.signal()
        _ = try await drainTask.value

        let leaseAfter = try DestinationOperationLock.acquire(
            destinationRoot: fixture.root,
            surface: "test",
            operation: "after revert"
        )
        leaseAfter.release()
    }
}

private final class BlockingMoveOperations: DeduplicateFileOperations, @unchecked Sendable {
    private let lock = NSLock()
    private var didEnter = false
    private let onFirstMoveEnter: @Sendable () -> Void

    init(onFirstMoveEnter: @escaping @Sendable () -> Void) {
        self.onFirstMoveEnter = onFirstMoveEnter
    }

    func removeItem(at url: URL) throws { try FileManager.default.removeItem(at: url) }
    func createDirectory(at url: URL, withIntermediateDirectories createIntermediates: Bool) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: createIntermediates)
    }
    func trashItem(at url: URL) throws -> URL? { nil }
    func moveItem(at sourceURL: URL, to destinationURL: URL) throws {
        let shouldBlock: Bool = lock.withLock {
            if didEnter { return false }
            didEnter = true
            return true
        }
        if shouldBlock {
            onFirstMoveEnter()
        }
        try FileManager.default.moveItem(at: sourceURL, to: destinationURL)
    }
}

private final class BlockingTrashOperations: DeduplicateFileOperations, @unchecked Sendable {
    private let trashRoot: URL
    private let lock = NSLock()
    private var didEnter = false
    private let onFirstTrashEnter: @Sendable () -> Void

    init(trashRoot: URL, onFirstTrashEnter: @escaping @Sendable () -> Void) {
        self.trashRoot = trashRoot
        self.onFirstTrashEnter = onFirstTrashEnter
    }

    func removeItem(at url: URL) throws { try FileManager.default.removeItem(at: url) }
    func moveItem(at sourceURL: URL, to destinationURL: URL) throws {
        try FileManager.default.moveItem(at: sourceURL, to: destinationURL)
    }
    func createDirectory(at url: URL, withIntermediateDirectories createIntermediates: Bool) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: createIntermediates)
    }
    func trashItem(at url: URL) throws -> URL? {
        let shouldBlock: Bool = lock.withLock {
            if didEnter { return false }
            didEnter = true
            return true
        }
        if shouldBlock {
            onFirstTrashEnter()
        }
        try FileManager.default.createDirectory(at: trashRoot, withIntermediateDirectories: true)
        let trashURL = trashRoot.appendingPathComponent("\(UUID().uuidString)-\(url.lastPathComponent)")
        try FileManager.default.moveItem(at: url, to: trashURL)
        return trashURL
    }
}

/// Pins the reconciliation outcome so settling is tested without staging Trash
/// state the test would then have to keep in sync with the executor.
private struct StubEvidence: TrialReconciliationEvidence {
    let result: TrialReconciliationOutcome

    func outcome(
        for reservation: OpenReservation,
        destinationRoot: URL
    ) -> TrialReconciliationOutcome {
        result
    }
}

/// Forwards to a real authorizer, but runs `whileAuthorizing` inside the gate's
/// suspension first — standing in for a StoreKit round-trip slow enough for the
/// world to change underneath the commit.
private final class HookedAuthorizer: TrialAuthorizing, @unchecked Sendable {
    private let wrapped: any TrialAuthorizing

    /// Set before the commit starts and not mutated afterwards.
    var whileAuthorizing: (@Sendable () async -> Void)?

    init(wrapping wrapped: any TrialAuthorizing) {
        self.wrapped = wrapped
    }

    func authorizeMeteredWork(
        runID: UUID,
        meter: TrialMeter,
        count: Int,
        destinationRoot: String?
    ) async -> TrialAuthorization {
        await whileAuthorizing?()
        return await wrapped.authorizeMeteredWork(
            runID: runID, meter: meter, count: count, destinationRoot: destinationRoot
        )
    }

    func finalizeMeteredWork(runID: UUID, actualCount: Int) async {
        await wrapped.finalizeMeteredWork(runID: runID, actualCount: actualCount)
    }

    func releaseMeteredWork(runID: UUID) async {
        await wrapped.releaseMeteredWork(runID: runID)
    }

    func authorizeUnlockOnlyWork() async -> TrialAuthorization {
        await wrapped.authorizeUnlockOnlyWork()
    }
}

/// Moves files into a scratch directory instead of the real Trash, so commits
/// are deterministic in sandboxed and headless environments.
private final class StubTrashOperations: DeduplicateFileOperations, @unchecked Sendable {
    private let trashRoot: URL

    init(trashRoot: URL) {
        self.trashRoot = trashRoot
    }

    func removeItem(at url: URL) throws {
        try FileManager.default.removeItem(at: url)
    }

    func trashItem(at url: URL) throws -> URL? {
        try FileManager.default.createDirectory(at: trashRoot, withIntermediateDirectories: true)
        let trashURL = trashRoot.appendingPathComponent("\(UUID().uuidString)-\(url.lastPathComponent)")
        try FileManager.default.moveItem(at: url, to: trashURL)
        return trashURL
    }

    func moveItem(at sourceURL: URL, to destinationURL: URL) throws {
        try FileManager.default.moveItem(at: sourceURL, to: destinationURL)
    }

    func createDirectory(at url: URL, withIntermediateDirectories createIntermediates: Bool) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: createIntermediates)
    }
}
