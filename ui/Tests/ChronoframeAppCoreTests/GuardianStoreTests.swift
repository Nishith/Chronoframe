import Foundation
import XCTest
@testable import ChronoframeAppCore
@testable import ChronoframeCore

private enum GuardianStoreTestError: Error { case boom }

/// Records engine calls and returns preset results. Tests drive it serially, but
/// the `GuardianEngine` protocol is `Sendable`, so it is `@unchecked Sendable`.
private final class MockGuardianEngine: GuardianEngine, @unchecked Sendable {
    var scanReport: GuardianIntegrityReport
    var restorePlan: GuardianRestorePlan?
    var mirrorResult = GuardianMirrorExecutionResult(copied: [], quarantinedDivergent: [], blockedAtCommit: [], receiptURL: nil)
    var restoreResult = GuardianRestoreExecutionResult(restored: [], blockedAtCommit: [], receiptURL: nil, journalURL: nil)
    var scanShouldThrow = false
    var onScanStarted: (@Sendable (@escaping @Sendable () -> Bool) async -> Void)?

    private(set) var scanCount = 0
    private(set) var acceptedPaths: Set<String> = []
    private(set) var acknowledgedPaths: Set<String> = []
    private(set) var lastRestoreContext: GuardianRestoreContext?
    private(set) var lastScanWasCancelled = false

    init(scanReport: GuardianIntegrityReport) {
        self.scanReport = scanReport
    }

    func scan(libraryURL: URL, libraryIdentity: GuardianLibraryIdentity, isCancelled: @escaping @Sendable () -> Bool) async throws -> GuardianScanOutcome {
        scanCount += 1
        if let onScanStarted {
            await onScanStarted(isCancelled)
        }
        lastScanWasCancelled = isCancelled()
        if scanShouldThrow { throw GuardianStoreTestError.boom }
        return GuardianScanOutcome(report: scanReport, libraryIdentity: libraryIdentity)
    }

    func acceptTrust(relativePaths: Set<String>, report: GuardianIntegrityReport, libraryIdentity: GuardianLibraryIdentity) async throws {
        acceptedPaths = relativePaths
    }

    func acknowledgeDeletions(relativePaths: Set<String>, report: GuardianIntegrityReport, libraryIdentity: GuardianLibraryIdentity) async throws {
        acknowledgedPaths = relativePaths
    }

    func planMirror(context: GuardianMirrorContext, libraryReport: GuardianIntegrityReport) async throws -> GuardianMirrorPlan {
        GuardianMirrorPlan(libraryRoot: context.libraryURL.path, mirrorRoot: context.mirrorURL.path, copies: [], blocked: [], retainedExtras: [], alreadyMirrored: [])
    }

    func runMirror(context: GuardianMirrorContext, plan: GuardianMirrorPlan) async throws -> GuardianMirrorExecutionResult {
        mirrorResult
    }

    func planRestore(libraryURL: URL, mirrorURL: URL, libraryReport: GuardianIntegrityReport) async throws -> GuardianRestorePlan {
        restorePlan ?? GuardianRestorePlan(libraryRoot: libraryURL.path, mirrorRoot: mirrorURL.path, restorable: [], blocked: [])
    }

    func runRestore(context: GuardianRestoreContext) async throws -> GuardianRestoreExecutionResult {
        lastRestoreContext = context
        return restoreResult
    }
}

private final class InMemorySchedulePersistence: GuardianSchedulePersisting, @unchecked Sendable {
    var state = GuardianScheduleState()
    private(set) var saveCount = 0

    func load(for identity: GuardianLibraryIdentity) -> GuardianScheduleState { state }
    func save(_ state: GuardianScheduleState, for identity: GuardianLibraryIdentity) {
        self.state = state
        saveCount += 1
    }
}

private final class RecordingNotifier: GuardianNotifying, @unchecked Sendable {
    private(set) var bitRotNotifications: [(String, Int)] = []
    func notifyBitRotDetected(libraryName: String, corruptCount: Int) {
        bitRotNotifications.append((libraryName, corruptCount))
    }
}

final class GuardianStoreTests: XCTestCase {
    private let identity = GuardianLibraryIdentity(libraryUUID: "lib-uuid")
    private let libraryURL = URL(fileURLWithPath: "/Volumes/Photos/Library")

    private func finding(_ path: String, _ status: GuardianIntegrityStatus, expected: FileIdentity? = nil, observed: FileIdentity? = nil) -> GuardianIntegrityFinding {
        GuardianIntegrityFinding(relativePath: path, status: status, trustState: .trusted, expectedIdentity: expected, observedIdentity: observed)
    }

    private func report(_ findings: [GuardianIntegrityFinding], partial: Bool = false, libraryRoot: String? = nil) -> GuardianIntegrityReport {
        GuardianIntegrityReport(libraryRoot: libraryRoot ?? libraryURL.path, findings: findings, partialScan: partial)
    }

    @MainActor
    func testScanPopulatesReportAndSummary() async {
        let engine = MockGuardianEngine(scanReport: report([
            finding("a.jpg", .verified),
            finding("b.jpg", .corrupt),
            finding("c.jpg", .new),
        ]))
        let store = GuardianStore(engine: engine, schedulePersistence: InMemorySchedulePersistence())
        store.configure(libraryIdentity: identity, libraryURL: libraryURL)

        await store.scan()

        XCTAssertEqual(store.lastScanSummary?.verified, 1)
        XCTAssertEqual(store.lastScanSummary?.corrupt, 1)
        XCTAssertEqual(store.lastScanSummary?.newFiles, 1)
        XCTAssertTrue(store.lastScanSummary?.hasFindingsNeedingReview == true)
        XCTAssertFalse(store.isScanning)
    }

    @MainActor
    func testScanNotifiesOnCorruption() async {
        let engine = MockGuardianEngine(scanReport: report([finding("a.jpg", .corrupt), finding("b.jpg", .corrupt)]))
        let notifier = RecordingNotifier()
        let store = GuardianStore(engine: engine, schedulePersistence: InMemorySchedulePersistence(), notifier: notifier)
        store.configure(libraryIdentity: identity, libraryURL: libraryURL)

        await store.scan()

        XCTAssertEqual(notifier.bitRotNotifications.count, 1)
        XCTAssertEqual(notifier.bitRotNotifications.first?.1, 2)
    }

    @MainActor
    func testScanFailureLeavesReassuringMessageAndNoReport() async {
        let engine = MockGuardianEngine(scanReport: report([]))
        engine.scanShouldThrow = true
        let store = GuardianStore(engine: engine, schedulePersistence: InMemorySchedulePersistence())
        store.configure(libraryIdentity: identity, libraryURL: libraryURL)

        await store.scan()

        XCTAssertNil(store.report)
        XCTAssertNotNil(store.statusMessage)
        XCTAssertFalse(store.isScanning)
    }

    @MainActor
    func testAcceptSelectedTrustForwardsSelectionAndRescans() async {
        let engine = MockGuardianEngine(scanReport: report([finding("a.jpg", .new, observed: FileIdentity(size: 1, digest: "x"))]))
        let store = GuardianStore(engine: engine, schedulePersistence: InMemorySchedulePersistence())
        store.configure(libraryIdentity: identity, libraryURL: libraryURL)
        await store.scan()

        store.toggleTrustSelection("a.jpg")
        await store.acceptSelectedTrust()

        XCTAssertEqual(engine.acceptedPaths, ["a.jpg"])
        XCTAssertTrue(store.selectedTrustPaths.isEmpty)
        XCTAssertEqual(engine.scanCount, 2, "accepting trust re-scans to refresh the report")
    }

    @MainActor
    func testPrepareRestorePreselectsRestorablePaths() async {
        let trusted = FileIdentity(size: 10, digest: "good")
        let engine = MockGuardianEngine(scanReport: report([finding("a.jpg", .corrupt, expected: trusted, observed: FileIdentity(size: 10, digest: "rot"))]))
        engine.restorePlan = GuardianRestorePlan(
            libraryRoot: "/lib", mirrorRoot: "/mir",
            restorable: [GuardianRestoreAction(relativePath: "a.jpg", trustedIdentity: trusted, reason: .primaryCorrupt, expectedCurrentPrimaryIdentity: FileIdentity(size: 10, digest: "rot"))],
            blocked: []
        )
        let store = GuardianStore(engine: engine, schedulePersistence: InMemorySchedulePersistence())
        store.configure(libraryIdentity: identity, libraryURL: libraryURL)
        await store.scan()

        await store.prepareRestore(libraryURL: libraryURL, mirrorURL: URL(fileURLWithPath: "/Volumes/Mirror"))

        XCTAssertEqual(store.restorePlan?.restorable.count, 1)
        XCTAssertEqual(store.selectedRestorePaths, ["a.jpg"])
    }

    @MainActor
    func testRunRestoreOnlyHealsSelectedPathsAndRescans() async {
        let trusted = FileIdentity(size: 10, digest: "good")
        let engine = MockGuardianEngine(scanReport: report([finding("a.jpg", .corrupt, expected: trusted, observed: FileIdentity(size: 10, digest: "rot"))]))
        let store = GuardianStore(engine: engine, schedulePersistence: InMemorySchedulePersistence())
        store.configure(libraryIdentity: identity, libraryURL: libraryURL)
        await store.scan()

        let bookmark = FolderBookmark(key: "k", path: "/p", data: Data())
        let context = GuardianRestoreContext(
            libraryIdentity: identity, libraryURL: libraryURL, libraryBookmark: bookmark,
            mirrorURL: URL(fileURLWithPath: "/Volumes/Mirror"), mirrorBookmark: bookmark,
            plan: GuardianRestorePlan(libraryRoot: "/lib", mirrorRoot: "/mir", restorable: [], blocked: []),
            selectedPaths: ["a.jpg"]
        )
        await store.runRestore(context: context)

        XCTAssertEqual(engine.lastRestoreContext?.selectedPaths, ["a.jpg"])
        XCTAssertNil(store.restorePlan)
        XCTAssertEqual(engine.scanCount, 2, "a completed restore re-scans to confirm the heal")
    }

    @MainActor
    func testMakeRestoreContextRefusesWhenPlanRootsDifferFromTargetRoots() async {
        let trusted = FileIdentity(size: 10, digest: "good")
        let libA = URL(fileURLWithPath: "/lib/A")
        let engine = MockGuardianEngine(scanReport: report([finding("a.jpg", .corrupt, expected: trusted, observed: FileIdentity(size: 10, digest: "rot"))], libraryRoot: libA.path))
        engine.restorePlan = GuardianRestorePlan(
            libraryRoot: "/lib/A", mirrorRoot: "/mir/A",
            restorable: [GuardianRestoreAction(relativePath: "a.jpg", trustedIdentity: trusted, reason: .primaryCorrupt, expectedCurrentPrimaryIdentity: FileIdentity(size: 10, digest: "rot"))],
            blocked: []
        )
        let store = GuardianStore(engine: engine, schedulePersistence: InMemorySchedulePersistence())
        store.configure(libraryIdentity: identity, libraryURL: libA)
        await store.scan()
        await store.prepareRestore(libraryURL: libA, mirrorURL: URL(fileURLWithPath: "/mir/A"))
        XCTAssertNotNil(store.restorePlan)

        let bookmark = FolderBookmark(key: "k", path: "/p", data: Data())
        // Different library root than the plan was built for → refused.
        let mismatched = store.makeRestoreContext(
            libraryIdentity: identity,
            libraryURL: URL(fileURLWithPath: "/lib/B"), libraryBookmark: bookmark,
            mirrorURL: URL(fileURLWithPath: "/mir/A"), mirrorBookmark: bookmark
        )
        XCTAssertNil(mismatched, "a plan reviewed against /lib/A must never be applied to /lib/B")

        // Same roots → allowed.
        let matched = store.makeRestoreContext(
            libraryIdentity: identity,
            libraryURL: libA, libraryBookmark: bookmark,
            mirrorURL: URL(fileURLWithPath: "/mir/A"), mirrorBookmark: bookmark
        )
        XCTAssertNotNil(matched)
    }

    @MainActor
    func testConfiguringADifferentLibraryClearsStaleReviewState() async {
        let trusted = FileIdentity(size: 10, digest: "good")
        let libA = URL(fileURLWithPath: "/lib/A")
        let engine = MockGuardianEngine(scanReport: report([finding("a.jpg", .corrupt, expected: trusted, observed: FileIdentity(size: 10, digest: "rot"))], libraryRoot: libA.path))
        engine.restorePlan = GuardianRestorePlan(
            libraryRoot: "/lib/A", mirrorRoot: "/mir/A",
            restorable: [GuardianRestoreAction(relativePath: "a.jpg", trustedIdentity: trusted, reason: .primaryCorrupt, expectedCurrentPrimaryIdentity: FileIdentity(size: 10, digest: "rot"))],
            blocked: []
        )
        let store = GuardianStore(engine: engine, schedulePersistence: InMemorySchedulePersistence())
        store.configure(libraryIdentity: identity, libraryURL: libA)
        await store.scan()
        await store.prepareRestore(libraryURL: libA, mirrorURL: URL(fileURLWithPath: "/mir/A"))
        XCTAssertNotNil(store.restorePlan)
        XCTAssertNotNil(store.report)

        // Pointing the store at a different library drops the previous library's
        // plan and report so nothing stale can be acted on.
        store.configure(libraryIdentity: GuardianLibraryIdentity(libraryUUID: "different"), libraryURL: URL(fileURLWithPath: "/lib/B"))
        XCTAssertNil(store.restorePlan)
        XCTAssertNil(store.report)
        XCTAssertTrue(store.selectedRestorePaths.isEmpty)
    }

    // MARK: - Scheduling (in-app + catch-up)

    @MainActor
    func testScheduledScrubRunsWhenDueAndPersistsAdvance() async {
        let engine = MockGuardianEngine(scanReport: report([finding("a.jpg", .verified)]))
        let persistence = InMemorySchedulePersistence()
        let store = GuardianStore(engine: engine, schedulePersistence: persistence)
        store.configure(libraryIdentity: identity, libraryURL: libraryURL)

        let now = Date(timeIntervalSince1970: 2_000_000)
        let ran = await store.runDueScrubIfNeeded(interval: 3_600, autoScrubEnabled: true, now: now)

        XCTAssertTrue(ran)
        XCTAssertEqual(engine.scanCount, 1)
        XCTAssertEqual(persistence.state.lastSucceededAt, now)
        XCTAssertEqual(persistence.state.nextRunAt, now.addingTimeInterval(3_600))
        XCTAssertEqual(persistence.saveCount, 1)
    }

    @MainActor
    func testScheduledScrubDoesNotRunWhenNotDue() async {
        let engine = MockGuardianEngine(scanReport: report([finding("a.jpg", .verified)]))
        let persistence = InMemorySchedulePersistence()
        let now = Date(timeIntervalSince1970: 2_000_000)
        persistence.state = GuardianScheduleState(nextRunAt: now.addingTimeInterval(1_000))
        let store = GuardianStore(engine: engine, schedulePersistence: persistence)
        store.configure(libraryIdentity: identity, libraryURL: libraryURL)

        let ran = await store.runDueScrubIfNeeded(interval: 3_600, autoScrubEnabled: true, now: now)

        XCTAssertFalse(ran)
        XCTAssertEqual(engine.scanCount, 0)
    }

    @MainActor
    func testScheduledScrubDisabledDoesNotRun() async {
        let engine = MockGuardianEngine(scanReport: report([finding("a.jpg", .verified)]))
        let store = GuardianStore(engine: engine, schedulePersistence: InMemorySchedulePersistence())
        store.configure(libraryIdentity: identity, libraryURL: libraryURL)

        let ran = await store.runDueScrubIfNeeded(interval: 3_600, autoScrubEnabled: false)

        XCTAssertFalse(ran)
        XCTAssertEqual(engine.scanCount, 0)
    }

    // AGENTS-INVARIANT: 23
    @MainActor
    func testAcceptSelectedTrustAndAcknowledgeDeletionsAreBlockedWhileScanIsInFlight() async {
        let initialReport = GuardianIntegrityReport(
            libraryRoot: libraryURL.path,
            findings: [
                finding("a.jpg", .new, observed: FileIdentity(size: 1, digest: "x")),
                finding("gone.jpg", .missing, expected: FileIdentity(size: 2, digest: "y")),
            ]
        )
        let engine = MockGuardianEngine(scanReport: initialReport)
        let store = GuardianStore(engine: engine, schedulePersistence: InMemorySchedulePersistence())
        store.configure(libraryIdentity: identity, libraryURL: libraryURL)
        await store.scan()

        let scanStarted = expectation(description: "second scan started")
        let allowScanToFinish = AsyncStream<Void>.makeStream()
        engine.onScanStarted = { _ in
            scanStarted.fulfill()
            for await _ in allowScanToFinish.stream { break }
        }

        let scanTask = Task { @MainActor in
            await store.scan()
        }
        await fulfillment(of: [scanStarted], timeout: 2.0)
        XCTAssertTrue(store.isScanning)

        store.toggleTrustSelection("a.jpg")
        await store.acceptSelectedTrust()
        await store.acknowledgeSelectedDeletions()

        XCTAssertTrue(engine.acceptedPaths.isEmpty, "must not accept trust while a scan is in flight")
        XCTAssertTrue(engine.acknowledgedPaths.isEmpty, "must not acknowledge deletions while a scan is in flight")

        allowScanToFinish.continuation.yield(())
        allowScanToFinish.continuation.finish()
        await scanTask.value
    }

    // AGENTS-INVARIANT: 23
    // AGENTS-INVARIANT: 25
    @MainActor
    func testConfigureCancelsInFlightScanAndDiscardsLateScanResult() async {
        let reportA = GuardianIntegrityReport(
            libraryRoot: "/lib/A",
            findings: [finding("a.jpg", .corrupt, expected: FileIdentity(size: 1, digest: "g"), observed: FileIdentity(size: 1, digest: "r"))]
        )
        let engine = MockGuardianEngine(scanReport: reportA)
        let scanStarted = expectation(description: "scan A started")
        let releaseScan = AsyncStream<Void>.makeStream()
        engine.onScanStarted = { _ in
            scanStarted.fulfill()
            for await _ in releaseScan.stream { break }
        }

        let store = GuardianStore(engine: engine, schedulePersistence: InMemorySchedulePersistence())
        store.configure(libraryIdentity: GuardianLibraryIdentity(libraryUUID: "lib-a"), libraryURL: URL(fileURLWithPath: "/lib/A"))

        let scanTask = Task { @MainActor in
            await store.scan()
        }
        await fulfillment(of: [scanStarted], timeout: 2.0)
        XCTAssertTrue(store.isScanning)

        // Switching library while scan A is in flight must cancel scan A and discard its result.
        store.configure(libraryIdentity: GuardianLibraryIdentity(libraryUUID: "lib-b"), libraryURL: URL(fileURLWithPath: "/lib/B"))
        XCTAssertFalse(store.isScanning)

        releaseScan.continuation.yield(())
        releaseScan.continuation.finish()
        await scanTask.value

        XCTAssertTrue(engine.lastScanWasCancelled, "configure for a new library must cancel the previous scan token")
        XCTAssertNil(store.report, "stale scan A completion must not populate Library B's report")
        XCTAssertNil(store.lastScanSummary)
        XCTAssertEqual(store.libraryURL?.path, "/lib/B")
    }

    // AGENTS-INVARIANT: 23
    func testSwiftGuardianEngineScanDoesNotOverwriteTrustAcceptedDuringProbe() async throws {
        let sandbox = FileManager.default.temporaryDirectory
            .appendingPathComponent("SwiftGuardianScanRace-\(UUID().uuidString)", isDirectory: true)
        let library = sandbox.appendingPathComponent("library", isDirectory: true)
        let stateRoot = sandbox.appendingPathComponent("state", isDirectory: true)
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: stateRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: sandbox) }

        let fileURL = library.appendingPathComponent("a.jpg")
        try Data("photo-bytes".utf8).write(to: fileURL)

        let id = GuardianLibraryIdentity(libraryUUID: "race-lib")
        let baseEngine = SwiftGuardianEngine { identity in
            stateRoot.appendingPathComponent(identity.libraryUUID, isDirectory: true)
        }

        // First scan observes `a.jpg` as `.new` / `.unprotected`.
        let initial = try await baseEngine.scan(libraryURL: library, libraryIdentity: id, isCancelled: { false })
        XCTAssertEqual(initial.report.findings.first?.status, .new)

        // Second scan simulates `acceptTrust` committing while the probe was running.
        var racingEngine = baseEngine
        racingEngine.onAfterProbeBeforeManifestRead = {
            try await baseEngine.acceptTrust(relativePaths: ["a.jpg"], report: initial.report, libraryIdentity: id)
        }
        let afterRace = try await racingEngine.scan(libraryURL: library, libraryIdentity: id, isCancelled: { false })
        XCTAssertEqual(afterRace.report.findings.first?.status, .verified)
        XCTAssertEqual(afterRace.report.findings.first?.trustState, .trusted)

        // Confirm SQLite manifest still holds `.trusted` (not overwritten back to `.unprotected`).
        let manifestStore = try GuardianManifestStore(
            url: stateRoot.appendingPathComponent(id.libraryUUID).appendingPathComponent("manifest.db"),
            libraryIdentity: id
        )
        defer { manifestStore.close() }
        let manifest = try manifestStore.loadKeyed()
        XCTAssertEqual(manifest["a.jpg"]?.trustState, .trusted)
    }
}
