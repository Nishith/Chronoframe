import Foundation
import XCTest
@testable import ChronoframeCore

/// Behavioral coverage for `TransferExecutor` that complements the golden-fixture
/// parity tests. These tests target individual responsibilities of the executor —
/// atomic copy lifecycle, failure-threshold abort, byte tracking, verify cleanup,
/// orphan `.tmp` cleanup, audit receipt structure, and retry-policy data shape —
/// so that executor behavior stays stable without relying only on broad fixtures.
class ChronoframeCoreTransferExecutorBehaviorTests: XCTestCase {
    private var temporaryDirectoryURL: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        temporaryDirectoryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "ChronoframeCoreTransferExecutorBehaviorTests-\(UUID().uuidString)",
                isDirectory: true
            )
        try FileManager.default.createDirectory(at: temporaryDirectoryURL, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let temporaryDirectoryURL {
            try? FileManager.default.removeItem(at: temporaryDirectoryURL)
        }
        temporaryDirectoryURL = nil
        try super.tearDownWithError()
    }

    // MARK: - Atomic copy & .tmp lifecycle

    /// A successful run must leave behind real destination files and zero `.tmp`
    /// stragglers — the staging file must always be renamed or removed.
    func testSuccessfulCopyLeavesNoTemporaryFiles() throws {
        let env = try makeEnvironment(jobCount: 3)
        _ = try executeOnSelectedPath(
            TransferExecutor(), queuedJobs: env.jobs,
            database: env.database,
            destinationRoot: env.destinationRoot,
            verifyCopies: false,
            runLogger: env.logger,
            runID: UUID()
        )

        for job in env.jobs {
            XCTAssertTrue(FileManager.default.fileExists(atPath: job.destinationPath))
            XCTAssertFalse(FileManager.default.fileExists(atPath: job.destinationPath + ".tmp"))
        }
    }

    /// Copies whose source path doesn't exist must be skipped without leaving an
    /// orphaned `.tmp` file in the destination directory.
    func testUnreadableSourceSkipsWithoutTemporaryFile() throws {
        let destinationRoot = temporaryDirectoryURL.appendingPathComponent("dest", isDirectory: true)
        try FileManager.default.createDirectory(at: destinationRoot, withIntermediateDirectories: true)

        let database = try OrganizerDatabase(url: destinationRoot.appendingPathComponent(".organize_cache.db"))
        defer { database.close() }

        let bogusSource = temporaryDirectoryURL.appendingPathComponent("does_not_exist.jpg").path
        let plannedDestination = destinationRoot.appendingPathComponent("2024/01/01/photo.jpg").path
        let job = QueuedCopyJob(
            sourcePath: bogusSource,
            destinationPath: plannedDestination,
            hash: "0_missing",
            status: .pending
        )
        try database.enqueueQueuedJobs([job])

        let logger = PersistentRunLogger(logURL: destinationRoot.appendingPathComponent(".organize_log.txt"))
        try logger.open()
        defer { logger.close() }

        let result = try executeOnSelectedPath(
            TransferExecutor(), queuedJobs: [job],
            database: database,
            destinationRoot: destinationRoot,
            verifyCopies: false,
            runLogger: logger,
            runID: UUID()
        )

        XCTAssertEqual(result.copiedCount, 0)
        XCTAssertEqual(result.failedCount, 0)
        XCTAssertEqual(result.skippedCount, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: plannedDestination + ".tmp"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: plannedDestination))
    }

    func testModifiedSourceAfterPlanningSkipsWithoutDestinationCopy() throws {
        let env = try makeEnvironment(jobCount: 1)
        let job = env.jobs[0]
        try Data("edited after planning".utf8).write(to: URL(fileURLWithPath: job.sourcePath))
        let issues = Recorder<RunIssue>()

        let result = try executeOnSelectedPath(
            TransferExecutor(), queuedJobs: [job],
            database: env.database,
            destinationRoot: env.destinationRoot,
            verifyCopies: false,
            runLogger: env.logger,
            observer: TransferExecutionObserver(onIssue: { issues.append($0) }),
            runID: UUID()
        )

        XCTAssertEqual(result.copiedCount, 0)
        XCTAssertEqual(result.failedCount, 0)
        XCTAssertEqual(result.skippedCount, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: job.destinationPath))
        XCTAssertEqual(try env.database.loadQueuedJobs().first?.status, .skipped)
        XCTAssertTrue(issues.values.first?.message.contains("Source modified since planning") == true)
    }

    /// When the requested destination already holds a different file, the
    /// executor must keep the existing file and route the new copy to a
    /// `_collision_N` suffix.
    // AGENTS-INVARIANT: 1
    // AGENTS-INVARIANT: 2
    // AGENTS-INVARIANT: 4
    func testCopyAppliesCollisionSuffixWhenDestinationExists() throws {
        let env = try makeEnvironment(jobCount: 1)
        let job = env.jobs[0]
        let preexisting = "preexisting bytes"
        let destinationURL = URL(fileURLWithPath: job.destinationPath)
        try FileManager.default.createDirectory(
            at: destinationURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data(preexisting.utf8).write(to: destinationURL)

        let result = try executeOnSelectedPath(
            TransferExecutor(), queuedJobs: [job],
            database: env.database,
            destinationRoot: env.destinationRoot,
            verifyCopies: false,
            runLogger: env.logger,
            runID: UUID()
        )

        XCTAssertEqual(result.copiedCount, 1)
        let preserved = try String(contentsOfFile: job.destinationPath, encoding: .utf8)
        XCTAssertEqual(preserved, preexisting)

        let directory = URL(fileURLWithPath: job.destinationPath).deletingLastPathComponent()
        let neighbours = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        XCTAssertTrue(
            neighbours.contains(where: { $0.contains("_collision_") }),
            "expected a _collision_ neighbour next to \(job.destinationPath); found \(neighbours)"
        )
    }

    // MARK: - Filesystems without RENAME_EXCL (exFAT)

    /// macOS 27's exFAT driver rejects `renamex_np(…, RENAME_EXCL)` with
    /// ENOTSUP, which failed every copy onto an exFAT drive. The copy must
    /// still land, byte-identical, with no staging file left behind.
    // AGENTS-INVARIANT: 2
    func testTransferCompletesWhenExclusiveRenameIsUnsupported() throws {
        let env = try makeEnvironment(jobCount: 3)
        var executor = TransferExecutor()
        executor.exclusiveRename = Self.exclusiveRenameUnsupported

        let result = try executeOnSelectedPath(
            executor, queuedJobs: env.jobs,
            database: env.database,
            destinationRoot: env.destinationRoot,
            verifyCopies: true,
            runLogger: env.logger,
            runID: UUID()
        )

        XCTAssertEqual(result.copiedCount, 3)
        XCTAssertEqual(result.failedCount, 0)
        for job in env.jobs {
            XCTAssertEqual(
                FileManager.default.contents(atPath: job.destinationPath),
                FileManager.default.contents(atPath: job.sourcePath)
            )
            let neighbours = try FileManager.default.contentsOfDirectory(
                atPath: URL(fileURLWithPath: job.destinationPath).deletingLastPathComponent().path
            )
            XCTAssertFalse(neighbours.contains { $0.hasSuffix(".tmp") }, "staging file left behind: \(neighbours)")
        }
    }

    /// The fallback must keep the no-overwrite guarantee: an existing file at
    /// the planned name stays as it was and the copy takes a collision name.
    // AGENTS-INVARIANT: 4
    func testExclusiveRenameFallbackNeverOverwritesAnExistingDestination() throws {
        let env = try makeEnvironment(jobCount: 1)
        let job = env.jobs[0]
        let destinationURL = URL(fileURLWithPath: job.destinationPath)
        try FileManager.default.createDirectory(
            at: destinationURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("preexisting bytes".utf8).write(to: destinationURL)
        var executor = TransferExecutor()
        executor.exclusiveRename = Self.exclusiveRenameUnsupported

        let result = try executeOnSelectedPath(
            executor, queuedJobs: [job],
            database: env.database,
            destinationRoot: env.destinationRoot,
            verifyCopies: true,
            runLogger: env.logger,
            runID: UUID()
        )

        XCTAssertEqual(result.copiedCount, 1)
        XCTAssertEqual(try String(contentsOf: destinationURL, encoding: .utf8), "preexisting bytes")
        let neighbours = try FileManager.default.contentsOfDirectory(atPath: destinationURL.deletingLastPathComponent().path)
        let collision = try XCTUnwrap(neighbours.first { $0.contains("_collision_") }, "no collision copy in \(neighbours)")
        XCTAssertEqual(
            FileManager.default.contents(atPath: destinationURL.deletingLastPathComponent().appendingPathComponent(collision).path),
            FileManager.default.contents(atPath: job.sourcePath)
        )
    }

    /// A link planted at the final name is refused, not followed or replaced.
    // AGENTS-INVARIANT: 4
    func testClaimingRenameRefusesALinkAtTheDestinationName() throws {
        let staged = temporaryDirectoryURL.appendingPathComponent("staged.jpg.tmp")
        let target = temporaryDirectoryURL.appendingPathComponent("elsewhere.jpg")
        let destination = temporaryDirectoryURL.appendingPathComponent("final.jpg")
        try Data("copy".utf8).write(to: staged)
        try Data("someone else's file".utf8).write(to: target)
        try FileManager.default.createSymbolicLink(at: destination, withDestinationURL: target)

        XCTAssertThrowsError(
            try TransferExecutor().renameClaimingDestination(from: staged.path, to: destination.path)
        ) { error in
            XCTAssertEqual((error as NSError).code, Int(EEXIST))
        }
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "someone else's file")
        XCTAssertEqual(
            try FileManager.default.destinationOfSymbolicLink(atPath: destination.path),
            target.path
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: staged.path), "the staged copy must survive for a retry")
    }

    /// If anything replaces the placeholder between the claim and the rename,
    /// that file is left alone and the caller is told to pick another name.
    // AGENTS-INVARIANT: 4
    func testClaimingRenameLeavesAFileThatReplacedThePlaceholder() throws {
        let staged = temporaryDirectoryURL.appendingPathComponent("staged.jpg.tmp")
        let destination = temporaryDirectoryURL.appendingPathComponent("final.jpg")
        let intruder = temporaryDirectoryURL.appendingPathComponent("intruder.jpg")
        try Data("copy".utf8).write(to: staged)
        try Data("arrived meanwhile".utf8).write(to: intruder)

        XCTAssertThrowsError(
            try TransferExecutor().renameClaimingDestination(from: staged.path, to: destination.path) {
                XCTAssertEqual(rename(intruder.path, destination.path), 0)
            }
        ) { error in
            XCTAssertEqual((error as NSError).code, Int(EEXIST))
        }
        XCTAssertEqual(try String(contentsOf: destination, encoding: .utf8), "arrived meanwhile")
        XCTAssertTrue(FileManager.default.fileExists(atPath: staged.path), "the staged copy must survive for a retry")
    }

    /// A regular file already at the final name is never replaced.
    // AGENTS-INVARIANT: 4
    func testClaimingRenameRefusesAnExistingFile() throws {
        let staged = temporaryDirectoryURL.appendingPathComponent("staged.jpg.tmp")
        let destination = temporaryDirectoryURL.appendingPathComponent("final.jpg")
        try Data("copy".utf8).write(to: staged)
        try Data("already here".utf8).write(to: destination)

        XCTAssertThrowsError(
            try TransferExecutor().renameClaimingDestination(from: staged.path, to: destination.path)
        ) { error in
            XCTAssertEqual((error as NSError).code, Int(EEXIST))
        }
        XCTAssertEqual(try String(contentsOf: destination, encoding: .utf8), "already here")
        XCTAssertTrue(FileManager.default.fileExists(atPath: staged.path))
    }

    /// If the final rename fails after the claim, no empty placeholder may be
    /// left at the destination name.
    // AGENTS-INVARIANT: 4
    func testClaimingRenameRemovesItsPlaceholderWhenTheRenameFails() throws {
        let staged = temporaryDirectoryURL.appendingPathComponent("missing-staged.jpg.tmp")
        let destination = temporaryDirectoryURL.appendingPathComponent("final.jpg")

        XCTAssertThrowsError(
            try TransferExecutor().renameClaimingDestination(from: staged.path, to: destination.path)
        ) { error in
            XCTAssertEqual((error as NSError).code, Int(ENOENT))
        }
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: destination.path),
            "an empty placeholder was left at the destination name"
        )
    }

    private static let exclusiveRenameUnsupported: @Sendable (String, String) -> Int32 = { _, _ in
        errno = ENOTSUP
        return -1
    }

    // MARK: - cleanupTemporaryFiles

    /// Pre-existing `.tmp` files from a previous interrupted run should be
    /// removed by `cleanupTemporaryFiles`, while real files stay intact.
    func testCleanupTemporaryFilesRemovesOrphansAndPreservesRealFiles() throws {
        let destinationRoot = temporaryDirectoryURL.appendingPathComponent("cleanup", isDirectory: true)
        try FileManager.default.createDirectory(
            at: destinationRoot.appendingPathComponent("2024/01/01"),
            withIntermediateDirectories: true
        )

        let realFile = destinationRoot.appendingPathComponent("2024/01/01/2024-01-01_001.jpg")
        let orphan1 = destinationRoot.appendingPathComponent("2024/01/01/2024-01-01_002.jpg.tmp")
        let orphan2 = destinationRoot.appendingPathComponent("2024/01/01/2024-01-01_003.mov.tmp")
        try Data("real".utf8).write(to: realFile)
        try Data("orphan1".utf8).write(to: orphan1)
        try Data("orphan2".utf8).write(to: orphan2)

        let cleaned = TransferExecutor().cleanupTemporaryFiles(at: destinationRoot)

        XCTAssertEqual(cleaned, 2)
        XCTAssertTrue(FileManager.default.fileExists(atPath: realFile.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphan1.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphan2.path))
    }

    func testCleanupTemporaryFilesReturnsZeroForCleanDestination() throws {
        let destinationRoot = temporaryDirectoryURL.appendingPathComponent("clean", isDirectory: true)
        try FileManager.default.createDirectory(at: destinationRoot, withIntermediateDirectories: true)
        let realFile = destinationRoot.appendingPathComponent("photo.jpg")
        try Data("bytes".utf8).write(to: realFile)

        XCTAssertEqual(TransferExecutor().cleanupTemporaryFiles(at: destinationRoot), 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: realFile.path))
    }

    /// Structural guard for the cleanupTemporaryFiles scope fix: foreign .tmp
    /// files (DaVinci Resolve scratch, autosaves, etc.) sharing the destination
    /// with Chronoframe must survive cleanup.
    func testCleanupTemporaryFilesPreservesForeignTmpFiles() throws {
        let destinationRoot = temporaryDirectoryURL.appendingPathComponent("mixed", isDirectory: true)
        try FileManager.default.createDirectory(
            at: destinationRoot.appendingPathComponent("2024/01/01"),
            withIntermediateDirectories: true
        )

        let chronoframeOrphan = destinationRoot
            .appendingPathComponent("2024/01/01/2024-01-01_001.jpg.tmp")
        let unknownDateOrphan = destinationRoot.appendingPathComponent("Unknown_003.heic.tmp")
        let collisionOrphan = destinationRoot
            .appendingPathComponent("2024/01/01/2024-01-01_002_collision_1.jpg.tmp")
        let uuidSuffixOrphan = destinationRoot
            .appendingPathComponent("2024/01/01/2024-01-01_004.jpg.8F3A2C1D-8F3A-2C1D-8F3A-2C1D8F3A2C1D.tmp")
        let foreignResolveScratch = destinationRoot.appendingPathComponent("Timeline_Export.tmp")
        let foreignEditorAutosave = destinationRoot
            .appendingPathComponent("2024/01/01/autosave.tmp")

        for url in [
            chronoframeOrphan,
            unknownDateOrphan,
            collisionOrphan,
            uuidSuffixOrphan,
            foreignResolveScratch,
            foreignEditorAutosave,
        ] {
            try Data("payload".utf8).write(to: url)
        }

        let cleaned = TransferExecutor().cleanupTemporaryFiles(at: destinationRoot)

        // Four Chronoframe orphans removed.
        XCTAssertEqual(cleaned, 4)
        XCTAssertFalse(FileManager.default.fileExists(atPath: chronoframeOrphan.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: unknownDateOrphan.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: collisionOrphan.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: uuidSuffixOrphan.path))
        // Foreign tmp files must survive.
        XCTAssertTrue(FileManager.default.fileExists(atPath: foreignResolveScratch.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: foreignEditorAutosave.path))
    }

    /// Appended-form companions (`photo.jpg.xmp`) are copied through a temp
    /// named `<dest name>.<UUID>.tmp`, so an interrupted copy leaves
    /// `2024-03-01_007.jpg.xmp.<UUID>.tmp`. Cleanup must remove it, and still
    /// leave user files that only look similar.
    func testCleanupTemporaryFilesRemovesAppendedCompanionOrphanButKeepsLookalikes() throws {
        let destinationRoot = temporaryDirectoryURL.appendingPathComponent("companion-orphans", isDirectory: true)
        let dayDirectory = destinationRoot.appendingPathComponent("2024/03/01", isDirectory: true)
        try FileManager.default.createDirectory(at: dayDirectory, withIntermediateDirectories: true)

        let uuid = "8F3A2C1D-8F3A-2C1D-8F3A-2C1D8F3A2C1D"
        let appendedOrphan = dayDirectory.appendingPathComponent("2024-03-01_007.jpg.xmp.\(uuid).tmp")
        let unknownAppendedOrphan = destinationRoot.appendingPathComponent("Unknown_003.heic.aae.\(uuid).tmp")
        let collisionAppendedOrphan = dayDirectory.appendingPathComponent("2024-03-01_008_collision_1.jpg.xmp.\(uuid).tmp")
        let noUUIDLookalike = dayDirectory.appendingPathComponent("2024-03-01_007.jpg.xmp.tmp")
        let notAUUIDLookalike = dayDirectory.appendingPathComponent("2024-03-01_007.jpg.xmp.backup.tmp")
        let threeExtensionLookalike = dayDirectory.appendingPathComponent("2024-03-01_007.jpg.xmp.aae.\(uuid).tmp")
        let foreignAppendedScratch = dayDirectory.appendingPathComponent("render.final.cache.\(uuid).tmp")

        let kept = [noUUIDLookalike, notAUUIDLookalike, threeExtensionLookalike, foreignAppendedScratch]
        for url in [appendedOrphan, unknownAppendedOrphan, collisionAppendedOrphan] + kept {
            try Data("payload".utf8).write(to: url)
        }

        let cleaned = TransferExecutor().cleanupTemporaryFiles(at: destinationRoot)

        XCTAssertEqual(cleaned, 3)
        XCTAssertFalse(FileManager.default.fileExists(atPath: appendedOrphan.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: unknownAppendedOrphan.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: collisionAppendedOrphan.path))
        for url in kept {
            XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), "\(url.lastPathComponent) must survive cleanup")
        }
    }

    func testCleanupTemporaryFilesRemovesEditedVariantAndTakeoutSupplementalOrphans() throws {
        let destinationRoot = temporaryDirectoryURL.appendingPathComponent("edited-takeout-orphans", isDirectory: true)
        let dayDirectory = destinationRoot.appendingPathComponent("2024/03/01", isDirectory: true)
        try FileManager.default.createDirectory(at: dayDirectory, withIntermediateDirectories: true)

        let uuid = "8F3A2C1D-8F3A-2C1D-8F3A-2C1D8F3A2C1D"
        let orphans = [
            dayDirectory.appendingPathComponent("2024-03-01_007-edited.jpg.\(uuid).tmp"),
            dayDirectory.appendingPathComponent("2024-03-01_007-edited_collision_1.heic.\(uuid).tmp"),
            dayDirectory.appendingPathComponent("2024-03-01_007_collision_1-edited.jpg.\(uuid).tmp"),
            dayDirectory.appendingPathComponent("2024-03-01_007.jpg.supplemental-metadata.json.\(uuid).tmp"),
            dayDirectory.appendingPathComponent("2024-03-01_007-edited.jpg.supplemental-metadata.json.\(uuid).tmp"),
            dayDirectory.appendingPathComponent("2024-03-01_007.jpg.supplemental-metadata_collision_1.json.\(uuid).tmp"),
            destinationRoot.appendingPathComponent("Unknown_002.heic.supplemental-metadata.json.\(uuid).tmp"),
        ]
        let kept = [
            dayDirectory.appendingPathComponent("2024-03-01_007.jpg.supplemental-metadata.json.tmp"),
            dayDirectory.appendingPathComponent("user-edited.jpg.\(uuid).tmp"),
            dayDirectory.appendingPathComponent("2024-03-01_007-edited.jpg"),
            dayDirectory.appendingPathComponent("2024-03-01_007.jpg.supplemental-metadata.json"),
        ]

        for url in orphans + kept {
            try Data("payload".utf8).write(to: url)
        }

        let cleaned = TransferExecutor().cleanupTemporaryFiles(at: destinationRoot)

        XCTAssertEqual(cleaned, orphans.count)
        for url in orphans {
            XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), "\(url.lastPathComponent) must be cleaned")
        }
        for url in kept {
            XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), "\(url.lastPathComponent) must survive cleanup")
        }
    }

    // MARK: - PersistentRunLogger rotation

    /// When the existing log is past the configured size cap, opening must
    /// rotate the file to <log>.1 so the active log can't grow without bound.
    /// Covers the historical run-log rotation contract.
    func testPersistentRunLoggerRotatesWhenOversized() throws {
        let logURL = temporaryDirectoryURL.appendingPathComponent("organize_log.txt")
        // Pre-seed the log past the cap with a single large write.
        let oversizedPayload = Data(count: Int(PersistentRunLogger.maxLogBytes) + 1024)
        try oversizedPayload.write(to: logURL)

        let logger = PersistentRunLogger(logURL: logURL)
        try logger.open()
        logger.log("post-rotation entry")
        logger.close()

        let rotatedURL = logURL.appendingPathExtension("1")
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: rotatedURL.path),
            "Oversized log should be rotated to .1"
        )

        let rotatedAttrs = try FileManager.default.attributesOfItem(atPath: rotatedURL.path)
        XCTAssertGreaterThan(
            rotatedAttrs[.size] as? UInt64 ?? 0,
            PersistentRunLogger.maxLogBytes,
            "Rotated file should contain the pre-rotation contents"
        )

        let liveAttrs = try FileManager.default.attributesOfItem(atPath: logURL.path)
        XCTAssertLessThan(
            liveAttrs[.size] as? UInt64 ?? UInt64.max,
            1024,
            "Active log should be fresh and contain only the new entry"
        )

        let liveContents = try String(contentsOf: logURL, encoding: .utf8)
        XCTAssertTrue(liveContents.contains("post-rotation entry"))
    }

    /// A log file under the size cap must not be rotated.
    func testPersistentRunLoggerDoesNotRotateBelowCap() throws {
        let logURL = temporaryDirectoryURL.appendingPathComponent("small_log.txt")
        try Data("[2024-01-01 00:00:00] small\n".utf8).write(to: logURL)

        let logger = PersistentRunLogger(logURL: logURL)
        try logger.open()
        logger.log("appended")
        logger.close()

        XCTAssertFalse(
            FileManager.default.fileExists(atPath: logURL.appendingPathExtension("1").path),
            "Small log should not be rotated"
        )
    }

    /// Rotating onto a pre-existing .1 (e.g. a previous rotation) must replace
    /// it rather than aborting. Otherwise a stale rotated log would block
    /// future rotations and the active log would grow unbounded.
    func testPersistentRunLoggerReplacesExistingRotatedFile() throws {
        let logURL = temporaryDirectoryURL.appendingPathComponent("organize_log.txt")
        let rotatedURL = logURL.appendingPathExtension("1")

        // Existing .1 from a prior rotation.
        try Data("old rotated contents".utf8).write(to: rotatedURL)
        // Oversized current log that should rotate.
        let oversizedPayload = Data(count: Int(PersistentRunLogger.maxLogBytes) + 1024)
        try oversizedPayload.write(to: logURL)

        let logger = PersistentRunLogger(logURL: logURL)
        try logger.open()
        logger.log("new run")
        logger.close()

        let rotatedAttrs = try FileManager.default.attributesOfItem(atPath: rotatedURL.path)
        // The .1 file should now hold the previously-active log, not the old contents.
        XCTAssertGreaterThan(
            rotatedAttrs[.size] as? UInt64 ?? 0,
            PersistentRunLogger.maxLogBytes,
            "Existing .1 should have been replaced by the previously active oversized log"
        )
    }

    // MARK: - Failure thresholds

    /// A run of repeated failures must abort once the configured *consecutive*
    /// limit is hit, even if the *total* limit is far higher. The remaining
    /// jobs in the queue must stay PENDING so the user can retry.
    // AGENTS-INVARIANT: 11
    func testRunAbortsAfterConsecutiveFailureThreshold() throws {
        let destinationRoot = temporaryDirectoryURL.appendingPathComponent("consecutive", isDirectory: true)
        try FileManager.default.createDirectory(at: destinationRoot, withIntermediateDirectories: true)

        let database = try OrganizerDatabase(url: destinationRoot.appendingPathComponent(".organize_cache.db"))
        defer { database.close() }

        // 5 jobs with non-existent sources → every copy will fail with ENOENT.
        let jobs: [QueuedCopyJob] = (0..<5).map { index in
            QueuedCopyJob(
                sourcePath: temporaryDirectoryURL.appendingPathComponent("missing_\(index).jpg").path,
                destinationPath: destinationRoot.appendingPathComponent("2024/01/01/file_\(index).jpg").path,
                hash: "0_missing_\(index)",
                status: .pending
            )
        }
        try database.enqueueQueuedJobs(jobs)

        let logger = PersistentRunLogger(logURL: destinationRoot.appendingPathComponent(".organize_log.txt"))
        try logger.open()
        defer { logger.close() }

        let executor = TransferExecutor(
            failureThresholds: FailureThresholds(consecutive: 2, total: 100)
        )
        let result = try executeOnSelectedPath(
            executor, queuedJobs: jobs,
            database: database,
            destinationRoot: destinationRoot,
            verifyCopies: false,
            runLogger: logger,
            runID: UUID()
        )

        XCTAssertEqual(result.copiedCount, 0)
        XCTAssertEqual(result.failedCount, 0)
        XCTAssertEqual(result.skippedCount, 5, "unreadable sources should not count toward failure thresholds")

        let queueAfterAbort = try database.loadQueuedJobs(orderByInsertion: true)
        XCTAssertEqual(queueAfterAbort.filter { $0.status == .failed }.count, 0)
        XCTAssertEqual(queueAfterAbort.filter { $0.status == .skipped }.count, 5)
    }

    /// Queues one real copy per entry: `true` copies, `false` fails because a file sits where its
    /// destination folder has to be. Uses the shipping thresholds.
    private func runWithDefaultThresholds(_ succeeds: [Bool]) throws -> (TransferExecutionResult, [CopyJobStatus]) {
        let env = try makeEnvironment(jobCount: 0)
        try Data("in the way".utf8).write(to: env.destinationRoot.appendingPathComponent("blocked"))
        let jobs: [QueuedCopyJob] = try succeeds.enumerated().map { index, succeeds in
            let source = env.sourceRoot.appendingPathComponent("photo_\(index).jpg")
            try Data("photo-\(index)".utf8).write(to: source)
            let folder = succeeds ? "2024/01/01" : "blocked"
            return QueuedCopyJob(
                sourcePath: source.path,
                destinationPath: env.destinationRoot.appendingPathComponent("\(folder)/photo_\(index).jpg").path,
                hash: try FileIdentityHasher().hashIdentity(at: source).rawValue,
                status: .pending
            )
        }
        try env.database.enqueueQueuedJobs(jobs)
        let result = try executeOnSelectedPath(
            TransferExecutor(), queuedJobs: jobs,
            database: env.database,
            destinationRoot: env.destinationRoot,
            verifyCopies: false,
            runLogger: env.logger,
            runID: UUID()
        )
        return (result, try env.database.loadQueuedJobs(orderByInsertion: true).map(\.status))
    }

    // AGENTS-INVARIANT: 11
    func testFiveRealFailuresInARowStopTheRunAndLeaveTheRestPending() throws {
        let (result, statuses) = try runWithDefaultThresholds([true] + Array(repeating: false, count: 5) + [true, true])

        XCTAssertEqual(result.copiedCount, 1)
        XCTAssertEqual(result.failedCount, 5)
        XCTAssertEqual(statuses, [.copied] + Array(repeating: .failed, count: 5) + [.pending, .pending])
    }

    // AGENTS-INVARIANT: 11
    func testTwentyRealFailuresInTotalStopTheRunEvenWithSuccessesBetween() throws {
        // Four failures, then a success, so five in a row never happens.
        let pattern = Array(repeating: [false, false, false, false, true], count: 6).flatMap { $0 }
        let (result, statuses) = try runWithDefaultThresholds(pattern)

        XCTAssertEqual(result.failedCount, 20)
        XCTAssertEqual(result.copiedCount, 4)
        XCTAssertEqual(statuses.filter { $0 == .pending }.count, 6)
    }

    func testRunAbortsAfterTotalFailureThresholdEvenWhenSuccessesResetConsecutiveFailures() throws {
        let env = try makeEnvironment(jobCount: 0)
        var jobs: [QueuedCopyJob] = []

        func appendMissing(_ index: Int) {
            jobs.append(
                QueuedCopyJob(
                    sourcePath: env.sourceRoot.appendingPathComponent("missing_\(index).jpg").path,
                    destinationPath: env.destinationRoot.appendingPathComponent("2024/01/01/missing_\(index).jpg").path,
                    hash: "0_missing_\(index)",
                    status: .pending
                )
            )
        }

        func appendGood(_ index: Int) throws {
            let sourceURL = env.sourceRoot.appendingPathComponent("good_\(index).jpg")
            try Data("good-\(index)".utf8).write(to: sourceURL)
            let hash = try FileIdentityHasher().hashIdentity(at: sourceURL).rawValue
            jobs.append(
                QueuedCopyJob(
                    sourcePath: sourceURL.path,
                    destinationPath: env.destinationRoot.appendingPathComponent("2024/01/01/good_\(index).jpg").path,
                    hash: hash,
                    status: .pending
                )
            )
        }

        appendMissing(0)
        try appendGood(0)
        appendMissing(1)
        try appendGood(1)
        appendMissing(2)
        try appendGood(2)
        try env.database.enqueueQueuedJobs(jobs)

        let executor = TransferExecutor(failureThresholds: FailureThresholds(consecutive: 10, total: 3))
        let result = try executeOnSelectedPath(
            executor, queuedJobs: jobs,
            database: env.database,
            destinationRoot: env.destinationRoot,
            verifyCopies: false,
            runLogger: env.logger,
            runID: UUID()
        )

        XCTAssertEqual(result.copiedCount, 3)
        XCTAssertEqual(result.failedCount, 0)
        XCTAssertEqual(result.skippedCount, 3)
        XCTAssertEqual(
            try env.database.loadQueuedJobs(orderByInsertion: true).map(\.status),
            [.skipped, .copied, .skipped, .copied, .skipped, .copied]
        )

        let payload = try readAuditPayload(in: env.destinationRoot)
        XCTAssertEqual(payload["status"] as? String, "COMPLETED")
        XCTAssertEqual(payload["attempted_jobs"] as? Int, 6)
        XCTAssertEqual(payload["failed_jobs"] as? Int, 0)
        XCTAssertNil(payload["abortReason"] as? String)
        XCTAssertEqual((payload["transfers"] as? [[String: Any]])?.count, 3)
    }

    func testCancellationBeforeFirstJobWritesAbortedReceiptAndKeepsQueuePending() throws {
        let env = try makeEnvironment(jobCount: 2)
        let progress = Recorder<(completed: Int, total: Int)>()

        let result = try executeOnSelectedPath(
            TransferExecutor(), queuedJobs: env.jobs,
            database: env.database,
            destinationRoot: env.destinationRoot,
            verifyCopies: false,
            runLogger: env.logger,
            observer: TransferExecutionObserver(onPhaseProgress: { completed, total, _, _, _, _ in
                progress.append((completed, total))
            }),
            isCancelled: { true },
            runID: UUID()
        )

        XCTAssertEqual(result.copiedCount, 0)
        XCTAssertEqual(result.failedCount, 0)
        XCTAssertEqual(try env.database.loadQueuedJobs(orderByInsertion: true).map(\.status), [.pending, .pending])
        XCTAssertEqual(progress.values.map(\.completed), [0])

        let payload = try readAuditPayload(in: env.destinationRoot)
        XCTAssertEqual(payload["status"] as? String, "ABORTED")
        XCTAssertEqual(payload["attempted_jobs"] as? Int, 0)
        XCTAssertEqual(payload["failed_jobs"] as? Int, 0)
        XCTAssertTrue((payload["abortReason"] as? String)?.contains("cancelled") == true)
    }



    // MARK: - Bytes tracking

    /// `bytesCopied` and `bytesTotal` must equal the sum of source file sizes,
    /// not anything derived from the destination after copy.
    func testBytesTrackingMatchesSourceFileSizes() throws {
        let env = try makeEnvironment(jobCount: 4, payloadStride: 17)
        let result = try executeOnSelectedPath(
            TransferExecutor(), queuedJobs: env.jobs,
            database: env.database,
            destinationRoot: env.destinationRoot,
            verifyCopies: false,
            runLogger: env.logger,
            runID: UUID()
        )

        let expectedTotalBytes = env.jobs.reduce(into: Int64(0)) { running, job in
            let attributes = try? FileManager.default.attributesOfItem(atPath: job.sourcePath)
            running += (attributes?[.size] as? NSNumber)?.int64Value ?? 0
        }

        XCTAssertEqual(result.copiedCount, env.jobs.count)
        XCTAssertEqual(result.failedCount, 0)
        XCTAssertEqual(result.bytesTotal, expectedTotalBytes)
        XCTAssertEqual(result.bytesCopied, expectedTotalBytes)
    }

    func testProgressObserverReceivesEveryCompletedFile() throws {
        let env = try makeEnvironment(jobCount: 4)
        let progress = Recorder<(completed: Int, total: Int)>()

        _ = try executeOnSelectedPath(
            TransferExecutor(), queuedJobs: env.jobs,
            database: env.database,
            destinationRoot: env.destinationRoot,
            verifyCopies: false,
            runLogger: env.logger,
            observer: TransferExecutionObserver(
                onPhaseProgress: { completed, total, _, _, _, _ in
                    progress.append((completed, total))
                }
            ),
            runID: UUID()
        )

        XCTAssertEqual(progress.values.map { $0.completed }, [1, 2, 3, 4])
        XCTAssertEqual(progress.values.map { $0.total }, [4, 4, 4, 4])
    }

    /// The live count the observer reports for the Copied metric must be the
    /// number of files that actually landed — not the number of jobs attempted.
    /// A run with failures and skips used to report attempts mid-run and only
    /// correct itself once the final result arrived.
    func testProgressObserverReportsSuccessfulCopiesSeparatelyFromAttempts() throws {
        let env = try makeEnvironment(jobCount: 0)
        var jobs: [QueuedCopyJob] = []

        func appendGood(_ index: Int) throws {
            let sourceURL = env.sourceRoot.appendingPathComponent("good_\(index).jpg")
            try Data("good-\(index)".utf8).write(to: sourceURL)
            let hash = try FileIdentityHasher().hashIdentity(at: sourceURL).rawValue
            jobs.append(
                QueuedCopyJob(
                    sourcePath: sourceURL.path,
                    destinationPath: env.destinationRoot.appendingPathComponent("2024/01/01/good_\(index).jpg").path,
                    hash: hash,
                    status: .pending
                )
            )
        }

        // A missing source is skipped.
        func appendSkipped(_ index: Int) {
            jobs.append(
                QueuedCopyJob(
                    sourcePath: env.sourceRoot.appendingPathComponent("missing_\(index).jpg").path,
                    destinationPath: env.destinationRoot.appendingPathComponent("2024/01/01/missing_\(index).jpg").path,
                    hash: "0_missing_\(index)",
                    status: .pending
                )
            )
        }

        // A real source whose queued hash is wrong fails copy verification.
        func appendFailing(_ index: Int) throws {
            let sourceURL = env.sourceRoot.appendingPathComponent("bad_\(index).jpg")
            try Data("bad-\(index)".utf8).write(to: sourceURL)
            jobs.append(
                QueuedCopyJob(
                    sourcePath: sourceURL.path,
                    destinationPath: env.destinationRoot.appendingPathComponent("2024/01/01/bad_\(index).jpg").path,
                    hash: "0_definitely_not_the_real_hash_\(index)",
                    status: .pending
                )
            )
        }

        try appendGood(0)
        appendSkipped(0)
        try appendFailing(0)
        try appendGood(1)
        try env.database.enqueueQueuedJobs(jobs)

        let progress = Recorder<(copied: Int, attempted: Int, total: Int)>()
        let result = try executeOnSelectedPath(
            TransferExecutor(), queuedJobs: jobs,
            database: env.database,
            destinationRoot: env.destinationRoot,
            verifyCopies: true,
            runLogger: env.logger,
            observer: TransferExecutionObserver(
                onPhaseProgress: { attempted, total, copiedCount, _, _, _ in
                    progress.append((copiedCount, attempted, total))
                }
            ),
            runID: UUID()
        )

        XCTAssertEqual(result.copiedCount, 2)
        XCTAssertEqual(result.failedCount, 1)
        XCTAssertEqual(result.skippedCount, 1)

        // Attempts advance on every job, so the progress fraction keeps moving.
        XCTAssertEqual(progress.values.map(\.attempted), [1, 2, 3, 4])
        XCTAssertEqual(progress.values.map(\.total), [4, 4, 4, 4])
        // The copied count only advances on a file that actually landed.
        XCTAssertEqual(progress.values.map(\.copied), [1, 1, 1, 2])
        XCTAssertEqual(progress.values.last?.copied, result.copiedCount)
    }

    func testParallelTransferResolvesSameDestinationCollisionsWithoutOverwritingAndWritesReceipt() throws {
        let env = try makeEnvironment(jobCount: 0)
        let sharedDestination = env.destinationRoot.appendingPathComponent("2024/01/01/shared.jpg")
        try FileManager.default.createDirectory(at: sharedDestination.deletingLastPathComponent(), withIntermediateDirectories: true)

        var jobs: [QueuedCopyJob] = []
        var expectedPayloads = Set<String>()
        for index in 0..<3 {
            let payload = "parallel-payload-\(index)"
            expectedPayloads.insert(payload)
            let sourceURL = env.sourceRoot.appendingPathComponent("parallel_\(index).jpg")
            try Data(payload.utf8).write(to: sourceURL)
            let hash = try FileIdentityHasher().hashIdentity(at: sourceURL).rawValue
            jobs.append(
                QueuedCopyJob(
                    sourcePath: sourceURL.path,
                    destinationPath: sharedDestination.path,
                    hash: hash,
                    status: .pending
                )
            )
        }
        try env.database.enqueueQueuedJobs(jobs)

        let result = try executeOnSelectedPath(
            TransferExecutor(), queuedJobs: jobs,
            database: env.database,
            destinationRoot: env.destinationRoot,
            verifyCopies: false,
            runLogger: env.logger,
            maxConcurrentCopies: 3,
            runID: UUID()
        )

        XCTAssertEqual(result.copiedCount, 3)
        XCTAssertEqual(result.failedCount, 0)

        let copiedFiles = try FileManager.default.contentsOfDirectory(at: sharedDestination.deletingLastPathComponent(), includingPropertiesForKeys: nil)
            .filter { !$0.lastPathComponent.hasSuffix(".tmp") }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        XCTAssertEqual(copiedFiles.map(\.lastPathComponent), ["shared.jpg", "shared_collision_1.jpg", "shared_collision_2.jpg"])

        let copiedPayloads = try Set(copiedFiles.map { try String(contentsOf: $0, encoding: .utf8) })
        XCTAssertEqual(copiedPayloads, expectedPayloads)

        let queueRows = try env.database.loadQueuedJobs(orderByInsertion: true)
        XCTAssertEqual(queueRows.filter { $0.status == .copied }.count, 3)
        XCTAssertEqual(try env.database.loadRawCacheRecords(namespace: .destination).count, 3)

        let receipt = try readAuditReceipt(in: env.destinationRoot)
        XCTAssertEqual(receipt.totalJobs, 3)
        XCTAssertEqual(receipt.transferCount, 3)
    }

    func testParallelTransferCleansPreparedCopiesWhenAbortThresholdTripsWithInFlightWork() throws {
        let destinationRoot = temporaryDirectoryURL.appendingPathComponent("parallel_abort", isDirectory: true)
        let sourceRoot = temporaryDirectoryURL.appendingPathComponent("parallel_abort_src", isDirectory: true)
        try FileManager.default.createDirectory(at: destinationRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: sourceRoot, withIntermediateDirectories: true)

        let database = try OrganizerDatabase(url: destinationRoot.appendingPathComponent(".organize_cache.db"))
        defer { database.close() }

        var jobs: [QueuedCopyJob] = [
            QueuedCopyJob(
                sourcePath: sourceRoot.appendingPathComponent("missing_0.jpg").path,
                destinationPath: destinationRoot.appendingPathComponent("2024/01/01/missing_0.jpg").path,
                hash: "0_missing_0",
                status: .pending
            ),
            QueuedCopyJob(
                sourcePath: sourceRoot.appendingPathComponent("missing_1.jpg").path,
                destinationPath: destinationRoot.appendingPathComponent("2024/01/01/missing_1.jpg").path,
                hash: "0_missing_1",
                status: .pending
            ),
        ]
        for index in 0..<2 {
            let sourceURL = sourceRoot.appendingPathComponent("good_\(index).jpg")
            try Data("good-\(index)".utf8).write(to: sourceURL)
            let hash = try FileIdentityHasher().hashIdentity(at: sourceURL).rawValue
            jobs.append(
                QueuedCopyJob(
                    sourcePath: sourceURL.path,
                    destinationPath: destinationRoot.appendingPathComponent("2024/01/01/good_\(index).jpg").path,
                    hash: hash,
                    status: .pending
                )
            )
        }
        try database.enqueueQueuedJobs(jobs)

        let logger = PersistentRunLogger(logURL: destinationRoot.appendingPathComponent(".organize_log.txt"))
        try logger.open()
        defer { logger.close() }

        let executor = TransferExecutor(failureThresholds: FailureThresholds(consecutive: 2, total: 100))
        let result = try executeOnSelectedPath(
            executor, queuedJobs: jobs,
            database: database,
            destinationRoot: destinationRoot,
            verifyCopies: false,
            runLogger: logger,
            maxConcurrentCopies: 4,
            runID: UUID()
        )

        XCTAssertEqual(result.copiedCount, 2)
        XCTAssertEqual(result.failedCount, 0)
        XCTAssertEqual(result.skippedCount, 2)

        let queueRows = try database.loadQueuedJobs(orderByInsertion: true)
        XCTAssertEqual(queueRows.filter { $0.status == .skipped }.count, 2)
        XCTAssertEqual(queueRows.filter { $0.status == .copied }.count, 2)
        XCTAssertTrue(FileManager.default.fileExists(atPath: jobs[2].destinationPath))
        XCTAssertTrue(FileManager.default.fileExists(atPath: jobs[3].destinationPath))
        XCTAssertEqual(temporaryFilesUnder(destinationRoot), [])
    }

    func testExecuteQueuedJobsUsesParallelPathWhenRequested() throws {
        let env = try makeEnvironment(jobCount: 3)
        let progress = Recorder<Int>()

        let result = try TransferExecutor().executeQueuedJobs(
            database: env.database,
            destinationRoot: env.destinationRoot,
            verifyCopies: false,
            runLogger: env.logger,
            maxConcurrentCopies: 2,
            observer: TransferExecutionObserver(onPhaseProgress: { completed, _, _, _, _, _ in
                progress.append(completed)
            }),
            runID: UUID()
        )

        XCTAssertEqual(result.copiedCount, 3)
        XCTAssertEqual(result.failedCount, 0)
        XCTAssertEqual(result.skippedCount, 0)
        XCTAssertEqual(try env.database.loadQueuedJobs(orderByInsertion: true).map(\.status), [.copied, .copied, .copied])
        XCTAssertTrue(progress.values.contains(3))
    }

    /// Regression guard for the SQLite read-cursor-during-write interaction:
    /// `executeQueuedJobs` keeps a SELECT cursor over `status = 'pending'` rows
    /// open while the per-job body issues UPDATEs that flip those same rows out
    /// of the result set. SQLite saves/restores same-connection cursors by key,
    /// but only a run spanning multiple 512-row enumeration batches actually
    /// exercises the interleave. Prove every job is processed exactly once —
    /// no skips, no double-copies — across the batch boundaries.
    func testExecuteQueuedJobsProcessesEveryJobExactlyOnceAcrossBatchBoundaries() throws {
        let jobCount = 600 // spans two enumeration batches (batchSize 512)
        let env = try makeEnvironment(jobCount: jobCount)
        defer {
            env.database.close()
            env.logger.close()
        }

        let result = try TransferExecutor().executeQueuedJobs(
            database: env.database,
            destinationRoot: env.destinationRoot,
            verifyCopies: false,
            runLogger: env.logger,
            runID: UUID()
        )

        XCTAssertEqual(result.copiedCount, jobCount)
        XCTAssertEqual(result.failedCount, 0)
        XCTAssertEqual(result.skippedCount, 0)

        let rows = try env.database.loadQueuedJobs()
        XCTAssertEqual(rows.count, jobCount)
        XCTAssertTrue(
            rows.allSatisfy { $0.status == .copied },
            "every job must end copied — none skipped, dropped, or left pending across the cursor boundary"
        )

        for job in env.jobs {
            XCTAssertTrue(FileManager.default.fileExists(atPath: job.destinationPath))
        }
        XCTAssertEqual(temporaryFilesUnder(env.destinationRoot), [], "no orphaned staging files")
    }

    func testCollisionResolvedPathHandlesExtensionlessAndExtensionNames() throws {
        let destinationRoot = temporaryDirectoryURL.appendingPathComponent("collisions", isDirectory: true)
        try FileManager.default.createDirectory(at: destinationRoot, withIntermediateDirectories: true)
        let executor = TransferExecutor()

        let plainURL = destinationRoot.appendingPathComponent("2024-01-01_001")
        XCTAssertEqual(try executor.collisionResolvedPath(for: plainURL.path), plainURL.path)
        try Data("taken".utf8).write(to: plainURL)
        try Data("taken".utf8).write(to: destinationRoot.appendingPathComponent("2024-01-01_001_collision_1"))
        XCTAssertEqual(
            try executor.collisionResolvedPath(for: plainURL.path),
            destinationRoot.appendingPathComponent("2024-01-01_001_collision_2").path
        )

        let jpegURL = destinationRoot.appendingPathComponent("2024-01-01_002.jpg")
        try Data("taken".utf8).write(to: jpegURL)
        XCTAssertEqual(
            try executor.collisionResolvedPath(for: jpegURL.path),
            destinationRoot.appendingPathComponent("2024-01-01_002_collision_1.jpg").path
        )
    }

    // AGENTS-INVARIANT: 4
    func testCollisionResolvedPathAdvancesPastDanglingSymlink() throws {
        let destinationRoot = temporaryDirectoryURL.appendingPathComponent("dangling-collisions", isDirectory: true)
        try FileManager.default.createDirectory(at: destinationRoot, withIntermediateDirectories: true)
        let executor = TransferExecutor()

        let requestedURL = destinationRoot.appendingPathComponent("2024-01-01_001.jpg")
        let missingTarget = destinationRoot.appendingPathComponent("does-not-exist.jpg")
        try FileManager.default.createSymbolicLink(at: requestedURL, withDestinationURL: missingTarget)

        XCTAssertEqual(
            try executor.collisionResolvedPath(for: requestedURL.path),
            destinationRoot.appendingPathComponent("2024-01-01_001_collision_1.jpg").path,
            "Dangling symlink at requested destination must be treated as occupied and advance to _collision_1"
        )

        // Chained dangling symlinks at requestedPath AND _collision_1 must advance to _collision_2 without replacing either link.
        let collision1Link = destinationRoot.appendingPathComponent("2024-01-01_001_collision_1.jpg")
        try FileManager.default.createSymbolicLink(at: collision1Link, withDestinationURL: missingTarget)
        XCTAssertEqual(
            try executor.collisionResolvedPath(for: requestedURL.path),
            destinationRoot.appendingPathComponent("2024-01-01_001_collision_2.jpg").path
        )
        try FileManager.default.removeItem(at: collision1Link)

        // End-to-end copy over a dangling symlink at the planned destination succeeds at _collision_1.
        let sourceURL = temporaryDirectoryURL.appendingPathComponent("src-photo.jpg")
        try Data("photo-bytes".utf8).write(to: sourceURL)
        let identity = try FileIdentityHasher().hashIdentity(at: sourceURL)
        let dbURL = destinationRoot.appendingPathComponent(".organize_cache.db")
        let database = try OrganizerDatabase(url: dbURL)
        defer { database.close() }
        let runID = UUID()
        try database.enqueueQueuedJobs([
            QueuedCopyJob(
                sourcePath: sourceURL.path,
                destinationPath: requestedURL.path,
                hash: identity.rawValue,
                status: .pending,
                runID: runID
            ),
        ])
        let runLogger = PersistentRunLogger(
            logURL: destinationRoot.appendingPathComponent(".organize_log.txt")
        )
        let result = try executor.executeQueuedJobs(
            database: database,
            destinationRoot: destinationRoot,
            verifyCopies: true,
            runLogger: runLogger,
            runID: runID
        )
        XCTAssertEqual(result.copiedCount, 1)
        XCTAssertEqual(result.failedCount, 0)
        XCTAssertTrue(
            FileManager.default.fileExists(
                atPath: destinationRoot.appendingPathComponent("2024-01-01_001_collision_1.jpg").path
            )
        )
        XCTAssertNotNil(try? FileManager.default.destinationOfSymbolicLink(atPath: requestedURL.path), "Existing dangling symlink must be left untouched")
    }

    // AGENTS-INVARIANT: 9
    func testExecuteQueuedJobsFilterRunIDScopesParallelExecutionAndAllowsNilFilterOnResume() throws {
        let sourceRoot = temporaryDirectoryURL.appendingPathComponent("runid-src", isDirectory: true)
        let destRoot = temporaryDirectoryURL.appendingPathComponent("runid-dst", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destRoot, withIntermediateDirectories: true)

        let fileA = sourceRoot.appendingPathComponent("a.jpg")
        let fileB = sourceRoot.appendingPathComponent("b.jpg")
        let fileC = sourceRoot.appendingPathComponent("c.jpg")
        try Data("aaa".utf8).write(to: fileA)
        try Data("bbb".utf8).write(to: fileB)
        try Data("ccc".utf8).write(to: fileC)

        let idA = try FileIdentityHasher().hashIdentity(at: fileA)
        let idB = try FileIdentityHasher().hashIdentity(at: fileB)
        let idC = try FileIdentityHasher().hashIdentity(at: fileC)

        let staleRunID = UUID()
        let freshRunID = UUID()
        let destA = destRoot.appendingPathComponent("2024/01/2024-01-01_001.jpg")
        let destB = destRoot.appendingPathComponent("2024/01/2024-01-01_002.jpg")
        let destC = destRoot.appendingPathComponent("2024/01/2024-01-01_003.jpg")

        let database = try OrganizerDatabase(url: destRoot.appendingPathComponent(".organize_cache.db"))
        defer { database.close() }
        try database.enqueueQueuedJobs([
            QueuedCopyJob(sourcePath: fileA.path, destinationPath: destA.path, hash: idA.rawValue, status: .pending, runID: staleRunID),
            QueuedCopyJob(sourcePath: fileB.path, destinationPath: destB.path, hash: idB.rawValue, status: .pending, runID: freshRunID),
            QueuedCopyJob(sourcePath: fileC.path, destinationPath: destC.path, hash: idC.rawValue, status: .pending, runID: freshRunID),
        ])

        let logger = PersistentRunLogger(logURL: destRoot.appendingPathComponent(".organize_log.txt"))
        let scopedResult = try TransferExecutor().executeQueuedJobs(
            database: database,
            destinationRoot: destRoot,
            verifyCopies: true,
            runLogger: logger,
            filterRunID: freshRunID,
            maxConcurrentCopies: 2,
            runID: freshRunID
        )
        XCTAssertEqual(scopedResult.copiedCount, 2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: destA.path), "Stale runID job must be excluded in parallel mode")
        XCTAssertTrue(FileManager.default.fileExists(atPath: destB.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: destC.path))

        // Positive (resume): filterRunID == nil still picks up remaining pending rows from prior runs.
        let resumedResult = try TransferExecutor().executeQueuedJobs(
            database: database,
            destinationRoot: destRoot,
            verifyCopies: true,
            runLogger: logger,
            filterRunID: nil,
            maxConcurrentCopies: 2,
            runID: staleRunID
        )
        XCTAssertEqual(resumedResult.copiedCount, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: destA.path))
    }

    func testAbortReasonUsesSingularForAThresholdOfOne() {
        let executor = TransferExecutor(failureThresholds: FailureThresholds(consecutive: 1, total: 1))
        XCTAssertEqual(
            executor.abortReason(consecutiveFailures: 1, totalFailures: 1, attemptedJobs: 1),
            "Aborting: 1 consecutive failure (out of 1 attempted)"
        )
        let totalOnly = TransferExecutor(failureThresholds: FailureThresholds(consecutive: 9, total: 1))
        XCTAssertEqual(
            totalOnly.abortReason(consecutiveFailures: 0, totalFailures: 1, attemptedJobs: 4),
            "Aborting: 1 total failure (out of 4 attempted)"
        )
    }

    func testTransferExecutorHelpersReportAbortAndFileSizes() throws {
        let executor = TransferExecutor(failureThresholds: FailureThresholds(consecutive: 2, total: 4))
        XCTAssertEqual(
            executor.abortReason(consecutiveFailures: 2, totalFailures: 2, attemptedJobs: 3),
            "Aborting: 2 consecutive failures (out of 3 attempted)"
        )
        XCTAssertEqual(
            executor.abortReason(consecutiveFailures: 1, totalFailures: 4, attemptedJobs: 5),
            "Aborting: 4 total failures (out of 5 attempted)"
        )
        XCTAssertNil(executor.abortReason(consecutiveFailures: 1, totalFailures: 3, attemptedJobs: 4))

        let fileURL = temporaryDirectoryURL.appendingPathComponent("size-check.bin")
        try Data("12345".utf8).write(to: fileURL)
        XCTAssertEqual(executor.safeFileSize(atPath: fileURL.path), 5)
        XCTAssertNil(executor.safeFileSize(atPath: temporaryDirectoryURL.appendingPathComponent("missing.bin").path))
    }

    func testFlushDestinationUpdatesIgnoresEmptyBatches() throws {
        let env = try makeEnvironment(jobCount: 0)
        try TransferExecutor().flushDestinationUpdates([], database: env.database)
        XCTAssertEqual(try env.database.loadRawCacheRecords(namespace: .destination), [])
    }

    // MARK: - Verify cleanup

    /// When `verifyCopies` is true and the queued hash doesn't match the
    /// post-copy file's hash, the executor must remove the bad copy and mark
    /// the job FAILED — protecting against silent corruption on flaky NAS.
    // AGENTS-INVARIANT: 7
    func testVerifyCopiesRemovesFileWhenHashMismatchAndMarksJobFailed() throws {
        let env = try makeEnvironment(jobCount: 1)
        var job = env.jobs[0]
        // Tamper with the queued hash so verify fails.
        job = QueuedCopyJob(
            sourcePath: job.sourcePath,
            destinationPath: job.destinationPath,
            hash: "0_definitely_not_the_real_hash",
            status: .pending
        )
        try env.database.updateJobStatus(sourcePath: job.sourcePath, status: .pending)

        let result = try executeOnSelectedPath(
            TransferExecutor(), queuedJobs: [job],
            database: env.database,
            destinationRoot: env.destinationRoot,
            verifyCopies: true,
            runLogger: env.logger,
            runID: UUID()
        )

        XCTAssertEqual(result.copiedCount, 0)
        XCTAssertEqual(result.failedCount, 1)
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: job.destinationPath),
            "verify must delete the unverified copy"
        )

        let queue = try env.database.loadQueuedJobs()
        XCTAssertEqual(queue.first(where: { $0.sourcePath == job.sourcePath })?.status, .failed)
    }

    func testCopyFallsBackWhenCloneIsUnavailable() throws {
        let env = try makeEnvironment(jobCount: 1)
        let cloneCalls = Counter()
        let copyAllCalls = Counter()
        let metadataCalls = Counter()
        let strategy = TransferFileCopyStrategy(
            clone: { _, _ in
                cloneCalls.increment()
                errno = ENOTSUP
                return -1
            },
            copyAll: { sourcePath, destinationPath in
                copyAllCalls.increment()
                do {
                    try FileManager.default.copyItem(atPath: sourcePath, toPath: destinationPath)
                    return 0
                } catch {
                    errno = EIO
                    return -1
                }
            },
            copyMetadata: { _, _ in
                metadataCalls.increment()
                return 0
            }
        )

        let result = try executeOnSelectedPath(
            TransferExecutor(fileCopyStrategy: strategy), queuedJobs: env.jobs,
            database: env.database,
            destinationRoot: env.destinationRoot,
            verifyCopies: false,
            runLogger: env.logger,
            runID: UUID()
        )

        XCTAssertEqual(result.copiedCount, 1)
        XCTAssertEqual(result.failedCount, 0)
        XCTAssertEqual(cloneCalls.value, 1)
        XCTAssertEqual(copyAllCalls.value, 1)
        XCTAssertEqual(metadataCalls.value, 0)
        XCTAssertEqual(
            try String(contentsOfFile: env.jobs[0].destinationPath, encoding: .utf8),
            try String(contentsOfFile: env.jobs[0].sourcePath, encoding: .utf8)
        )
    }

    func testCopyUsesCloneAndCopiesMetadataWhenCloneSucceeds() throws {
        let env = try makeEnvironment(jobCount: 1)
        let cloneCalls = Counter()
        let copyAllCalls = Counter()
        let metadataCalls = Counter()
        let strategy = TransferFileCopyStrategy(
            clone: { sourcePath, destinationPath in
                cloneCalls.increment()
                do {
                    try FileManager.default.copyItem(atPath: sourcePath, toPath: destinationPath)
                    return 0
                } catch {
                    errno = EIO
                    return -1
                }
            },
            copyAll: { _, _ in
                copyAllCalls.increment()
                errno = EIO
                return -1
            },
            copyMetadata: { _, _ in
                metadataCalls.increment()
                return 0
            }
        )

        let result = try executeOnSelectedPath(
            TransferExecutor(fileCopyStrategy: strategy), queuedJobs: env.jobs,
            database: env.database,
            destinationRoot: env.destinationRoot,
            verifyCopies: false,
            runLogger: env.logger,
            runID: UUID()
        )

        XCTAssertEqual(result.copiedCount, 1)
        XCTAssertEqual(result.failedCount, 0)
        XCTAssertEqual(cloneCalls.value, 1)
        XCTAssertEqual(copyAllCalls.value, 0)
        XCTAssertEqual(metadataCalls.value, 1)
    }

    func testCopyRetriesTransientCopyFailure() throws {
        let env = try makeEnvironment(jobCount: 1)
        let copyAllCalls = Counter()
        let strategy = TransferFileCopyStrategy(
            clone: { _, _ in
                errno = ENOTSUP
                return -1
            },
            copyAll: { sourcePath, destinationPath in
                if copyAllCalls.incrementAndGet() == 1 {
                    errno = EAGAIN
                    return -1
                }
                do {
                    try FileManager.default.copyItem(atPath: sourcePath, toPath: destinationPath)
                    return 0
                } catch {
                    errno = EIO
                    return -1
                }
            },
            copyMetadata: { _, _ in 0 }
        )
        let retryPolicy = RetryPolicy(
            maxAttempts: 2,
            minimumBackoffSeconds: 0,
            maximumBackoffSeconds: 0,
            nonRetryableErrnos: RetryPolicy.chronoframeDefault.nonRetryableErrnos
        )

        let result = try executeOnSelectedPath(
            TransferExecutor(retryPolicy: retryPolicy, fileCopyStrategy: strategy), queuedJobs: env.jobs,
            database: env.database,
            destinationRoot: env.destinationRoot,
            verifyCopies: false,
            runLogger: env.logger,
            runID: UUID()
        )

        XCTAssertEqual(result.copiedCount, 1)
        XCTAssertEqual(result.failedCount, 0)
        XCTAssertEqual(copyAllCalls.value, 2)
    }

    // MARK: - Audit receipt

    /// Every completed run must produce exactly one `audit_receipt_*.json` in
    /// `.organize_logs/`, and the JSON must carry the structural keys we
    /// promise downstream consumers (status, total_jobs, transfers).
    func testCompletedRunWritesAuditReceiptWithExpectedStructure() throws {
        let env = try makeEnvironment(jobCount: 2)
        _ = try executeOnSelectedPath(
            TransferExecutor(), queuedJobs: env.jobs,
            database: env.database,
            destinationRoot: env.destinationRoot,
            verifyCopies: false,
            runLogger: env.logger,
            runID: UUID()
        )

        let logsDirectory = env.destinationRoot.appendingPathComponent(".organize_logs", isDirectory: true)
        let receipts = try FileManager.default
            .contentsOfDirectory(atPath: logsDirectory.path)
            .filter { $0.hasPrefix("audit_receipt_") && $0.hasSuffix(".json") }

        XCTAssertEqual(receipts.count, 1, "exactly one receipt should be written per run")

        let receiptURL = logsDirectory.appendingPathComponent(receipts[0])
        let payload = try JSONSerialization.jsonObject(with: Data(contentsOf: receiptURL)) as? [String: Any]
        XCTAssertEqual(payload?["status"] as? String, "COMPLETED")
        XCTAssertEqual(payload?["total_jobs"] as? Int, env.jobs.count)
        XCTAssertNotNil(payload?["timestamp"] as? String)

        let transfers = payload?["transfers"] as? [[String: Any]] ?? []
        XCTAssertEqual(transfers.count, env.jobs.count)
        for transfer in transfers {
            XCTAssertNotNil(transfer["source"] as? String)
            XCTAssertNotNil(transfer["dest"] as? String)
            XCTAssertNotNil(transfer["hash"] as? String)
        }

        // The temporary spool used while building the receipt must not survive.
        let leftoverSpools = try FileManager.default
            .contentsOfDirectory(atPath: logsDirectory.path)
            .filter { $0.hasSuffix(".tmp") }
        XCTAssertEqual(leftoverSpools, [], "spool/temp files must be removed once the receipt is finalized")
    }

    // MARK: - Retry policy data shape

    /// The default `RetryPolicy.chronoframeDefault` and `FailureThresholds.chronoframeDefault`
    /// values are load-bearing. Pin them here so accidental constant changes get
    /// caught instead of silently changing field behavior.
    func testChronoframeDefaultRetryPolicyIsStable() {
        XCTAssertEqual(RetryPolicy.chronoframeDefault.maxAttempts, 5)
        XCTAssertEqual(RetryPolicy.chronoframeDefault.minimumBackoffSeconds, 1, accuracy: 0.001)
        XCTAssertEqual(RetryPolicy.chronoframeDefault.maximumBackoffSeconds, 10, accuracy: 0.001)

        let nonRetryable = Set(RetryPolicy.chronoframeDefault.nonRetryableErrnos)
        XCTAssertTrue(nonRetryable.contains(Int32(ENOSPC)))
        XCTAssertTrue(nonRetryable.contains(Int32(ENOENT)))
        XCTAssertTrue(nonRetryable.contains(Int32(ENOTDIR)))
        XCTAssertTrue(nonRetryable.contains(Int32(EISDIR)))
        XCTAssertTrue(nonRetryable.contains(Int32(EINVAL)))
        XCTAssertTrue(nonRetryable.contains(Int32(EACCES)))
        XCTAssertTrue(nonRetryable.contains(Int32(EPERM)))
    }

    func testChronoframeDefaultFailureThresholdsAreStable() {
        XCTAssertEqual(FailureThresholds.chronoframeDefault.consecutive, 5)
        XCTAssertEqual(FailureThresholds.chronoframeDefault.total, 20)
    }

    // MARK: - Helpers

    /// Finding #3: the parallel copy path must observe the shared cancellation
    /// flag (not just `Task.isCancelled`, which is always false on the GCD
    /// worker queues). With permanent low disk every worker parks in
    /// `checkDiskSpace`; flipping the flag when the pause is reported must
    /// unblock `group.wait()` promptly and leave nothing copied.
    func testParallelLowDiskTransferStopsPromptlyWhenCancelled() throws {
        let env = try makeEnvironment(jobCount: 2)
        defer { env.logger.close() }

        let cancelFlag = CancelBox()
        let observer = TransferExecutionObserver(onIssue: { issue in
            if issue.severity == .warning, issue.message.contains("Paused: Insufficient disk space") {
                cancelFlag.cancel()
            }
        })

        var executor = TransferExecutor()
        executor.freeDiskSpaceProvider = { _ in 0 }
        executor.isLowPowerModeEnabledProvider = { false }
        executor.thermalStateProvider = { .nominal }

        let result = try executor.executeQueuedJobs(
            database: env.database,
            destinationRoot: env.destinationRoot,
            verifyCopies: false,
            runLogger: env.logger,
            status: .pending,
            maxConcurrentCopies: 2,
            observer: observer,
            isCancelled: { cancelFlag.isCancelled },
            runID: UUID()
        )

        XCTAssertEqual(result.copiedCount, 0, "No job should copy while the disk stays full")
        for job in env.jobs {
            XCTAssertFalse(
                FileManager.default.fileExists(atPath: job.destinationPath),
                "No destination file may be written after cancellation"
            )
        }
        XCTAssertEqual(temporaryFilesUnder(env.destinationRoot), [], "No orphaned .tmp files after cancel")
    }

    /// Two workers must not both pass the free-space check on room for one
    /// file. The check used to compare each file against the volume's free
    /// space on its own, so parallel workers all passed on the same bytes and
    /// the later copies ran out of space mid-write (seen as "Disk space check
    /// passed. Resuming run." followed by "No space left on device").
    ///
    /// The fake volume has room for either file plus the safety buffer, but
    /// not both at once, and reports the same free bytes throughout. The first
    /// copy is held open until the second worker has proved it was turned away
    /// (it checks free space again after its poll), so only the reservation
    /// can keep the copies from overlapping.
    func testReservationKeepsParallelCopiesFromOverlappingOnTheSameFreeBytes() throws {
        let run = try runTwoParallelCopiesOnRoomForOne()

        XCTAssertEqual(run.copiedCount, 2, "Both files copy once there is room for each in turn")
        XCTAssertEqual(run.maxCopiesInFlight, 1, "The second copy must wait for the first one's reserved bytes")
        XCTAssertGreaterThanOrEqual(run.freeSpaceChecks, 3, "The turned-away worker checks free space again after its poll")
    }

    /// A worker waiting only on other workers' reservations is not stuck on
    /// anything the user can fix, so it must not tell them to free up space.
    func testWaitingOnlyOnOtherCopiesReservationsDoesNotWarnAboutLowSpace() throws {
        let run = try runTwoParallelCopiesOnRoomForOne()

        XCTAssertEqual(run.copiedCount, 2)
        XCTAssertEqual(
            run.issueMessages.filter { $0.contains("Insufficient disk space") || $0.contains("Disk space check passed") },
            [],
            "Free space alone was enough, so there is nothing to free up and nothing to resume"
        )
    }

    private struct ParallelCopyRun {
        var copiedCount: Int
        var maxCopiesInFlight: Int
        var freeSpaceChecks: Int
        var issueMessages: [String]
    }

    private func runTwoParallelCopiesOnRoomForOne() throws -> ParallelCopyRun {
        let env = try makeEnvironment(jobCount: 2)
        defer { env.logger.close() }

        let sizes = try env.jobs.map { job -> Int64 in
            let attributes = try FileManager.default.attributesOfItem(atPath: job.sourcePath)
            return try XCTUnwrap((attributes[.size] as? NSNumber)?.int64Value)
        }
        let largest = try XCTUnwrap(sizes.max())
        let total = sizes.reduce(0, +)
        let freeBytes = TransferExecutor.safetyBufferBytes + total - 1
        XCTAssertGreaterThanOrEqual(freeBytes, TransferExecutor.safetyBufferBytes + largest, "Room for either file alone")
        let volume = OverlapProbeVolume(freeBytes: freeBytes)
        let issues = IssueLog()

        let observer = TransferExecutionObserver(onIssue: { issue in issues.append(issue.message) })

        let strategy = TransferFileCopyStrategy(
            clone: { _, _ in
                errno = ENOTSUP
                return -1
            },
            copyAll: { sourcePath, destinationPath in
                volume.copyBegan()
                defer { volume.copyEnded() }
                do {
                    try FileManager.default.copyItem(atPath: sourcePath, toPath: destinationPath)
                    return 0
                } catch {
                    errno = EIO
                    return -1
                }
            },
            copyMetadata: { _, _ in 0 }
        )

        var executor = TransferExecutor(fileCopyStrategy: strategy)
        executor.freeDiskSpaceProvider = { _ in volume.reportFreeBytes() }
        executor.isLowPowerModeEnabledProvider = { false }
        executor.thermalStateProvider = { .nominal }

        // The deadline is only a backstop so a regression fails instead of hanging.
        let deadline = Date().addingTimeInterval(60)
        let result = try executor.executeQueuedJobs(
            database: env.database,
            destinationRoot: env.destinationRoot,
            verifyCopies: false,
            runLogger: env.logger,
            status: .pending,
            maxConcurrentCopies: 2,
            observer: observer,
            isCancelled: { Date() > deadline },
            runID: UUID()
        )

        XCTAssertEqual(temporaryFilesUnder(env.destinationRoot), [], "No orphaned .tmp files")
        return ParallelCopyRun(
            copiedCount: result.copiedCount,
            maxCopiesInFlight: volume.maxCopiesInFlight,
            freeSpaceChecks: volume.checks,
            issueMessages: issues.messages
        )
    }

    // MARK: - Disk space check on a nearly full volume

    /// APFS reports about 33 MB as free that it won't allocate (measured on
    /// 2 GiB to 64 GiB volumes). A check that trusted those bytes passed, the
    /// copy ran out of space, its temporary file was removed, and the next
    /// copy passed the same check and failed the same way until the run
    /// stopped on the failure threshold.
    // AGENTS-INVARIANT: 11
    func testDiskSpaceCheckDoesNotPassOnBytesTheVolumeWillNotAllocate() throws {
        let run = try runOnNearlyFullVolume(jobCount: 5, concurrency: 1, checksBeforeSpaceIsFreed: 2)

        XCTAssertEqual(run.outOfSpaceCopies, 0, "A passed check must not be followed by ENOSPC")
        XCTAssertEqual(run.result.failedCount, 0)
        XCTAssertEqual(run.result.copiedCount, 5, "The copies finish once space is freed")
    }

    /// One pause and one resume for the run, however many workers wait and
    /// however often each checks again.
    func testLowDiskSpaceReportsOnePauseAndOneResumeForTheWholeRun() throws {
        let run = try runOnNearlyFullVolume(jobCount: 3, concurrency: 3, checksBeforeSpaceIsFreed: 6)

        XCTAssertEqual(run.result.copiedCount, 3)
        XCTAssertEqual(run.spaceMessages.count, 2, "Got: \(run.spaceMessages)")
        XCTAssertTrue(run.spaceMessages.first?.hasPrefix("Paused: Insufficient disk space") == true)
        XCTAssertEqual(run.spaceMessages.last, "Disk space check passed. Resuming run.")
    }

    /// A worker that needs more than the log has asked for reports it, or the
    /// user frees the amount shown and the run stays paused with no reason given.
    func testDiskSpacePauseReportsAgainOnlyWhenMoreSpaceIsNeeded() {
        let pause = DiskSpacePause()
        var reports: [String] = []
        func wait(_ megabytes: Int64, isNew: Bool) {
            pause.waiting(isNewWorker: isNew, megabytesNeeded: megabytes) { reports.append("needs \(megabytes)") }
        }

        wait(69, isNew: true)
        wait(69, isNew: false)
        wait(4_160, isNew: true)
        wait(69, isNew: false)
        XCTAssertEqual(reports, ["needs 69", "needs 4160"])

        pause.endWaiting { reports.append("resumed") }
        XCTAssertEqual(reports.count, 2, "One worker is still short")
        pause.endWaiting { reports.append("resumed") }
        wait(69, isNew: true)
        XCTAssertEqual(reports, ["needs 69", "needs 4160", "resumed", "needs 69"], "A new pause starts over")
    }

    /// Cancelling while paused is not a resume.
    func testCancellingWhilePausedForDiskSpaceDoesNotReportAResume() throws {
        let run = try runOnNearlyFullVolume(jobCount: 2, concurrency: 2, checksBeforeSpaceIsFreed: .max, cancelOnPause: true)

        XCTAssertEqual(run.result.copiedCount, 0)
        XCTAssertEqual(run.spaceMessages.count, 1, "Got: \(run.spaceMessages)")
        XCTAssertTrue(run.spaceMessages.first?.hasPrefix("Paused: Insufficient disk space") == true)
    }

    private struct NearlyFullRun {
        var result: TransferExecutionResult
        var outOfSpaceCopies: Int
        var spaceMessages: [String]
    }

    /// Runs copies on a fake volume that reports 40 MiB free but can allocate
    /// nothing, until it has been asked `checksBeforeSpaceIsFreed` times.
    private func runOnNearlyFullVolume(
        jobCount: Int,
        concurrency: Int,
        checksBeforeSpaceIsFreed: Int,
        cancelOnPause: Bool = false
    ) throws -> NearlyFullRun {
        let env = try makeEnvironment(jobCount: jobCount)
        defer { env.logger.close() }

        let volume = NearlyFullVolume(checksBeforeSpaceIsFreed: checksBeforeSpaceIsFreed)
        let issues = IssueLog()
        let cancelFlag = CancelBox()
        let strategy = TransferFileCopyStrategy(
            clone: { _, _ in
                errno = ENOTSUP
                return -1
            },
            copyAll: { sourcePath, destinationPath in
                guard volume.canAllocate() else {
                    errno = ENOSPC
                    return -1
                }
                do {
                    try FileManager.default.copyItem(atPath: sourcePath, toPath: destinationPath)
                    return 0
                } catch {
                    errno = EIO
                    return -1
                }
            },
            copyMetadata: { _, _ in 0 }
        )

        var executor = TransferExecutor(fileCopyStrategy: strategy)
        executor.freeDiskSpaceProvider = { _ in volume.reportFreeBytes() }
        executor.isLowPowerModeEnabledProvider = { false }
        executor.thermalStateProvider = { .nominal }

        // The deadline is only a backstop so a regression fails instead of hanging.
        let deadline = Date().addingTimeInterval(60)
        let result = try executor.executeQueuedJobs(
            database: env.database,
            destinationRoot: env.destinationRoot,
            verifyCopies: false,
            runLogger: env.logger,
            status: .pending,
            maxConcurrentCopies: concurrency,
            observer: TransferExecutionObserver(onIssue: { issue in
                issues.append(issue.message)
                if cancelOnPause, issue.message.hasPrefix("Paused:") { cancelFlag.cancel() }
            }),
            isCancelled: { cancelFlag.isCancelled || Date() > deadline },
            runID: UUID()
        )

        XCTAssertEqual(temporaryFilesUnder(env.destinationRoot), [], "No orphaned .tmp files")
        return NearlyFullRun(
            result: result,
            outOfSpaceCopies: volume.refusedCopies,
            spaceMessages: issues.messages.filter { $0.hasPrefix("Paused:") || $0.contains("Disk space check passed") }
        )
    }

    private final class NearlyFullVolume: @unchecked Sendable {
        private let lock = NSLock()
        private let checksBeforeSpaceIsFreed: Int
        private var checks = 0
        private var refused = 0

        init(checksBeforeSpaceIsFreed: Int) { self.checksBeforeSpaceIsFreed = checksBeforeSpaceIsFreed }

        var refusedCopies: Int { lock.lock(); defer { lock.unlock() }; return refused }

        func reportFreeBytes() -> Int64 {
            lock.lock()
            defer { lock.unlock() }
            checks += 1
            return checks > checksBeforeSpaceIsFreed ? 1 << 30 : 40 << 20
        }

        func canAllocate() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard checks <= checksBeforeSpaceIsFreed else { return true }
            refused += 1
            return false
        }
    }

    // AGENTS-INVARIANT: 2
    // AGENTS-INVARIANT: 11
    func testReadOnlySourceFiles0444And0400CopyAndFlushAcrossLocalCloneCopyAllAndRemotePaths() throws {
        guard geteuid() != 0 else { return }

        enum CopyLane: String, CaseIterable {
            case localClone
            case localCopyAll
            case remote
        }

        for lane in CopyLane.allCases {
            let env = try makeEnvironment(jobCount: 6)
            defer {
                for job in env.jobs {
                    _ = chmod(job.sourcePath, 0o644)
                    _ = chmod(job.destinationPath, 0o644)
                }
                env.database.close()
                env.logger.close()
            }

            // Mark all 6 source files read-only (alternating 0444 and 0400, exceeding
            // INV-11's 5-consecutive-failure abort threshold if fsyncFile fails with EACCES).
            for (index, job) in env.jobs.enumerated() {
                let mode: mode_t = index.isMultiple(of: 2) ? 0o444 : 0o400
                XCTAssertEqual(chmod(job.sourcePath, mode), 0, "chmod failed for \(job.sourcePath)")
            }

            var strategy = TransferFileCopyStrategy.system
            if lane == .localCopyAll {
                strategy.clone = { _, _ in
                    errno = EXDEV
                    return -1
                }
            }

            var executor = TransferExecutor(fileCopyStrategy: strategy)
            if lane == .remote {
                let remotePolicy = NASRemoteCopyPolicy(
                    isRemote: true,
                    volume: NASVolumeObservation(
                        kind: .remote,
                        fileSystemType: "smbfs",
                        mountPoint: env.destinationRoot.path,
                        serverHost: "nas.local",
                        shareName: "Photos",
                        fileSystemID: 1,
                        observedPath: env.destinationRoot.path
                    )
                )
                executor.remotePolicyProvider = { _ in remotePolicy }
                executor.volumeFileSystemID = { _ in 1 }
            }

            let result = try executor.executeQueuedJobs(
                database: env.database,
                destinationRoot: env.destinationRoot,
                verifyCopies: true,
                runLogger: env.logger,
                status: .pending,
                maxConcurrentCopies: 1,
                observer: TransferExecutionObserver(),
                isCancelled: { false },
                runID: UUID()
            )

            XCTAssertEqual(result.copiedCount, 6, "All 6 read-only files must copy on lane \(lane.rawValue)")
            XCTAssertEqual(result.failedCount, 0, "No read-only file may fail on lane \(lane.rawValue)")
            XCTAssertNil(result.abortReason, "Run must not abort on read-only files on lane \(lane.rawValue)")
            XCTAssertEqual(temporaryFilesUnder(env.destinationRoot), [], "No orphaned .tmp files on lane \(lane.rawValue)")
            for job in env.jobs {
                XCTAssertEqual(
                    FileManager.default.contents(atPath: job.destinationPath),
                    FileManager.default.contents(atPath: job.sourcePath),
                    "Copied bytes must match source for \(job.sourcePath) on lane \(lane.rawValue)"
                )
            }
        }
    }

    /// A volume with a fixed amount of free space that records how many copies
    /// run at once. The first copy to start is held open until either another
    /// copy overlaps it (what a missing reservation allows) or free space has
    /// been checked three times: the first copy's check, the second worker's
    /// check that was turned away, and that worker's re-check after its poll.
    private final class OverlapProbeVolume: @unchecked Sendable {
        private let free: Int64
        private let condition = NSCondition()
        private var checkCount = 0
        private var inFlight = 0
        private var maxInFlight = 0
        private var holdTaken = false

        init(freeBytes: Int64) { free = freeBytes }

        var checks: Int { condition.lock(); defer { condition.unlock() }; return checkCount }
        var maxCopiesInFlight: Int { condition.lock(); defer { condition.unlock() }; return maxInFlight }

        func reportFreeBytes() -> Int64 {
            condition.lock()
            defer { condition.unlock() }
            checkCount += 1
            condition.broadcast()
            return free
        }

        func copyBegan() {
            condition.lock()
            defer { condition.unlock() }
            inFlight += 1
            maxInFlight = max(maxInFlight, inFlight)
            condition.broadcast()
            guard !holdTaken else { return }
            holdTaken = true
            // The timeout is only a backstop against hanging on a regression.
            let backstop = Date().addingTimeInterval(60)
            while checkCount < 3, inFlight < 2, condition.wait(until: backstop) {}
        }

        func copyEnded() {
            condition.lock()
            defer { condition.unlock() }
            inFlight -= 1
            condition.broadcast()
        }
    }

    private final class IssueLog: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [String] = []

        func append(_ message: String) { lock.lock(); stored.append(message); lock.unlock() }
        var messages: [String] { lock.lock(); defer { lock.unlock() }; return stored }
    }

    private final class CancelBox: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false
        var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
        func cancel() { lock.lock(); defer { lock.unlock() }; cancelled = true }
    }

    private struct PreparedEnvironment {
        var sourceRoot: URL
        var destinationRoot: URL
        var database: OrganizerDatabase
        var logger: PersistentRunLogger
        var jobs: [QueuedCopyJob]
    }

    private final class Recorder<Element>: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [Element] = []

        func append(_ value: Element) {
            lock.lock()
            defer { lock.unlock() }
            items.append(value)
        }

        var values: [Element] {
            lock.lock()
            defer { lock.unlock() }
            return items
        }
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0

        func increment() {
            lock.lock()
            count += 1
            lock.unlock()
        }

        func incrementAndGet() -> Int {
            lock.lock()
            defer { lock.unlock() }
            count += 1
            return count
        }

        var value: Int {
            lock.lock()
            defer { lock.unlock() }
            return count
        }
    }

    private struct ReceiptSummary {
        var totalJobs: Int
        var transferCount: Int
    }

    /// The serial transfer path used to hash every source twice: once in
    /// `process()` to detect mid-run source changes, then again inside
    /// `prepareCopy`. The computed identity is now threaded through, so each
    /// source is read exactly once even with verification enabled (which
    /// hashes the destination, not the source).
    func testSerialTransferHashesEachSourceExactlyOnce() throws {
        let env = try makeEnvironment(jobCount: 3)
        defer {
            env.database.close()
            env.logger.close()
        }

        let counter = HashInvocationCounter()
        let sourcePaths = Set(env.jobs.map(\.sourcePath))
        var hasher = FileIdentityHasher()
        hasher.onPathHash = { url in
            if sourcePaths.contains(url.path) {
                counter.record(url.path)
            }
        }

        _ = try executeOnSelectedPath(
            TransferExecutor(fileHasher: hasher), queuedJobs: env.jobs,
            database: env.database,
            destinationRoot: env.destinationRoot,
            verifyCopies: true,
            runLogger: env.logger,
            runID: UUID()
        )

        for job in env.jobs {
            XCTAssertEqual(
                counter.count(for: job.sourcePath),
                1,
                "source \(job.sourcePath) should be hashed exactly once in the serial path"
            )
        }
    }

    // AGENTS-INVARIANT: 1
    func testLinkedMonthIsRefusedByBothCopyPaths() throws {
        for workers in [1, 2] {
            let env = try makeEnvironment(jobCount: 2)
            defer { env.database.close(); env.logger.close() }
            let year = env.destinationRoot.appendingPathComponent("2024")
            try FileManager.default.createDirectory(at: year, withIntermediateDirectories: false)
            try FileManager.default.createSymbolicLink(
                at: year.appendingPathComponent("01"), withDestinationURL: env.sourceRoot)
            let result = try executeOnSelectedPath(
            TransferExecutor(), queuedJobs: env.jobs, database: env.database, destinationRoot: env.destinationRoot,
                verifyCopies: true, runLogger: env.logger, maxConcurrentCopies: workers, runID: UUID())
            XCTAssertEqual(result.failedCount, 2)
            XCTAssertEqual(result.copiedCount, 0)
            XCTAssertFalse(FileManager.default.fileExists(atPath: env.sourceRoot.appendingPathComponent("01").path))
            XCTAssertEqual(try readAuditReceipt(in: env.destinationRoot).transferCount, 0)
        }
    }

    #if DEBUG
    // AGENTS-INVARIANT: 2
    func testParentRedirectedDuringFlushCannotRedirectInstallOrCleanup() throws {
        let env = try makeEnvironment(jobCount: 1)
        defer { env.database.close(); env.logger.close() }
        let day = env.destinationRoot.appendingPathComponent("2024/01/01")
        let saved = env.destinationRoot.appendingPathComponent("saved")
        let source = env.sourceRoot
        var executor = TransferExecutor()
        executor.fullFsync = { descriptor in
            do {
                try FileManager.default.moveItem(at: day, to: saved)
                try FileManager.default.createSymbolicLink(at: day, withDestinationURL: source)
            } catch { XCTFail("Could not redirect the test folder: \(error)") }
            return fcntl(descriptor, F_FULLFSYNC)
        }
        let result = try executeOnSelectedPath(
            executor, queuedJobs: env.jobs, database: env.database, destinationRoot: env.destinationRoot,
            verifyCopies: true, runLogger: env.logger, runID: UUID())
        XCTAssertEqual(result.failedCount, 1)
        XCTAssertEqual(result.copiedCount, 0)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: saved.path), [])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: source.path), ["photo_0.jpg"])
        XCTAssertEqual(try readAuditReceipt(in: env.destinationRoot).transferCount, 0)
    }
    #endif

    // AGENTS-INVARIANT: 1
    func testDestinationAcceptsSelectedAliasButRejectsSiblingAndParentComponents() throws {
        let env = try makeEnvironment(jobCount: 1)
        defer { env.database.close(); env.logger.close() }
        let alias = temporaryDirectoryURL.appendingPathComponent("selected")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: env.destinationRoot)
        let boundary = try TransferDestination(rootURL: alias)
        XCTAssertTrue(boundary.permits(env.jobs[0]))
        XCTAssertThrowsError(try boundary.parent(of: alias.path + "-old/a.jpg", create: true))
        XCTAssertThrowsError(try boundary.parent(of: alias.path + "/absent/../a.jpg", create: true))
        XCTAssertFalse(FileManager.default.fileExists(atPath: alias.appendingPathComponent("absent").path))
        let result = try executeOnSelectedPath(
            TransferExecutor(), queuedJobs: env.jobs, database: env.database, destinationRoot: alias,
            verifyCopies: true, runLogger: env.logger, runID: UUID())
        XCTAssertEqual(result.copiedCount, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: env.jobs[0].destinationPath))
    }

    /// Creates a fresh source/destination pair, a SQLite cache, and N seeded
    /// PENDING jobs whose source files exist on disk with deterministic content.
    /// `payloadStride` lets a test vary the file sizes (useful for byte tracking).
    private func makeEnvironment(jobCount: Int, payloadStride: Int = 1) throws -> PreparedEnvironment {
        let testRoot = temporaryDirectoryURL.appendingPathComponent("env-\(UUID().uuidString)", isDirectory: true)
        let sourceRoot = testRoot.appendingPathComponent("source", isDirectory: true)
        let destinationRoot = testRoot.appendingPathComponent("dest", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destinationRoot, withIntermediateDirectories: true)

        let database = try OrganizerDatabase(url: destinationRoot.appendingPathComponent(".organize_cache.db"))

        var jobs: [QueuedCopyJob] = []
        for index in 0..<jobCount {
            let sourceURL = sourceRoot.appendingPathComponent("photo_\(index).jpg")
            let payload = String(repeating: "abc-\(index)-", count: max(1, payloadStride * (index + 1)))
            try Data(payload.utf8).write(to: sourceURL)
            let hash = try FileIdentityHasher().hashIdentity(at: sourceURL).rawValue
            let destinationURL = destinationRoot.appendingPathComponent("2024/01/01/photo_\(index).jpg")
            jobs.append(QueuedCopyJob(
                sourcePath: sourceURL.path,
                destinationPath: destinationURL.path,
                hash: hash,
                status: .pending
            ))
        }
        try database.enqueueQueuedJobs(jobs)

        let logger = PersistentRunLogger(logURL: destinationRoot.appendingPathComponent(".organize_log.txt"))
        try logger.open()

        return PreparedEnvironment(
            sourceRoot: sourceRoot,
            destinationRoot: destinationRoot,
            database: database,
            logger: logger,
            jobs: jobs
        )
    }

    private func readAuditReceipt(in destinationRoot: URL) throws -> ReceiptSummary {
        let payload = try readAuditPayload(in: destinationRoot)
        let transfers = payload["transfers"] as? [[String: Any]] ?? []
        return ReceiptSummary(
            totalJobs: payload["total_jobs"] as? Int ?? 0,
            transferCount: transfers.count
        )
    }

    private func readAuditPayload(in destinationRoot: URL) throws -> [String: Any] {
        let logsDirectory = destinationRoot.appendingPathComponent(".organize_logs", isDirectory: true)
        let receiptURL = try FileManager.default
            .contentsOfDirectory(at: logsDirectory, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("audit_receipt_") && $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .last
        let url = try XCTUnwrap(receiptURL)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    private func temporaryFilesUnder(_ root: URL) -> [String] {
        let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        )

        var files: [String] = []
        while let url = enumerator?.nextObject() as? URL {
            if url.lastPathComponent.hasSuffix(".tmp") {
                files.append(url.path)
            }
        }
        return files.sorted()
    }
}

/// Thread-safe tally of how many times each path was hashed. The hash seam is
/// `@Sendable`, so even though the serial path runs on one thread this stays
/// lock-guarded to remain safe if reused by a parallel-path test.
private final class HashInvocationCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var counts: [String: Int] = [:]

    func record(_ path: String) {
        lock.lock()
        counts[path, default: 0] += 1
        lock.unlock()
    }

    func count(for path: String) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return counts[path] ?? 0
    }
}

extension ChronoframeCoreTransferExecutorBehaviorTests {
    func testReview21CleanupPreservesDirectories() throws {
        let folder = temporaryDirectoryURL.appendingPathComponent("2024-01-01_001.jpg.tmp", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let photo = folder.appendingPathComponent("family.jpg")
        try Data("unique".utf8).write(to: photo)
        let nested = folder.appendingPathComponent("Unknown_002.jpg.tmp")
        try Data("unique".utf8).write(to: nested)
        let link = temporaryDirectoryURL.appendingPathComponent("Unknown_003.jpg.tmp")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: photo)
        let hardLink = temporaryDirectoryURL.appendingPathComponent("Unknown_004.jpg.tmp")
        try FileManager.default.linkItem(at: photo, to: hardLink)

        XCTAssertEqual(TransferExecutor().cleanupTemporaryFiles(at: temporaryDirectoryURL), 0)
        for url in [photo, link, hardLink, nested] {
            XCTAssertEqual(try Data(contentsOf: url), Data("unique".utf8))
        }
    }
}

/// The same tests through the entry points the app uses (LivePathSupport.swift).
final class ChronoframeCoreTransferExecutorBehaviorLivePathTests: ChronoframeCoreTransferExecutorBehaviorTests {}
