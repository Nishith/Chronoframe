import Foundation
import XCTest
@testable import ChronoframeAppCore
@testable import ChronoframeCore

private enum VerifyStoreTestError: Error { case boom }

/// Releases a suspended engine call when the test says so.
final class VerifyGate: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Never>?
    private var opened = false
    private var waiting = false

    var isWaiting: Bool {
        lock.lock()
        defer { lock.unlock() }
        return waiting
    }

    func wait() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            lock.lock()
            if opened {
                lock.unlock()
                continuation.resume()
            } else {
                self.continuation = continuation
                waiting = true
                lock.unlock()
            }
        }
    }

    func open() {
        lock.lock()
        opened = true
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume()
    }
}

/// Records engine calls and returns preset results. The store calls it from one
/// task at a time; the lock keeps the counters honest across executors.
final class MockGuardianVerifyEngine: GuardianVerifyEngine, @unchecked Sendable {
    private let lock = NSLock()
    private var _verifyCount = 0
    private var _trackingCount = 0
    private var _markCalls: [Set<String>] = []
    private var _verifyURLs: [URL] = []

    var verifyResult: Result<GuardianVerifyOutcome, Error>
    var trackingResult: Result<GuardianVerifyTrackingResult, Error> = .success(
        GuardianVerifyTrackingResult(trackedFromReceipts: 2, trackedAsToday: 3, heldForReview: 0, trackedAt: Date(timeIntervalSince1970: 1_900_000_000))
    )
    var markError: Error?
    var verifyGate: VerifyGate?
    var trackingGate: VerifyGate?
    var markGate: VerifyGate?

    init(verifyResult: Result<GuardianVerifyOutcome, Error>) {
        self.verifyResult = verifyResult
    }

    var verifyCount: Int { lock.withLock { _verifyCount } }
    var trackingCount: Int { lock.withLock { _trackingCount } }
    var markCalls: [Set<String>] { lock.withLock { _markCalls } }
    var verifyURLs: [URL] { lock.withLock { _verifyURLs } }

    func verify(
        libraryURL: URL,
        libraryIdentity: GuardianLibraryIdentity,
        isCancelled: @escaping @Sendable () -> Bool
    ) async throws -> GuardianVerifyOutcome {
        lock.withLock {
            _verifyCount += 1
            _verifyURLs.append(libraryURL)
        }
        if let verifyGate { await verifyGate.wait() }
        return try verifyResult.get()
    }

    func startTracking(
        libraryURL: URL,
        outcome: GuardianVerifyOutcome,
        libraryIdentity: GuardianLibraryIdentity
    ) async throws -> GuardianVerifyTrackingResult {
        lock.withLock { _trackingCount += 1 }
        if let trackingGate { await trackingGate.wait() }
        return try trackingResult.get()
    }

    func markExpected(
        relativePaths: Set<String>,
        outcome: GuardianVerifyOutcome,
        libraryIdentity: GuardianLibraryIdentity
    ) async throws {
        lock.withLock { _markCalls.append(relativePaths) }
        if let markGate { await markGate.wait() }
        if let markError { throw markError }
    }
}

private final class InMemoryVerifySchedulePersistence: GuardianSchedulePersisting, @unchecked Sendable {
    private let lock = NSLock()
    private var states: [String: GuardianScheduleState] = [:]
    private var _saveCount = 0

    var saveCount: Int { lock.withLock { _saveCount } }

    func seed(_ state: GuardianScheduleState, for identity: GuardianLibraryIdentity) {
        lock.withLock { states[identity.libraryUUID] = state }
    }

    func state(for identity: GuardianLibraryIdentity) -> GuardianScheduleState? {
        lock.withLock { states[identity.libraryUUID] }
    }

    func load(for identity: GuardianLibraryIdentity) -> GuardianScheduleState {
        lock.withLock { states[identity.libraryUUID] ?? GuardianScheduleState() }
    }

    func save(_ state: GuardianScheduleState, for identity: GuardianLibraryIdentity) {
        lock.withLock {
            states[identity.libraryUUID] = state
            _saveCount += 1
        }
    }
}

private final class RecordingVerifyNotifier: GuardianVerifyNotifying, @unchecked Sendable {
    private let lock = NSLock()
    private var _calls: [(folder: String, changed: Int, missing: Int)] = []
    var calls: [(folder: String, changed: Int, missing: Int)] { lock.withLock { _calls } }

    func notifyVerifyFindings(folderName: String, changed: Int, missing: Int) {
        lock.withLock { _calls.append((folderName, changed, missing)) }
    }
}

private final class RecordingExportWriter: @unchecked Sendable {
    private let lock = NSLock()
    private var _writes: [(data: Data, url: URL)] = []
    var shouldThrow = false
    var writes: [(data: Data, url: URL)] { lock.withLock { _writes } }

    func write(_ data: Data, _ url: URL) throws {
        if shouldThrow { throw VerifyStoreTestError.boom }
        lock.withLock { _writes.append((data, url)) }
    }
}

@MainActor
final class GuardianVerifyStoreTests: XCTestCase {
    private let identityA = GuardianLibraryIdentity(libraryUUID: "verify-a")
    private let identityB = GuardianLibraryIdentity(libraryUUID: "verify-b")
    private let now = Date(timeIntervalSince1970: 1_900_000_000)

    private var root: URL!
    private var library: URL!
    private var otherLibrary: URL!
    private var outside: URL!
    private var persistence: InMemoryVerifySchedulePersistence!
    private var notifier: RecordingVerifyNotifier!

    override func setUp() async throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("GuardianVerifyStoreTests-\(UUID().uuidString)", isDirectory: true)
        root = base
        library = base.appendingPathComponent("Archive", isDirectory: true)
        otherLibrary = base.appendingPathComponent("Other", isDirectory: true)
        outside = base.appendingPathComponent("Elsewhere", isDirectory: true)
        for directory in [library, otherLibrary, outside] {
            try FileManager.default.createDirectory(at: directory!, withIntermediateDirectories: true)
        }
        persistence = InMemoryVerifySchedulePersistence()
        notifier = RecordingVerifyNotifier()
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
        root = nil
        library = nil
        otherLibrary = nil
        outside = nil
        persistence = nil
        notifier = nil
    }

    // MARK: Fixtures

    private func row(_ path: String, _ kind: GuardianVerifyRowKind) -> GuardianVerifyRow {
        let status: GuardianIntegrityStatus
        switch kind {
        case .changed: status = .modified
        case .missing: status = .missing
        case .couldNotCheck: status = .unreadable
        case .notTracked: status = .new
        }
        return GuardianVerifyRow(relativePath: path, kind: kind, status: status, lastVerifiedAt: now, foundAt: now)
    }

    private func outcome(
        rows: [GuardianVerifyRow] = [],
        trackable: Set<String> = [],
        complete: Bool = true,
        alreadyTrusted: Int = 0,
        held: Int = 0,
        unchanged: Int = 0
    ) -> GuardianVerifyOutcome {
        func count(_ kind: GuardianVerifyRowKind) -> Int { rows.filter { $0.kind == kind }.count }
        let summary = GuardianVerifySummary(
            checkedAt: now,
            unchanged: unchanged,
            changed: count(.changed),
            missing: count(.missing),
            couldNotCheck: count(.couldNotCheck),
            notTracked: count(.notTracked),
            isComplete: complete
        )
        let baseline = GuardianVerifyBaselinePlan(
            isComplete: complete,
            startTrackingPaths: trackable,
            alreadyTrustedCount: alreadyTrusted,
            heldForReviewCount: held,
            couldNotReadCount: count(.couldNotCheck)
        )
        return GuardianVerifyOutcome(
            report: GuardianIntegrityReport(generatedAt: now, libraryRoot: library.path, findings: [], partialScan: !complete),
            summary: summary,
            rows: rows,
            baseline: baseline,
            receiptMatchCount: 0
        )
    }

    private func makeStore(
        _ engine: MockGuardianVerifyEngine,
        writer: RecordingExportWriter? = nil
    ) -> GuardianVerifyStore {
        if let writer {
            return GuardianVerifyStore(
                engine: engine,
                schedulePersistence: persistence,
                notifier: notifier,
                writeExport: { try writer.write($0, $1) }
            )
        }
        return GuardianVerifyStore(engine: engine, schedulePersistence: persistence, notifier: notifier)
    }

    private func listing(of directory: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []).sorted()
    }

    // MARK: Configure, verify

    func testConfigureNewFolderClearsPreviousState() async {
        let engine = MockGuardianVerifyEngine(verifyResult: .success(outcome(rows: [row("a.jpg", .changed)], trackable: ["n.jpg"])))
        let store = makeStore(engine)
        persistence.seed(GuardianScheduleState(nextRunAt: now), for: identityB)
        XCTAssertEqual(store.phase, .noFolder)

        store.configure(libraryIdentity: identityA, libraryURL: library)
        XCTAssertEqual(store.phase, .idle)
        await store.verify()
        store.selectedPaths = ["a.jpg"]
        XCTAssertNotNil(store.outcome)

        // Same folder again keeps everything.
        store.configure(libraryIdentity: identityA, libraryURL: library)
        XCTAssertNotNil(store.outcome)
        XCTAssertEqual(store.selectedPaths, ["a.jpg"])

        store.configure(libraryIdentity: identityB, libraryURL: otherLibrary)
        XCTAssertNil(store.outcome)
        XCTAssertNil(store.trackingResult)
        XCTAssertTrue(store.selectedPaths.isEmpty)
        XCTAssertNil(store.statusMessage)
        XCTAssertEqual(store.phase, .idle)
        XCTAssertEqual(store.libraryURL, otherLibrary)
        XCTAssertEqual(store.libraryIdentity, identityB)
        XCTAssertEqual(store.scheduleState.nextRunAt, now)

        store.clearFolder()
        XCTAssertEqual(store.phase, .noFolder)
        XCTAssertNil(store.libraryURL)
        XCTAssertNil(store.libraryIdentity)
    }

    func testVerifyStoresOutcomeAndReturnsToIdle() async {
        let expected = outcome(rows: [row("a.jpg", .changed)], alreadyTrusted: 2, unchanged: 2)
        let engine = MockGuardianVerifyEngine(verifyResult: .success(expected))
        let store = makeStore(engine)
        store.configure(libraryIdentity: identityA, libraryURL: library)
        store.selectedPaths = ["stale.jpg"]

        await store.verify()

        XCTAssertEqual(store.outcome, expected)
        XCTAssertEqual(store.phase, .idle)
        XCTAssertTrue(store.selectedPaths.isEmpty)
        XCTAssertNil(store.statusMessage)
        XCTAssertEqual(engine.verifyCount, 1)
        XCTAssertEqual(engine.verifyURLs, [library])
    }

    func testVerifyWithoutFolderDoesNothing() async {
        let engine = MockGuardianVerifyEngine(verifyResult: .success(outcome()))
        let store = makeStore(engine)
        await store.verify()
        XCTAssertEqual(engine.verifyCount, 0)
        XCTAssertEqual(store.phase, .noFolder)
    }

    func testPartialScanShowsIncompleteMessage() async {
        let engine = MockGuardianVerifyEngine(verifyResult: .success(outcome(rows: [row("a.jpg", .couldNotCheck)], complete: false)))
        let store = makeStore(engine)
        store.configure(libraryIdentity: identityA, libraryURL: library)

        await store.verify()

        XCTAssertEqual(
            store.statusMessage,
            "Some folders couldn't be read, so this check is incomplete. No file was marked missing and nothing was changed."
        )
        XCTAssertNotNil(store.outcome)
        XCTAssertEqual(store.phase, .idle)
    }

    func testEngineFailureShowsPlainMessage() async {
        let engine = MockGuardianVerifyEngine(verifyResult: .failure(GuardianVerifyEngineError.failed))
        let store = makeStore(engine)
        store.configure(libraryIdentity: identityA, libraryURL: library)

        await store.verify()
        XCTAssertEqual(store.statusMessage, "Chronoframe couldn't finish checking this folder. Your files were not changed.")
        XCTAssertNil(store.outcome)
        XCTAssertEqual(store.phase, .idle)

        // An error the engine did not wrap never reaches the user as raw text.
        engine.verifyResult = .failure(NSError(domain: NSPOSIXErrorDomain, code: 5, userInfo: [NSLocalizedDescriptionKey: "Input/output error"]))
        await store.verify()
        XCTAssertEqual(store.statusMessage, "Chronoframe couldn't finish checking this folder. Your files were not changed.")
        XCTAssertFalse(store.statusMessage?.contains("Input/output") ?? true)
    }

    func testCancelledVerifyReturnsToIdleWithoutMessage() async {
        let engine = MockGuardianVerifyEngine(verifyResult: .failure(CancellationError()))
        let store = makeStore(engine)
        store.configure(libraryIdentity: identityA, libraryURL: library)

        await store.verify()

        XCTAssertNil(store.statusMessage)
        XCTAssertNil(store.outcome)
        XCTAssertEqual(store.phase, .idle)
    }

    func testLateResultAfterFolderSwitchIsDiscarded() async {
        let engine = MockGuardianVerifyEngine(verifyResult: .success(outcome(rows: [row("late.jpg", .changed)])))
        let gate = VerifyGate()
        engine.verifyGate = gate
        let store = makeStore(engine)
        store.configure(libraryIdentity: identityA, libraryURL: library)

        let inFlight = Task { await store.verify() }
        while !gate.isWaiting { await Task.yield() }
        XCTAssertEqual(store.phase, .checking)

        store.configure(libraryIdentity: identityB, libraryURL: otherLibrary)
        XCTAssertEqual(store.phase, .idle)
        gate.open()
        await inFlight.value

        XCTAssertNil(store.outcome)
        XCTAssertTrue(store.selectedPaths.isEmpty)
        XCTAssertNil(store.statusMessage)
        XCTAssertEqual(store.phase, .idle)
        XCTAssertEqual(store.libraryIdentity, identityB)
    }

    func testLateTrackingResultAfterFolderSwitchIsDiscarded() async {
        let engine = MockGuardianVerifyEngine(verifyResult: .success(outcome(trackable: ["n.jpg"])))
        let gate = VerifyGate()
        engine.trackingGate = gate
        let store = makeStore(engine)
        store.configure(libraryIdentity: identityA, libraryURL: library)
        await store.verify()

        let inFlight = Task { await store.startTracking() }
        while !gate.isWaiting { await Task.yield() }
        XCTAssertEqual(store.phase, .tracking)

        store.configure(libraryIdentity: identityB, libraryURL: otherLibrary)
        gate.open()
        await inFlight.value

        XCTAssertNil(store.trackingResult)
        XCTAssertNil(store.outcome)
        XCTAssertNil(store.statusMessage)
        XCTAssertEqual(store.phase, .idle)
    }

    // MARK: Start tracking

    func testStartTrackingStoresResultAndClearsOutcome() async {
        let engine = MockGuardianVerifyEngine(verifyResult: .success(outcome(rows: [row("n.jpg", .notTracked)], trackable: ["n.jpg"])))
        let store = makeStore(engine)
        store.configure(libraryIdentity: identityA, libraryURL: library)
        await store.verify()
        XCTAssertTrue(store.canStartTracking)

        await store.startTracking()

        XCTAssertEqual(store.trackingResult?.trackedFromReceipts, 2)
        XCTAssertEqual(store.trackingResult?.trackedAsToday, 3)
        XCTAssertNil(store.outcome)
        XCTAssertTrue(store.selectedPaths.isEmpty)
        XCTAssertNil(store.statusMessage)
        XCTAssertEqual(store.phase, .idle)
        XCTAssertEqual(engine.trackingCount, 1)
        XCTAssertEqual(engine.verifyCount, 1, "Clean tracking should not rehash the archive")
    }

    // AGENTS-INVARIANT: 33
    func testStartTrackingKeepsOutstandingFindingsVisible() async throws {
        let pending = [row("a.jpg", .changed), row("b.jpg", .missing), row("c.jpg", .couldNotCheck)]
        let initial = outcome(rows: pending + [row("new.jpg", .notTracked)], trackable: ["new.jpg"], held: 2)
        let engine = MockGuardianVerifyEngine(verifyResult: .success(initial))
        engine.trackingResult = .success(GuardianVerifyTrackingResult(
            trackedFromReceipts: 0, trackedAsToday: 1, heldForReview: 2, trackedAt: now
        ))
        let store = makeStore(engine)
        store.configure(libraryIdentity: identityA, libraryURL: library)
        await store.verify()
        engine.verifyResult = .success(outcome(rows: pending, alreadyTrusted: 1, held: 2, unchanged: 1))
        await store.startTracking()

        let refreshed = try XCTUnwrap(store.outcome)
        XCTAssertEqual(refreshed.rows, pending)
        XCTAssertEqual(refreshed.summary.notTracked, 0)
        XCTAssertFalse(store.canStartTracking)
        store.selectedPaths = ["b.jpg"]
        XCTAssertTrue(store.canMarkExpected)
        XCTAssertTrue(engine.markCalls.isEmpty)
    }

    func testStoppedTrackingRefreshKeepsPreviousCheckButCannotTrackItTwice() async {
        let initial = outcome(rows: [row("changed.jpg", .changed), row("new.jpg", .notTracked)],
                              trackable: ["new.jpg"], held: 1)
        let engine = MockGuardianVerifyEngine(verifyResult: .success(initial))
        let store = makeStore(engine)
        store.configure(libraryIdentity: identityA, libraryURL: library)
        await store.verify()
        engine.verifyResult = .failure(CancellationError())
        await store.startTracking()
        XCTAssertEqual(engine.verifyCount, 2)
        XCTAssertEqual(store.outcome, initial)
        XCTAssertFalse(store.canStartTracking)

        engine.verifyResult = .success(outcome(trackable: ["another.jpg"], alreadyTrusted: 1))
        await store.verify()
        XCTAssertTrue(store.canStartTracking)
    }

    func testStartTrackingErrorsMapToPlainText() async {
        let engine = MockGuardianVerifyEngine(verifyResult: .success(outcome(rows: [row("n.jpg", .notTracked)], trackable: ["n.jpg"])))
        let store = makeStore(engine)
        store.configure(libraryIdentity: identityA, libraryURL: library)
        await store.verify()

        engine.trackingResult = .failure(GuardianVerifyEngineError.incompleteScan)
        await store.startTracking()
        XCTAssertEqual(
            store.statusMessage,
            "Some folders couldn't be read, so Chronoframe didn't start tracking. Check that Chronoframe can open the whole folder and try again. Nothing was changed."
        )

        engine.trackingResult = .failure(GuardianVerifyEngineError.nothingToTrack)
        await store.startTracking()
        XCTAssertEqual(
            store.statusMessage,
            "Every file in this folder is already tracked or waiting for your review. Nothing was changed."
        )

        engine.trackingResult = .failure(GuardianVerifyEngineError.failed)
        await store.startTracking()
        XCTAssertEqual(store.statusMessage, "Chronoframe couldn't record this folder. Your files were not changed.")

        engine.trackingResult = .failure(NSError(domain: "SQLite", code: 14, userInfo: [NSLocalizedDescriptionKey: "unable to open database file"]))
        await store.startTracking()
        XCTAssertEqual(store.statusMessage, "Chronoframe couldn't record this folder. Your files were not changed.")

        engine.trackingResult = .failure(CancellationError())
        await store.startTracking()
        XCTAssertNil(store.statusMessage)

        XCTAssertNotNil(store.outcome, "a failed or cancelled tracking attempt keeps the reviewed check")
        XCTAssertNil(store.trackingResult)
        XCTAssertEqual(store.phase, .idle)
    }

    func testStartTrackingDoesNothingWhenNotEligible() async {
        let engine = MockGuardianVerifyEngine(verifyResult: .success(outcome(trackable: ["n.jpg"], complete: false)))
        let store = makeStore(engine)
        store.configure(libraryIdentity: identityA, libraryURL: library)

        // No check yet.
        await store.startTracking()
        XCTAssertEqual(engine.trackingCount, 0)

        // A partial scan: the engine is not called, the user is told why.
        await store.verify()
        await store.startTracking()
        XCTAssertEqual(engine.trackingCount, 0)
        XCTAssertEqual(store.statusMessage, GuardianVerifyEngineError.incompleteScan.errorDescription)
        XCTAssertNotNil(store.outcome)
        XCTAssertNil(store.trackingResult)
        XCTAssertEqual(store.phase, .idle)

        // A complete scan with nothing eligible.
        engine.verifyResult = .success(outcome(trackable: [], alreadyTrusted: 2))
        await store.verify()
        await store.startTracking()
        XCTAssertEqual(engine.trackingCount, 0)
        XCTAssertEqual(store.statusMessage, GuardianVerifyEngineError.nothingToTrack.errorDescription)
        XCTAssertEqual(persistence.saveCount, 0)
    }

    func testCanStartTrackingFalseForPartialOrEmpty() async {
        let engine = MockGuardianVerifyEngine(verifyResult: .success(outcome(trackable: ["n.jpg"])))
        let store = makeStore(engine)
        store.configure(libraryIdentity: identityA, libraryURL: library)
        XCTAssertFalse(store.canStartTracking, "no check yet")

        await store.verify()
        XCTAssertTrue(store.canStartTracking)

        engine.verifyResult = .success(outcome(trackable: ["n.jpg"], complete: false))
        await store.verify()
        XCTAssertFalse(store.canStartTracking, "a partial scan never offers tracking")

        engine.verifyResult = .success(outcome(trackable: []))
        await store.verify()
        XCTAssertFalse(store.canStartTracking, "nothing eligible")
    }

    // MARK: Mark as expected

    func testMarkExpectedRequiresChangedOrMissingSelection() async {
        let rows = [row("c.jpg", .changed), row("m.jpg", .missing), row("n.jpg", .notTracked), row("u.jpg", .couldNotCheck)]
        let engine = MockGuardianVerifyEngine(verifyResult: .success(outcome(rows: rows)))
        let store = makeStore(engine)
        store.configure(libraryIdentity: identityA, libraryURL: library)
        await store.verify()

        XCTAssertFalse(store.canMarkExpected, "empty selection")
        store.selectedPaths = ["n.jpg"]
        XCTAssertFalse(store.canMarkExpected)
        store.selectedPaths = ["c.jpg", "u.jpg"]
        XCTAssertFalse(store.canMarkExpected, "every selected path must be changed or missing")
        store.selectedPaths = ["unknown.jpg"]
        XCTAssertFalse(store.canMarkExpected)

        await store.markSelectedExpected()
        XCTAssertTrue(engine.markCalls.isEmpty, "an invalid selection never reaches the engine")

        store.selectedPaths = ["c.jpg", "m.jpg"]
        XCTAssertTrue(store.canMarkExpected)
    }

    func testMarkExpectedReverifies() async {
        let engine = MockGuardianVerifyEngine(verifyResult: .success(outcome(rows: [row("c.jpg", .changed), row("m.jpg", .missing)])))
        let store = makeStore(engine)
        store.configure(libraryIdentity: identityA, libraryURL: library)
        await store.verify()
        store.selectedPaths = ["c.jpg"]

        engine.verifyResult = .success(outcome(rows: [row("m.jpg", .missing)]))
        await store.markSelectedExpected()

        XCTAssertEqual(engine.markCalls, [["c.jpg"]])
        XCTAssertEqual(engine.verifyCount, 2, "marking is followed by a fresh check")
        XCTAssertEqual(store.outcome?.rows.map(\.relativePath), ["m.jpg"])
        XCTAssertTrue(store.selectedPaths.isEmpty)
        XCTAssertEqual(store.phase, .idle)
        XCTAssertNil(store.statusMessage)
    }

    func testMarkExpectedFailureShowsPlainMessageAndDoesNotReverify() async {
        let engine = MockGuardianVerifyEngine(verifyResult: .success(outcome(rows: [row("c.jpg", .changed)])))
        let store = makeStore(engine)
        store.configure(libraryIdentity: identityA, libraryURL: library)
        await store.verify()
        store.selectedPaths = ["c.jpg"]
        engine.markError = GuardianVerifyEngineError.failed

        await store.markSelectedExpected()

        XCTAssertEqual(
            store.statusMessage,
            "Chronoframe couldn't update its record for these files. Your files were not changed."
        )
        XCTAssertEqual(engine.verifyCount, 1)
        XCTAssertEqual(store.selectedPaths, ["c.jpg"])
        XCTAssertEqual(store.phase, .idle)
    }

    // MARK: Export

    // AGENTS-INVARIANT: 33
    func testExportRefusesLocationInsideLibrary() async throws {
        let writer = RecordingExportWriter()
        let engine = MockGuardianVerifyEngine(verifyResult: .success(outcome(rows: [row("c.jpg", .changed)])))
        let store = makeStore(engine, writer: writer)
        store.configure(libraryIdentity: identityA, libraryURL: library)
        await store.verify()
        try FileManager.default.createDirectory(at: library.appendingPathComponent("Existing"), withIntermediateDirectories: true)
        let before = listing(of: library)

        let refusal = "Choose a location outside the archive folder. Chronoframe doesn't write into the folder it checks."
        let destinations: [URL] = [
            library.appendingPathComponent("list.csv"),
            library.appendingPathComponent("Existing/list.csv"),
            library.appendingPathComponent("NotCreatedYet/Deeper/list.csv"),
        ]
        for destination in destinations {
            XCTAssertFalse(store.exportCSV(to: destination), destination.path)
            XCTAssertEqual(store.statusMessage, refusal, destination.path)
        }

        XCTAssertTrue(writer.writes.isEmpty, "writeExport is never called on a refusal")
        XCTAssertEqual(listing(of: library), before)
        XCTAssertFalse(FileManager.default.fileExists(atPath: library.appendingPathComponent("NotCreatedYet").path))
    }

    // AGENTS-INVARIANT: 33
    func testExportRefusesLibraryItselfAndSymlinkIntoLibrary() async throws {
        let writer = RecordingExportWriter()
        let engine = MockGuardianVerifyEngine(verifyResult: .success(outcome(rows: [row("c.jpg", .changed)])))
        let store = makeStore(engine, writer: writer)
        store.configure(libraryIdentity: identityA, libraryURL: library)
        await store.verify()

        // A folder reached through a symlink that points into the library.
        let linkToLibrary = root.appendingPathComponent("LinkToArchive")
        try FileManager.default.createSymbolicLink(atPath: linkToLibrary.path, withDestinationPath: library.path)
        // A file outside the library that is itself a symlink to a file inside it.
        let target = library.appendingPathComponent("target.csv")
        try Data("x".utf8).write(to: target)
        let linkToFile = outside.appendingPathComponent("alias.csv")
        try FileManager.default.createSymbolicLink(atPath: linkToFile.path, withDestinationPath: target.path)

        let destinations: [URL] = [
            library,                                              // the library path itself
            library.appendingPathComponent("."),                 // same path, spelled differently
            library.deletingLastPathComponent().appendingPathComponent("Archive/../Archive"),
            linkToLibrary.appendingPathComponent("list.csv"),
            linkToLibrary,
            linkToFile,
        ]
        for destination in destinations {
            XCTAssertFalse(store.exportCSV(to: destination), destination.path)
        }
        XCTAssertTrue(writer.writes.isEmpty)
        XCTAssertEqual(try Data(contentsOf: target), Data("x".utf8))

        // The library itself reached through the symlink: still refused.
        let viaLink = makeStore(engine, writer: writer)
        viaLink.configure(libraryIdentity: identityA, libraryURL: linkToLibrary)
        await viaLink.verify()
        XCTAssertFalse(viaLink.exportCSV(to: library.appendingPathComponent("list.csv")))
        XCTAssertTrue(writer.writes.isEmpty)
    }

    // AGENTS-INVARIANT: 33
    func testExportRefusesCaseVariantOfLibrary() async {
        let writer = RecordingExportWriter()
        let engine = MockGuardianVerifyEngine(verifyResult: .success(outcome(rows: [row("c.jpg", .changed)])))
        let store = makeStore(engine, writer: writer)
        store.configure(libraryIdentity: identityA, libraryURL: library)
        await store.verify()

        let upper = root.appendingPathComponent("ARCHIVE", isDirectory: true)
        let lower = root.appendingPathComponent("archive", isDirectory: true)
        for destination in [upper.appendingPathComponent("list.csv"), lower.appendingPathComponent("sub/list.csv"), upper, lower] {
            XCTAssertFalse(store.exportCSV(to: destination), destination.path)
        }
        XCTAssertTrue(writer.writes.isEmpty)
    }

    // AGENTS-INVARIANT: 33
    func testExportRefusesDotDotThroughSymlinkIntoLibrary() async throws {
        let writer = RecordingExportWriter()
        let engine = MockGuardianVerifyEngine(verifyResult: .success(outcome(rows: [row("c.jpg", .changed)])))
        let store = makeStore(engine, writer: writer)
        store.configure(libraryIdentity: identityA, libraryURL: library)
        await store.verify()

        // `link/..` is the library itself (the real parent of the folder `link` points
        // at), even though lexically it is `Elsewhere`.
        let inside = library.appendingPathComponent("Sub", isDirectory: true)
        try FileManager.default.createDirectory(at: inside, withIntermediateDirectories: true)
        let link = outside.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: inside.path)

        XCTAssertFalse(store.exportCSV(to: URL(fileURLWithPath: link.path + "/../x.csv")))
        XCTAssertFalse(store.exportCSV(to: URL(fileURLWithPath: link.path + "/..")))
        XCTAssertTrue(writer.writes.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: library.appendingPathComponent("x.csv").path))

        // Control: the same shape through a link that points outside the library is fine.
        let elsewhereSub = outside.appendingPathComponent("RealSub", isDirectory: true)
        try FileManager.default.createDirectory(at: elsewhereSub, withIntermediateDirectories: true)
        let safeLink = outside.appendingPathComponent("safeLink")
        try FileManager.default.createSymbolicLink(atPath: safeLink.path, withDestinationPath: elsewhereSub.path)
        XCTAssertTrue(store.exportCSV(to: URL(fileURLWithPath: safeLink.path + "/../x.csv")))
        XCTAssertEqual(writer.writes.count, 1)
    }

    // AGENTS-INVARIANT: 33
    func testExportRefusesWhenLibraryHasTrailingSlash() async {
        let writer = RecordingExportWriter()
        let engine = MockGuardianVerifyEngine(verifyResult: .success(outcome(rows: [row("c.jpg", .changed)])))
        let store = makeStore(engine, writer: writer)
        store.configure(libraryIdentity: identityA, libraryURL: URL(fileURLWithPath: library.path + "/", isDirectory: true))
        await store.verify()

        XCTAssertFalse(store.exportCSV(to: library.appendingPathComponent("list.csv")))
        XCTAssertFalse(store.exportCSV(to: URL(fileURLWithPath: library.path + "/")))
        XCTAssertFalse(store.exportCSV(to: URL(fileURLWithPath: library.path + "//list.csv")))
        XCTAssertTrue(writer.writes.isEmpty)
        XCTAssertTrue(store.exportCSV(to: outside.appendingPathComponent("list.csv")))
    }

    // AGENTS-INVARIANT: 33
    func testExportRefusesTmpAliasOfLibrary() async throws {
        // The temporary directory lives behind a system alias (`/var` is `/private/var`
        // and `/tmp` is `/private/tmp`). The test builds the other spelling of its own
        // temp folder; it never creates anything under `/tmp`.
        let spelled = root.path
        let alias: String
        if spelled.hasPrefix("/private/") {
            alias = String(spelled.dropFirst("/private".count))
        } else {
            alias = "/private" + spelled
        }
        // The alias must be another way to reach the same folder (compare inodes).
        var spelledInfo = stat()
        var aliasInfo = stat()
        guard stat(spelled, &spelledInfo) == 0, stat(alias, &aliasInfo) == 0,
              spelledInfo.st_ino == aliasInfo.st_ino, spelledInfo.st_dev == aliasInfo.st_dev,
              alias != spelled else {
            throw XCTSkip("the temporary directory has no alias on this machine")
        }
        let aliasLibrary = URL(fileURLWithPath: alias).appendingPathComponent("Archive", isDirectory: true)

        let writer = RecordingExportWriter()
        let engine = MockGuardianVerifyEngine(verifyResult: .success(outcome(rows: [row("c.jpg", .changed)])))

        // Library configured by one spelling, destination by the other, and back.
        let store = makeStore(engine, writer: writer)
        store.configure(libraryIdentity: identityA, libraryURL: library)
        await store.verify()
        XCTAssertFalse(store.exportCSV(to: aliasLibrary.appendingPathComponent("list.csv")))

        let aliased = makeStore(engine, writer: writer)
        aliased.configure(libraryIdentity: identityA, libraryURL: aliasLibrary)
        await aliased.verify()
        XCTAssertFalse(aliased.exportCSV(to: library.appendingPathComponent("list.csv")))
        XCTAssertFalse(aliased.exportCSV(to: aliasLibrary.appendingPathComponent("new/list.csv")))
        XCTAssertTrue(writer.writes.isEmpty)
    }

    func testExportWritesCSVOutsideLibrary() async throws {
        let rows = [row("a,b.jpg", .changed), row("m.jpg", .missing)]
        let engine = MockGuardianVerifyEngine(verifyResult: .success(outcome(rows: rows)))
        let store = makeStore(engine)
        store.configure(libraryIdentity: identityA, libraryURL: library)
        await store.verify()

        let destination = outside.appendingPathComponent("list.csv")
        XCTAssertTrue(store.exportCSV(to: destination))
        XCTAssertNil(store.statusMessage)
        XCTAssertEqual(try Data(contentsOf: destination), Data(GuardianVerifyCSV.render(rows: rows).utf8))

        // The folder that contains the library, and a sibling whose name starts
        // with the library's name, are both outside it.
        let parentFile = root.appendingPathComponent("parent.csv")
        XCTAssertTrue(store.exportCSV(to: parentFile))
        let sibling = root.appendingPathComponent("Archive2", isDirectory: true)
        try FileManager.default.createDirectory(at: sibling, withIntermediateDirectories: true)
        XCTAssertTrue(store.exportCSV(to: sibling.appendingPathComponent("list.csv")))
        XCTAssertEqual(listing(of: library), [])
    }

    func testExportWithoutCheckWritesNothing() {
        let writer = RecordingExportWriter()
        let engine = MockGuardianVerifyEngine(verifyResult: .success(outcome()))
        let store = makeStore(engine, writer: writer)
        store.configure(libraryIdentity: identityA, libraryURL: library)
        XCTAssertFalse(store.exportCSV(to: outside.appendingPathComponent("list.csv")))
        XCTAssertTrue(writer.writes.isEmpty)
    }

    func testExportWriteFailureIsPlain() async {
        let writer = RecordingExportWriter()
        writer.shouldThrow = true
        let engine = MockGuardianVerifyEngine(verifyResult: .success(outcome(rows: [row("c.jpg", .changed)])))
        let store = makeStore(engine, writer: writer)
        store.configure(libraryIdentity: identityA, libraryURL: library)
        await store.verify()

        XCTAssertFalse(store.exportCSV(to: outside.appendingPathComponent("list.csv")))
        XCTAssertEqual(store.statusMessage, "Chronoframe couldn't save the list. Your files were not changed.")
    }

    // MARK: Scheduled check

    private func primedStore(
        _ engine: MockGuardianVerifyEngine,
        primedWith primed: GuardianVerifyOutcome
    ) async -> GuardianVerifyStore {
        let store = makeStore(engine)
        store.configure(libraryIdentity: identityA, libraryURL: library)
        engine.verifyResult = .success(primed)
        await store.verify()
        return store
    }

    func testDueCheckRunsOnceAndAdvancesSchedule() async {
        let clean = outcome(alreadyTrusted: 3, unchanged: 3)
        let engine = MockGuardianVerifyEngine(verifyResult: .success(clean))
        let store = await primedStore(engine, primedWith: clean)
        XCTAssertEqual(engine.verifyCount, 1)

        let ran = await store.runDueCheckIfNeeded(interval: 604_800, enabled: true, now: now)

        XCTAssertTrue(ran)
        XCTAssertEqual(engine.verifyCount, 2)
        XCTAssertEqual(store.scheduleState.lastAttemptedAt, now)
        XCTAssertEqual(store.scheduleState.lastSucceededAt, now)
        XCTAssertEqual(store.scheduleState.nextRunAt, now.addingTimeInterval(604_800))
        XCTAssertEqual(persistence.state(for: identityA), store.scheduleState)
        XCTAssertEqual(persistence.saveCount, 1)

        let again = await store.runDueCheckIfNeeded(interval: 604_800, enabled: true, now: now.addingTimeInterval(60))
        XCTAssertFalse(again)
        XCTAssertEqual(engine.verifyCount, 2)

        let later = await store.runDueCheckIfNeeded(interval: 604_800, enabled: true, now: now.addingTimeInterval(604_801))
        XCTAssertTrue(later)
        XCTAssertEqual(engine.verifyCount, 3)
    }

    func testDueCheckAfterIncompleteCheckAdvancesWithoutSuccess() async {
        let clean = outcome(alreadyTrusted: 3, unchanged: 3)
        let engine = MockGuardianVerifyEngine(verifyResult: .success(clean))
        let store = await primedStore(engine, primedWith: clean)

        engine.verifyResult = .failure(GuardianVerifyEngineError.failed)
        let ran = await store.runDueCheckIfNeeded(interval: 604_800, enabled: true, now: now)

        XCTAssertTrue(ran)
        XCTAssertEqual(store.scheduleState.lastAttemptedAt, now)
        XCTAssertNil(store.scheduleState.lastSucceededAt, "a stale earlier outcome never counts as this attempt's success")
        XCTAssertTrue(notifier.calls.isEmpty)
    }

    func testDueCheckSkipsWhenDisabledOrNoBaseline() async {
        let clean = outcome(alreadyTrusted: 3, unchanged: 3)
        let engine = MockGuardianVerifyEngine(verifyResult: .success(clean))

        // No folder.
        let bare = makeStore(engine)
        let noFolder = await bare.runDueCheckIfNeeded(interval: 604_800, enabled: true, now: now)
        XCTAssertFalse(noFolder)

        // Folder, but nothing known about a baseline.
        bare.configure(libraryIdentity: identityA, libraryURL: library)
        let unknown = await bare.runDueCheckIfNeeded(interval: 604_800, enabled: true, now: now)
        XCTAssertFalse(unknown)

        // A check that found no baseline.
        let untracked = await primedStore(engine, primedWith: outcome(rows: [row("n.jpg", .notTracked)], trackable: ["n.jpg"]))
        let noBaseline = await untracked.runDueCheckIfNeeded(interval: 604_800, enabled: true, now: now)
        XCTAssertFalse(noBaseline)

        // Baseline known, preference off.
        let tracked = await primedStore(engine, primedWith: clean)
        let countBefore = engine.verifyCount
        let disabled = await tracked.runDueCheckIfNeeded(interval: 604_800, enabled: false, now: now)
        XCTAssertFalse(disabled)
        XCTAssertEqual(engine.verifyCount, countBefore)
        XCTAssertEqual(persistence.saveCount, 0, "a skipped tick never touches the schedule")
    }

    func testDueCheckUsesTrackingResultAsBaseline() async {
        let engine = MockGuardianVerifyEngine(verifyResult: .success(outcome(trackable: ["n.jpg"])))
        let store = makeStore(engine)
        store.configure(libraryIdentity: identityA, libraryURL: library)
        await store.verify()
        await store.startTracking()
        XCTAssertNil(store.outcome)
        XCTAssertNotNil(store.trackingResult)

        engine.verifyResult = .success(outcome(alreadyTrusted: 1, unchanged: 1))
        let ran = await store.runDueCheckIfNeeded(interval: 604_800, enabled: true, now: now)
        XCTAssertTrue(ran)
    }

    func testLateDueCheckAfterFolderSwitchSavesNothingAndDoesNotNotify() async {
        let changed = outcome(rows: [row("c.jpg", .changed)], alreadyTrusted: 3)
        let engine = MockGuardianVerifyEngine(verifyResult: .success(changed))
        persistence.seed(GuardianScheduleState(nextRunAt: now.addingTimeInterval(-10), lastSucceededAt: now.addingTimeInterval(-700_000)), for: identityA)
        let gate = VerifyGate()
        engine.verifyGate = gate
        let store = makeStore(engine)
        store.configure(libraryIdentity: identityA, libraryURL: library)

        let inFlight = Task { await store.runDueCheckIfNeeded(interval: 604_800, enabled: true, now: now) }
        while !gate.isWaiting { await Task.yield() }
        store.configure(libraryIdentity: identityB, libraryURL: otherLibrary)
        gate.open()
        let ran = await inFlight.value

        XCTAssertFalse(ran)
        XCTAssertEqual(persistence.saveCount, 0)
        XCTAssertTrue(notifier.calls.isEmpty)
        XCTAssertNil(store.outcome)
        XCTAssertEqual(store.scheduleState, GuardianScheduleState())
        XCTAssertEqual(persistence.state(for: identityA)?.lastSucceededAt, now.addingTimeInterval(-700_000))
        XCTAssertEqual(store.phase, .idle)
    }

    func testLateMarkExpectedAfterFolderSwitchIsDiscarded() async {
        let engine = MockGuardianVerifyEngine(verifyResult: .success(outcome(rows: [row("c.jpg", .changed)])))
        let gate = VerifyGate()
        engine.markGate = gate
        let store = makeStore(engine)
        store.configure(libraryIdentity: identityA, libraryURL: library)
        await store.verify()
        store.selectedPaths = ["c.jpg"]

        let inFlight = Task { await store.markSelectedExpected() }
        while !gate.isWaiting { await Task.yield() }
        XCTAssertEqual(store.phase, .tracking)
        store.configure(libraryIdentity: identityB, libraryURL: otherLibrary)
        gate.open()
        await inFlight.value

        XCTAssertEqual(engine.markCalls, [["c.jpg"]])
        XCTAssertEqual(engine.verifyCount, 1, "a marked-expected result for a folder the user left is not followed by a check")
        XCTAssertNil(store.outcome)
        XCTAssertTrue(store.selectedPaths.isEmpty)
        XCTAssertNil(store.statusMessage)
        XCTAssertEqual(store.phase, .idle)
    }

    func testTrackingRecordsLastSucceededInSchedule() async {
        let engine = MockGuardianVerifyEngine(verifyResult: .success(outcome(trackable: ["n.jpg"])))
        let trackedAt = now.addingTimeInterval(-3_600)
        engine.trackingResult = .success(GuardianVerifyTrackingResult(trackedFromReceipts: 1, trackedAsToday: 1, heldForReview: 0, trackedAt: trackedAt))
        let attempted = now.addingTimeInterval(-86_400)
        let next = now.addingTimeInterval(86_400)
        persistence.seed(GuardianScheduleState(nextRunAt: next, lastAttemptedAt: attempted, lastSucceededAt: nil), for: identityA)
        let store = makeStore(engine)
        store.configure(libraryIdentity: identityA, libraryURL: library)
        await store.verify()
        XCTAssertEqual(persistence.saveCount, 0)

        await store.startTracking()

        let expected = GuardianScheduleState(nextRunAt: next, lastAttemptedAt: attempted, lastSucceededAt: trackedAt)
        XCTAssertEqual(store.scheduleState, expected)
        XCTAssertEqual(persistence.state(for: identityA), expected)
        XCTAssertEqual(persistence.saveCount, 1)

        // A failed attempt records nothing.
        engine.trackingResult = .failure(GuardianVerifyEngineError.failed)
        engine.verifyResult = .success(outcome(trackable: ["n.jpg"]))
        await store.verify()
        await store.startTracking()
        XCTAssertEqual(persistence.saveCount, 1)
    }

    func testTrackingAnUntrackedFolderStartsItsSchedulePeriod() async {
        let engine = MockGuardianVerifyEngine(verifyResult: .success(outcome(trackable: ["n.jpg"])))
        let store = makeStore(engine)
        store.configure(libraryIdentity: identityA, libraryURL: library)
        XCTAssertNil(store.scheduleState.nextRunAt)
        await store.verify()

        await store.startTracking(scheduleInterval: 604_800)

        let trackedAt = now
        let expected = GuardianScheduleState(
            nextRunAt: trackedAt.addingTimeInterval(604_800),
            lastAttemptedAt: trackedAt,
            lastSucceededAt: trackedAt
        )
        XCTAssertEqual(store.scheduleState, expected)
        XCTAssertEqual(persistence.state(for: identityA), expected)
        // The scheduled tick that follows (the app becoming active) must not hash the
        // whole archive again right after the user recorded it.
        let ran = await store.runDueCheckIfNeeded(interval: 604_800, enabled: true, now: trackedAt.addingTimeInterval(60))
        XCTAssertFalse(ran)
        XCTAssertEqual(engine.verifyCount, 1)
    }

    func testDueCheckRunsAfterRelaunchWhenScheduleShowsBaseline() async {
        let engine = MockGuardianVerifyEngine(verifyResult: .success(outcome(alreadyTrusted: 3, unchanged: 3)))
        persistence.seed(
            GuardianScheduleState(nextRunAt: now.addingTimeInterval(-10), lastAttemptedAt: nil, lastSucceededAt: now.addingTimeInterval(-700_000)),
            for: identityA
        )
        let store = makeStore(engine)
        store.configure(libraryIdentity: identityA, libraryURL: library)
        XCTAssertNil(store.outcome)
        XCTAssertNil(store.trackingResult)

        let ran = await store.runDueCheckIfNeeded(interval: 604_800, enabled: true, now: now)

        XCTAssertTrue(ran)
        XCTAssertEqual(engine.verifyCount, 1)
        XCTAssertEqual(store.scheduleState.lastSucceededAt, now)
        XCTAssertEqual(engine.trackingCount, 0)
        XCTAssertTrue(engine.markCalls.isEmpty)
    }

    func testDueCheckNotifiesOnlyWhenChangedOrMissing() async {
        let clean = outcome(alreadyTrusted: 3, unchanged: 3)
        let engine = MockGuardianVerifyEngine(verifyResult: .success(clean))
        let store = await primedStore(engine, primedWith: clean)

        _ = await store.runDueCheckIfNeeded(interval: 604_800, enabled: true, now: now)
        XCTAssertTrue(notifier.calls.isEmpty, "a clean check is silent")

        engine.verifyResult = .success(outcome(rows: [row("n.jpg", .notTracked), row("u.jpg", .couldNotCheck)], alreadyTrusted: 3, unchanged: 3))
        _ = await store.runDueCheckIfNeeded(interval: 604_800, enabled: true, now: now.addingTimeInterval(700_000))
        XCTAssertTrue(notifier.calls.isEmpty, "new and unreadable files are not a change")

        engine.verifyResult = .success(outcome(rows: [row("c.jpg", .changed), row("m1.jpg", .missing), row("m2.jpg", .missing)], alreadyTrusted: 3))
        _ = await store.runDueCheckIfNeeded(interval: 604_800, enabled: true, now: now.addingTimeInterval(1_400_000))
        XCTAssertEqual(notifier.calls.count, 1)
        XCTAssertEqual(notifier.calls.first?.folder, "Archive")
        XCTAssertEqual(notifier.calls.first?.changed, 1)
        XCTAssertEqual(notifier.calls.first?.missing, 2)
    }

    func testUnfinishedDueCheckRetriesAfterADayNotAFullPeriod() async {
        let clean = outcome(alreadyTrusted: 3, unchanged: 3)
        let engine = MockGuardianVerifyEngine(verifyResult: .success(clean))
        let store = await primedStore(engine, primedWith: clean)

        // The folder is offline when the weekly check comes due.
        engine.verifyResult = .failure(GuardianVerifyEngineError.folderUnavailable)
        let ran = await store.runDueCheckIfNeeded(interval: 604_800, enabled: true, now: now)
        XCTAssertTrue(ran)
        let retryAt = now.addingTimeInterval(GuardianVerifyStore.retryAfterUnfinishedCheck)
        XCTAssertEqual(store.scheduleState.nextRunAt, retryAt)
        XCTAssertEqual(store.scheduleState.lastAttemptedAt, now)
        XCTAssertNil(store.scheduleState.lastSucceededAt)
        XCTAssertEqual(persistence.state(for: identityA), store.scheduleState)

        // Not retried at once (no hourly hammering), but well before a week has passed.
        let tooSoon = await store.runDueCheckIfNeeded(interval: 604_800, enabled: true, now: now.addingTimeInterval(3_600))
        XCTAssertFalse(tooSoon)
        engine.verifyResult = .success(clean)
        let retried = await store.runDueCheckIfNeeded(interval: 604_800, enabled: true, now: retryAt)
        XCTAssertTrue(retried)
        XCTAssertEqual(store.scheduleState.lastSucceededAt, retryAt)
        XCTAssertEqual(store.scheduleState.nextRunAt, retryAt.addingTimeInterval(604_800))

        // A check the user stops is retried the same way.
        let gate = VerifyGate()
        engine.verifyGate = gate
        let stopAt = retryAt.addingTimeInterval(604_800)
        let inFlight = Task { await store.runDueCheckIfNeeded(interval: 604_800, enabled: true, now: stopAt) }
        while !gate.isWaiting { await Task.yield() }
        engine.verifyResult = .failure(CancellationError())
        store.cancel()
        gate.open()
        _ = await inFlight.value
        XCTAssertEqual(store.scheduleState.nextRunAt, stopAt.addingTimeInterval(GuardianVerifyStore.retryAfterUnfinishedCheck))
    }

    func testDueCheckDoesNotRepeatKnownFindings() async {
        let clean = outcome(alreadyTrusted: 3, unchanged: 3)
        let engine = MockGuardianVerifyEngine(verifyResult: .success(clean))
        let store = await primedStore(engine, primedWith: clean)

        // c.jpg and m.jpg were first found by an earlier check; n2.jpg is new this time.
        let earlier = now.addingTimeInterval(-604_800)
        func found(_ path: String, _ kind: GuardianVerifyRowKind, at date: Date) -> GuardianVerifyRow {
            GuardianVerifyRow(relativePath: path, kind: kind, status: kind == .missing ? .missing : .corrupt, lastVerifiedAt: earlier, foundAt: date)
        }
        let known = outcome(rows: [found("c.jpg", .changed, at: earlier), found("m.jpg", .missing, at: earlier)], alreadyTrusted: 3)
        engine.verifyResult = .success(known)
        _ = await store.runDueCheckIfNeeded(interval: 604_800, enabled: true, now: now)
        XCTAssertTrue(notifier.calls.isEmpty, "findings the user has already seen are not announced again")

        let oneNew = outcome(
            rows: [found("c.jpg", .changed, at: earlier), found("m.jpg", .missing, at: earlier), found("n2.jpg", .changed, at: now)],
            alreadyTrusted: 3
        )
        engine.verifyResult = .success(oneNew)
        _ = await store.runDueCheckIfNeeded(interval: 604_800, enabled: true, now: now.addingTimeInterval(700_000))
        XCTAssertEqual(notifier.calls.count, 1)
        XCTAssertEqual(notifier.calls.first?.changed, 1)
        XCTAssertEqual(notifier.calls.first?.missing, 0)
    }

    func testManualCheckOfTrackedFolderAdvancesSchedule() async {
        let clean = outcome(alreadyTrusted: 3, unchanged: 3)
        let engine = MockGuardianVerifyEngine(verifyResult: .success(clean))
        let store = makeStore(engine)
        store.configure(libraryIdentity: identityA, libraryURL: library)

        await store.verify(scheduleInterval: 604_800, now: now)

        let expected = GuardianScheduleState(nextRunAt: now.addingTimeInterval(604_800), lastAttemptedAt: now, lastSucceededAt: now)
        XCTAssertEqual(store.scheduleState, expected)
        XCTAssertEqual(persistence.state(for: identityA), expected)
        // So the scheduled tick that follows (the app becoming active) doesn't hash again.
        let ran = await store.runDueCheckIfNeeded(interval: 604_800, enabled: true, now: now.addingTimeInterval(60))
        XCTAssertFalse(ran)
        XCTAssertEqual(engine.verifyCount, 1)
    }

    func testManualCheckLeavesScheduleAloneWhenUntrackedIncompleteOrFailed() async {
        let engine = MockGuardianVerifyEngine(verifyResult: .success(outcome(rows: [row("n.jpg", .notTracked)], trackable: ["n.jpg"])))
        let store = makeStore(engine)
        store.configure(libraryIdentity: identityA, libraryURL: library)

        await store.verify(scheduleInterval: 604_800, now: now)
        engine.verifyResult = .success(outcome(complete: false, alreadyTrusted: 3))
        await store.verify(scheduleInterval: 604_800, now: now)
        engine.verifyResult = .failure(GuardianVerifyEngineError.failed)
        await store.verify(scheduleInterval: 604_800, now: now)
        // Without a cadence the schedule is never touched.
        engine.verifyResult = .success(outcome(alreadyTrusted: 3, unchanged: 3))
        await store.verify()

        XCTAssertEqual(persistence.saveCount, 0)
        XCTAssertEqual(store.scheduleState, GuardianScheduleState())
    }

    // AGENTS-INVARIANT: 33
    func testDueCheckNeverTracksOrMarks() async {
        let findings = outcome(
            rows: [row("c.jpg", .changed), row("m.jpg", .missing), row("n.jpg", .notTracked)],
            trackable: ["n.jpg"],
            alreadyTrusted: 3
        )
        let engine = MockGuardianVerifyEngine(verifyResult: .success(findings))
        let store = await primedStore(engine, primedWith: findings)

        let ran = await store.runDueCheckIfNeeded(interval: 604_800, enabled: true, now: now)

        XCTAssertTrue(ran)
        XCTAssertEqual(engine.trackingCount, 0)
        XCTAssertTrue(engine.markCalls.isEmpty)
        XCTAssertEqual(notifier.calls.count, 1)
    }

    // MARK: Scheduled checks and the user's own actions

    // AGENTS-INVARIANT: 33
    func testDueCheckWaitsWhileAConfirmationIsOpenOrAnySelectionIsPending() async {
        let findings = outcome(rows: [row("c.jpg", .changed), row("n.jpg", .notTracked)], trackable: ["n.jpg"], alreadyTrusted: 3)
        let engine = MockGuardianVerifyEngine(verifyResult: .success(findings))
        let store = await primedStore(engine, primedWith: findings)
        XCTAssertEqual(engine.verifyCount, 1)
        let due = now.addingTimeInterval(700_000)

        // A "Start Tracking" confirmation is open: the tick must not replace the outcome
        // the user is confirming against.
        store.confirmingTracking = true
        var ran = await store.runDueCheckIfNeeded(interval: 604_800, enabled: true, now: due)
        XCTAssertFalse(ran)
        store.confirmingTracking = false

        store.confirmingMarkExpected = true
        ran = await store.runDueCheckIfNeeded(interval: 604_800, enabled: true, now: due)
        XCTAssertFalse(ran)
        store.confirmingMarkExpected = false

        // A selection waiting for "Mark as Expected" is not cleared by a scheduled check.
        store.selectedPaths = ["c.jpg"]
        ran = await store.runDueCheckIfNeeded(interval: 604_800, enabled: true, now: due)
        XCTAssertFalse(ran)
        XCTAssertEqual(store.selectedPaths, ["c.jpg"])
        XCTAssertEqual(engine.verifyCount, 1, "no check started")
        XCTAssertTrue(store.hasPendingUserAction)

        // Once the user is done, the missed check runs.
        store.dismissPendingInteraction()
        XCTAssertFalse(store.hasPendingUserAction)
        ran = await store.runDueCheckIfNeeded(interval: 604_800, enabled: true, now: due)
        XCTAssertTrue(ran)
        XCTAssertEqual(engine.verifyCount, 2)
    }

    func testConfigureAnotherFolderClosesPendingConfirmations() async {
        let engine = MockGuardianVerifyEngine(verifyResult: .success(outcome(trackable: ["n.jpg"])))
        let store = makeStore(engine)
        store.configure(libraryIdentity: identityA, libraryURL: library)
        store.confirmingTracking = true
        store.confirmingMarkExpected = true

        store.configure(libraryIdentity: identityB, libraryURL: otherLibrary)
        XCTAssertFalse(store.confirmingTracking)
        XCTAssertFalse(store.confirmingMarkExpected)
    }

    func testActionsRefusedWhileACheckRunsSayWhy() async {
        let findings = outcome(rows: [row("c.jpg", .changed), row("n.jpg", .notTracked)], trackable: ["n.jpg"])
        let engine = MockGuardianVerifyEngine(verifyResult: .success(findings))
        let store = await primedStore(engine, primedWith: findings)
        store.selectedPaths = ["c.jpg"]
        let gate = VerifyGate()
        engine.verifyGate = gate
        let running = Task { await store.verify() }
        while !gate.isWaiting { await Task.yield() }
        XCTAssertEqual(store.phase, .checking)
        XCTAssertNil(store.statusMessage)

        await store.startTracking()
        let busy = "A check is still running, so Chronoframe didn't record this. Try again when it finishes. Nothing was changed."
        XCTAssertEqual(store.statusMessage, busy)
        XCTAssertEqual(engine.trackingCount, 0)

        store.selectedPaths = ["c.jpg"]
        await store.markSelectedExpected()
        XCTAssertEqual(store.statusMessage, busy)
        XCTAssertTrue(engine.markCalls.isEmpty)

        gate.open()
        await running.value
    }
}
