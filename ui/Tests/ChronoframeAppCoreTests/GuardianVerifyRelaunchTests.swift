#if canImport(ChronoframeCore)
import ChronoframeCore
#endif
import Foundation
import XCTest
@testable import ChronoframeAppCore

/// What Verify shows about the last check after a relaunch, read from the records a
/// real engine wrote (chronoframe-planning#136).
@MainActor
final class GuardianVerifyRelaunchTests: XCTestCase {
    private var rootURL: URL!
    private var libraryURL: URL!
    private var stateURL: URL!

    private let identity = GuardianLibraryIdentity(libraryUUID: "verify-relaunch")
    private let t0 = Date(timeIntervalSince1970: 1_700_000_000)
    private let t1 = Date(timeIntervalSince1970: 1_700_100_000)

    override func setUp() async throws {
        rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("GuardianVerifyRelaunchTests-\(UUID().uuidString)", isDirectory: true)
        libraryURL = rootURL.appendingPathComponent("library", isDirectory: true)
        stateURL = rootURL.appendingPathComponent("state", isDirectory: true)
        try FileManager.default.createDirectory(at: libraryURL, withIntermediateDirectories: true)
        for (name, text) in [("a.jpg", "alpha-bytes"), ("b.jpg", "bravo-bytes"), ("c.jpg", "charlie-bytes")] {
            try Data(text.utf8).write(to: libraryURL.appendingPathComponent(name))
        }
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: rootURL)
    }

    private func engine(at date: Date) -> SwiftGuardianVerifyEngine {
        let state = stateURL!
        return SwiftGuardianVerifyEngine(
            probe: GuardianLibraryProbe(),
            receiptReader: GuardianVerifyReceiptReader(),
            clock: { date },
            stateDirectory: { _ in state }
        )
    }

    private func check(at date: Date) async throws -> GuardianVerifyOutcome {
        try await engine(at: date).verify(libraryURL: libraryURL, libraryIdentity: identity, isCancelled: { false })
    }

    private func checkAndTrack() async throws {
        let outcome = try await check(at: t0)
        _ = try await engine(at: t0).startTracking(libraryURL: libraryURL, outcome: outcome, libraryIdentity: identity)
    }

    /// A store as the app builds it after a relaunch: only the records are left.
    private func relaunchedStore() -> GuardianVerifyStore {
        let state = stateURL!
        let store = GuardianVerifyStore(
            engine: engine(at: t1),
            schedulePersistence: GuardianVerifyFileSchedulePersistence(stateDirectory: { _ in state })
        )
        store.configure(libraryIdentity: identity, libraryURL: libraryURL)
        return store
    }

    /// Every file under `root` with its bytes and modification date. SQLite's shared
    /// memory index is left out: reading a database may touch it.
    private func snapshot(of root: URL) throws -> [String: String] {
        var result: [String: String] = [:]
        for path in try FileManager.default.subpathsOfDirectory(atPath: root.path) where !path.hasSuffix("-shm") {
            let url = root.appendingPathComponent(path)
            let modified = try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
            let bytes = (try? Data(contentsOf: url))?.base64EncodedString() ?? "folder"
            result[path] = "\(modified?.timeIntervalSince1970 ?? 0) \(bytes)"
        }
        return result
    }

    // AGENTS-INVARIANT: 33
    func testRelaunchShowsTheLastCheckAndTheOpenChangesWithoutWriting() async throws {
        try await checkAndTrack()
        try Data("alpha-BYTES".utf8).write(to: libraryURL.appendingPathComponent("a.jpg"))
        try FileManager.default.removeItem(at: libraryURL.appendingPathComponent("b.jpg"))
        _ = try await check(at: t1)

        let store = relaunchedStore()
        XCTAssertNil(store.lastCheck, "configuring reads nothing from the records")
        let library = try snapshot(of: libraryURL)
        let records = try snapshot(of: stateURL)

        await store.loadLastCheck()

        XCTAssertEqual(store.lastCheck, GuardianVerifyStoredCheck(
            checkedAt: t1, changed: 1, missing: 1, awaitingReview: 0, isCompleteCheckDate: false
        ))
        XCTAssertNil(store.outcome, "nothing is rebuilt as if the folder had been checked")
        XCTAssertFalse(store.canStartTracking)
        XCTAssertEqual(try snapshot(of: libraryURL), library)
        XCTAssertEqual(try snapshot(of: stateURL), records)
    }

    func testRelaunchAfterACleanCheckHasNoOpenChanges() async throws {
        try await checkAndTrack()
        _ = try await check(at: t1)

        let store = relaunchedStore()
        await store.loadLastCheck()

        XCTAssertEqual(store.lastCheck, GuardianVerifyStoredCheck(
            checkedAt: t1, changed: 0, missing: 0, awaitingReview: 0, isCompleteCheckDate: false
        ))
    }

    /// A folder nobody started tracking has no stored check to speak of, and looking
    /// for one creates no record.
    func testRelaunchShowsNothingForAFolderWithoutARecord() async throws {
        let fresh = relaunchedStore()
        await fresh.loadLastCheck()
        XCTAssertNil(fresh.lastCheck)
        XCTAssertFalse(FileManager.default.fileExists(atPath: stateURL.path))

        _ = try await check(at: t0)
        let untracked = relaunchedStore()
        await untracked.loadLastCheck()
        XCTAssertNil(untracked.lastCheck)
    }

    /// The manifest keeps a restored file pending (INV-23), but it isn't
    /// waiting on the person: the last check found it matching again.
    func testARestoredFileIsNotCountedAsWaiting() async throws {
        try await checkAndTrack()
        let file = libraryURL.appendingPathComponent("a.jpg")
        try Data("alpha-BYTES".utf8).write(to: file)
        _ = try await check(at: t1)
        try Data("alpha-bytes".utf8).write(to: file)
        _ = try await check(at: t1.addingTimeInterval(1000))
        // The app records the success a moment after the check itself.
        GuardianVerifyFileSchedulePersistence(stateDirectory: { [stateURL] _ in stateURL! })
            .save(GuardianScheduleState(lastSucceededAt: t1.addingTimeInterval(1001)), for: identity)
        let records = try snapshot(of: stateURL)

        let store = relaunchedStore()
        await store.loadLastCheck()

        XCTAssertEqual(store.lastCheck?.awaitingReview, 0)
        XCTAssertEqual(store.lastCheck?.changed, 0)
        XCTAssertEqual(try snapshot(of: stateURL), records)
    }

    /// A check that couldn't read a folder says nothing about its files, so the
    /// date shown is the last complete check's, or the note says what is left out.
    func testRelaunchDoesNotPassAnIncompleteCheckOffAsTheLastCheck() async throws {
        let sub = libraryURL.appendingPathComponent("sub", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        try Data("delta-bytes".utf8).write(to: sub.appendingPathComponent("d.jpg"))
        try await checkAndTrack()
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: sub.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: sub.path) }
        let partial = try await check(at: t1)
        XCTAssertFalse(partial.summary.isComplete)

        let unrecorded = relaunchedStore()
        await unrecorded.loadLastCheck()
        XCTAssertEqual(unrecorded.lastCheck?.checkedAt, t1)
        XCTAssertEqual(unrecorded.lastCheck?.isCompleteCheckDate, false)

        GuardianVerifyFileSchedulePersistence(stateDirectory: { [stateURL] _ in stateURL! })
            .save(GuardianScheduleState(lastSucceededAt: t0), for: identity)
        let recorded = relaunchedStore()
        await recorded.loadLastCheck()
        XCTAssertEqual(recorded.lastCheck?.checkedAt, t0)
        XCTAssertEqual(recorded.lastCheck?.isCompleteCheckDate, true)
    }

    /// Switching folders drops the previous folder's stored check.
    func testSwitchingFolderDropsTheStoredCheck() async throws {
        try await checkAndTrack()
        let store = relaunchedStore()
        await store.loadLastCheck()
        XCTAssertNotNil(store.lastCheck)

        store.configure(
            libraryIdentity: GuardianLibraryIdentity(libraryUUID: "another"),
            libraryURL: rootURL.appendingPathComponent("another", isDirectory: true)
        )

        XCTAssertNil(store.lastCheck)
    }

    /// Files held back when tracking started have no recorded finding yet, but they
    /// are still waiting.
    func testPendingEntriesWithoutAFindingAreStillCounted() {
        func entry(_ path: String, _ state: GuardianTrustState) -> GuardianManifestEntry {
            GuardianManifestEntry(
                relativePath: path, size: 1, modificationTime: 1, digest: "d",
                trustState: state, firstObservedAt: t0, lastVerifiedAt: state == .trusted ? t1 : nil
            )
        }
        let stored = GuardianVerifyStoredCheck(
            entries: [entry("a.jpg", .trusted), entry("b.jpg", .changedPendingReview)],
            changeLog: GuardianVerifyChangeLog(),
            lastSucceededAt: nil
        )
        XCTAssertEqual(stored, GuardianVerifyStoredCheck(
            checkedAt: t1, changed: 0, missing: 0, awaitingReview: 1, isCompleteCheckDate: false
        ))
    }

    /// When the change log is missing or unreadable on a single-file (or all-changed)
    /// folder, pending entries still fail closed into `awaitingReview`.
    func testMissingOrUnreadableChangeLogKeepsPendingFindingsVisibleOnSingleFileLibrary() async throws {
        // Leave only a single tracked file in the library.
        try FileManager.default.removeItem(at: libraryURL.appendingPathComponent("b.jpg"))
        try FileManager.default.removeItem(at: libraryURL.appendingPathComponent("c.jpg"))
        try await checkAndTrack()
        try Data("alpha-CHANGED".utf8).write(to: libraryURL.appendingPathComponent("a.jpg"))
        _ = try await check(at: t1)

        // Simulate missing/unreadable verify_changes.json.
        try FileManager.default.removeItem(at: stateURL.appendingPathComponent("verify_changes.json"))

        let store = relaunchedStore()
        await store.loadLastCheck()

        XCTAssertEqual(store.lastCheck?.awaitingReview, 1)
        XCTAssertEqual(store.lastCheck?.changed, 0)
    }

    /// A restored file stays clear even if a later action verifies another file at a newer time.
    func testRestoredFileStaysClearAfterAnotherFileIsTrackedLater() async throws {
        try await checkAndTrack()
        let file = libraryURL.appendingPathComponent("a.jpg")
        try Data("alpha-BYTES".utf8).write(to: file)
        _ = try await check(at: t1)
        try Data("alpha-bytes".utf8).write(to: file)
        _ = try await check(at: t1.addingTimeInterval(60))

        // Add and track a new file later, advancing the manifest's newest lastVerifiedAt.
        try Data("delta-bytes".utf8).write(to: libraryURL.appendingPathComponent("d.jpg"))
        let later = t1.addingTimeInterval(3_600)
        let outcome = try await check(at: later)
        _ = try await engine(at: later).startTracking(
            libraryURL: libraryURL,
            outcome: outcome,
            libraryIdentity: identity
        )

        let store = relaunchedStore()
        await store.loadLastCheck()

        XCTAssertEqual(store.lastCheck?.awaitingReview, 0)
        XCTAssertEqual(store.lastCheck?.changed, 0)
    }
}
