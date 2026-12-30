import Darwin
import Foundation
import XCTest
@testable import ChronoframeAppCore
@testable import ChronoframeCore

/// A mutable clock the engine reads through a `@Sendable` closure.
private final class VerifyTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ date: Date) { current = date }

    var now: Date {
        get { lock.lock(); defer { lock.unlock() }; return current }
        set { lock.lock(); defer { lock.unlock() }; current = newValue }
    }
}

/// A cancellation token that turns true on call number `after + 1`.
private final class CountingCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    private let after: Int

    init(after: Int) { self.after = after }

    var calls: Int { lock.lock(); defer { lock.unlock() }; return count }

    func check() -> Bool {
        lock.lock(); defer { lock.unlock() }
        count += 1
        return count > after
    }
}

class SwiftGuardianVerifyEngineTests: XCTestCase {
    private var rootURL: URL!
    private var libraryURL: URL!
    private var stateURL: URL!
    private var clock: VerifyTestClock!
    private var engine: SwiftGuardianVerifyEngine!
    private var restoredPermissions: [URL] = []

    private let identity = GuardianLibraryIdentity(libraryUUID: "verify-engine-test")
    private let fixedMTime = Date(timeIntervalSince1970: 1_600_000_000)
    private let t0 = Date(timeIntervalSince1970: 1_700_000_000)
    private let t1 = Date(timeIntervalSince1970: 1_700_100_000)
    private let t2 = Date(timeIntervalSince1970: 1_700_200_000)
    private let t3 = Date(timeIntervalSince1970: 1_700_300_000)

    override func setUpWithError() throws {
        try super.setUpWithError()
        rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("SwiftGuardianVerifyEngineTests-\(UUID().uuidString)", isDirectory: true)
        libraryURL = rootURL.appendingPathComponent("library", isDirectory: true)
        stateURL = rootURL.appendingPathComponent("state", isDirectory: true)
        try FileManager.default.createDirectory(at: libraryURL, withIntermediateDirectories: true)
        clock = VerifyTestClock(t0)
        engine = makeEngine(stateDirectory: stateURL)
    }

    override func tearDownWithError() throws {
        for url in restoredPermissions {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }
        restoredPermissions = []
        if let rootURL {
            try? FileManager.default.removeItem(at: rootURL)
        }
        engine = nil
        clock = nil
        rootURL = nil
        libraryURL = nil
        stateURL = nil
        try super.tearDownWithError()
    }

    // MARK: - Helpers

    private func makeEngine(stateDirectory: URL) -> SwiftGuardianVerifyEngine {
        let clock = self.clock!
        return SwiftGuardianVerifyEngine(
            probe: GuardianLibraryProbe(),
            receiptReader: GuardianVerifyReceiptReader(),
            clock: { clock.now },
            stateDirectory: { _ in stateDirectory }
        )
    }

    @discardableResult
    private func writeFile(_ relativePath: String, _ text: String, in root: URL? = nil) throws -> URL {
        let url = (root ?? libraryURL).appendingPathComponent(relativePath)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: fixedMTime], ofItemAtPath: url.path)
        return url
    }

    private func standardLibrary() throws {
        try writeFile("a.jpg", "alpha-bytes")
        try writeFile("b.jpg", "bravo-bytes")
        try writeFile("sub/c.jpg", "charlie-bytes")
    }

    /// Same size, same modification date, different bytes: silent corruption.
    private func flipByte(_ relativePath: String, to replacement: String) throws {
        try writeFile(relativePath, replacement)
    }

    private func verify(isCancelled: @escaping @Sendable () -> Bool = { false }) async throws -> GuardianVerifyOutcome {
        try await engine.verify(libraryURL: libraryURL, libraryIdentity: identity, isCancelled: isCancelled)
    }

    private func loadManifest() throws -> [String: GuardianManifestEntry] {
        let store = try GuardianManifestStore(
            url: stateURL.appendingPathComponent("manifest.db"),
            libraryIdentity: identity
        )
        defer { store.close() }
        return try store.loadKeyed()
    }

    private func loadChangeLog() throws -> GuardianVerifyChangeLog {
        let data = try Data(contentsOf: stateURL.appendingPathComponent("verify_changes.json"))
        return try JSONDecoder().decode(GuardianVerifyChangeLog.self, from: data)
    }

    private func writeReceipt(
        named name: String = "audit_receipt_20260101_000000.json",
        transfers: [(dest: URL, hash: String)],
        status: String? = "COMPLETED",
        schemaVersion: Int? = 3,
        timestamp: String? = nil
    ) throws {
        let logs = libraryURL.appendingPathComponent(".organize_logs", isDirectory: true)
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        var object: [String: Any] = [
            "transfers": transfers.map { ["source": "/src/x", "dest": $0.dest.path, "hash": $0.hash] },
        ]
        if let status { object["status"] = status }
        if let timestamp { object["timestamp"] = timestamp }
        if let schemaVersion { object["schemaVersion"] = schemaVersion }
        try JSONSerialization.data(withJSONObject: object).write(to: logs.appendingPathComponent(name))
    }

    private func identityRawValue(of relativePath: String) throws -> String {
        try FileIdentityHasher().hashIdentity(at: libraryURL.appendingPathComponent(relativePath)).rawValue
    }

    private struct FileState: Equatable {
        let isDirectory: Bool
        let size: Int
        let modificationTime: TimeInterval
        let content: Data?
    }

    /// Recursive listing with sizes, mtimes and full contents (the fixtures are tiny).
    private func snapshot(of root: URL) throws -> [String: FileState] {
        var result: [String: FileState] = [:]
        let enumerator = try XCTUnwrap(FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: nil,
            options: []
        ))
        func state(of url: URL) throws -> FileState {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            let isDirectory = (attributes[.type] as? FileAttributeType) == .typeDirectory
            return FileState(
                isDirectory: isDirectory,
                size: (attributes[.size] as? NSNumber)?.intValue ?? -1,
                modificationTime: (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? -1,
                content: isDirectory ? nil : try Data(contentsOf: url)
            )
        }
        result["<root>"] = try state(of: root)
        for case let url as URL in enumerator {
            result[url.path.replacingOccurrences(of: root.path, with: "")] = try state(of: url)
        }
        return result
    }

    // MARK: - Fresh folder and tracking

    func testFirstVerifyOfFreshFolderReportsAllNotTracked() async throws {
        try standardLibrary()

        let outcome = try await verify()

        XCTAssertEqual(outcome.summary.notTracked, 3)
        XCTAssertEqual(outcome.summary.changed, 0)
        XCTAssertEqual(outcome.summary.missing, 0)
        XCTAssertEqual(outcome.summary.unchanged, 0)
        XCTAssertTrue(outcome.summary.isComplete)
        XCTAssertEqual(outcome.summary.checkedAt, t0)
        XCTAssertEqual(outcome.rows.map(\.kind), [.notTracked, .notTracked, .notTracked])
        XCTAssertEqual(outcome.baseline.startTrackingPaths, ["a.jpg", "b.jpg", "sub/c.jpg"])
        XCTAssertEqual(outcome.receiptMatchCount, 0)
        let manifest = try loadManifest()
        XCTAssertEqual(manifest.count, 3)
        XCTAssertTrue(manifest.values.allSatisfy { $0.trustState == .unprotected })
    }

    func testStartTrackingSeedsReceiptMatchesThenAcceptsTheRest() async throws {
        try standardLibrary()
        try writeReceipt(transfers: [
            (libraryURL.appendingPathComponent("a.jpg"), try identityRawValue(of: "a.jpg")),
            // A receipt that disagrees with the bytes on disk is never trusted as today:
            // the file is recorded from its receipt and held for review (INV-33).
            (libraryURL.appendingPathComponent("b.jpg"), "999_deadbeef"),
        ])

        let outcome = try await verify()
        XCTAssertEqual(outcome.receiptMatchCount, 1)
        XCTAssertEqual(outcome.receiptMismatchCount, 1)

        clock.now = t1
        let result = try await engine.startTracking(libraryURL: libraryURL, outcome: outcome, libraryIdentity: identity)

        XCTAssertEqual(result.trackedFromReceipts, 1)
        XCTAssertEqual(result.trackedAsToday, 1)
        XCTAssertEqual(result.receiptMismatches, 1)
        XCTAssertEqual(result.heldForReview, 0)
        XCTAssertEqual(result.alreadyTracked, 0)
        XCTAssertEqual(result.totalTracked, 3)
        XCTAssertEqual(result.trackedAt, t1)
        let manifest = try loadManifest()
        XCTAssertEqual(manifest["a.jpg"]?.trustState, .trusted)
        XCTAssertEqual(manifest["a.jpg"]?.provenance, .verifiedTransfer)
        XCTAssertEqual(manifest["b.jpg"]?.trustState, .changedPendingReview)
        XCTAssertEqual(manifest["b.jpg"]?.digest, "deadbeef")
        XCTAssertEqual(manifest["b.jpg"]?.size, 999)
        XCTAssertEqual(manifest["sub/c.jpg"]?.trustState, .trusted)
        XCTAssertEqual(manifest["sub/c.jpg"]?.provenance, .userAccepted)

        clock.now = t2
        let after = try await verify()
        XCTAssertEqual(after.summary.unchanged, 2)
        XCTAssertEqual(after.rows.map(\.relativePath), ["b.jpg"])
        XCTAssertEqual(after.rows.first?.kind, .changed)
        XCTAssertEqual(after.rows.first?.status, .modified, "a different size reads as an edit")
    }

    // AGENTS-INVARIANT: 33
    func testStartTrackingNeverTrustsAFileThatNoLongerMatchesItsReceipt() async throws {
        try standardLibrary()
        // Organize copied a.jpg and recorded its verified hash; it then silently decayed
        // (same size, same modification date, different bytes) before Verify ever saw it.
        try writeReceipt(transfers: [
            (libraryURL.appendingPathComponent("a.jpg"), try identityRawValue(of: "a.jpg")),
        ])
        let receiptDigest = try XCTUnwrap(FileIdentity(rawValue: try identityRawValue(of: "a.jpg"))).digest
        try flipByte("a.jpg", to: "ALPHA-bytes")

        let outcome = try await verify()
        XCTAssertEqual(outcome.receiptMatchCount, 0)
        XCTAssertEqual(outcome.receiptMismatchCount, 1)
        XCTAssertTrue(outcome.baseline.startTrackingPaths.contains("a.jpg"))

        clock.now = t1
        let result = try await engine.startTracking(libraryURL: libraryURL, outcome: outcome, libraryIdentity: identity)
        XCTAssertEqual(result.receiptMismatches, 1)
        XCTAssertEqual(result.trackedFromReceipts, 0)
        XCTAssertEqual(result.trackedAsToday, 2)

        // The decayed bytes are never recorded as good: the receipt stays the baseline.
        let entry = try XCTUnwrap(try loadManifest()["a.jpg"])
        XCTAssertEqual(entry.digest, receiptDigest)
        XCTAssertEqual(entry.trustState, .changedPendingReview)
        XCTAssertNotEqual(entry.provenance, .userAccepted)

        // Every later check reports it as changed, as possible damage, until the user acts.
        for moment in [t2, t3] {
            clock.now = moment
            let check = try await verify()
            XCTAssertEqual(check.rows.map(\.relativePath), ["a.jpg"])
            XCTAssertEqual(check.rows.first?.kind, .changed)
            XCTAssertEqual(check.rows.first?.status, .corrupt)
            XCTAssertEqual(check.rows.first?.foundAt, t2, "found on the first check after tracking")
            XCTAssertEqual(check.summary.unchanged, 2)
        }

        // A second Start Tracking can't sweep it in either: it is no longer eligible.
        let again = try await verify()
        XCTAssertFalse(again.baseline.startTrackingPaths.contains("a.jpg"))
    }

    // AGENTS-INVARIANT: 33
    func testStartTrackingHoldsAFileChangedSinceAnAbortedOrLegacyReceipt() async throws {
        try standardLibrary()
        // An ABORTED run's listed transfers were copied and verified; a receipt with no
        // status (legacy shape) is accepted by Revert too. Both are provenance.
        let aIdentity = try identityRawValue(of: "a.jpg")
        let bIdentity = try identityRawValue(of: "b.jpg")
        try writeReceipt(
            named: "audit_receipt_20260101_000000.json",
            transfers: [(libraryURL.appendingPathComponent("a.jpg"), aIdentity)],
            status: "ABORTED"
        )
        try writeReceipt(
            named: "audit_receipt_20250101_000000.json",
            transfers: [(libraryURL.appendingPathComponent("b.jpg"), bIdentity)],
            status: nil,
            schemaVersion: nil
        )
        try flipByte("a.jpg", to: "ALPHA-bytes")
        try flipByte("b.jpg", to: "BRAVO-bytes")

        let outcome = try await verify()
        XCTAssertEqual(outcome.receiptMismatchCount, 2)

        clock.now = t1
        let result = try await engine.startTracking(libraryURL: libraryURL, outcome: outcome, libraryIdentity: identity)
        XCTAssertEqual(result.receiptMismatches, 2)
        XCTAssertEqual(result.trackedAsToday, 1)
        let manifest = try loadManifest()
        for path in ["a.jpg", "b.jpg"] {
            XCTAssertEqual(manifest[path]?.trustState, .changedPendingReview, path)
            XCTAssertNotEqual(manifest[path]?.provenance, .userAccepted, path)
        }
    }

    // AGENTS-INVARIANT: 33
    func testStartTrackingRefusesWhenLibraryMovesOrLogsCannotBeStatted() async throws {
        try standardLibrary()
        try writeReceipt(transfers: [
            (libraryURL.appendingPathComponent("a.jpg"), try identityRawValue(of: "a.jpg")),
        ])
        try flipByte("a.jpg", to: "ALPHA-bytes")

        let outcome = try await verify()
        XCTAssertEqual(outcome.receiptMismatchCount, 1)

        // 1. Folder is moved/disconnected before clicking Start Tracking.
        let movedURL = libraryURL.deletingLastPathComponent().appendingPathComponent("moved-library", isDirectory: true)
        try FileManager.default.moveItem(at: libraryURL, to: movedURL)
        defer {
            if FileManager.default.fileExists(atPath: movedURL.path),
               !FileManager.default.fileExists(atPath: libraryURL.path) {
                try? FileManager.default.moveItem(at: movedURL, to: libraryURL)
            }
        }

        do {
            _ = try await engine.startTracking(libraryURL: libraryURL, outcome: outcome, libraryIdentity: identity)
            XCTFail("Expected startTracking to refuse when the library folder is unavailable")
        } catch let error as GuardianVerifyEngineError {
            XCTAssertEqual(error, .folderUnavailable)
        }
        XCTAssertNotEqual(
            try loadManifest()["a.jpg"]?.trustState,
            .trusted,
            "Corrupt file must never be blessed as trusted when library folder is unavailable"
        )

        // 2. Folder exists, but lstat(.organize_logs) fails with EACCES.
        try FileManager.default.moveItem(at: movedURL, to: libraryURL)
        if geteuid() != 0 {
            XCTAssertEqual(chmod(libraryURL.path, 0o000), 0)
            defer { _ = chmod(libraryURL.path, 0o755) }
            do {
                _ = try await engine.startTracking(libraryURL: libraryURL, outcome: outcome, libraryIdentity: identity)
                XCTFail("Expected startTracking to refuse when .organize_logs cannot be statted")
            } catch let error as GuardianVerifyEngineError {
                XCTAssertEqual(error, .receiptsUnreadable)
            }
            XCTAssertNotEqual(
                try loadManifest()["a.jpg"]?.trustState,
                .trusted,
                "Corrupt file must never be blessed as trusted when .organize_logs fails lstat"
            )
        }
    }

    // AGENTS-INVARIANT: 33
    func testStartTrackingRefusesWhenAReceiptCannotBeRead() async throws {
        try standardLibrary()
        try writeReceipt(transfers: [(libraryURL.appendingPathComponent("a.jpg"), try identityRawValue(of: "a.jpg"))])
        let logs = libraryURL.appendingPathComponent(".organize_logs", isDirectory: true)
        try Data("{ not json".utf8).write(to: logs.appendingPathComponent("audit_receipt_20260102_000000.json"))
        try flipByte("a.jpg", to: "ALPHA-bytes")

        let outcome = try await verify()
        clock.now = t1
        do {
            _ = try await engine.startTracking(libraryURL: libraryURL, outcome: outcome, libraryIdentity: identity)
            XCTFail("an unreadable receipt must stop Start Tracking, not fall through to 'as it is today'")
        } catch let error as GuardianVerifyEngineError {
            XCTAssertEqual(error, .receiptsUnreadable)
        }
        XCTAssertTrue(try loadManifest().values.allSatisfy { $0.trustState == .unprotected })
    }

    // AGENTS-INVARIANT: 33
    func testStartTrackingRefusesWhenTheLogsFolderCannotBeRead() async throws {
        try standardLibrary()
        let elsewhere = rootURL.appendingPathComponent("elsewhere-logs", isDirectory: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: libraryURL.appendingPathComponent(".organize_logs"),
            withDestinationURL: elsewhere
        )
        let outcome = try await verify()
        do {
            _ = try await engine.startTracking(libraryURL: libraryURL, outcome: outcome, libraryIdentity: identity)
            XCTFail("an unreadable logs folder must stop Start Tracking")
        } catch let error as GuardianVerifyEngineError {
            XCTAssertEqual(error, .receiptsUnreadable)
        }
    }

    // AGENTS-INVARIANT: 33
    func testReceiptsStillApplyAfterTheFolderIsRenamedOrRemounted() async throws {
        try standardLibrary()
        // The receipts were written when the folder lived somewhere else, under another
        // name and case; their `dest` paths no longer start with the folder's own path.
        let old = URL(fileURLWithPath: "/Volumes/PHOTOS old", isDirectory: true)
        try writeReceipt(transfers: [
            (old.appendingPathComponent("a.jpg"), try identityRawValue(of: "a.jpg")),
            (old.appendingPathComponent("sub/c.jpg"), try identityRawValue(of: "sub/c.jpg")),
        ])
        try flipByte("a.jpg", to: "ALPHA-bytes")

        let outcome = try await verify()
        XCTAssertEqual(outcome.receiptMatchCount, 1, "sub/c.jpg still matches its receipt")
        XCTAssertEqual(outcome.receiptMismatchCount, 1, "a.jpg changed since it was copied")

        clock.now = t1
        let result = try await engine.startTracking(libraryURL: libraryURL, outcome: outcome, libraryIdentity: identity)
        XCTAssertEqual(result.receiptMismatches, 1)
        XCTAssertEqual(result.trackedFromReceipts, 1)
        XCTAssertEqual(result.trackedAsToday, 1)
        let manifest = try loadManifest()
        XCTAssertEqual(manifest["a.jpg"]?.trustState, .changedPendingReview)
        XCTAssertEqual(manifest["sub/c.jpg"]?.provenance, .verifiedTransfer)
    }

    // AGENTS-INVARIANT: 33
    func testStartTrackingRefusesWhenReceiptsMatchNothingInTheFolder() async throws {
        try standardLibrary()
        // Receipts exist, but none of their transfers can be placed under this folder.
        let elsewhere = URL(fileURLWithPath: "/Volumes/Somewhere", isDirectory: true)
        try writeReceipt(transfers: [(elsewhere.appendingPathComponent("2020/never-here.jpg"), "10_abc")])
        try flipByte("a.jpg", to: "ALPHA-bytes")

        let outcome = try await verify()
        clock.now = t1
        do {
            _ = try await engine.startTracking(libraryURL: libraryURL, outcome: outcome, libraryIdentity: identity)
            XCTFail("receipts that can't be placed in the folder are not 'no provenance'")
        } catch let error as GuardianVerifyEngineError {
            XCTAssertEqual(error, .receiptsDontMatchFolder)
        }
        XCTAssertTrue(try loadManifest().values.allSatisfy { $0.trustState == .unprotected })
    }

    func testHardLinkedFileIsTrackedUnderEveryNameAndNeverReportedMissing() async throws {
        try standardLibrary()
        let original = libraryURL.appendingPathComponent("a.jpg")
        try FileManager.default.createDirectory(at: libraryURL.appendingPathComponent("album"), withIntermediateDirectories: true)
        XCTAssertEqual(link(original.path, libraryURL.appendingPathComponent("album/a-link.jpg").path), 0)

        let first = try await verify()
        XCTAssertEqual(first.baseline.startTrackingPaths, ["a.jpg", "album/a-link.jpg", "b.jpg", "sub/c.jpg"])

        clock.now = t1
        let result = try await engine.startTracking(libraryURL: libraryURL, outcome: first, libraryIdentity: identity)
        XCTAssertEqual(result.trackedAsToday, 4)

        clock.now = t2
        let after = try await verify()
        XCTAssertEqual(after.summary.unchanged, 4)
        XCTAssertEqual(after.summary.missing, 0)
        XCTAssertEqual(after.summary.changed, 0)
        XCTAssertTrue(after.rows.isEmpty)
    }

    func testVerifyOfUnavailableFolderSaysSoAndReportsNothingMissing() async throws {
        try standardLibrary()
        let outcome = try await verify()
        _ = try await engine.startTracking(libraryURL: libraryURL, outcome: outcome, libraryIdentity: identity)
        let manifestBefore = try loadManifest()

        // The drive holding the folder is disconnected.
        let parked = rootURL.appendingPathComponent("parked", isDirectory: true)
        try FileManager.default.moveItem(at: libraryURL, to: parked)
        clock.now = t1
        do {
            _ = try await verify()
            XCTFail("an unavailable folder must not be checked")
        } catch let error as GuardianVerifyEngineError {
            XCTAssertEqual(error, .folderUnavailable)
            XCTAssertEqual(
                error.errorDescription,
                "Chronoframe can't open this folder right now. If it's on an external drive, connect the drive and try again. Nothing was changed."
            )
        }
        XCTAssertEqual(try loadManifest(), manifestBefore, "nothing is marked missing or changed")

        // A path that is a file, not a folder, is unavailable too.
        try Data("x".utf8).write(to: libraryURL)
        do {
            _ = try await verify()
            XCTFail("a file in place of the folder must not be checked")
        } catch let error as GuardianVerifyEngineError {
            XCTAssertEqual(error, .folderUnavailable)
        }
        try FileManager.default.removeItem(at: libraryURL)

        try FileManager.default.moveItem(at: parked, to: libraryURL)
        clock.now = t2
        let back = try await verify()
        XCTAssertEqual(back.summary.unchanged, 3)
        XCTAssertEqual(back.summary.missing, 0)
    }

    func testFolderOverlappingAppRecordsIsDetected() {
        let guardianRoot = RuntimePaths.applicationSupportDirectory()
            .appendingPathComponent("guardian", isDirectory: true)
        XCTAssertTrue(SwiftGuardianVerifyEngine.folderOverlapsAppRecords(guardianRoot))
        XCTAssertTrue(SwiftGuardianVerifyEngine.folderOverlapsAppRecords(guardianRoot.deletingLastPathComponent()))
        XCTAssertFalse(SwiftGuardianVerifyEngine.folderOverlapsAppRecords(libraryURL))
        XCTAssertEqual(
            GuardianVerifyEngineError.folderContainsAppRecords.errorDescription,
            "This folder holds Chronoframe's own records, so it can't be checked. Choose the folder that holds your photos and videos. Nothing was changed."
        )
    }

    func testCompanionReceiptEntriesAreNeverCountedAsReceiptMatches() async throws {
        let photoA = try writeFile("2024/IMG_0001.jpg", "alpha-bytes")
        let photoB = try writeFile("2024/IMG_0002.jpg", "bravo-bytes")
        let xmp = try writeFile("2024/IMG_0001.xmp", "<x:xmpmeta/>")
        let aae = try writeFile("2024/IMG_0002.aae", "<plist/>")
        func hash(_ url: URL) throws -> String {
            try FileIdentityHasher().hashIdentity(at: url).rawValue
        }
        try writeReceipt(transfers: [
            (photoA, try hash(photoA)),
            (photoB, try hash(photoB)),
            (xmp, try hash(xmp)),
            (aae, try hash(aae)),
        ])

        let outcome = try await verify()

        XCTAssertEqual(outcome.receiptMatchCount, 2, "companions are not tracked, so a receipt entry for one is not a match")
        XCTAssertEqual(outcome.baseline.startTrackingPaths, ["2024/IMG_0001.jpg", "2024/IMG_0002.jpg"])
        XCTAssertFalse(outcome.baseline.startTrackingPaths.contains { $0.hasSuffix(".xmp") || $0.hasSuffix(".aae") })
        XCTAssertFalse(outcome.report.findings.contains { $0.relativePath.hasSuffix(".xmp") || $0.relativePath.hasSuffix(".aae") })
    }

    // AGENTS-INVARIANT: 33
    func testStartTrackingRefusesPartialScan() async throws {
        try standardLibrary()
        let locked = libraryURL.appendingPathComponent("locked", isDirectory: true)
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        try writeFile("locked/hidden.jpg", "hidden-bytes")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        restoredPermissions.append(locked)

        let outcome = try await verify()
        XCTAssertFalse(outcome.baseline.isComplete, "an unreadable folder must make the scan partial")
        XCTAssertFalse(outcome.summary.isComplete)

        do {
            _ = try await engine.startTracking(libraryURL: libraryURL, outcome: outcome, libraryIdentity: identity)
            XCTFail("tracking must be refused after a partial scan")
        } catch let error as GuardianVerifyEngineError {
            XCTAssertEqual(error, .incompleteScan)
        }
        let manifest = try loadManifest()
        XCTAssertFalse(manifest.values.contains { $0.trustState == .trusted }, "a partial scan never changes trust")
    }

    // AGENTS-INVARIANT: 33
    func testStartTrackingRefusesWhenNothingIsEligible() async throws {
        let outcome = try await verify()
        XCTAssertTrue(outcome.baseline.startTrackingPaths.isEmpty)
        do {
            _ = try await engine.startTracking(libraryURL: libraryURL, outcome: outcome, libraryIdentity: identity)
            XCTFail("an empty library has nothing to track")
        } catch let error as GuardianVerifyEngineError {
            XCTAssertEqual(error, .nothingToTrack)
        }
    }

    // AGENTS-INVARIANT: 33
    func testStartTrackingNeverReblessesAChangedFile() async throws {
        try standardLibrary()
        let first = try await verify()
        _ = try await engine.startTracking(libraryURL: libraryURL, outcome: first, libraryIdentity: identity)
        let baselineDigest = try XCTUnwrap(loadManifest()["a.jpg"]?.digest)

        clock.now = t1
        try flipByte("a.jpg", to: "ALPHA-bytes")
        try writeFile("d.jpg", "delta-bytes")
        let second = try await verify()
        XCTAssertEqual(second.summary.changed, 1)
        XCTAssertEqual(second.baseline.startTrackingPaths, ["d.jpg"])

        // A caller that claims a.jpg is eligible is not believed.
        let forgedBaseline = GuardianVerifyBaselinePlan(
            isComplete: true,
            startTrackingPaths: ["a.jpg", "d.jpg"],
            alreadyTrustedCount: second.baseline.alreadyTrustedCount,
            heldForReviewCount: second.baseline.heldForReviewCount,
            couldNotReadCount: second.baseline.couldNotReadCount
        )
        let forged = GuardianVerifyOutcome(
            report: second.report,
            summary: second.summary,
            rows: second.rows,
            baseline: forgedBaseline,
            receiptMatchCount: 0
        )

        clock.now = t2
        let result = try await engine.startTracking(libraryURL: libraryURL, outcome: forged, libraryIdentity: identity)

        XCTAssertEqual(result.trackedFromReceipts + result.trackedAsToday, 1)
        XCTAssertEqual(result.heldForReview, 1)
        let manifest = try loadManifest()
        XCTAssertEqual(manifest["a.jpg"]?.digest, baselineDigest, "the baseline digest of a changed file is never replaced")
        XCTAssertEqual(manifest["a.jpg"]?.trustState, .changedPendingReview)
        XCTAssertEqual(manifest["d.jpg"]?.trustState, .trusted)

        clock.now = t3
        let third = try await verify()
        XCTAssertEqual(third.summary.changed, 1)
    }

    // AGENTS-INVARIANT: 33
    func testStartTrackingRechecksEligibilityAgainstCurrentManifest() async throws {
        try standardLibrary()
        let stale = try await verify()
        clock.now = t1
        _ = try await engine.startTracking(libraryURL: libraryURL, outcome: stale, libraryIdentity: identity)
        let before = try loadManifest()

        // The same outcome again: every path it names is trusted now.
        clock.now = t2
        do {
            _ = try await engine.startTracking(libraryURL: libraryURL, outcome: stale, libraryIdentity: identity)
            XCTFail("a stale outcome naming trusted paths must not be accepted again")
        } catch let error as GuardianVerifyEngineError {
            XCTAssertEqual(error, .nothingToTrack)
        }
        XCTAssertEqual(try loadManifest(), before, "nothing is re-stamped or re-accepted")
    }

    // MARK: - Findings

    func testFlippedByteIsReportedChangedWithDates() async throws {
        try standardLibrary()
        let first = try await verify()
        clock.now = t0
        _ = try await engine.startTracking(libraryURL: libraryURL, outcome: first, libraryIdentity: identity)

        clock.now = t1
        let clean = try await verify()
        XCTAssertEqual(clean.summary.unchanged, 3)

        try flipByte("a.jpg", to: "ALPHA-bytes")
        clock.now = t2
        let outcome = try await verify()

        XCTAssertEqual(outcome.summary.changed, 1)
        XCTAssertEqual(outcome.summary.unchanged, 2)
        let row = try XCTUnwrap(outcome.rows.first)
        XCTAssertEqual(row.relativePath, "a.jpg")
        XCTAssertEqual(row.kind, .changed)
        XCTAssertEqual(row.status, .corrupt)
        XCTAssertEqual(row.lastVerifiedAt, t1)
        XCTAssertEqual(row.foundAt, t2)
        XCTAssertEqual(try loadChangeLog().changes["a.jpg"]?.firstFoundAt, t2)
    }

    func testDeletedFileIsReportedMissingWithDates() async throws {
        try standardLibrary()
        let first = try await verify()
        _ = try await engine.startTracking(libraryURL: libraryURL, outcome: first, libraryIdentity: identity)
        clock.now = t1
        _ = try await verify()

        try FileManager.default.removeItem(at: libraryURL.appendingPathComponent("b.jpg"))
        clock.now = t2
        let outcome = try await verify()

        XCTAssertEqual(outcome.summary.missing, 1)
        let row = try XCTUnwrap(outcome.rows.first)
        XCTAssertEqual(row.relativePath, "b.jpg")
        XCTAssertEqual(row.kind, .missing)
        XCTAssertEqual(row.lastVerifiedAt, t1)
        XCTAssertEqual(row.foundAt, t2)
    }

    func testFoundDateStableAcrossTwoChecks() async throws {
        try standardLibrary()
        let first = try await verify()
        _ = try await engine.startTracking(libraryURL: libraryURL, outcome: first, libraryIdentity: identity)
        clock.now = t1
        _ = try await verify()
        try flipByte("a.jpg", to: "ALPHA-bytes")
        clock.now = t2
        _ = try await verify()

        clock.now = t3
        let again = try await verify()

        let row = try XCTUnwrap(again.rows.first)
        XCTAssertEqual(row.foundAt, t2, "the found date is the first detection, not the latest check")
        XCTAssertEqual(row.lastVerifiedAt, t1, "a changed file is never re-verified")
        XCTAssertEqual(try loadChangeLog().changes["a.jpg"]?.lastSeenAt, t3)
    }

    func testMarkExpectedAcceptsChangedAndRetiresMissingOnly() async throws {
        try standardLibrary()
        let first = try await verify()
        _ = try await engine.startTracking(libraryURL: libraryURL, outcome: first, libraryIdentity: identity)
        clock.now = t1
        try flipByte("a.jpg", to: "ALPHA-bytes")
        try FileManager.default.removeItem(at: libraryURL.appendingPathComponent("b.jpg"))
        let outcome = try await verify()
        XCTAssertEqual(Set(outcome.rows.map(\.relativePath)), ["a.jpg", "b.jpg"])
        XCTAssertEqual(Set(try loadChangeLog().changes.keys), ["a.jpg", "b.jpg"])
        let cBefore = try XCTUnwrap(loadManifest()["sub/c.jpg"])

        clock.now = t2
        try await engine.markExpected(
            relativePaths: ["a.jpg", "b.jpg", "sub/c.jpg"],
            outcome: outcome,
            libraryIdentity: identity
        )

        let manifest = try loadManifest()
        XCTAssertEqual(manifest["a.jpg"]?.trustState, .trusted)
        XCTAssertEqual(manifest["a.jpg"]?.provenance, .userAccepted)
        XCTAssertEqual(manifest["a.jpg"]?.lastVerifiedAt, t2)
        XCTAssertEqual(manifest["b.jpg"]?.trustState, .retired)
        XCTAssertEqual(manifest["sub/c.jpg"], cBefore, "an unchanged file is untouched")
        XCTAssertTrue(try loadChangeLog().changes.isEmpty, "marked paths leave the change log (D-GVF-108)")

        // A later change to the accepted file is a new finding with a new found date.
        clock.now = t3
        try flipByte("a.jpg", to: "ALPHA-BYTES")
        let later = try await verify()
        XCTAssertEqual(later.summary.changed, 1)
        XCTAssertEqual(later.rows.first?.foundAt, t3)
        XCTAssertEqual(later.summary.missing, 0, "a retired file is not reported missing")
    }

    // AGENTS-INVARIANT: 33
    func testMarkExpectedIgnoresPathsNotInChangedOrMissingRows() async throws {
        try standardLibrary()
        let first = try await verify()
        _ = try await engine.startTracking(libraryURL: libraryURL, outcome: first, libraryIdentity: identity)
        clock.now = t1
        try flipByte("a.jpg", to: "ALPHA-bytes")
        try writeFile("d.jpg", "delta-bytes")
        let outcome = try await verify()
        XCTAssertEqual(outcome.rows.map(\.kind), [.changed, .notTracked])
        let manifestBefore = try loadManifest()
        let logBefore = try loadChangeLog()

        clock.now = t2
        try await engine.markExpected(
            relativePaths: ["d.jpg", "sub/c.jpg", "unknown.jpg"],
            outcome: outcome,
            libraryIdentity: identity
        )

        XCTAssertEqual(try loadManifest(), manifestBefore, "not-tracked, unchanged and unknown paths are ignored")
        XCTAssertEqual(try loadChangeLog(), logBefore, "an ignored path does not drop another file's found date")
    }

    func testUndecodableChangeLogIsTreatedAsEmpty() async throws {
        try standardLibrary()
        let first = try await verify()
        _ = try await engine.startTracking(libraryURL: libraryURL, outcome: first, libraryIdentity: identity)
        clock.now = t1
        try flipByte("a.jpg", to: "ALPHA-bytes")
        _ = try await verify()
        try Data("{ this is not json".utf8).write(to: stateURL.appendingPathComponent("verify_changes.json"))

        clock.now = t2
        let outcome = try await verify()

        XCTAssertEqual(outcome.summary.changed, 1, "the finding comes from the manifest, not the log")
        XCTAssertEqual(outcome.rows.first?.foundAt, t2, "the worst case is a later found date")
        XCTAssertEqual(try loadChangeLog().changes["a.jpg"]?.firstFoundAt, t2)
    }

    // MARK: - Safety

    // AGENTS-INVARIANT: 23
    // AGENTS-INVARIANT: 33
    func testVerifyNeverWritesTheLibrary() async throws {
        try standardLibrary()
        try writeReceipt(transfers: [
            (libraryURL.appendingPathComponent("a.jpg"), try identityRawValue(of: "a.jpg")),
        ])
        let logsURL = libraryURL.appendingPathComponent(".organize_logs", isDirectory: true)
        try FileManager.default.setAttributes([.modificationDate: fixedMTime], ofItemAtPath: logsURL.path)
        let untouched = try snapshot(of: libraryURL)

        let first = try await verify()
        XCTAssertEqual(first.receiptMatchCount, 1)
        clock.now = t1
        _ = try await engine.startTracking(libraryURL: libraryURL, outcome: first, libraryIdentity: identity)
        clock.now = t2
        _ = try await verify()
        XCTAssertEqual(try snapshot(of: libraryURL), untouched, "verify and startTracking leave the folder byte-identical")

        // The user changes the folder; the snapshot is retaken, then findings are marked.
        try flipByte("a.jpg", to: "ALPHA-bytes")
        try FileManager.default.removeItem(at: libraryURL.appendingPathComponent("b.jpg"))
        let afterEdit = try snapshot(of: libraryURL)
        clock.now = t3
        let found = try await verify()
        XCTAssertEqual(found.summary.changed, 1)
        XCTAssertEqual(found.summary.missing, 1)
        try await engine.markExpected(relativePaths: ["a.jpg", "b.jpg"], outcome: found, libraryIdentity: identity)
        XCTAssertEqual(try snapshot(of: libraryURL), afterEdit, "verify and markExpected leave the folder byte-identical")

        let libraryEntries = try FileManager.default.contentsOfDirectory(atPath: libraryURL.path).sorted()
        XCTAssertEqual(libraryEntries, [".organize_logs", "a.jpg", "sub"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: stateURL.appendingPathComponent("manifest.db").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: stateURL.appendingPathComponent("verify_changes.json").path))
    }

    func testStateDirectoryInsideLibraryIsRefused() async throws {
        try standardLibrary()
        let untouched = try snapshot(of: libraryURL)
        let inside = libraryURL.appendingPathComponent(".guardian-state", isDirectory: true)

        // A state directory nested in the library is refused before anything is created.
        let nested = makeEngine(stateDirectory: inside)
        do {
            _ = try await nested.verify(libraryURL: libraryURL, libraryIdentity: identity, isCancelled: { false })
            XCTFail("a state directory inside the library must be refused")
        } catch let error as GuardianVerifyEngineError {
            XCTAssertEqual(error, .folderContainsAppRecords)
        }
        // A state directory equal to the library is refused.
        let same = makeEngine(stateDirectory: libraryURL)
        do {
            _ = try await same.verify(libraryURL: libraryURL, libraryIdentity: identity, isCancelled: { false })
            XCTFail("a state directory equal to the library must be refused")
        } catch let error as GuardianVerifyEngineError {
            XCTAssertEqual(error, .folderContainsAppRecords)
        }
        // A symlink that leads into the library does not hide the overlap.
        let link = rootURL.appendingPathComponent("state-link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: libraryURL)
        let viaLink = makeEngine(stateDirectory: link.appendingPathComponent("nested-state", isDirectory: true))
        do {
            _ = try await viaLink.verify(libraryURL: libraryURL, libraryIdentity: identity, isCancelled: { false })
            XCTFail("a state directory reached through a symlink into the library must be refused")
        } catch let error as GuardianVerifyEngineError {
            XCTAssertEqual(error, .folderContainsAppRecords)
        }
        XCTAssertEqual(try snapshot(of: libraryURL), untouched, "a refused run creates nothing in the library")

        // startTracking and markExpected refuse as well.
        let outcome = try await verify()
        do {
            _ = try await nested.startTracking(libraryURL: libraryURL, outcome: outcome, libraryIdentity: identity)
            XCTFail("startTracking must refuse an overlapping state directory")
        } catch let error as GuardianVerifyEngineError {
            XCTAssertEqual(error, .folderContainsAppRecords)
        }
        _ = try await engine.startTracking(libraryURL: libraryURL, outcome: outcome, libraryIdentity: identity)
        clock.now = t1
        try flipByte("a.jpg", to: "ALPHA-bytes")
        let changed = try await verify()
        XCTAssertEqual(changed.rows.map(\.kind), [.changed])
        let afterEdit = try snapshot(of: libraryURL)
        do {
            try await nested.markExpected(relativePaths: ["a.jpg"], outcome: changed, libraryIdentity: identity)
            XCTFail("markExpected must refuse an overlapping state directory")
        } catch let error as GuardianVerifyEngineError {
            XCTAssertEqual(error, .folderContainsAppRecords)
        }
        XCTAssertEqual(try snapshot(of: libraryURL), afterEdit)
        XCTAssertEqual(try loadManifest()["a.jpg"]?.trustState, .changedPendingReview)
    }

    /// The chosen folder can be a link, or lie below one. The link chosen is followed; a link
    /// inside the folder is not.
    // AGENTS-INVARIANT: 15
    // AGENTS-INVARIANT: 33
    func testAFolderReachedThroughALinkIsChecked() async throws {
        try standardLibrary()
        let elsewhere = rootURL.appendingPathComponent("elsewhere", isDirectory: true)
        try writeFile("outside.jpg", "outside-bytes", in: elsewhere)
        try FileManager.default.createSymbolicLink(
            at: libraryURL.appendingPathComponent("linked"), withDestinationURL: elsewhere
        )
        let link = rootURL.appendingPathComponent("library-link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: libraryURL)
        let parentLink = rootURL.appendingPathComponent("root-link")
        try FileManager.default.createSymbolicLink(at: parentLink, withDestinationURL: rootURL)
        let untouched = try FileManager.default.subpathsOfDirectory(atPath: libraryURL.path).sorted()

        for chosen in [link, parentLink.appendingPathComponent("library", isDirectory: true)] {
            let outcome = try await engine.verify(libraryURL: chosen, libraryIdentity: identity, isCancelled: { false })
            XCTAssertFalse(outcome.report.partialScan, chosen.path)
            XCTAssertEqual(
                Set(outcome.report.findings.map(\.relativePath)), ["a.jpg", "b.jpg", "sub/c.jpg"], chosen.path
            )
        }

        // Tracked through the link, it is the same folder without it.
        let viaLink = try await engine.verify(libraryURL: link, libraryIdentity: identity, isCancelled: { false })
        _ = try await engine.startTracking(libraryURL: link, outcome: viaLink, libraryIdentity: identity)
        let direct = try await verify()
        XCTAssertEqual(direct.baseline.startTrackingPaths, [])
        XCTAssertEqual(direct.rows.map(\.relativePath), [])
        XCTAssertEqual(try FileManager.default.subpathsOfDirectory(atPath: libraryURL.path).sorted(), untouched)
    }

    func testCancelledVerifyWritesNothing() async throws {
        try standardLibrary()
        do {
            _ = try await verify(isCancelled: { true })
            XCTFail("a cancelled verify must throw")
        } catch is CancellationError {
            // expected
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: stateURL.path), "a cancelled verify creates no state")

        // With state already on disk, a cancelled verify leaves it untouched.
        let first = try await verify()
        _ = try await engine.startTracking(libraryURL: libraryURL, outcome: first, libraryIdentity: identity)
        clock.now = t1
        _ = try await verify()
        let manifestBefore = try loadManifest()
        let logBefore = try Data(contentsOf: stateURL.appendingPathComponent("verify_changes.json"))

        try flipByte("a.jpg", to: "ALPHA-bytes")
        clock.now = t2
        do {
            _ = try await verify(isCancelled: { true })
            XCTFail("a cancelled verify must throw")
        } catch is CancellationError {
            // expected
        }
        XCTAssertEqual(try loadManifest(), manifestBefore)
        XCTAssertEqual(try Data(contentsOf: stateURL.appendingPathComponent("verify_changes.json")), logBefore)
    }

    // AGENTS-INVARIANT: 33
    func testStartTrackingRefusesOutcomeFromAnotherFolder() async throws {
        try standardLibrary()
        let outcomeA = try await verify()

        let folderB = rootURL.appendingPathComponent("library-b", isDirectory: true)
        try FileManager.default.createDirectory(at: folderB, withIntermediateDirectories: true)
        try writeFile("other.jpg", "other-bytes", in: folderB)
        let stateB = rootURL.appendingPathComponent("state-b", isDirectory: true)
        let engineB = makeEngine(stateDirectory: stateB)
        let identityB = GuardianLibraryIdentity(libraryUUID: "verify-engine-test-b")

        do {
            _ = try await engineB.startTracking(libraryURL: folderB, outcome: outcomeA, libraryIdentity: identityB)
            XCTFail("an outcome built for another folder must be refused")
        } catch let error as GuardianVerifyEngineError {
            XCTAssertEqual(error, .failed)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: stateB.path), "a refused call creates no state")
        XCTAssertEqual(try loadManifest().values.filter { $0.trustState == .trusted }.count, 0)

        // Control: the same outcome with its own folder is accepted.
        let result = try await engine.startTracking(libraryURL: libraryURL, outcome: outcomeA, libraryIdentity: identity)
        XCTAssertEqual(result.trackedAsToday, 3)
    }

    // AGENTS-INVARIANT: 33
    func testMarkExpectedRefusesStaleOutcomeForAlreadyMarkedPath() async throws {
        try standardLibrary()
        let first = try await verify()
        _ = try await engine.startTracking(libraryURL: libraryURL, outcome: first, libraryIdentity: identity)
        clock.now = t1
        try flipByte("a.jpg", to: "ALPHA-bytes")
        let old = try await verify()
        XCTAssertEqual(old.rows.map(\.kind), [.changed])

        clock.now = t2
        try await engine.markExpected(relativePaths: ["a.jpg"], outcome: old, libraryIdentity: identity)
        let recorded = try XCTUnwrap(loadManifest()["a.jpg"])
        XCTAssertEqual(recorded.trustState, .trusted)

        // The file changes again; the old outcome must not re-bless anything.
        try flipByte("a.jpg", to: "AlPhA-bYtEs")
        clock.now = t3
        try await engine.markExpected(relativePaths: ["a.jpg"], outcome: old, libraryIdentity: identity)

        XCTAssertEqual(try loadManifest()["a.jpg"], recorded, "the digest recorded by the first mark is kept")
    }

    func testVerifyChangeLogURLSitsBesideManifest() {
        let url = GuardianPaths.verifyChangeLogURL(for: identity)
        XCTAssertEqual(url.deletingLastPathComponent(), GuardianPaths.stateDirectory(for: identity))
        XCTAssertEqual(url.lastPathComponent, "verify_changes.json")
        XCTAssertEqual(
            GuardianPaths.manifestURL(for: identity).deletingLastPathComponent(),
            url.deletingLastPathComponent()
        )
    }

    func testCancelAfterProbeWritesNothing() async throws {
        try standardLibrary()
        // Learn how many times the walk polls the token for this library.
        let counting = CountingCancellation(after: Int.max)
        _ = try GuardianLibraryProbe().probe(libraryRoot: libraryURL, isCancelled: { counting.check() })
        let walkCalls = counting.calls
        XCTAssertGreaterThan(walkCalls, 0)

        // Cancelled only after the walk has finished.
        let late = CountingCancellation(after: walkCalls)
        do {
            _ = try await verify(isCancelled: { late.check() })
            XCTFail("a verify cancelled after the probe must throw")
        } catch is CancellationError {
            // expected
        }
        XCTAssertGreaterThan(late.calls, walkCalls, "the engine checks again after the probe")
        XCTAssertFalse(FileManager.default.fileExists(atPath: stateURL.path), "nothing is written after the probe")
    }

    func testErrorsCarryNoRawText() async throws {
        let descriptions = [
            GuardianVerifyEngineError.failed.errorDescription,
            GuardianVerifyEngineError.incompleteScan.errorDescription,
            GuardianVerifyEngineError.nothingToTrack.errorDescription,
        ]
        XCTAssertEqual(descriptions[0], "Chronoframe couldn't finish checking this folder. Your files were not changed.")
        XCTAssertEqual(
            descriptions[1],
            "Some folders couldn't be read, so Chronoframe didn't start tracking. Check that Chronoframe can open the whole folder and try again. Nothing was changed."
        )
        XCTAssertEqual(
            descriptions[2],
            "Every file in this folder is already tracked or waiting for your review. Nothing was changed."
        )

        // An I/O failure (the state directory path is a regular file) surfaces as the plain case.
        try standardLibrary()
        let blocker = rootURL.appendingPathComponent("blocker")
        try Data("not a directory".utf8).write(to: blocker)
        let broken = makeEngine(stateDirectory: blocker.appendingPathComponent("state", isDirectory: true))
        do {
            _ = try await broken.verify(libraryURL: libraryURL, libraryIdentity: identity, isCancelled: { false })
            XCTFail("an unusable state directory must fail")
        } catch let error as GuardianVerifyEngineError {
            XCTAssertEqual(error, .failed)
            let text = error.localizedDescription
            for forbidden in ["SQLite", "POSIX", "NSError", "errno", "Error Domain", "decoding", "blocker"] {
                XCTAssertFalse(text.contains(forbidden), "\(forbidden) must not reach the user")
            }
        }
    }

    // MARK: - Receipt reader (D-GVF-105)

    func testReaderRefusesLinkedLogsFifoAndHardLink() throws {
        let reader = GuardianVerifyReceiptReader()
        let receiptObject: [String: Any] = [
            "schemaVersion": 3,
            "status": "COMPLETED",
            "transfers": [["source": "/src/x", "dest": libraryURL.appendingPathComponent("a.jpg").path, "hash": "5_abc"]],
        ]
        let receiptData = try JSONSerialization.data(withJSONObject: receiptObject)

        // 1. A symlink standing in for .organize_logs is not followed.
        let linkedRoot = rootURL.appendingPathComponent("linked-root", isDirectory: true)
        let realLogs = rootURL.appendingPathComponent("real-logs", isDirectory: true)
        try FileManager.default.createDirectory(at: linkedRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: realLogs, withIntermediateDirectories: true)
        try receiptData.write(to: realLogs.appendingPathComponent("audit_receipt_1.json"))
        try FileManager.default.createSymbolicLink(
            at: linkedRoot.appendingPathComponent(".organize_logs"),
            withDestinationURL: realLogs
        )
        let linked = reader.loadCompletedOrganizeReceipts(libraryRoot: linkedRoot)
        XCTAssertTrue(linked.receipts.isEmpty)

        // 2. A FIFO named like a receipt is skipped without being opened (it would block).
        let fifoRoot = rootURL.appendingPathComponent("fifo-root", isDirectory: true)
        let fifoLogs = fifoRoot.appendingPathComponent(".organize_logs", isDirectory: true)
        try FileManager.default.createDirectory(at: fifoLogs, withIntermediateDirectories: true)
        XCTAssertEqual(mkfifo(fifoLogs.appendingPathComponent("audit_receipt_x.json").path, 0o600), 0)
        let fifo = reader.loadCompletedOrganizeReceipts(libraryRoot: fifoRoot)
        XCTAssertTrue(fifo.receipts.isEmpty)
        XCTAssertEqual(fifo.skippedCount, 1)

        // 3. A hard-linked receipt is refused.
        let hardRoot = rootURL.appendingPathComponent("hard-root", isDirectory: true)
        let hardLogs = hardRoot.appendingPathComponent(".organize_logs", isDirectory: true)
        try FileManager.default.createDirectory(at: hardLogs, withIntermediateDirectories: true)
        let original = rootURL.appendingPathComponent("elsewhere-receipt.json")
        try receiptData.write(to: original)
        XCTAssertEqual(link(original.path, hardLogs.appendingPathComponent("audit_receipt_h.json").path), 0)
        let hard = reader.loadCompletedOrganizeReceipts(libraryRoot: hardRoot)
        XCTAssertTrue(hard.receipts.isEmpty)
        XCTAssertEqual(hard.skippedCount, 1)

        // Control: the same receipt as a plain file is read.
        let plainRoot = rootURL.appendingPathComponent("plain-root", isDirectory: true)
        let plainLogs = plainRoot.appendingPathComponent(".organize_logs", isDirectory: true)
        try FileManager.default.createDirectory(at: plainLogs, withIntermediateDirectories: true)
        try receiptData.write(to: plainLogs.appendingPathComponent("audit_receipt_p.json"))
        XCTAssertEqual(reader.loadCompletedOrganizeReceipts(libraryRoot: plainRoot).receipts.count, 1)
    }
}

extension SwiftGuardianVerifyEngineTests {

    // AGENTS-INVARIANT: 33
    func testReview21ReceiptConflict() async throws {
        let url = try writeFile("a.jpg", "one")
        try writeReceipt(transfers: [(url, try identityRawValue(of: "a.jpg"))])
        try writeFile("a.jpg", "two")
        try writeReceipt(
            named: "audit_receipt_20260102_000000.json", transfers: [(url, try identityRawValue(of: "a.jpg"))])
        try writeFile("a.jpg", "bad")
        try writeFile("unrelated.jpg", "new")
        let outcome = try await verify()
        XCTAssertEqual(outcome.receiptMismatchCount, 1)
        let result = try await engine.startTracking(
            libraryURL: libraryURL, outcome: outcome, libraryIdentity: identity)
        XCTAssertEqual(result.receiptMismatches, 1)
        XCTAssertEqual(result.trackedAsToday, 1)
        let manifest = try loadManifest()
        XCTAssertEqual(manifest["a.jpg"]?.trustState, .changedPendingReview)
        XCTAssertNotEqual(manifest["a.jpg"]?.identity.rawValue, try identityRawValue(of: "a.jpg"))
        XCTAssertEqual(manifest["unrelated.jpg"]?.trustState, .trusted)
    }

    // AGENTS-INVARIANT: 33
    func testTrackingAfterUndoAndRecopySeedsOnlyTheNewCopy() async throws {
        let source = rootURL.appendingPathComponent("source")
        let name = "IMG_20240102_101010.jpg"
        try writeFile(name, "old", in: source)
        let first = try planOnSelectedPath(DryRunPlanner(), sourceRoot: source, destinationRoot: libraryURL)
        let path = try XCTUnwrap(first.transfers.first?.destinationPath)
        XCTAssertEqual(try CompanionExecution.run(plan: first, destinationRoot: libraryURL).copiedCount, 1)
        let reader = GuardianVerifyReceiptReader()
        let receipt = try XCTUnwrap(reader.loadCompletedOrganizeReceipts(libraryRoot: libraryURL).receipts.first)
        let undo = RevertExecutor().revert(receipt: receipt, destinationBoundary: libraryURL)
        XCTAssertEqual(undo.revertedPaths.count, 1)
        // Receipts record the start of the copy to the nearest second.
        try await Task.sleep(nanoseconds: 1_100_000_000)
        try writeFile(name, "different photo", in: source)
        let second = try planOnSelectedPath(DryRunPlanner(), sourceRoot: source, destinationRoot: libraryURL)
        XCTAssertEqual(second.transfers.first?.destinationPath, path)
        XCTAssertEqual(try CompanionExecution.run(plan: second, destinationRoot: libraryURL).copiedCount, 1)
        XCTAssertEqual(reader.loadCompletedOrganizeReceipts(libraryRoot: libraryURL).receipts.count, 2)
        let outcome = try await verify()
        XCTAssertEqual(outcome.receiptMatchCount, 1)
        let result = try await engine.startTracking(
            libraryURL: libraryURL, outcome: outcome, libraryIdentity: identity)
        XCTAssertEqual(result.trackedFromReceipts, 1)
        XCTAssertEqual(result.trackedAsToday, 0)
        XCTAssertEqual(result.receiptMismatches, 0)
    }

    // AGENTS-INVARIANT: 33
    func testOlderMatchAndTiedReceiptsStayPendingEvenWhenFileMatchesOne() async throws {
        let a = try writeFile("a.jpg", "old")
        let b = try writeFile("b.jpg", "old")
        let old = try identityRawValue(of: "a.jpg")
        try writeFile("a.jpg", "new")
        let new = try identityRawValue(of: "a.jpg")
        try writeFile("a.jpg", "old")
        // The newest receipt sorts first by name. The tie for b is unresolved.
        let latest = "2026-12-01T12:00:00Z"
        try writeReceipt(transfers: [(a, new), (b, old)], timestamp: latest)
        try writeReceipt(named: "audit_receipt_B.json", transfers: [(b, new)], timestamp: latest)
        try writeReceipt(named: "audit_receipt_C.json", transfers: [(a, old)], timestamp: "2026-12-01T11:00:00Z")
        let outcome = try await verify()
        XCTAssertEqual(outcome.receiptMismatchCount, 2)
        let result = try await engine.startTracking(
            libraryURL: libraryURL, outcome: outcome, libraryIdentity: identity)
        XCTAssertEqual(result.receiptMismatches, 2)
        XCTAssertEqual(result.trackedFromReceipts, 0)
        XCTAssertEqual(result.trackedAsToday, 0)
        let manifest = try loadManifest()
        XCTAssertEqual(manifest["a.jpg"]?.identity.rawValue, new)
        XCTAssertEqual(manifest["a.jpg"]?.trustState, .changedPendingReview)
        XCTAssertEqual(manifest["b.jpg"]?.trustState, .changedPendingReview)
    }
    // AGENTS-INVARIANT: 33
    func testReview21Manifest() async throws {
        try standardLibrary()
        let first = try await verify()
        _ = try await engine.startTracking(libraryURL: libraryURL, outcome: first, libraryIdentity: identity)
        for manifest in [
            #"{"items":[]}"#,
            #"{"items":[{"path":"a.jpg","isDirectory":false}]}"#,
            "invalid JSON",
        ] {
            try writeFile(".chronoframe_drop_manifest.json", manifest)
            let outcome = try await verify()
            XCTAssertEqual(outcome.summary.missing, 0)
            XCTAssertEqual(outcome.summary.unchanged, 3)
            XCTAssertTrue(outcome.baseline.isComplete)
        }
    }

}

/// The same tests through the entry points the app uses (LivePathSupport.swift).
final class SwiftGuardianVerifyEngineLivePathTests: SwiftGuardianVerifyEngineTests {}
