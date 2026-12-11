import Foundation
import XCTest
@testable import ChronoframeAppCore
@testable import ChronoframeCore

/// Covers the engine guard (protected folders, C-07): a plan that names a
/// protected path is refused before any lock, reservation, receipt or Trash move.
final class DeduplicateEngineProtectionTests: XCTestCase {
    private var temporaryDirectoryURL: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        temporaryDirectoryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("DeduplicateEngineProtectionTests-\(UUID().uuidString)", isDirectory: true)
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

    private struct Fixture {
        let root: URL
        let protectedFolder: URL
        let openFolder: URL
        let protectedFiles: [URL]
        let openFiles: [URL]

        var allFiles: [URL] { protectedFiles + openFiles }
    }

    private func makeItem(for fileURL: URL, size: Int) throws -> DeduplicationPlan.Item {
        DeduplicationPlan.Item(
            path: fileURL.path,
            sizeBytes: Int64(size),
            owningClusterID: UUID(),
            owningClusterKind: .exactDuplicate,
            pairOrigin: nil,
            expectedIdentity: testFileIdentity(at: fileURL)
        )
    }

    /// A fresh destination with a `Protected` and an `Open` subfolder, each
    /// holding real files.
    private func makeFixture(protectedFileCount: Int, openFileCount: Int) throws -> Fixture {
        let root = temporaryDirectoryURL.appendingPathComponent("dest-\(UUID().uuidString)", isDirectory: true)
        let protectedFolder = root.appendingPathComponent("Protected", isDirectory: true)
        let openFolder = root.appendingPathComponent("Open", isDirectory: true)
        try FileManager.default.createDirectory(at: protectedFolder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: openFolder, withIntermediateDirectories: true)

        var protectedFiles: [URL] = []
        for index in 0..<protectedFileCount {
            let url = protectedFolder.appendingPathComponent("protected-\(index).jpg")
            try Data(repeating: UInt8(0x10 + index), count: 16 + index).write(to: url)
            protectedFiles.append(url)
        }
        var openFiles: [URL] = []
        for index in 0..<openFileCount {
            let url = openFolder.appendingPathComponent("open-\(index).jpg")
            try Data(repeating: UInt8(0x80 + index), count: 32 + index).write(to: url)
            openFiles.append(url)
        }
        return Fixture(
            root: root,
            protectedFolder: protectedFolder,
            openFolder: openFolder,
            protectedFiles: protectedFiles,
            openFiles: openFiles
        )
    }

    private func plan(for files: [URL]) throws -> DeduplicationPlan {
        DeduplicationPlan(items: try files.enumerated().map { try makeItem(for: $1, size: 16 + $0) })
    }

    @MainActor
    private func makeEngine(
        authorizer: RecordingAuthorizer,
        fileOperations: RecordingFileOperations
    ) -> NativeDeduplicateEngine {
        NativeDeduplicateEngine(
            authorizer: authorizer,
            executor: DeduplicateExecutor(fileOperations: fileOperations)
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

    private func newTrashRoot() -> URL {
        temporaryDirectoryURL.appendingPathComponent("trash-\(UUID().uuidString)", isDirectory: true)
    }

    // MARK: - Refusal

    // AGENTS-INVARIANT: 35
    @MainActor
    func testCommitRefusesAPlanNamingAProtectedPathBeforeReservingAnything() throws {
        let fixture = try makeFixture(protectedFileCount: 1, openFileCount: 2)
        let authorizer = RecordingAuthorizer()
        let fileOperations = RecordingFileOperations(trashRoot: newTrashRoot())
        let engine = makeEngine(authorizer: authorizer, fileOperations: fileOperations)
        defer { engine.cancelCurrentScan() }

        // The protected file sits among ordinary ones; one is enough.
        let plan = try plan(for: fixture.openFiles + fixture.protectedFiles)
        let configuration = DeduplicateConfiguration(
            destinationPath: fixture.root.path,
            protectedFolders: [fixture.protectedFolder.path]
        )

        XCTAssertThrowsError(try engine.commit(plan: plan, configuration: configuration)) { error in
            XCTAssertEqual(error as? DeduplicateProtectionRefusal, DeduplicateProtectionRefusal(itemCount: 1))
        }

        XCTAssertEqual(authorizer.authorizeCount, 0, "The guard runs before the authorizer is asked")
        XCTAssertEqual(authorizer.releaseCount, 0)
        XCTAssertEqual(authorizer.finalizeCount, 0)
        XCTAssertEqual(fileOperations.callCount, 0, "The executor must never be reached")
        for fileURL in fixture.allFiles {
            XCTAssertTrue(
                FileManager.default.fileExists(atPath: fileURL.path),
                "A refused commit must move nothing to the Trash: \(fileURL.lastPathComponent) is gone"
            )
        }
    }

    // AGENTS-INVARIANT: 35
    @MainActor
    func testRefusalHoldsNoLockAndWritesNoReceipt() throws {
        let fixture = try makeFixture(protectedFileCount: 2, openFileCount: 1)
        let authorizer = RecordingAuthorizer()
        let fileOperations = RecordingFileOperations(trashRoot: newTrashRoot())
        let engine = makeEngine(authorizer: authorizer, fileOperations: fileOperations)
        defer { engine.cancelCurrentScan() }

        XCTAssertThrowsError(
            try engine.commit(
                plan: try plan(for: fixture.allFiles),
                configuration: DeduplicateConfiguration(
                    destinationPath: fixture.root.path,
                    protectedFolders: [fixture.protectedFolder.path]
                )
            )
        )

        XCTAssertNil(engine.activeLease, "A refused commit must not leave a lease behind")
        XCTAssertNil(engine.activeLeaseDestination)
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: fixture.root.appendingPathComponent(".organize_logs/.chronoframe-operation.lock").path
            ),
            "A refused commit must not take the destination lock"
        )
        XCTAssertTrue(
            logsContents(of: fixture.root).isEmpty,
            "A refused commit must write no receipt, spool or lock, got \(logsContents(of: fixture.root))"
        )
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: fixture.root.appendingPathComponent(".organize_cache.db").path)
        )

        // And the destination is genuinely free for the next operation.
        let lease = try DestinationOperationLock.acquire(
            destinationRoot: fixture.root,
            surface: "test",
            operation: "after protection refusal"
        )
        lease.release()
    }

    // AGENTS-INVARIANT: 35
    @MainActor
    func testCommitUsesTheConfigurationItWasStartedWith() async throws {
        let fixture = try makeFixture(protectedFileCount: 1, openFileCount: 1)
        let authorizer = RecordingAuthorizer()
        let fileOperations = RecordingFileOperations(trashRoot: newTrashRoot())
        let engine = makeEngine(authorizer: authorizer, fileOperations: fileOperations)

        let protectsProtectedFolder = DeduplicateConfiguration(
            destinationPath: fixture.root.path,
            protectedFolders: [fixture.protectedFolder.path]
        )
        let protectsOpenFolder = DeduplicateConfiguration(
            destinationPath: fixture.root.path,
            protectedFolders: [fixture.openFolder.path]
        )

        // A plan over the Protected folder: refused by the configuration that
        // protects it, accepted by the one that protects something else.
        XCTAssertThrowsError(
            try engine.commit(plan: try plan(for: fixture.protectedFiles), configuration: protectsProtectedFolder)
        ) { error in
            XCTAssertTrue(error is DeduplicateProtectionRefusal, "Got \(error)")
        }
        XCTAssertEqual(authorizer.authorizeCount, 0)
        XCTAssertEqual(fileOperations.callCount, 0)

        let allowed = try engine.commit(
            plan: try plan(for: fixture.protectedFiles),
            configuration: protectsOpenFolder
        )
        _ = try await Self.drain(allowed)
        XCTAssertEqual(authorizer.authorizeCount, 1, "A configuration that does not protect the path lets the commit through")

        // The converse, over the Open folder.
        XCTAssertThrowsError(
            try engine.commit(plan: try plan(for: fixture.openFiles), configuration: protectsOpenFolder)
        ) { error in
            XCTAssertTrue(error is DeduplicateProtectionRefusal, "Got \(error)")
        }
        XCTAssertEqual(authorizer.authorizeCount, 1, "The refusal must not reach the authorizer")

        let converseAllowed = try engine.commit(
            plan: try plan(for: fixture.openFiles),
            configuration: protectsProtectedFolder
        )
        _ = try await Self.drain(converseAllowed)
        XCTAssertEqual(authorizer.authorizeCount, 2)
    }

    // MARK: - Pass-through

    @MainActor
    func testCommitProceedsWhenNoItemIsProtected() async throws {
        let fixture = try makeFixture(protectedFileCount: 1, openFileCount: 2)
        let authorizer = RecordingAuthorizer()
        let fileOperations = RecordingFileOperations(trashRoot: newTrashRoot())
        let engine = makeEngine(authorizer: authorizer, fileOperations: fileOperations)

        let stream = try engine.commit(
            plan: try plan(for: fixture.openFiles),
            configuration: DeduplicateConfiguration(
                destinationPath: fixture.root.path,
                protectedFolders: [fixture.protectedFolder.path]
            )
        )
        let events = try await Self.drain(stream)

        XCTAssertFalse(events.isEmpty)
        XCTAssertEqual(authorizer.authorizeCount, 1)
        XCTAssertEqual(authorizer.lastAuthorizedCount, 2)
        XCTAssertGreaterThan(fileOperations.trashCount, 0, "The executor must be reached")
        for fileURL in fixture.openFiles {
            XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path), "\(fileURL.lastPathComponent) should be in the Trash")
        }
        for fileURL in fixture.protectedFiles {
            XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path), "A protected file was not in the plan and must stay")
        }
    }

    // MARK: - Order

    @MainActor
    func testGuardRunsBeforeTheNASAndAuthorizerChecks() throws {
        let fixture = try makeFixture(protectedFileCount: 1, openFileCount: 1)
        let authorizer = RecordingAuthorizer()
        let fileOperations = RecordingFileOperations(trashRoot: newTrashRoot())
        let engine = makeEngine(authorizer: authorizer, fileOperations: fileOperations)
        engine.volumeClassifier = NASVolumeClassifier { _ in
            NASStatfsSnapshot(
                fileSystemType: "smbfs",
                mountedOn: "/Volumes/Share",
                mountedFrom: "//user@nas.local/Share",
                flags: 0,
                fileSystemID: 1
            )
        }
        defer { engine.cancelCurrentScan() }

        let configuration = DeduplicateConfiguration(
            destinationPath: fixture.root.path,
            protectedFolders: [fixture.protectedFolder.path]
        )

        XCTAssertThrowsError(
            try engine.commit(plan: try plan(for: fixture.allFiles), configuration: configuration)
        ) { error in
            XCTAssertTrue(
                error is DeduplicateProtectionRefusal,
                "The protection refusal must win over the network refusal, got \(error)"
            )
        }
        XCTAssertEqual(authorizer.authorizeCount, 0)
        XCTAssertEqual(fileOperations.callCount, 0)

        // Control: the same engine still refuses an unprotected plan as a network folder.
        XCTAssertThrowsError(
            try engine.commit(plan: try plan(for: fixture.openFiles), configuration: configuration)
        ) { error in
            XCTAssertTrue(error is NASDeduplicateFolderRefusal, "Got \(error)")
        }
        XCTAssertEqual(authorizer.authorizeCount, 0)
    }

    // MARK: - What the refusal says

    @MainActor
    func testRefusalCountsItemsButNeverNamesPaths() throws {
        let fixture = try makeFixture(protectedFileCount: 3, openFileCount: 2)
        let engine = makeEngine(
            authorizer: RecordingAuthorizer(),
            fileOperations: RecordingFileOperations(trashRoot: newTrashRoot())
        )
        defer { engine.cancelCurrentScan() }

        XCTAssertThrowsError(
            try engine.commit(
                plan: try plan(for: fixture.allFiles),
                configuration: DeduplicateConfiguration(
                    destinationPath: fixture.root.path,
                    protectedFolders: [fixture.protectedFolder.path]
                )
            )
        ) { error in
            guard let refusal = error as? DeduplicateProtectionRefusal else {
                return XCTFail("Expected DeduplicateProtectionRefusal, got \(error)")
            }
            XCTAssertEqual(refusal.itemCount, 3, "Counts the protected items, not the whole plan")

            let texts = [
                String(describing: refusal),
                String(reflecting: refusal),
                refusal.localizedDescription,
                refusal.errorDescription ?? ""
            ]
            for text in texts {
                XCTAssertFalse(text.contains(fixture.root.lastPathComponent), "Names the folder: \(text)")
                XCTAssertFalse(text.contains("Protected"), "Names a folder: \(text)")
                XCTAssertFalse(text.contains(".jpg"), "Names a file: \(text)")
                XCTAssertFalse(text.contains("/"), "Contains a path: \(text)")
            }
            XCTAssertEqual(
                refusal.errorDescription,
                "A file in a protected folder was in the removal list, so nothing was moved to the Trash. Your files are untouched."
            )
        }
    }
}

// MARK: - Doubles

private final class RecordingAuthorizer: TrialAuthorizing, @unchecked Sendable {
    private let lock = NSLock()
    private var authorize = 0
    private var release = 0
    private var finalize = 0
    private var authorizedCount: Int?

    var authorizeCount: Int { lock.withLock { authorize } }
    var releaseCount: Int { lock.withLock { release } }
    var finalizeCount: Int { lock.withLock { finalize } }
    var lastAuthorizedCount: Int? { lock.withLock { authorizedCount } }

    func authorizeMeteredWork(
        runID: UUID,
        meter: TrialMeter,
        count: Int,
        destinationRoot: String?
    ) async -> TrialAuthorization {
        lock.withLock {
            authorize += 1
            authorizedCount = count
        }
        return .permitted
    }

    func finalizeMeteredWork(runID: UUID, actualCount: Int) async {
        lock.withLock { finalize += 1 }
    }

    func releaseMeteredWork(runID: UUID) async {
        lock.withLock { release += 1 }
    }

    func authorizeUnlockOnlyWork() async -> TrialAuthorization {
        .permitted
    }
}

/// Counts every call the executor makes and moves files into a scratch
/// directory instead of the real Trash.
private final class RecordingFileOperations: DeduplicateFileOperations, @unchecked Sendable {
    private let trashRoot: URL
    private let lock = NSLock()
    private var calls = 0
    private var trashes = 0

    init(trashRoot: URL) {
        self.trashRoot = trashRoot
    }

    var callCount: Int { lock.withLock { calls } }
    var trashCount: Int { lock.withLock { trashes } }

    private func record(trash: Bool = false) {
        lock.withLock {
            calls += 1
            if trash { trashes += 1 }
        }
    }

    func removeItem(at url: URL) throws {
        record()
        try FileManager.default.removeItem(at: url)
    }

    func trashItem(at url: URL) throws -> URL? {
        record(trash: true)
        try FileManager.default.createDirectory(at: trashRoot, withIntermediateDirectories: true)
        let trashURL = trashRoot.appendingPathComponent("\(UUID().uuidString)-\(url.lastPathComponent)")
        try FileManager.default.moveItem(at: url, to: trashURL)
        return trashURL
    }

    func moveItem(at sourceURL: URL, to destinationURL: URL) throws {
        record()
        try FileManager.default.moveItem(at: sourceURL, to: destinationURL)
    }

    func createDirectory(at url: URL, withIntermediateDirectories createIntermediates: Bool) throws {
        record()
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: createIntermediates)
    }
}
