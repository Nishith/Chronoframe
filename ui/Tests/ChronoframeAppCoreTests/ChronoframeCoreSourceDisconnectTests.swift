import Foundation
import XCTest
@testable import ChronoframeCore

/// A source that goes away during a copy (a NAS share that disconnects, a drive
/// that is unplugged) stops the run instead of skipping every remaining file
/// (Nishith/chronoframe-planning#80, found in NAS hardware row H5). A single
/// unreadable file on a source that is still there is skipped, as before.
class ChronoframeCoreSourceDisconnectTests: XCTestCase {
    private var temporaryDirectoryURL: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        temporaryDirectoryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("ChronoframeCoreSourceDisconnectTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporaryDirectoryURL, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let temporaryDirectoryURL {
            _ = try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: temporaryDirectoryURL.path)
            try? FileManager.default.removeItem(at: temporaryDirectoryURL)
        }
        temporaryDirectoryURL = nil
        try super.tearDownWithError()
    }

    // MARK: - Classifier

    func testDisconnectErrorsMeanTheSourceIsUnreachableEvenWhenItsFolderStillChecks() {
        for code in [ENXIO, ETIMEDOUT, ENOTCONN, ENETDOWN, ENETUNREACH, EHOSTDOWN, EHOSTUNREACH] {
            XCTAssertTrue(
                SourceReachability.sourceIsUnreachable(readErrorCode: code, folder: .present),
                "errno \(code)"
            )
        }
    }

    func testAMissingOrUnreadableFileInAReachableFolderIsNotUnreachable() {
        for code in [ENOENT, EACCES, EPERM, EIO] {
            XCTAssertFalse(
                SourceReachability.sourceIsUnreachable(readErrorCode: code, folder: .present),
                "errno \(code)"
            )
        }
        XCTAssertFalse(SourceReachability.sourceIsUnreachable(readErrorCode: nil, folder: .present))
    }

    func testAFolderThisAccountCannotOpenIsNotUnreachable() {
        XCTAssertFalse(SourceReachability.sourceIsUnreachable(readErrorCode: EACCES, folder: .accessDenied))
        XCTAssertFalse(SourceReachability.sourceIsUnreachable(readErrorCode: nil, folder: .accessDenied))
    }

    /// A subfolder deleted or renamed between preview and copy is skipped, not
    /// reported as a disconnected NAS; a folder whose volume unmounted stops.
    func testAMissingFolderStopsOnlyWhenItsVolumeIsGone() {
        XCTAssertFalse(SourceReachability.sourceIsUnreachable(readErrorCode: ENOENT, folder: .missing(volumeGone: false)))
        XCTAssertTrue(SourceReachability.sourceIsUnreachable(readErrorCode: ENOENT, folder: .missing(volumeGone: true)))
    }

    func testAFolderThatCannotBeCheckedMeansTheSourceIsUnreachable() {
        XCTAssertTrue(SourceReachability.sourceIsUnreachable(readErrorCode: EIO, folder: .failed(EIO)))
        XCTAssertTrue(SourceReachability.sourceIsUnreachable(readErrorCode: nil, folder: .failed(ETIMEDOUT)))
    }

    func testPOSIXCodeIsReadFromHasherFoundationAndSwiftErrors() {
        XCTAssertEqual(SourceReachability.posixCode(of: NSError(domain: NSPOSIXErrorDomain, code: Int(ENXIO))), ENXIO)
        XCTAssertEqual(SourceReachability.posixCode(of: POSIXError(.ETIMEDOUT)), ETIMEDOUT)
        let wrapped = NSError(
            domain: NSCocoaErrorDomain,
            code: NSFileReadUnknownError,
            userInfo: [NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(ENOTCONN))]
        )
        XCTAssertEqual(SourceReachability.posixCode(of: wrapped), ENOTCONN)
        XCTAssertNil(SourceReachability.posixCode(of: NSError(domain: NSCocoaErrorDomain, code: NSFileReadUnknownError)))
    }

    func testCheckFolderTellsAPresentFolderFromADeletedOneAndAnUnmountedVolume() throws {
        XCTAssertEqual(SourceReachability.checkFolder(ofFileAtPath: temporaryDirectoryURL.appendingPathComponent("a.jpg").path), .present)
        XCTAssertEqual(
            SourceReachability.checkFolder(ofFileAtPath: temporaryDirectoryURL.appendingPathComponent("gone/deeper/a.jpg").path),
            .missing(volumeGone: false)
        )
        let unmounted = "/Volumes/chronoframe-test-\(UUID().uuidString)/Library/a.jpg"
        XCTAssertEqual(SourceReachability.checkFolder(ofFileAtPath: unmounted), .missing(volumeGone: true))

        let locked = temporaryDirectoryURL.appendingPathComponent("locked", isDirectory: true)
        try FileManager.default.createDirectory(at: locked.appendingPathComponent("inner"), withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        defer { _ = try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }
        XCTAssertEqual(SourceReachability.checkFolder(ofFileAtPath: locked.appendingPathComponent("inner/a.jpg").path), .accessDenied)
    }

    func testTheVolumeOfAMissingFileIsReadFromTheNearestFolderStillThere() throws {
        let here = SourceReachability.deviceHolding(fileAtPath: temporaryDirectoryURL.appendingPathComponent("a.jpg").path)
        XCTAssertNotNil(here)
        XCTAssertEqual(
            SourceReachability.deviceHolding(fileAtPath: temporaryDirectoryURL.appendingPathComponent("gone/deeper/a.jpg").path),
            here,
            "A deleted subfolder on a mounted drive is still on that drive."
        )
        XCTAssertNotEqual(SourceReachability.deviceHolding(fileAtPath: "/dev/a.jpg"), here)
    }

    // MARK: - Executor

    #if DEBUG
    /// The source folder disappears after the first copy, the way a share's
    /// mount point does when it disconnects. The run stops at the next file:
    /// nothing more is skipped, the rest stays pending for a later copy, the
    /// receipt is ABORTED and the message is plain and says the originals were
    /// left untouched.
    // AGENTS-INVARIANT: 10
    func testSourceFolderVanishingMidRunStopsTheRunAndLeavesTheRestPending() throws {
        let env = try makeEnvironment(jobCount: 4)
        let issues = IssueRecorder()
        let sourceRoot = env.sourceRoot

        let result = try executeOnSelectedPath(
            unmountingExecutor(sourceRoot: sourceRoot), queuedJobs: env.jobs,
            database: env.database,
            destinationRoot: env.destinationRoot,
            verifyCopies: true,
            runLogger: env.logger,
            observer: TransferExecutionObserver(
                onPhaseProgress: { _, _, copied, _, _, _ in
                    if copied == 1 { try? FileManager.default.removeItem(at: sourceRoot) }
                },
                onIssue: { issues.append($0) }
            ),
            runID: UUID()
        )

        XCTAssertEqual(result.copiedCount, 1)
        XCTAssertEqual(result.failedCount, 0)
        XCTAssertEqual(result.skippedCount, 0)
        XCTAssertEqual(result.status, "ABORTED")
        XCTAssertEqual(result.stopReason, .sourceUnreachable)
        XCTAssertEqual(
            try env.database.loadQueuedJobs(orderByInsertion: true).map(\.status),
            [.copied, .pending, .pending, .pending]
        )

        let expectedMessage = SourceReachability.stopMessage(folderPath: sourceRoot.path)
        XCTAssertEqual(result.abortReason, expectedMessage)
        XCTAssertTrue(expectedMessage.contains("your originals were left untouched"))
        XCTAssertEqual(issues.values.filter { $0.severity == .error }.map(\.message), [expectedMessage])
        XCTAssertTrue(issues.values.filter { $0.severity == .warning }.isEmpty)
        for issue in issues.values {
            XCTAssertFalse(issue.message.contains("No such file"), issue.message)
            XCTAssertFalse(issue.message.contains("skipping"), issue.message)
        }

        let payload = try readAuditPayload(in: env.destinationRoot)
        XCTAssertEqual(payload["status"] as? String, "ABORTED")
        XCTAssertEqual(payload["abortReason"] as? String, expectedMessage)
        XCTAssertEqual((payload["transfers"] as? [[String: Any]])?.count, 1)
        XCTAssertTrue(try temporaryFiles(in: env.destinationRoot).isEmpty)
    }

    /// The parallel path stops the same way, and doesn't install any copy it
    /// prepared after the stop.
    func testParallelRunStopsWhenTheSourceFolderIsGone() throws {
        let env = try makeEnvironment(jobCount: 5)
        try FileManager.default.removeItem(at: env.sourceRoot)

        let result = try unmountingExecutor(sourceRoot: env.sourceRoot).executeQueuedJobs(
            database: env.database,
            destinationRoot: env.destinationRoot,
            verifyCopies: true,
            runLogger: env.logger,
            maxConcurrentCopies: 3,
            runID: UUID()
        )

        XCTAssertEqual(result.copiedCount, 0)
        XCTAssertEqual(result.skippedCount, 0)
        XCTAssertEqual(result.failedCount, 0)
        XCTAssertEqual(result.status, "ABORTED")
        XCTAssertEqual(result.stopReason, .sourceUnreachable)
        XCTAssertEqual(try env.database.loadQueuedJobs(orderByInsertion: true).map(\.status), Array(repeating: .pending, count: 5))
        XCTAssertTrue(try temporaryFiles(in: env.destinationRoot).isEmpty)
    }

    /// A network folder that times out when checked counts as unreachable, even
    /// though its path still exists on this Mac.
    func testASourceFolderThatTimesOutWhenCheckedStopsTheRun() throws {
        let env = try makeEnvironment(jobCount: 3)
        try FileManager.default.removeItem(atPath: env.jobs[1].sourcePath)
        var executor = TransferExecutor()
        let missing = env.jobs[1].sourcePath
        executor.sourceFolderCheckProvider = { path in
            path == missing ? .failed(ETIMEDOUT) : SourceReachability.checkFolder(ofFileAtPath: path)
        }

        let result = try executeOnSelectedPath(
            executor, queuedJobs: env.jobs,
            database: env.database,
            destinationRoot: env.destinationRoot,
            verifyCopies: true,
            runLogger: env.logger,
            runID: UUID()
        )

        XCTAssertEqual(result.copiedCount, 1)
        XCTAssertEqual(result.skippedCount, 0)
        XCTAssertEqual(result.stopReason, .sourceUnreachable)
        XCTAssertEqual(try env.database.loadQueuedJobs(orderByInsertion: true).map(\.status), [.copied, .pending, .pending])
    }

    /// A drive's files vanish about 30 ms before macOS removes its `/Volumes`
    /// folder, and a share mounted on a folder of the person's own leaves that
    /// folder behind. In both cases the folder is still there but is no longer
    /// on the drive, so the run stops instead of skipping every file left.
    func testFilesGoneFromAFolderNoLongerOnItsVolumeStopTheRun() throws {
        for workers in [1, 3] {
            let env = try makeEnvironment(jobCount: 8)
            let ejected = LockedFlag()
            var executor = TransferExecutor()
            executor.sourceDeviceProvider = { _ in ejected.isSet ? 2 : 1 }
            let sources = env.jobs.map(\.sourcePath)

            let result = try executor.executeQueuedJobs(
                database: env.database,
                destinationRoot: env.destinationRoot,
                verifyCopies: true,
                runLogger: env.logger,
                maxConcurrentCopies: workers,
                observer: TransferExecutionObserver(onPhaseProgress: { _, _, copied, _, _, _ in
                    guard copied == workers, !ejected.isSet else { return }
                    ejected.set()
                    for path in sources { try? FileManager.default.removeItem(atPath: path) }
                }),
                runID: UUID()
            )

            XCTAssertTrue(FileManager.default.fileExists(atPath: env.sourceRoot.path))
            XCTAssertEqual(result.copiedCount, workers)
            XCTAssertEqual(result.skippedCount, 0, "\(workers) worker(s)")
            XCTAssertEqual(result.failedCount, 0)
            XCTAssertEqual(result.status, "ABORTED")
            XCTAssertEqual(result.stopReason, .sourceUnreachable)
            XCTAssertEqual(
                try env.database.loadQueuedJobs(orderByInsertion: true).map(\.status),
                Array(repeating: .copied, count: workers) + Array(repeating: .pending, count: 8 - workers)
            )
            XCTAssertTrue(try temporaryFiles(in: env.destinationRoot).isEmpty)
        }
    }

    /// The same for photos in a subfolder: the subfolder goes with the drive
    /// while the drive's own folder is still there, which used to read as a
    /// subfolder the person had deleted.
    func testASubfolderGoneWithItsVolumeStopsTheRun() throws {
        let env = try makeEnvironment(jobCount: 3)
        let ejected = LockedFlag()
        var executor = TransferExecutor()
        executor.sourceDeviceProvider = { _ in ejected.isSet ? 2 : 1 }
        let sourceRoot = env.sourceRoot
        let trip = sourceRoot.appendingPathComponent("Trip", isDirectory: true)
        try FileManager.default.createDirectory(at: trip, withIntermediateDirectories: true)
        let jobs = try env.jobs.map { job -> QueuedCopyJob in
            let moved = trip.appendingPathComponent((job.sourcePath as NSString).lastPathComponent)
            try FileManager.default.moveItem(atPath: job.sourcePath, toPath: moved.path)
            return QueuedCopyJob(sourcePath: moved.path, destinationPath: job.destinationPath, hash: job.hash, status: .pending)
        }

        let result = try executeOnSelectedPath(
            executor, queuedJobs: jobs,
            database: env.database,
            destinationRoot: env.destinationRoot,
            verifyCopies: true,
            runLogger: env.logger,
            observer: TransferExecutionObserver(onPhaseProgress: { _, _, copied, _, _, _ in
                guard copied == 1 else { return }
                ejected.set()
                try? FileManager.default.removeItem(at: trip)
            }),
            runID: UUID()
        )

        XCTAssertEqual(result.copiedCount, 1)
        XCTAssertEqual(result.skippedCount, 0)
        XCTAssertEqual(result.status, "ABORTED")
        XCTAssertEqual(result.stopReason, .sourceUnreachable)
    }

    /// Reports a missing folder under `sourceRoot` the way an unmounted share
    /// looks (nearest existing folder `/Volumes`), since a test can't unmount
    /// a real volume.
    private func unmountingExecutor(sourceRoot: URL) -> TransferExecutor {
        var executor = TransferExecutor()
        let rootPath = sourceRoot.path
        executor.sourceFolderCheckProvider = { path in
            let check = SourceReachability.checkFolder(ofFileAtPath: path)
            if path.hasPrefix(rootPath + "/"), check == .missing(volumeGone: false) {
                return .missing(volumeGone: true)
            }
            return check
        }
        return executor
    }
    #endif

    /// A subfolder deleted between preview and copy, on a volume that is still
    /// mounted, is skipped and the rest of the source still copies.
    func testADeletedSubfolderOnAMountedVolumeIsSkippedAndTheRunGoesOn() throws {
        let env = try makeEnvironment(jobCount: 2)
        let subfolder = env.sourceRoot.appendingPathComponent("Trip", isDirectory: true)
        try FileManager.default.createDirectory(at: subfolder, withIntermediateDirectories: true)
        let inSubfolder = subfolder.appendingPathComponent("photo_trip.jpg")
        try Data("trip".utf8).write(to: inSubfolder)
        let job = QueuedCopyJob(
            sourcePath: inSubfolder.path,
            destinationPath: env.destinationRoot.appendingPathComponent("2024/01/02/photo_trip.jpg").path,
            hash: try FileIdentityHasher().hashIdentity(at: inSubfolder).rawValue,
            status: .pending
        )
        try env.database.enqueueQueuedJobs([job])
        try FileManager.default.removeItem(at: subfolder)

        let result = try executeOnSelectedPath(
            TransferExecutor(), queuedJobs: [job] + env.jobs,
            database: env.database,
            destinationRoot: env.destinationRoot,
            verifyCopies: true,
            runLogger: env.logger,
            runID: UUID()
        )

        XCTAssertEqual(result.copiedCount, 2)
        XCTAssertEqual(result.skippedCount, 1)
        XCTAssertEqual(result.status, "COMPLETED")
        XCTAssertNil(result.stopReason)
    }

    /// One file the account can't read, on a source that is still there, is
    /// skipped and the run goes on, as before.
    func testAnUnreadableFileOnAReachableSourceIsStillSkipped() throws {
        let env = try makeEnvironment(jobCount: 3)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: env.jobs[1].sourcePath)
        defer { _ = try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: env.jobs[1].sourcePath) }

        let result = try executeOnSelectedPath(
            TransferExecutor(), queuedJobs: env.jobs,
            database: env.database,
            destinationRoot: env.destinationRoot,
            verifyCopies: true,
            runLogger: env.logger,
            runID: UUID()
        )

        XCTAssertEqual(result.copiedCount, 2)
        XCTAssertEqual(result.skippedCount, 1)
        XCTAssertEqual(result.status, "COMPLETED")
        XCTAssertNil(result.stopReason)
        XCTAssertEqual(try env.database.loadQueuedJobs(orderByInsertion: true).map(\.status), [.copied, .skipped, .copied])
    }

    /// A file deleted from a source folder that is still there is skipped too.
    func testAFileRemovedFromAReachableSourceIsStillSkipped() throws {
        let env = try makeEnvironment(jobCount: 2)
        try FileManager.default.removeItem(atPath: env.jobs[0].sourcePath)

        let result = try executeOnSelectedPath(
            TransferExecutor(), queuedJobs: env.jobs,
            database: env.database,
            destinationRoot: env.destinationRoot,
            verifyCopies: true,
            runLogger: env.logger,
            runID: UUID()
        )

        XCTAssertEqual(result.copiedCount, 1)
        XCTAssertEqual(result.skippedCount, 1)
        XCTAssertEqual(result.status, "COMPLETED")
        XCTAssertNil(result.stopReason)
    }

    // MARK: - Helpers

    private struct Environment {
        let sourceRoot: URL
        let destinationRoot: URL
        let database: OrganizerDatabase
        let logger: PersistentRunLogger
        let jobs: [QueuedCopyJob]
    }

    private final class LockedFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        var isSet: Bool { lock.withLock { value } }
        func set() { lock.withLock { value = true } }
    }

    private final class IssueRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [RunIssue] = []
        func append(_ issue: RunIssue) { lock.lock(); storage.append(issue); lock.unlock() }
        var values: [RunIssue] { lock.lock(); defer { lock.unlock() }; return storage }
    }

    private func makeEnvironment(jobCount: Int) throws -> Environment {
        let root = temporaryDirectoryURL.appendingPathComponent("env-\(UUID().uuidString)", isDirectory: true)
        let sourceRoot = root.appendingPathComponent("source", isDirectory: true)
        let destinationRoot = root.appendingPathComponent("dest", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destinationRoot, withIntermediateDirectories: true)
        let database = try OrganizerDatabase(url: destinationRoot.appendingPathComponent(".organize_cache.db"))
        addTeardownBlock { database.close() }

        let jobs: [QueuedCopyJob] = try (0..<jobCount).map { index in
            let source = sourceRoot.appendingPathComponent("photo_\(index).jpg")
            try Data("photo-\(index)-payload".utf8).write(to: source)
            return QueuedCopyJob(
                sourcePath: source.path,
                destinationPath: destinationRoot.appendingPathComponent("2024/01/01/photo_\(index).jpg").path,
                hash: try FileIdentityHasher().hashIdentity(at: source).rawValue,
                status: .pending
            )
        }
        try database.enqueueQueuedJobs(jobs)

        let logger = PersistentRunLogger(logURL: destinationRoot.appendingPathComponent(".organize_log.txt"))
        try logger.open()
        addTeardownBlock { logger.close() }
        return Environment(sourceRoot: sourceRoot, destinationRoot: destinationRoot, database: database, logger: logger, jobs: jobs)
    }

    private func readAuditPayload(in destinationRoot: URL) throws -> [String: Any] {
        let logs = destinationRoot.appendingPathComponent(".organize_logs", isDirectory: true)
        let receipt = try XCTUnwrap(
            try FileManager.default.contentsOfDirectory(at: logs, includingPropertiesForKeys: nil)
                .first { $0.lastPathComponent.hasPrefix("audit_receipt_") && $0.pathExtension == "json" }
        )
        return try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: receipt)) as? [String: Any])
    }

    private func temporaryFiles(in root: URL) throws -> [String] {
        let enumerator = FileManager.default.enumerator(atPath: root.path)
        var result: [String] = []
        while let path = enumerator?.nextObject() as? String {
            if path.hasSuffix(".tmp") { result.append(path) }
        }
        return result
    }
}

/// The same tests through the entry points the app uses (LivePathSupport.swift).
final class ChronoframeCoreSourceDisconnectLivePathTests: ChronoframeCoreSourceDisconnectTests {}
