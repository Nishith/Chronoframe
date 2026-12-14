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
    private(set) var planMirrorCount = 0
    private(set) var runMirrorCount = 0
    private(set) var planRestoreCount = 0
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

    var onAcceptStarted: (@Sendable () async -> Void)?

    func acceptTrust(relativePaths: Set<String>, report: GuardianIntegrityReport, libraryIdentity: GuardianLibraryIdentity) async throws {
        if let onAcceptStarted {
            await onAcceptStarted()
        }
        acceptedPaths = relativePaths
    }

    func acknowledgeDeletions(relativePaths: Set<String>, report: GuardianIntegrityReport, libraryIdentity: GuardianLibraryIdentity) async throws {
        acknowledgedPaths = relativePaths
    }

    func planMirror(context: GuardianMirrorContext, libraryReport: GuardianIntegrityReport) async throws -> GuardianMirrorPlan {
        planMirrorCount += 1
        return GuardianMirrorPlan(libraryRoot: context.libraryURL.path, mirrorRoot: context.mirrorURL.path, copies: [], blocked: [], retainedExtras: [], alreadyMirrored: [])
    }

    func runMirror(context: GuardianMirrorContext, plan: GuardianMirrorPlan) async throws -> GuardianMirrorExecutionResult {
        runMirrorCount += 1
        return mirrorResult
    }

    func planRestore(libraryURL: URL, mirrorURL: URL, libraryReport: GuardianIntegrityReport) async throws -> GuardianRestorePlan {
        planRestoreCount += 1
        return restorePlan ?? GuardianRestorePlan(libraryRoot: libraryURL.path, mirrorRoot: mirrorURL.path, restorable: [], blocked: [])
    }

    var restoreError: Error?
    var onRestoreStarted: (@Sendable () async -> Void)?

    func runRestore(context: GuardianRestoreContext) async throws -> GuardianRestoreExecutionResult {
        lastRestoreContext = context
        if let onRestoreStarted {
            await onRestoreStarted()
        }
        if let restoreError { throw restoreError }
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

    private func restoreContext(libraryURL: URL) -> GuardianRestoreContext {
        let bookmark = FolderBookmark(key: "k", path: "/p", data: Data())
        return GuardianRestoreContext(
            libraryIdentity: identity, libraryURL: libraryURL, libraryBookmark: bookmark,
            mirrorURL: URL(fileURLWithPath: "/Volumes/Mirror"), mirrorBookmark: bookmark,
            plan: GuardianRestorePlan(libraryRoot: libraryURL.path, mirrorRoot: "/Volumes/Mirror", restorable: [], blocked: []),
            selectedPaths: ["2024/a.jpg"]
        )
    }

    // AGENTS-INVARIANT: 25
    @MainActor
    func testFailedRollbackSaysTheOriginalIsInQuarantineNotThatNothingChanged() async {
        let engine = MockGuardianEngine(scanReport: report([]))
        engine.restoreError = GuardianRestoreExecutorError.rollbackFailed(
            relativePath: "2024/a.jpg",
            quarantinePath: "/Volumes/Photos/Library/.guardian_restore_quarantine/run/2024/a.jpg"
        )
        let store = GuardianStore(engine: engine, schedulePersistence: InMemorySchedulePersistence())
        store.configure(libraryIdentity: identity, libraryURL: libraryURL)
        await store.scan()

        await store.runRestore(context: restoreContext(libraryURL: libraryURL))

        let message = store.statusMessage
        XCTAssertTrue(message?.contains("2024/a.jpg") == true, "names the file: \(message ?? "nil")")
        XCTAssertTrue(message?.contains("quarantine") == true, "says where the original is: \(message ?? "nil")")
        XCTAssertFalse(message?.contains("were not changed") == true, "must not claim nothing changed: \(message ?? "nil")")
        XCTAssertFalse(message?.contains(".guardian_restore_quarantine/run") == true, "no raw path: \(message ?? "nil")")
    }

    // AGENTS-INVARIANT: 25
    @MainActor
    func testRestoreErrorIsStillShownAfterTheLibraryChangesMidRestore() async {
        let familyLibrary = URL(fileURLWithPath: "/Volumes/Photos/Family Library")
        let engine = MockGuardianEngine(scanReport: report([], libraryRoot: familyLibrary.path))
        engine.restoreError = GuardianRestoreExecutorError.rollbackFailed(
            relativePath: "2024/a.jpg",
            quarantinePath: "/x"
        )
        let restoreStarted = expectation(description: "restore started")
        let releaseRestore = AsyncStream<Void>.makeStream()
        engine.onRestoreStarted = {
            restoreStarted.fulfill()
            for await _ in releaseRestore.stream { break }
        }
        let store = GuardianStore(engine: engine, schedulePersistence: InMemorySchedulePersistence())
        store.configure(libraryIdentity: identity, libraryURL: familyLibrary)
        await store.scan()

        let restoreTask = Task { @MainActor in
            await store.runRestore(context: self.restoreContext(libraryURL: familyLibrary))
        }
        await fulfillment(of: [restoreStarted], timeout: 2.0)

        // The user switches the Organize destination while the restore is running.
        store.syncLibraryRoot(URL(fileURLWithPath: "/Volumes/Other"))
        XCTAssertNil(store.report)

        releaseRestore.continuation.yield(())
        releaseRestore.continuation.finish()
        await restoreTask.value

        let message = store.statusMessage ?? ""
        XCTAssertTrue(message.contains("Family Library"), "names the library the restore ran on: \(message)")
        XCTAssertTrue(message.contains("2024/a.jpg"), "names the file left in quarantine: \(message)")
        XCTAssertNil(store.report, "the late failure must not bring back the old library's report")
        XCTAssertEqual(engine.scanCount, 1, "no re-scan for a library that is no longer active")
    }

    @MainActor
    func testRestoreErrorAfterTheLibraryChangesNamesTheLibraryForOtherErrorsToo() async {
        let familyLibrary = URL(fileURLWithPath: "/Volumes/Photos/Family Library")
        let engine = MockGuardianEngine(scanReport: report([], libraryRoot: familyLibrary.path))
        engine.restoreError = GuardianStoreTestError.boom
        let restoreStarted = expectation(description: "restore started")
        let releaseRestore = AsyncStream<Void>.makeStream()
        engine.onRestoreStarted = {
            restoreStarted.fulfill()
            for await _ in releaseRestore.stream { break }
        }
        let store = GuardianStore(engine: engine, schedulePersistence: InMemorySchedulePersistence())
        store.configure(libraryIdentity: identity, libraryURL: familyLibrary)
        await store.scan()

        let restoreTask = Task { @MainActor in
            await store.runRestore(context: self.restoreContext(libraryURL: familyLibrary))
        }
        await fulfillment(of: [restoreStarted], timeout: 2.0)
        store.syncLibraryRoot(URL(fileURLWithPath: "/Volumes/Other"))
        releaseRestore.continuation.yield(())
        releaseRestore.continuation.finish()
        await restoreTask.value

        XCTAssertTrue(store.statusMessage?.contains("Family Library") == true, "got \(store.statusMessage ?? "nil")")
    }

    func testSameRootComparesPathsWithoutResolvingThemOnDisk() throws {
        // Lexically equal spellings are the same root.
        XCTAssertTrue(GuardianStore.sameRoot(URL(fileURLWithPath: "/lib/A/"), URL(fileURLWithPath: "/lib/./A")))
        XCTAssertTrue(GuardianStore.sameRoot(URL(fileURLWithPath: "/lib/x/../A"), URL(fileURLWithPath: "/lib/A")))
        XCTAssertFalse(GuardianStore.sameRoot(URL(fileURLWithPath: "/lib/A"), URL(fileURLWithPath: "/lib/AB")))

        // A symlink alias is not followed: comparing must never touch the disk, which
        // could stall the main actor on an offline network share. Treating an alias
        // as a different root only clears state or refuses an action.
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("GuardianSameRoot-\(UUID().uuidString)", isDirectory: true)
        let real = tmp.appendingPathComponent("real", isDirectory: true)
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let alias = tmp.appendingPathComponent("alias", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: real)
        XCTAssertFalse(GuardianStore.sameRoot(alias, real))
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
    func testScanIsRefusedWhileTrustAcceptanceIsInFlight() async {
        let initialReport = GuardianIntegrityReport(
            libraryRoot: libraryURL.path,
            findings: [finding("a.jpg", .new, observed: FileIdentity(size: 1, digest: "x"))]
        )
        let engine = MockGuardianEngine(scanReport: initialReport)
        let store = GuardianStore(engine: engine, schedulePersistence: InMemorySchedulePersistence())
        store.configure(libraryIdentity: identity, libraryURL: libraryURL)
        await store.scan()
        XCTAssertEqual(engine.scanCount, 1)

        let acceptStarted = expectation(description: "accept started")
        let releaseAccept = AsyncStream<Void>.makeStream()
        engine.onAcceptStarted = {
            acceptStarted.fulfill()
            for await _ in releaseAccept.stream { break }
        }

        store.toggleTrustSelection("a.jpg")
        let acceptTask = Task { @MainActor in
            await store.acceptSelectedTrust()
        }
        await fulfillment(of: [acceptStarted], timeout: 2.0)

        // A scan started while the trust write is in flight could load the manifest
        // before the write and upsert the file back to unprotected.
        await store.scan()
        let ran = await store.runDueScrubIfNeeded(interval: 3_600, autoScrubEnabled: true, now: Date.distantFuture)
        XCTAssertFalse(ran)
        XCTAssertEqual(engine.scanCount, 1, "no scan may start while trust acceptance is in flight")

        releaseAccept.continuation.yield(())
        releaseAccept.continuation.finish()
        await acceptTask.value

        XCTAssertEqual(engine.acceptedPaths, ["a.jpg"])
        XCTAssertEqual(engine.scanCount, 2, "the post-accept rescan still runs")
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

    // AGENTS-INVARIANT: 23
    func testSwiftGuardianEngineCancelledScanDoesNotMutateManifestAndAcceptAfterChangeSurvivesRace() async throws {
        let sandbox = FileManager.default.temporaryDirectory
            .appendingPathComponent("SwiftGuardianCancelAndChangedRace-\(UUID().uuidString)", isDirectory: true)
        let library = sandbox.appendingPathComponent("library", isDirectory: true)
        let stateRoot = sandbox.appendingPathComponent("state", isDirectory: true)
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: stateRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: sandbox) }

        let fileURL = library.appendingPathComponent("a.jpg")
        try Data("v1".utf8).write(to: fileURL)

        let id = GuardianLibraryIdentity(libraryUUID: "cancel-race-lib")
        let baseEngine = SwiftGuardianEngine { identity in
            stateRoot.appendingPathComponent(identity.libraryUUID, isDirectory: true)
        }

        // Negative 1: scan cancelled during probe throws CancellationError and never writes manifest rows.
        do {
            _ = try await baseEngine.scan(libraryURL: library, libraryIdentity: id, isCancelled: { true })
            XCTFail("expected CancellationError when scan is cancelled during probe")
        } catch is CancellationError {
            // Expected
        }
        let manifestURL = stateRoot.appendingPathComponent(id.libraryUUID).appendingPathComponent("manifest.db")
        let storeAfterProbeCancel = try GuardianManifestStore(url: manifestURL, libraryIdentity: id)
        XCTAssertTrue(try storeAfterProbeCancel.loadKeyed().isEmpty, "cancelled scan must not write manifest upserts")
        storeAfterProbeCancel.close()

        // Negative 2: scan cancelled right after probe completes still skips manifest upserts.
        final class LateCancelFlag: @unchecked Sendable {
            let lock = NSLock()
            var cancelled = false
            func cancel() { lock.lock(); cancelled = true; lock.unlock() }
            func isCancelled() -> Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
        }
        let lateCancel = LateCancelFlag()
        var lateCancelEngine = baseEngine
        lateCancelEngine.onAfterProbeBeforeManifestRead = {
            lateCancel.cancel()
        }
        _ = try await lateCancelEngine.scan(libraryURL: library, libraryIdentity: id, isCancelled: { lateCancel.isCancelled() })
        let storeAfterLateCancel = try GuardianManifestStore(url: manifestURL, libraryIdentity: id)
        XCTAssertTrue(try storeAfterLateCancel.loadKeyed().isEmpty, "late-cancelled scan must not write manifest upserts")
        storeAfterLateCancel.close()

        // Positive: scan -> accept v1 -> modify to v2 -> scan marks changedPendingReview ->
        // concurrent accept of v2 during next scan's probe must stay `.trusted` (not demoted back).
        let scan1 = try await baseEngine.scan(libraryURL: library, libraryIdentity: id, isCancelled: { false })
        try await baseEngine.acceptTrust(relativePaths: ["a.jpg"], report: scan1.report, libraryIdentity: id)
        try Data("v2-edited".utf8).write(to: fileURL)
        let scan2 = try await baseEngine.scan(libraryURL: library, libraryIdentity: id, isCancelled: { false })
        XCTAssertEqual(scan2.report.findings.first?.trustState, .changedPendingReview)

        var racingEngine = baseEngine
        racingEngine.onAfterProbeBeforeManifestRead = {
            try await baseEngine.acceptTrust(relativePaths: ["a.jpg"], report: scan2.report, libraryIdentity: id)
        }
        let scan3 = try await racingEngine.scan(libraryURL: library, libraryIdentity: id, isCancelled: { false })
        XCTAssertEqual(scan3.report.findings.first?.status, .verified)
        XCTAssertEqual(scan3.report.findings.first?.trustState, .trusted)
    }

    // AGENTS-INVARIANT: 24
    // AGENTS-INVARIANT: 25
    @MainActor
    func testPrepareRestoreAndRunMirrorRefuseMismatchedLibraryRootReport() async {
        let trusted = FileIdentity(size: 10, digest: "good")
        let libA = URL(fileURLWithPath: "/lib/A")
        let libB = URL(fileURLWithPath: "/lib/B")
        let mirror = URL(fileURLWithPath: "/mir/A")
        let engine = MockGuardianEngine(scanReport: report([
            finding("a.jpg", .corrupt, expected: trusted, observed: FileIdentity(size: 10, digest: "rot")),
        ], libraryRoot: libA.path))
        let store = GuardianStore(engine: engine, schedulePersistence: InMemorySchedulePersistence())
        store.configure(libraryIdentity: identity, libraryURL: libA)
        await store.scan()
        XCTAssertEqual(store.report?.libraryRoot, libA.path)

        // Negative: prepareRestore targeting Library B with Library A's report must refuse and clear stale state.
        await store.prepareRestore(libraryURL: libB, mirrorURL: mirror)
        XCTAssertEqual(engine.planRestoreCount, 0)
        XCTAssertNil(store.restorePlan)
        XCTAssertNil(store.report)

        // Re-scan Library A, then test runMirror targeting Library B.
        store.configure(libraryIdentity: identity, libraryURL: libA)
        await store.scan()
        let bookmark = FolderBookmark(key: "k", path: libB.path, data: Data())
        let mirrorContext = GuardianMirrorContext(
            libraryIdentity: identity, libraryURL: libB, libraryBookmark: bookmark,
            mirrorURL: mirror, mirrorBookmark: bookmark
        )
        await store.runMirror(context: mirrorContext)
        XCTAssertEqual(engine.planMirrorCount, 0)
        XCTAssertEqual(engine.runMirrorCount, 0)
        XCTAssertNil(store.report)
    }

    // AGENTS-INVARIANT: 23
    @MainActor
    func testScheduledScrubSupersededByConfigureDiscardsResultAndDoesNotSaveSchedule() async {
        let reportA = GuardianIntegrityReport(
            libraryRoot: "/lib/A",
            findings: [finding("a.jpg", .verified)]
        )
        let engine = MockGuardianEngine(scanReport: reportA)
        let persistence = InMemorySchedulePersistence()
        let scanStarted = expectation(description: "scheduled scrub started")
        let releaseScan = AsyncStream<Void>.makeStream()
        engine.onScanStarted = { _ in
            scanStarted.fulfill()
            for await _ in releaseScan.stream { break }
        }

        let store = GuardianStore(engine: engine, schedulePersistence: persistence)
        store.configure(libraryIdentity: GuardianLibraryIdentity(libraryUUID: "lib-a"), libraryURL: URL(fileURLWithPath: "/lib/A"))

        let scrubTask = Task { @MainActor in
            await store.runDueScrubIfNeeded(interval: 3_600, autoScrubEnabled: true, now: Date(timeIntervalSince1970: 2_000_000))
        }
        await fulfillment(of: [scanStarted], timeout: 2.0)

        store.configure(libraryIdentity: GuardianLibraryIdentity(libraryUUID: "lib-b"), libraryURL: URL(fileURLWithPath: "/lib/B"))
        releaseScan.continuation.yield(())
        releaseScan.continuation.finish()
        let ran = await scrubTask.value

        XCTAssertFalse(ran)
        XCTAssertNil(store.report)
        XCTAssertEqual(persistence.saveCount, 0, "superseded scheduled scrub must not overwrite the new library's schedule")
    }

    // AGENTS-INVARIANT: 23
    @MainActor
    func testExplicitCancelScanPreservesPriorReportAndAllowsSubsequentAcceptTrust() async {
        let cleanReport = report([finding("a.jpg", .new, observed: FileIdentity(size: 1, digest: "x"))])
        let engine = MockGuardianEngine(scanReport: cleanReport)
        let store = GuardianStore(engine: engine, schedulePersistence: InMemorySchedulePersistence())
        store.configure(libraryIdentity: identity, libraryURL: libraryURL)
        await store.scan()
        XCTAssertEqual(store.report, cleanReport)

        let scanStarted = expectation(description: "rescan started")
        let releaseScan = AsyncStream<Void>.makeStream()
        engine.scanReport = report([finding("partial.jpg", .unreadable)], partial: true)
        engine.onScanStarted = { _ in
            scanStarted.fulfill()
            for await _ in releaseScan.stream { break }
        }

        let scanTask = Task { @MainActor in await store.scan() }
        await fulfillment(of: [scanStarted], timeout: 2.0)
        store.cancelScan()
        releaseScan.continuation.yield(())
        releaseScan.continuation.finish()
        await scanTask.value

        // Cancelled rescan must not overwrite the existing report.
        XCTAssertEqual(store.report, cleanReport)
        XCTAssertFalse(store.isScanning)

        // Positive: once the scan ends, accepting trust proceeds normally.
        engine.onScanStarted = nil
        engine.scanReport = report([finding("a.jpg", .verified)])
        store.toggleTrustSelection("a.jpg")
        await store.acceptSelectedTrust()
        XCTAssertEqual(engine.acceptedPaths, ["a.jpg"])
        XCTAssertEqual(store.report?.findings.first?.status, .verified)
    }

    // AGENTS-INVARIANT: 25
    func testSwiftGuardianEngineRecoverInterruptedRestoresEndToEnd() async throws {
        let sandbox = FileManager.default.temporaryDirectory
            .appendingPathComponent("SwiftGuardianRecoverE2E-\(UUID().uuidString)", isDirectory: true)
        let library = sandbox.appendingPathComponent("library", isDirectory: true)
        let mirror = sandbox.appendingPathComponent("mirror", isDirectory: true)
        let stateRoot = sandbox.appendingPathComponent("state", isDirectory: true)
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: mirror, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: stateRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: sandbox) }

        let id = GuardianLibraryIdentity(libraryUUID: "recover-e2e")
        let stateDir = stateRoot.appendingPathComponent(id.libraryUUID, isDirectory: true)
        let relative = "a.jpg"
        try Data("rotten".utf8).write(to: library.appendingPathComponent(relative))
        try Data("good".utf8).write(to: mirror.appendingPathComponent(relative))
        let hasher = FileIdentityHasher()
        let trusted = try hasher.hashIdentity(at: mirror.appendingPathComponent(relative))
        let rotten = try hasher.hashIdentity(at: library.appendingPathComponent(relative))

        struct SimulatedCrash: Error {}
        let restorePlan = GuardianRestorePlan(
            libraryRoot: library.path,
            mirrorRoot: mirror.path,
            restorable: [GuardianRestoreAction(
                relativePath: relative,
                trustedIdentity: trusted,
                reason: .primaryCorrupt,
                expectedCurrentPrimaryIdentity: rotten
            )],
            blocked: []
        )
        XCTAssertThrowsError(
            try GuardianRestoreExecutor().execute(
                plan: restorePlan,
                selectedPaths: [relative],
                libraryRoot: library,
                mirrorRoot: mirror,
                stateDirectory: stateDir,
                afterState: { state, _ in if state == .originalQuarantined { throw SimulatedCrash() } }
            )
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: library.appendingPathComponent(relative).path))

        let engine = SwiftGuardianEngine { identity in
            stateRoot.appendingPathComponent(identity.libraryUUID, isDirectory: true)
        }
        let recovered = try await engine.recoverInterruptedRestores(libraryURL: library, libraryIdentity: id)
        XCTAssertEqual(recovered, [relative])
        XCTAssertEqual(try Data(contentsOf: library.appendingPathComponent(relative)), Data("rotten".utf8))
    }
}
