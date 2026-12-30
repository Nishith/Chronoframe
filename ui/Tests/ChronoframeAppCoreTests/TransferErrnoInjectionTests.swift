#if DEBUG
import Darwin
import Foundation
import XCTest
@testable import ChronoframeAppCore
@testable import ChronoframeCore

/// A dying drive, a dropped network folder and a full disk, injected as the errno they produce.
///
/// Source reads fail through `FileIdentityHasher.injectedReadError` (hashing) and through the
/// executor's copy-strategy seam (the copy itself). Destination writes fail through that same seam
/// and, on the production copy path, through the executor's flush seam.
final class TransferErrnoInjectionTests: XCTestCase {
    private var root: URL!
    private var source: URL!
    private var destination: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("TransferErrno-\(UUID().uuidString)", isDirectory: true)
        source = root.appendingPathComponent("source", isDirectory: true)
        destination = root.appendingPathComponent("destination", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    private static let codes: [Int32] = [EIO, ENXIO, ENOSPC]

    // MARK: - Destination writes

    /// The write fails part way through the file, leaving bytes behind, as a full or failing
    /// drive does.
    // AGENTS-INVARIANT: 2
    func testACopyThatFailsPartWayLeavesNothingAtTheDestination() throws {
        for code in Self.codes {
            let run = try makeRun(files: 3, name: "part-\(code)")
            let failing = run.jobs[1].sourcePath
            let executor = TransferExecutor(
                retryPolicy: Self.noWaiting,
                fileCopyStrategy: TransferFileCopyStrategy(
                    clone: { _, _ in errno = ENOTSUP; return -1 },
                    copyAll: { sourcePath, staged in
                        if sourcePath == failing {
                            _ = FileManager.default.createFile(atPath: staged, contents: Data("half of".utf8))
                            errno = code
                            return -1
                        }
                        return copyfile(sourcePath, staged, nil, copyfile_flags_t(COPYFILE_ALL))
                    },
                    copyMetadata: { _, _ in 0 }
                )
            )

            let outcome = try run.execute(executor)

            try assertOnlyThisFileFailed(run, outcome, failing: 1, label: String(cString: strerror(code)))
        }
    }

    /// The same on the copy path the app ships: the bytes are written and the flush fails.
    // AGENTS-INVARIANT: 2
    func testAFlushThatFailsLeavesNothingAtTheDestination() throws {
        for code in Self.codes {
            let run = try makeRun(files: 3, name: "flush-\(code)")
            var executor = TransferExecutor(retryPolicy: Self.noWaiting)
            let flushes = Counter()
            executor.fullFsync = { descriptor in
                // The second file's flush, every time it is tried.
                if Self.name(of: descriptor).contains("photo_01") {
                    flushes.increment()
                    errno = code
                    return -1
                }
                return fcntl(descriptor, F_FULLFSYNC)
            }

            let outcome = try run.execute(executor)

            try assertOnlyThisFileFailed(run, outcome, failing: 1, label: String(cString: strerror(code)))
            XCTAssertEqual(
                flushes.value, code == ENOSPC ? 1 : 5,
                "a full disk is not retried; a read or device error is tried five times"
            )
        }
    }

    // MARK: - Source reads

    /// A read error on one file of a source that is still there skips that file and goes on. It is
    /// never counted as copied and never planned into the destination.
    // AGENTS-INVARIANT: 1
    func testASourceReadErrorLeavesThatFileOutAndCopiesTheRest() throws {
        let run = try makeRun(files: 3, name: "read")
        let failing = run.jobs[1].sourcePath
        var hasher = FileIdentityHasher()
        hasher.injectedReadError = { $0.path == failing ? EIO : nil }

        let outcome = try run.execute(TransferExecutor(fileHasher: hasher, retryPolicy: Self.noWaiting))

        XCTAssertEqual(outcome.result.copiedCount, 2)
        XCTAssertEqual(outcome.result.skippedCount, 1)
        XCTAssertEqual(outcome.result.failedCount, 0)
        XCTAssertNil(outcome.result.stopReason)
        try assertNothingPartial(run, copied: [0, 2])
        XCTAssertEqual(outcome.issues.map(\.severity), [.warning], "the person is told about the file left out")
    }

    /// ENXIO means the device or the network behind the file has gone, so the run stops instead of
    /// skipping every file after it.
    // AGENTS-INVARIANT: 10
    func testASourceThatHasGoneStopsTheRunAndSaysTheOriginalsAreSafe() throws {
        let run = try makeRun(files: 4, name: "gone")
        let failing = run.jobs[1].sourcePath
        var hasher = FileIdentityHasher()
        hasher.injectedReadError = { $0.path == failing ? ENXIO : nil }

        let outcome = try run.execute(TransferExecutor(fileHasher: hasher, retryPolicy: Self.noWaiting))

        XCTAssertEqual(outcome.result.stopReason, .sourceUnreachable)
        XCTAssertEqual(outcome.result.status, "ABORTED")
        XCTAssertEqual(outcome.result.copiedCount, 1)
        try assertNothingPartial(run, copied: [0])
        let message = try XCTUnwrap(outcome.issues.first { $0.severity == .error }).message
        let shown = UserFacingErrorMessage.runIssueMessage(message, severity: .error)
        XCTAssertTrue(shown.contains("originals were left untouched"), shown)
        assertPlain(shown)
    }

    /// What the run log shows for a failed write: a plain sentence first, the system's words only
    /// as details.
    @MainActor
    func testAFailedWriteIsReportedInPlainWords() throws {
        for code in Self.codes {
            let run = try makeRun(files: 1, name: "words-\(code)")
            var executor = TransferExecutor(retryPolicy: Self.noWaiting)
            executor.fullFsync = { _ in errno = code; return -1 }
            let outcome = try run.execute(executor)

            let log = RunLogStore()
            for issue in outcome.issues { log.append(issue: issue) }

            XCTAssertEqual(log.errorCount, 1)
            let shown = try XCTUnwrap(log.lines.first)
            XCTAssertTrue(
                shown.contains("Chronoframe could not copy this file, so the source was left untouched."), shown
            )
            assertPlain(shown)
        }
    }

    /// An unreadable source file is named in a plain sentence, without the system's words.
    @MainActor
    func testAFileLeftOutAfterAReadErrorIsReportedInPlainWords() throws {
        let run = try makeRun(files: 1, name: "skip-words")
        var hasher = FileIdentityHasher()
        hasher.injectedReadError = { _ in EIO }
        let outcome = try run.execute(TransferExecutor(fileHasher: hasher, retryPolicy: Self.noWaiting))

        let log = RunLogStore()
        for issue in outcome.issues { log.append(issue: issue) }

        XCTAssertEqual(log.warningCount, 1)
        let shown = try XCTUnwrap(log.lines.first)
        XCTAssertFalse(shown.contains("Input/output error"), shown)
        XCTAssertFalse(shown.contains("Source unreadable, skipping"), shown)
        XCTAssertTrue(shown.contains("could not read this file, so it was not copied"), shown)
        XCTAssertTrue(shown.contains(run.jobs[0].sourcePath), shown)
    }

    // MARK: - Failure thresholds

    // AGENTS-INVARIANT: 11
    func testFiveFailedWritesInARowStopTheRun() throws {
        let run = try makeRun(files: 9, name: "consecutive")
        var executor = TransferExecutor(retryPolicy: Self.noWaiting)
        executor.fullFsync = { _ in errno = EIO; return -1 }

        let outcome = try run.execute(executor)

        XCTAssertEqual(outcome.result.failedCount, 5)
        XCTAssertEqual(outcome.result.status, "ABORTED")
        XCTAssertTrue(outcome.result.abortReason?.contains("5 consecutive failures") == true)
        try assertNothingPartial(run, copied: [])
        XCTAssertEqual(
            try run.database.loadQueuedJobs(orderByInsertion: true).map(\.status),
            Array(repeating: .failed, count: 5) + Array(repeating: .pending, count: 4)
        )
    }

    // AGENTS-INVARIANT: 11
    func testTwentyFailedWritesInAllStopTheRun() throws {
        let run = try makeRun(files: 30, name: "total")
        var executor = TransferExecutor(retryPolicy: Self.noWaiting)
        // Every fourth file succeeds, so five in a row never happens.
        let succeeding = (0..<30).filter { $0 % 4 == 3 }
        executor.fullFsync = { descriptor in
            let name = Self.name(of: descriptor)
            if succeeding.contains(where: { name.contains(String(format: "photo_%02d", $0)) }) {
                return fcntl(descriptor, F_FULLFSYNC)
            }
            if !name.contains("photo_") { return fcntl(descriptor, F_FULLFSYNC) }
            errno = EIO
            return -1
        }

        let outcome = try run.execute(executor)

        XCTAssertEqual(outcome.result.failedCount, 20)
        XCTAssertEqual(outcome.result.copiedCount, 6)
        XCTAssertEqual(outcome.result.status, "ABORTED")
        XCTAssertTrue(outcome.result.abortReason?.contains("20 total failures") == true)
        try assertNothingPartial(run, copied: Array(succeeding.prefix(6)))
    }

    // AGENTS-INVARIANT: 11
    func testFiveUnreadableSourceFilesInARowStopTheRun() throws {
        for workers in [1, 4] {
            let run = try makeRun(files: 9, name: "unreadable-row-\(workers)")
            let readable = run.jobs[0].sourcePath
            var hasher = FileIdentityHasher()
            hasher.injectedReadError = { $0.path == readable ? nil : EIO }

            let outcome = try run.execute(
                TransferExecutor(fileHasher: hasher, retryPolicy: Self.noWaiting), workers: workers
            )

            XCTAssertEqual(outcome.result.copiedCount, 1)
            XCTAssertEqual(outcome.result.skippedCount, 5)
            XCTAssertEqual(outcome.result.failedCount, 0)
            XCTAssertEqual(outcome.result.status, "ABORTED")
            XCTAssertTrue(outcome.result.abortReason?.contains("5 consecutive failures") == true)
            try assertNothingPartial(run, copied: [0])
            XCTAssertEqual(
                try run.database.loadQueuedJobs(orderByInsertion: true).map(\.status),
                [.copied] + Array(repeating: .skipped, count: 5) + Array(repeating: .pending, count: 3)
            )
        }
    }

    // AGENTS-INVARIANT: 11
    func testUnreadableSourceFilesHereAndThereNeverStopTheRun() throws {
        let run = try makeRun(files: 50, name: "unreadable-scattered")
        // Every other file: 25 in all, more than the limit on failures.
        let unreadable = Set(run.jobs.enumerated().filter { $0.offset % 2 == 1 }.map(\.element.sourcePath))
        var hasher = FileIdentityHasher()
        hasher.injectedReadError = { unreadable.contains($0.path) ? EIO : nil }

        let outcome = try run.execute(TransferExecutor(fileHasher: hasher, retryPolicy: Self.noWaiting))

        XCTAssertEqual(outcome.result.copiedCount, 25)
        XCTAssertEqual(outcome.result.skippedCount, 25)
        XCTAssertEqual(outcome.result.status, "COMPLETED")
        XCTAssertEqual(outcome.issues.count, 25, "each one is still reported")
        try assertNothingPartial(run, copied: (0..<50).filter { $0 % 2 == 0 })
    }

    // MARK: - Harness

    private static let noWaiting = RetryPolicy(
        maxAttempts: RetryPolicy.chronoframeDefault.maxAttempts,
        minimumBackoffSeconds: 0, maximumBackoffSeconds: 0,
        nonRetryableErrnos: RetryPolicy.chronoframeDefault.nonRetryableErrnos
    )

    /// The file name behind an open descriptor.
    private static func name(of descriptor: Int32) -> String {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(descriptor, F_GETPATH, &buffer) == 0 else { return "" }
        return (String(cString: buffer) as NSString).lastPathComponent
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        var value: Int { lock.withLock { count } }
        func increment() { lock.withLock { count += 1 } }
    }

    private final class Issues: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [RunIssue] = []
        var values: [RunIssue] { lock.withLock { stored } }
        func append(_ issue: RunIssue) { lock.withLock { stored.append(issue) } }
    }

    private struct Run {
        let jobs: [QueuedCopyJob]
        let database: OrganizerDatabase
        let destination: URL
        let logger: PersistentRunLogger
        let originals: [String: Data]

        func execute(_ executor: TransferExecutor, workers: Int = 1) throws -> (result: TransferExecutionResult, issues: [RunIssue]) {
            let issues = Issues()
            try database.clearPendingJobs()
            try database.enqueueQueuedJobs(jobs)
            let result = try executor.executeQueuedJobs(
                database: database, destinationRoot: destination, verifyCopies: true,
                runLogger: logger, maxConcurrentCopies: workers, observer: TransferExecutionObserver(onIssue: { issues.append($0) }), runID: UUID()
            )
            return (result, issues.values)
        }
    }

    private func makeRun(files: Int, name: String) throws -> Run {
        let from = source.appendingPathComponent(name, isDirectory: true)
        let to = destination.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: from, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: to, withIntermediateDirectories: true)
        let database = try OrganizerDatabase(url: to.appendingPathComponent(".organize_cache.db"))
        addTeardownBlock { database.close() }
        var originals: [String: Data] = [:]
        let jobs: [QueuedCopyJob] = try (0..<files).map { index in
            let file = from.appendingPathComponent(String(format: "photo_%02d.jpg", index))
            let bytes = Data("photo \(index) of \(name)".utf8)
            try bytes.write(to: file)
            originals[file.path] = bytes
            return QueuedCopyJob(
                sourcePath: file.path,
                destinationPath: to.appendingPathComponent(String(format: "2024/01/01/photo_%02d.jpg", index)).path,
                hash: try FileIdentityHasher().hashIdentity(at: file).rawValue,
                status: .pending
            )
        }
        try database.enqueueQueuedJobs(jobs)
        let logger = PersistentRunLogger(logURL: to.appendingPathComponent(".organize_log.txt"))
        try logger.open()
        addTeardownBlock { logger.close() }
        return Run(jobs: jobs, database: database, destination: to, logger: logger, originals: originals)
    }

    /// Only the chosen files are at the destination, whole; nothing temporary or partial is left;
    /// every original is as it was.
    private func assertNothingPartial(
        _ run: Run, copied: [Int], file: StaticString = #filePath, line: UInt = #line
    ) throws {
        let dated = run.destination.appendingPathComponent("2024/01/01", isDirectory: true)
        let present = ((try? FileManager.default.contentsOfDirectory(atPath: dated.path)) ?? []).sorted()
        XCTAssertEqual(present, copied.map { String(format: "photo_%02d.jpg", $0) }, file: file, line: line)
        for index in copied {
            XCTAssertEqual(
                FileManager.default.contents(atPath: run.jobs[index].destinationPath),
                run.originals[run.jobs[index].sourcePath], file: file, line: line
            )
        }
        let everything = try FileManager.default.subpathsOfDirectory(atPath: run.destination.path)
        XCTAssertEqual(everything.filter { $0.hasSuffix(".tmp") }, [], file: file, line: line)
        for (path, bytes) in run.originals {
            XCTAssertEqual(FileManager.default.contents(atPath: path), bytes, "original \(path)", file: file, line: line)
        }
    }

    private func assertOnlyThisFileFailed(
        _ run: Run, _ outcome: (result: TransferExecutionResult, issues: [RunIssue]), failing: Int, label: String
    ) throws {
        XCTAssertEqual(outcome.result.failedCount, 1, label)
        XCTAssertEqual(outcome.result.copiedCount, run.jobs.count - 1, label)
        try assertNothingPartial(run, copied: run.jobs.indices.filter { $0 != failing })
        XCTAssertEqual(try run.database.loadQueuedJobs(orderByInsertion: true)[failing].status, .failed, label)
        let message = try XCTUnwrap(outcome.issues.first { $0.severity == .error }, label).message
        assertPlain(UserFacingErrorMessage.runIssueMessage(message, severity: .error))
    }

    /// No error type, domain or code: what a person who does not program can read.
    private func assertPlain(_ message: String, file: StaticString = #filePath, line: UInt = #line) {
        for jargon in ["NSPOSIXErrorDomain", "NSCocoaErrorDomain", "Error Domain", "Code=", "errno", "POSIXError"] {
            XCTAssertFalse(message.contains(jargon), "\(jargon) in: \(message)", file: file, line: line)
        }
    }
}
#endif
