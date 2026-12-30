import Darwin
import Foundation
import os

public struct TransferExecutionObserver: Sendable {
    public var onPhaseStarted: @Sendable (_ total: Int, _ bytesTotal: Int64) -> Void
    /// `attempted` counts every job the executor has finished with, including
    /// failures and skips, so a progress fraction keeps advancing. `copiedCount`
    /// is the running number of files that actually landed — the only honest
    /// source for a "Copied" count shown while the run is still going.
    public var onPhaseProgress: @Sendable (_ attempted: Int, _ total: Int, _ copiedCount: Int, _ bytesCopied: Int64, _ bytesTotal: Int64, _ currentSourcePath: String?) -> Void
    public var onIssue: @Sendable (_ issue: RunIssue) -> Void

    public init(
        onPhaseStarted: @escaping @Sendable (_ total: Int, _ bytesTotal: Int64) -> Void = { _, _ in },
        onPhaseProgress: @escaping @Sendable (_ attempted: Int, _ total: Int, _ copiedCount: Int, _ bytesCopied: Int64, _ bytesTotal: Int64, _ currentSourcePath: String?) -> Void = { _, _, _, _, _, _ in },
        onIssue: @escaping @Sendable (_ issue: RunIssue) -> Void = { _ in }
    ) {
        self.onPhaseStarted = onPhaseStarted
        self.onPhaseProgress = onPhaseProgress
        self.onIssue = onIssue
    }
}

public struct TransferExecutionResult: Equatable, Sendable {
    public var copiedCount: Int
    public var failedCount: Int
    public var skippedCount: Int
    public var bytesCopied: Int64
    public var bytesTotal: Int64
    public var status: String
    public var abortReason: String?
    /// Set when the run stopped for a reason the app explains on its own,
    /// such as a source that disconnected (#80).
    public var stopReason: RunStopReason?
    public var artifacts: RunArtifactPaths

    public init(
        copiedCount: Int,
        failedCount: Int,
        skippedCount: Int = 0,
        bytesCopied: Int64,
        bytesTotal: Int64,
        status: String = "COMPLETED",
        abortReason: String? = nil,
        stopReason: RunStopReason? = nil,
        artifacts: RunArtifactPaths
    ) {
        self.copiedCount = copiedCount
        self.failedCount = failedCount
        self.skippedCount = skippedCount
        self.bytesCopied = bytesCopied
        self.bytesTotal = bytesTotal
        self.status = status
        self.abortReason = abortReason
        self.stopReason = stopReason
        self.artifacts = artifacts
    }
}

struct TransferFileCopyStrategy: Sendable {
    var clone: @Sendable (_ sourcePath: String, _ destinationPath: String) -> Int32
    var copyAll: @Sendable (_ sourcePath: String, _ destinationPath: String) -> Int32
    var copyMetadata: @Sendable (_ sourcePath: String, _ destinationPath: String) -> Int32
    var copyData: @Sendable (_ sourcePath: String, _ destinationPath: String) -> Int32 = { sourcePath, destinationPath in
        sourcePath.withCString { sourcePointer in
            destinationPath.withCString { destinationPointer in
                copyfile(sourcePointer, destinationPointer, nil, copyfile_flags_t(COPYFILE_DATA))
            }
        }
    }

    static let system = TransferFileCopyStrategy(
        clone: { sourcePath, destinationPath in
            sourcePath.withCString { sourcePointer in
                destinationPath.withCString { destinationPointer in
                    clonefile(sourcePointer, destinationPointer, 0)
                }
            }
        },
        copyAll: { sourcePath, destinationPath in
            sourcePath.withCString { sourcePointer in
                destinationPath.withCString { destinationPointer in
                    copyfile(sourcePointer, destinationPointer, nil, copyfile_flags_t(COPYFILE_ALL))
                }
            }
        },
        copyMetadata: { sourcePath, destinationPath in
            sourcePath.withCString { sourcePointer in
                destinationPath.withCString { destinationPointer in
                    copyfile(
                        sourcePointer,
                        destinationPointer,
                        nil,
                        copyfile_flags_t(COPYFILE_STAT | COPYFILE_XATTR | COPYFILE_ACL)
                    )
                }
            }
        }
    )
}

public final class PersistentRunLogger: @unchecked Sendable {
    public static let maxLogBytes: UInt64 = 5 * 1024 * 1024

    public let logURL: URL

    // OSAllocatedUnfairLock guards all access to `handle`, making concurrent
    // open/close/append calls safe from multiple async contexts.
    private let lock = OSAllocatedUnfairLock<FileHandle?>(initialState: nil)

    public init(logURL: URL) {
        self.logURL = logURL
    }

    deinit {
        close()
    }

    public func open() throws {
        try FileManager.default.createDirectory(
            at: logURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )

        // Rotate when the existing log is past the cap so the file stays bounded.
        // Keep at most one prior generation as <log>.1.
        if FileManager.default.fileExists(atPath: logURL.path),
           let attrs = try? FileManager.default.attributesOfItem(atPath: logURL.path),
           let size = attrs[.size] as? UInt64,
           size > Self.maxLogBytes {
            let rotatedURL = logURL.appendingPathExtension("1")
            try? FileManager.default.removeItem(at: rotatedURL)
            try? FileManager.default.moveItem(at: logURL, to: rotatedURL)
        }

        let newHandle = try DestinationMetadataFile.openForAppending(at: logURL)
        lock.withLock { $0 = newHandle }
    }

    public func close() {
        lock.withLock { handle in
            try? handle?.close()
            handle = nil
        }
    }

    public func log(_ message: String) {
        append(line: message)
    }

    public func warn(_ message: String) {
        append(line: "WARNING: \(message)")
    }

    public func error(_ message: String) {
        append(line: "ERROR: \(message)")
    }

    private func append(line: String) {
        let renderedLine = "[\(Self.timestampFormatter.string(from: Date()))] \(line)\n"
        guard let data = renderedLine.data(using: .utf8) else {
            return
        }

        lock.withLock { handle in
            try? handle?.write(contentsOf: data)
        }
    }

    private static let timestampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }()
}

/// Bytes that copies in flight have claimed on the destination volume.
/// Parallel workers each check free space before copying; without a shared
/// claim they all pass on the same free bytes and run out of space mid-copy.
final class InFlightCopyReservations: @unchecked Sendable {
    private let lock = NSLock()
    private var reservedBytes: Int64 = 0

    /// Claims `bytes` when the volume has room for them, the safety buffer and
    /// every claim already held. Returns whether the claim was made.
    func reserve(_ bytes: Int64, freeBytes: Int64, safetyBufferBytes: Int64) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard freeBytes >= bytes + safetyBufferBytes + reservedBytes else { return false }
        reservedBytes += bytes
        return true
    }

    func release(_ bytes: Int64) {
        lock.lock()
        defer { lock.unlock() }
        reservedBytes = max(0, reservedBytes - bytes)
    }

    var heldBytes: Int64 {
        lock.lock()
        defer { lock.unlock() }
        return reservedBytes
    }
}

/// Whether the run is paused for disk space. Every parallel worker waits on
/// its own, so without shared state each one reported its own pause and
/// resume, and a resume could appear beside another worker's shortfall (#84).
/// Reports run under the lock, so they reach the log in order.
final class DiskSpacePause: @unchecked Sendable {
    private let lock = NSLock()
    private var waitingWorkers = 0
    private var reportedMegabytesNeeded: Int64 = 0

    /// Records that a worker is short of space, on every check it makes while
    /// short. The first one reports; after that only a larger need does, so the
    /// last pause in the log always names enough space to resume the run.
    func waiting(isNewWorker: Bool, megabytesNeeded: Int64, report: () -> Void) {
        lock.lock()
        defer { lock.unlock() }
        if isNewWorker { waitingWorkers += 1 }
        guard megabytesNeeded > reportedMegabytesNeeded else { return }
        reportedMegabytesNeeded = megabytesNeeded
        report()
    }

    /// Removes a worker that found room or was cancelled. Only the last one
    /// reports; pass nil when nothing resumed.
    func endWaiting(report: (() -> Void)?) {
        lock.lock()
        defer { lock.unlock() }
        waitingWorkers = max(0, waitingWorkers - 1)
        if waitingWorkers == 0 {
            reportedMegabytesNeeded = 0
            report?()
        }
    }
}

public struct TransferExecutor: Sendable {
    public static let orphanedTemporarySuffix = ".tmp"
    /// Reported free space a copy must leave unused. APFS reports about 33 MB
    /// as free that it won't allocate (measured 2026-12-25: 11 MB on a 512 MiB
    /// volume, 33 MB from 2 GiB to 64 GiB), so a smaller buffer lets the check
    /// pass and the copy still run out of space.
    public static let safetyBufferBytes: Int64 = 64 * 1024 * 1024
    public static let maxCollisionCount = 9_999
    public static let destinationCacheBatchSize = 256

    // Matches Chronoframe's own .tmp files only (including `-edited` variants
    // and `.supplemental-metadata.json` Takeout sidecars). Update both sides if
    // the filename convention changes.
    private static let chronoframeTmpPattern: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"^(?:\d{4}-\d{2}-\d{2}|Unknown)_\d+(?:_collision_\d+)?(?:(?i:-edited))?(?:_collision_\d+)?\.[a-zA-Z0-9]+(?:(?:\.[a-zA-Z0-9]+|(?i:\.supplemental-metadata(?:_collision_\d+)?\.json))(?=\.[0-9a-fA-F-]{36}\.tmp$))?(?:\.[0-9a-fA-F-]{36})?\.tmp$"#
    )

    public var fileHasher: FileIdentityHasher
    public var retryPolicy: RetryPolicy
    public var failureThresholds: FailureThresholds
    public var namingRules: PlannerNamingRules
    // Only the test initializer injects path-based copy operations.
    private let fileCopyStrategy: TransferFileCopyStrategy?
    private let inFlightReservations = InFlightCopyReservations()
    private let diskSpacePause = DiskSpacePause()

    #if DEBUG
    public var isLowPowerModeEnabledProvider: @Sendable () -> Bool = { ProcessInfo.processInfo.isLowPowerModeEnabled }
    public var thermalStateProvider: @Sendable () -> ProcessInfo.ThermalState = { ProcessInfo.processInfo.thermalState }
    public var freeDiskSpaceProvider: @Sendable (String) -> Int64? = { path in
        var fileSystemStatus = statvfs()
        let result = path.withCString { pointer in
            statvfs(pointer, &fileSystemStatus)
        }
        guard result == 0 else { return nil }
        return Int64(fileSystemStatus.f_bavail) * Int64(fileSystemStatus.f_frsize)
    }
    /// Stands in for `renamex_np(…, RENAME_EXCL)`, so tests can reproduce a
    /// filesystem that rejects it. Returns the syscall's result, with `errno`
    /// set on failure.
    public var exclusiveRename: (@Sendable (String, String) -> Int32)?
    public var remotePolicyProvider: @Sendable (URL) -> NASRemoteCopyPolicy = { NASRemoteCopyPolicy.resolve(destinationRoot: $0) }
    public var fullFsync: @Sendable (Int32) -> Int32 = { fcntl($0, F_FULLFSYNC) }
    public var plainFsync: @Sendable (Int32) -> Int32 = { fsync($0) }
    public var volumeFileSystemID: @Sendable (String) -> UInt64? = { NASVolumeClassifier.live.statfs($0)?.fileSystemID }
    /// Stands in for checking the folder of a source file after a failed read,
    /// so tests can reproduce a network folder that times out (#80).
    public var sourceFolderCheckProvider: @Sendable (String) -> SourceReachability.FolderCheck = { SourceReachability.checkFolder(ofFileAtPath: $0) }
    /// Stands in for reading which volume a source file is on, so tests can
    /// reproduce a drive that is ejected while its folder is still there (#80).
    public var sourceDeviceProvider: @Sendable (String) -> dev_t? = { SourceReachability.deviceHolding(fileAtPath: $0) }
    #endif

    public init(
        fileHasher: FileIdentityHasher = FileIdentityHasher(),
        retryPolicy: RetryPolicy = .chronoframeDefault,
        failureThresholds: FailureThresholds = .chronoframeDefault,
        namingRules: PlannerNamingRules = .chronoframeDefault
    ) {
        self.fileHasher = fileHasher
        self.retryPolicy = retryPolicy
        self.failureThresholds = failureThresholds
        self.namingRules = namingRules
        self.fileCopyStrategy = nil
    }

    init(
        fileHasher: FileIdentityHasher = FileIdentityHasher(),
        retryPolicy: RetryPolicy = .chronoframeDefault,
        failureThresholds: FailureThresholds = .chronoframeDefault,
        namingRules: PlannerNamingRules = .chronoframeDefault,
        fileCopyStrategy: TransferFileCopyStrategy
    ) {
        self.fileHasher = fileHasher
        self.retryPolicy = retryPolicy
        self.failureThresholds = failureThresholds
        self.namingRules = namingRules
        self.fileCopyStrategy = fileCopyStrategy
    }

    public func artifactPaths(destinationRoot: URL) -> RunArtifactPaths {
        let logsDirectoryURL = destinationRoot.appendingPathComponent(
            EngineArtifactLayout.chronoframeDefault.logsDirectoryName,
            isDirectory: true
        )
        let logURL = destinationRoot.appendingPathComponent(EngineArtifactLayout.chronoframeDefault.runLogFilename)

        return RunArtifactPaths(
            destinationRoot: destinationRoot.path,
            reportPath: nil,
            logFilePath: logURL.path,
            logsDirectoryPath: logsDirectoryURL.path
        )
    }

    public func cleanupTemporaryFiles(at destinationRoot: URL) -> Int {
        guard let boundary = try? TransferDestination(rootURL: destinationRoot),
              let enumerator = FileManager.default.enumerator(
            at: destinationRoot,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else {
            return 0
        }

        var cleanedCount = 0
        for case let fileURL as URL in enumerator {
            let filename = fileURL.lastPathComponent
            guard filename.hasSuffix(Self.orphanedTemporarySuffix) else { continue }
            guard let pattern = Self.chronoframeTmpPattern else { continue }

            let range = NSRange(filename.startIndex..<filename.endIndex, in: filename)
            guard pattern.firstMatch(in: filename, range: range) != nil else { continue }

            // Never sweep inside a directory that itself looks like a temp.
            // Bind the check and nonrecursive unlink to the same parent.
            guard let parent = try? boundary.parent(of: fileURL.path, create: false) else { continue }
            var info = stat()
            guard fstatat(parent.fd, filename, &info, AT_SYMLINK_NOFOLLOW) == 0 else { continue }
            if info.st_mode & S_IFMT == S_IFDIR {
                enumerator.skipDescendants()
                continue
            }
            guard info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
                  unlinkat(parent.fd, filename, 0) == 0 else { continue }
            cleanedCount += 1
        }

        // The enumeration above skips hidden folders, so the logs folder's own
        // temporaries (receipt, report and review files whose write was cut off)
        // are swept here.
        cleanedCount += DestinationMetadataFile.removeOrphanedTemporaries(
            in: destinationRoot.appendingPathComponent(
                EngineArtifactLayout.chronoframeDefault.logsDirectoryName,
                isDirectory: true
            )
        )

        return cleanedCount
    }

    /// Phase 1 finding #3: detect audit receipts left in PENDING state
    /// by a crashed run, read the associated `.transfers.tmp` spool,
    /// and rewrite the receipt as an ABORTED receipt that includes the
    /// transfers actually completed before the interruption. The user
    /// then sees the recovered run in Run History and can revert it
    /// like any other run.
    ///
    /// Best-effort: any failure leaves the PENDING receipt + spool in
    /// place for the next attempt. Returns the number of receipts
    /// successfully consolidated.
    enum OrganizeReceiptRecoveryOutcome: Sendable, Equatable {
        case notPending
        case recovered
        case failed
    }

    func recoverPendingOrganizeReceipt(at receiptURL: URL, logsDirectory: URL) -> OrganizeReceiptRecoveryOutcome {
        guard let data = try? Data(contentsOf: receiptURL),
              let raw = try? JSONSerialization.jsonObject(with: data),
              let receipt = raw as? [String: Any],
              (receipt["status"] as? String) == "PENDING"
        else {
            return .notPending
        }
        let stem = receiptURL.deletingPathExtension().lastPathComponent
        let spoolURL = logsDirectory.appendingPathComponent("\(stem).transfers.tmp")
        return consolidatePendingReceipt(
            receiptURL: receiptURL,
            spoolURL: spoolURL,
            header: receipt
        ) ? .recovered : .failed
    }

    @discardableResult
    public func recoverInterruptedRuns(at destinationRoot: URL) -> Int {
        let logsDirectory = destinationRoot.appendingPathComponent(
            EngineArtifactLayout.chronoframeDefault.logsDirectoryName,
            isDirectory: true
        )
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: logsDirectory,
            includingPropertiesForKeys: nil
        ) else {
            return 0
        }

        var recovered = 0
        for receiptURL in files where receiptURL.lastPathComponent.hasPrefix(
            EngineArtifactLayout.chronoframeDefault.auditReceiptPrefix
        ) && receiptURL.pathExtension == "json" {
            if recoverPendingOrganizeReceipt(at: receiptURL, logsDirectory: logsDirectory) == .recovered {
                recovered += 1
            }
        }
        return recovered
    }

    private func consolidatePendingReceipt(
        receiptURL: URL,
        spoolURL: URL,
        header: [String: Any]
    ) -> Bool {
        // Read the spool's contents as a UTF-8 substring. The spool is
        // already JSON-array-element-shaped (each entry is a `{...}`
        // object indented by four spaces and comma-separated), exactly
        // matching what `pipeTransferSpool` writes into the receipt's
        // "transfers" array during normal `finish()`.
        let spoolBody: String
        do {
            if let data = try DestinationMetadataFile.readContentsIfPresent(at: spoolURL) {
                // Each kept line keeps its newline so the `,\n` framing that
                // `sanitizedSpoolBody` splits on survives a dropped line.
                spoolBody = JournalLines.validUTF8(in: data).map { $0 + "\n" }.joined()
            } else {
                spoolBody = ""
            }
        } catch is DestinationMetadataUnsafeError {
            // A link or special file at the spool's name is not the journal
            // this run wrote. Leave the receipt PENDING and the entry in
            // place rather than splice another file's bytes into it.
            return false
        } catch {
            // Any other read failure (EACCES, EIO, a NAS timeout) says nothing
            // about what the run copied. Finalizing now would write an ABORTED
            // receipt with no transfers and delete the spool, losing revert for
            // every file it lists. Leave both for a later recovery.
            return false
        }

        // Compose a final receipt that reflects "this run was
        // interrupted; here is what completed before". Status is
        // ABORTED rather than COMPLETED so callers can distinguish.
        var out = "{\n"
        // Carry the PENDING header's own version forward rather than stamping
        // today's. This receipt is a rewrite of a header some earlier build may
        // have written, and its `runID` is whatever that build put there. A
        // pre-v3 header carries the writer's private UUID, not a reservation ID
        // — restamping it as v3 would tell a refund the value is a key it can
        // trust. Absent means the legacy v1/v2 shape.
        let headerSchemaVersion = (header["schemaVersion"] as? Int) ?? 2
        out += "  \"schemaVersion\" : \(headerSchemaVersion),\n"
        if let runID = header["runID"] as? String {
            out += "  \"runID\" : \(jsonStringEscape(runID)),\n"
        }
        out += "  \"operation\" : \"organize\",\n"
        out += "  \"status\" : \"ABORTED\",\n"
        if let timestamp = header["timestamp"] as? String {
            out += "  \"timestamp\" : \(jsonStringEscape(timestamp)),\n"
        }
        if let startedAt = header["startedAt"] as? String {
            out += "  \"startedAt\" : \(jsonStringEscape(startedAt)),\n"
        }
        out += "  \"recoveredAt\" : \(jsonStringEscape(ISO8601DateFormatter().string(from: Date()))),\n"
        out += "  \"abortReason\" : \"Chronoframe was interrupted before this run finished. The transfers below completed and are revertable.\",\n"
        out += "  \"transfers\" : [\n"
        out += sanitizedSpoolBody(spoolBody)
        out += "\n  ]\n}\n"

        do {
            try ReceiptDurability.durablyWrite(data: Data(out.utf8), to: receiptURL)
            try? FileManager.default.removeItem(at: spoolURL)
            return true
        } catch {
            return false
        }
    }

    /// Parse the transfer spool into individually-validated JSON object
    /// fragments and re-frame them for embedding in the receipt's
    /// "transfers" array. A process can be SIGKILL'd / lose power between
    /// `appendTransfer`'s separate `,\n`, indent, and object writes, leaving
    /// the spool ending in a trailing separator or a half-written object.
    /// Splicing that raw tail into the receipt produced invalid JSON that
    /// `RevertExecutor.loadReceipt` then rejected — losing revertability for
    /// the *entire* recovered run, not just the partial last entry. Each
    /// `appendTransfer` object is compact (no interior newlines), so the
    /// `,\n` separator is unambiguous; we validate every fragment as a JSON
    /// object and drop only the malformed trailing one.
    private func sanitizedSpoolBody(_ body: String) -> String {
        body
            .components(separatedBy: ",\n")
            .compactMap { fragment -> String? in
                let trimmed = fragment.trimmingCharacters(in: .whitespacesAndNewlines)
                guard
                    !trimmed.isEmpty,
                    let data = trimmed.data(using: .utf8),
                    let object = try? JSONSerialization.jsonObject(with: data),
                    object is [String: Any]
                else {
                    return nil
                }
                return "    " + trimmed
            }
            .joined(separator: ",\n")
    }

    private func jsonStringEscape(_ value: String) -> String {
        guard let data = try? JSONSerialization.data(
            withJSONObject: value,
            options: [.fragmentsAllowed]
        ) else {
            return "\"\""
        }
        return String(data: data, encoding: .utf8) ?? "\"\""
    }

    func execute(
        queuedJobs: [QueuedCopyJob],
        database: OrganizerDatabase,
        destinationRoot: URL,
        verifyCopies: Bool,
        runLogger: PersistentRunLogger,
        maxConcurrentCopies: Int = 1,
        observer: TransferExecutionObserver = TransferExecutionObserver(),
        isCancelled: @escaping @Sendable () -> Bool = { false },
        runID: UUID
    ) throws -> TransferExecutionResult {
        let activity = ProcessInfo.processInfo.beginActivity(
            options: [.idleSystemSleepDisabled, .userInitiated],
            reason: "Chronoframe: active photo/video transfer"
        )
        defer {
            ProcessInfo.processInfo.endActivity(activity)
        }

        let totalJobs = queuedJobs.count
        var sourceVolumes = SourceVolumes()
        let bytesTotal = queuedJobs.reduce(into: Int64(0)) { partialResult, job in
            partialResult += safeFileSize(atPath: job.sourcePath) ?? 0
            sourceVolumes.note(fileAtPath: job.sourcePath, device: sourceDevice)
        }
        let context = try TransferExecutionContext(
            executor: self,
            database: database,
            destinationRoot: destinationRoot,
            verifyCopies: verifyCopies,
            runLogger: runLogger,
            observer: observer,
            isCancelled: isCancelled,
            totalJobs: totalJobs,
            bytesTotal: bytesTotal,
            sourceVolumes: sourceVolumes,
            runID: runID
        )
        context.start()

        if maxConcurrentCopies > 1 {
            return try executeParallel(
                queuedJobs: queuedJobs,
                context: context,
                maxConcurrentCopies: maxConcurrentCopies,
                isCancelled: isCancelled
            )
        }

        var attemptedJobs = 0
        for job in queuedJobs {
            if isCancelled() {
                break
            }

            attemptedJobs += 1
            let shouldContinue = try context.process(job: job, attemptedJobs: attemptedJobs)
            if !shouldContinue {
                break
            }
        }

        return try context.finish(attemptedJobs: attemptedJobs)
    }

    public func executeQueuedJobs(
        database: OrganizerDatabase,
        destinationRoot: URL,
        verifyCopies: Bool,
        runLogger: PersistentRunLogger,
        status: CopyJobStatus = .pending,
        filterRunID: UUID? = nil,
        orderByInsertion: Bool = true,
        batchSize: Int = 512,
        maxConcurrentCopies: Int = 1,
        observer: TransferExecutionObserver = TransferExecutionObserver(),
        isCancelled: @escaping @Sendable () -> Bool = { false },
        runID: UUID
    ) throws -> TransferExecutionResult {
        let activity = ProcessInfo.processInfo.beginActivity(
            options: [.idleSystemSleepDisabled, .userInitiated],
            reason: "Chronoframe: active photo/video transfer"
        )
        defer {
            ProcessInfo.processInfo.endActivity(activity)
        }

        #if DEBUG
        let policy = remotePolicyProvider(destinationRoot)
        #else
        let policy = NASRemoteCopyPolicy.resolve(destinationRoot: destinationRoot)
        #endif

        if maxConcurrentCopies > 1 {
            let totalJobs = try database.queuedJobCount(status: status, runID: filterRunID)
            var sourceVolumes = SourceVolumes()
            let bytesTotal = try totalBytesForQueuedJobs(
                database: database,
                status: status,
                runID: filterRunID,
                orderByInsertion: orderByInsertion,
                batchSize: batchSize,
                noting: &sourceVolumes
            )
            let context = try TransferExecutionContext(
                executor: self,
                database: database,
                destinationRoot: destinationRoot,
                verifyCopies: verifyCopies,
                runLogger: runLogger,
                observer: observer,
                isCancelled: isCancelled,
                totalJobs: totalJobs,
                bytesTotal: bytesTotal,
                sourceVolumes: sourceVolumes,
                runID: runID,
                policy: policy
            )
            context.start()

            if policy.isRemote && !verifyCopies {
                context.abortRunFatally(.verificationRequired(destinationPath: destinationRoot.path))
                return try context.finish(attemptedJobs: 0)
            }

            var attemptedJobs = 0
            var lastThrottledReason: String? = nil

            do {
                try database.enumerateQueuedJobBatches(
                    status: status,
                    runID: filterRunID,
                    orderByInsertion: orderByInsertion,
                    batchSize: batchSize
                ) { batch in
                    if isCancelled() {
                        throw TransferExecutionStopSignal.stopRequested
                    }

                    var batchStart = 0
                    while batchStart < batch.count {
                        if isCancelled() {
                            throw TransferExecutionStopSignal.stopRequested
                        }

                        let (concurrency, currentReason) = determineConcurrency(requested: maxConcurrentCopies)

                        if currentReason != lastThrottledReason {
                            lastThrottledReason = currentReason
                            if let reason = currentReason {
                                context.observer.onIssue(RunIssue(severity: .warning, message: "Running gently: \(reason)"))
                            } else {
                                context.observer.onIssue(RunIssue(severity: .warning, message: "Resuming standard speed: Low Power Mode/Thermal restriction cleared"))
                            }
                        }

                        let batchEnd = min(batchStart + concurrency, batch.count)
                        let batchJobs = Array(batch[batchStart..<batchEnd])

                        let outcomes = runBlockingPrepare(
                            batchJobs: batchJobs,
                            context: context,
                            concurrency: concurrency
                        )

                        for offset in batchJobs.indices {
                            if isCancelled() {
                                outcomes.removePreparedCopies(after: offset - 1, runLogger: runLogger, executor: self)
                                throw TransferExecutionStopSignal.stopRequested
                            }

                            attemptedJobs += 1
                            let shouldContinue = try context.apply(
                                outcome: outcomes.value(at: offset),
                                for: batchJobs[offset],
                                attemptedJobs: attemptedJobs
                            )
                            if !shouldContinue {
                                outcomes.removePreparedCopies(after: offset, runLogger: runLogger, executor: self)
                                throw TransferExecutionStopSignal.stopRequested
                            }
                        }

                        batchStart = batchEnd
                    }
                }
            } catch TransferExecutionStopSignal.stopRequested {
                // Stop requested via cancellation or abort threshold.
            }

            return try context.finish(attemptedJobs: attemptedJobs)
        }

        let totalJobs = try database.queuedJobCount(status: status, runID: filterRunID)
        var sourceVolumes = SourceVolumes()
        let bytesTotal = try totalBytesForQueuedJobs(
            database: database,
            status: status,
            runID: filterRunID,
            orderByInsertion: orderByInsertion,
            batchSize: batchSize,
            noting: &sourceVolumes
        )
        let context = try TransferExecutionContext(
            executor: self,
            database: database,
            destinationRoot: destinationRoot,
            verifyCopies: verifyCopies,
            runLogger: runLogger,
            observer: observer,
            isCancelled: isCancelled,
            totalJobs: totalJobs,
            bytesTotal: bytesTotal,
            sourceVolumes: sourceVolumes,
            runID: runID,
            policy: policy
        )
        context.start()

        if policy.isRemote && !verifyCopies {
            context.abortRunFatally(.verificationRequired(destinationPath: destinationRoot.path))
            return try context.finish(attemptedJobs: 0)
        }

        var attemptedJobs = 0

        do {
            try database.enumerateQueuedJobBatches(
                status: status,
                runID: filterRunID,
                orderByInsertion: orderByInsertion,
                batchSize: batchSize
            ) { batch in
                for job in batch {
                    if isCancelled() {
                        throw TransferExecutionStopSignal.stopRequested
                    }

                    attemptedJobs += 1
                    // Drain autoreleased URL/NSString/FileManager temporaries per job;
                    // across 14k+ copies this otherwise retains until the outer call returns.
                    let shouldContinue: Bool = try autoreleasepool {
                        try context.process(job: job, attemptedJobs: attemptedJobs)
                    }
                    if !shouldContinue {
                        throw TransferExecutionStopSignal.stopRequested
                    }
                }
            }
        } catch TransferExecutionStopSignal.stopRequested {
            // Stop requested via cancellation or abort threshold.
        }

        return try context.finish(attemptedJobs: attemptedJobs)
    }

    private func executeParallel(
        queuedJobs: [QueuedCopyJob],
        context: TransferExecutionContext,
        maxConcurrentCopies: Int,
        isCancelled: @escaping @Sendable () -> Bool
    ) throws -> TransferExecutionResult {
        var attemptedJobs = 0
        var batchStart = 0
        var lastThrottledReason: String? = nil

        while batchStart < queuedJobs.count {
            if isCancelled() {
                break
            }

            let (concurrency, currentReason) = determineConcurrency(requested: maxConcurrentCopies)

            if currentReason != lastThrottledReason {
                lastThrottledReason = currentReason
                if let reason = currentReason {
                    context.observer.onIssue(RunIssue(severity: .warning, message: "Running gently: \(reason)"))
                } else {
                    context.observer.onIssue(RunIssue(severity: .warning, message: "Resuming standard speed: Low Power Mode/Thermal restriction cleared"))
                }
            }

            let batchEnd = min(batchStart + concurrency, queuedJobs.count)
            let batchJobs = Array(queuedJobs[batchStart..<batchEnd])

            let outcomes = runBlockingPrepare(
                batchJobs: batchJobs,
                context: context,
                concurrency: concurrency
            )

            for offset in batchJobs.indices {
                if isCancelled() {
                    outcomes.removePreparedCopies(after: offset - 1, runLogger: context.runLogger, executor: self)
                    return try context.finish(attemptedJobs: attemptedJobs)
                }

                attemptedJobs += 1
                let shouldContinue = try context.apply(
                    outcome: outcomes.value(at: offset),
                    for: batchJobs[offset],
                    attemptedJobs: attemptedJobs
                )
                if !shouldContinue {
                    outcomes.removePreparedCopies(after: offset, runLogger: context.runLogger, executor: self)
                    return try context.finish(attemptedJobs: attemptedJobs)
                }
            }

            batchStart = batchEnd
        }

        return try context.finish(attemptedJobs: attemptedJobs)
    }

    func determineConcurrency(requested: Int) -> (Int, String?) {
        #if DEBUG
        let isLPM = isLowPowerModeEnabledProvider()
        let thermal = thermalStateProvider()
        #else
        let isLPM = ProcessInfo.processInfo.isLowPowerModeEnabled
        let thermal = ProcessInfo.processInfo.thermalState
        #endif

        if isLPM {
            return (1, "Low Power Mode is on")
        }
        if thermal == .serious || thermal == .critical {
            return (1, "Device thermal state is elevated")
        }

        let activeProcessors = ProcessInfo.processInfo.activeProcessorCount
        let maxLimit = min(max(4, activeProcessors), 6)
        let concurrency = min(max(1, requested), maxLimit)
        return (concurrency, nil)
    }

    private func runBlockingPrepare(
        batchJobs: [QueuedCopyJob],
        context: TransferExecutionContext,
        concurrency: Int
    ) -> ParallelTransferOutcomes {
        let outcomes = ParallelTransferOutcomes(count: batchJobs.count)
        let verifyCopies = context.verifyCopies
        let runLogger = context.runLogger
        let isCancelledRef = context.isCancelled
        let observerRef = context.observer
        let policy = context.policy
        let destinationRoot = context.destinationRoot
        let boundary = context.boundary
        let sourceVolumes = context.sourceVolumes

        let semaphore = DispatchSemaphore(value: concurrency)
        let group = DispatchGroup()

        for (offset, job) in batchJobs.enumerated() {
            semaphore.wait()
            DispatchQueue.global().async(group: group) {
                let outcome = autoreleasepool {
                    self.prepareCopy(
                        job: job,
                        verifyCopies: verifyCopies,
                        policy: policy,
                        destinationRoot: destinationRoot,
                        boundary: boundary,
                        sourceVolumes: sourceVolumes,
                        runLogger: runLogger,
                        isCancelled: isCancelledRef,
                        onIssue: { issue in observerRef.onIssue(issue) }
                    )
                }
                outcomes.store(outcome, at: offset)
                semaphore.signal()
            }
        }

        group.wait()
        return outcomes
    }

    /// What a run reports for a source file it can't read. The system's reason
    /// goes to the log file only.
    public static func unreadableSourceMessage(path: String) -> String {
        "Source unreadable, skipping: \(path)"
    }

    func abortReason(
        consecutiveFailures: Int,
        totalFailures: Int,
        attemptedJobs: Int
    ) -> String? {
        if consecutiveFailures >= failureThresholds.consecutive {
            return "Aborting: \(consecutiveFailures) consecutive \(consecutiveFailures == 1 ? "failure" : "failures") (out of \(attemptedJobs) attempted)"
        }
        if totalFailures >= failureThresholds.total {
            return "Aborting: \(totalFailures) total \(totalFailures == 1 ? "failure" : "failures") (out of \(attemptedJobs) attempted)"
        }
        return nil
    }

    fileprivate func removeUnverifiedCopyIfNeeded(_ staged: StagedTransfer, runLogger: PersistentRunLogger) {
        do {
            try staged.remove()
        } catch {
            runLogger.warn("Failed to remove unverified copy: \(staged.path): \(error.localizedDescription)")
        }
    }

    func flushDestinationUpdates(
        _ updates: [RawFileCacheRecord],
        database: OrganizerDatabase
    ) throws {
        guard !updates.isEmpty else {
            return
        }

        try database.saveRawCacheRecords(updates)
    }

    fileprivate func prepareCopy(
        job: QueuedCopyJob,
        verifyCopies: Bool,
        policy: NASRemoteCopyPolicy,
        destinationRoot: URL,
        boundary: TransferDestination,
        sourceVolumes: SourceVolumes,
        runLogger: PersistentRunLogger,
        isCancelled: @escaping @Sendable () -> Bool = { false },
        onIssue: @escaping @Sendable (RunIssue) -> Void = { _ in }
    ) -> TransferJobOutcome {
        do {
            // Hash the source here — immediately before the copy — so a source
            // edited or replaced after planning is caught and skipped rather
            // than copied with the stale planned hash recorded. This is the
            // single source read per job (both serial and parallel paths reach
            // it); the earlier double-hash in the serial path was the
            // redundant one and has been removed from `process()`.
            let identity = try fileHasher.hashIdentity(at: URL(fileURLWithPath: job.sourcePath))
            if isTrustedPlannedIdentity(job.hash), identity.rawValue != job.hash {
                let message = "Source modified since planning, skipping: \(job.sourcePath)"
                return .skipped(message: message, logMessage: message, isReadError: false)
            }
        } catch {
            let code = SourceReachability.posixCode(of: error)
            if let stop = sourceUnreachableOutcome(sourcePath: job.sourcePath, error: error, readErrorCode: code, sourceVolumes: sourceVolumes) {
                return stop
            }
            let message = Self.unreadableSourceMessage(path: job.sourcePath)
            return .skipped(
                message: message,
                logMessage: "\(message): \(error.localizedDescription)",
                // A file deleted since the preview says nothing about the drive.
                isReadError: code != ENOENT
            )
        }

        do {
            if policy.isRemote {
                #if DEBUG
                let currentVolumeID = volumeFileSystemID(destinationRoot.path)
                #else
                let currentVolumeID = NASVolumeClassifier.live.statfs(destinationRoot.path)?.fileSystemID
                #endif
                guard currentVolumeID == policy.volume.fileSystemID else {
                    throw NASRemoteCopyError.destinationVolumeChanged(mountPoint: policy.volume.mountPoint)
                }
            }

            guard let parent = try boundary.parent(of: job.destinationPath, create: true) else {
                throw POSIXError(.ENOENT)
            }
            let staged = try prepareAtomicCopyWithRetry(
                parent: parent,
                sourcePath: job.sourcePath,
                requestedDestinationPath: job.destinationPath,
                policy: policy,
                isCancelled: isCancelled,
                onIssue: onIssue
            )

            var verifiedHash: String?
            if verifyCopies {
                do {
                    let verifiedIdentity = try parent.identity(of: staged.path, using: fileHasher)
                    verifiedHash = verifiedIdentity.rawValue
                    if verifiedIdentity.rawValue != job.hash {
                        removeUnverifiedCopyIfNeeded(staged, runLogger: runLogger)
                        return .failed(
                            message: "Verification failed: \(job.sourcePath) -> \(job.destinationPath)",
                            logMessage: "Verification failed: \(job.sourcePath) → \(job.destinationPath)"
                        )
                    }
                } catch {
                    runLogger.warn("Verification could not read prepared copy; temp copy retained for cleanup: \(staged.path): \(error.localizedDescription)")
                    return .failed(
                        message: "Verification could not read the prepared copy, so Chronoframe did not finalize it: \(job.destinationPath)",
                        logMessage: "Verification hash error before finalize: \(job.sourcePath) → \(job.destinationPath): \(error.localizedDescription)"
                    )
                }
            }

            return .prepared(staged, verifiedHash: verifiedHash)
        } catch let error as NASRemoteCopyError {
            return .runFatal(error)
        } catch {
            // A copy error can come from either side, so only the source
            // folder's own state decides here, not the error's code.
            if let stop = sourceUnreachableOutcome(sourcePath: job.sourcePath, error: error, readErrorCode: nil, sourceVolumes: sourceVolumes) {
                return stop
            }
            return .failed(
                message: "Copy failed: \(job.sourcePath) -> \(job.destinationPath): \(error.localizedDescription)",
                logMessage: "Copy failed: \(job.sourcePath) → \(job.destinationPath): \(error.localizedDescription)"
            )
        }
    }

    /// `.sourceUnreachable` when a failed read means the source itself has gone
    /// away (#80), otherwise nil and the caller skips or fails the one file.
    private func sourceUnreachableOutcome(
        sourcePath: String,
        error: Error,
        readErrorCode: Int32?,
        sourceVolumes: SourceVolumes
    ) -> TransferJobOutcome? {
        // Before the folder check: once the drive's folder goes too, that check sees it.
        let volumeChanged = sourceVolumes.hasChanged(fileAtPath: sourcePath, device: sourceDevice(sourcePath))
        #if DEBUG
        let folder = sourceFolderCheckProvider(sourcePath)
        #else
        let folder = SourceReachability.checkFolder(ofFileAtPath: sourcePath)
        #endif
        guard SourceReachability.sourceIsUnreachable(readErrorCode: readErrorCode, folder: folder, volumeChanged: volumeChanged) else {
            return nil
        }
        return .sourceUnreachable(
            folderPath: (sourcePath as NSString).deletingLastPathComponent,
            detail: error.localizedDescription
        )
    }

    private func sourceDevice(_ path: String) -> dev_t? {
        #if DEBUG
        sourceDeviceProvider(path)
        #else
        SourceReachability.deviceHolding(fileAtPath: path)
        #endif
    }

    private func prepareAtomicCopy(
        parent: TransferDirectory,
        sourcePath: String,
        requestedDestinationPath: String,
        policy: NASRemoteCopyPolicy = .local,
        isCancelled: @escaping @Sendable () -> Bool = { false },
        onIssue: @escaping @Sendable (RunIssue) -> Void = { _ in }
    ) throws -> StagedTransfer {
        let destinationURL = URL(fileURLWithPath: requestedDestinationPath)
        let destinationDirectoryURL = destinationURL.deletingLastPathComponent()
        let reservedBytes = try checkDiskSpace(
            sourcePath: sourcePath,
            destinationDirectoryPath: destinationDirectoryURL.path,
            isCancelled: isCancelled,
            onIssue: onIssue
        )
        // Once the copy has finished or failed, the volume's own free space
        // tells the next check what is left.
        defer { inFlightReservations.release(reservedBytes) }

        let staged = StagedTransfer(parent: parent, path: try uniqueTemporaryCopyPath(for: requestedDestinationPath))
        func metadataWarning() {
            onIssue(RunIssue(
                severity: .warning,
                message: "Chronoframe copied and verified this file, but the network folder didn't accept some of its Finder metadata (tags, permissions or dates): \(requestedDestinationPath)"
            ))
        }
        if let fileCopyStrategy {
            // Fault-injection seam for clone failures, damaged copies and simulated NAS shares.
            do {
                if policy.isRemote {
                    guard fileCopyStrategy.copyData(sourcePath, staged.path) == 0 else { throw currentPOSIXError() }
                } else if fileCopyStrategy.clone(sourcePath, staged.path) == 0 {
                    _ = fileCopyStrategy.copyMetadata(sourcePath, staged.path)
                } else if fileCopyStrategy.copyAll(sourcePath, staged.path) != 0 {
                    throw currentPOSIXError()
                }
                let file = openat(parent.fd, staged.name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
                guard file >= 0 else { throw currentPOSIXError() }
                defer { close(file) }
                try fsyncFile(file, policy: policy)
                if policy.isRemote && fileCopyStrategy.copyMetadata(sourcePath, staged.path) != 0 { metadataWarning() }
            } catch {
                try? staged.remove()
                throw error
            }
        } else {
            try staged.copy(
                from: sourcePath, remote: policy.isRemote,
                flush: { try fsyncFile($0, policy: policy) }, metadataWarning: metadataWarning
            )
        }
        return staged
    }

    private func prepareAtomicCopyWithRetry(
        parent: TransferDirectory,
        sourcePath: String,
        requestedDestinationPath: String,
        policy: NASRemoteCopyPolicy,
        isCancelled: @escaping @Sendable () -> Bool,
        onIssue: @escaping @Sendable (RunIssue) -> Void
    ) throws -> StagedTransfer {
        var lastError: Error?

        for attempt in 1...max(1, retryPolicy.maxAttempts) {
            do {
                return try prepareAtomicCopy(
                    parent: parent,
                    sourcePath: sourcePath,
                    requestedDestinationPath: requestedDestinationPath,
                    policy: policy,
                    isCancelled: isCancelled,
                    onIssue: onIssue
                )
            } catch {
                lastError = error
                guard shouldRetry(after: error), attempt < retryPolicy.maxAttempts else {
                    throw error
                }

                let backoff = min(
                    retryPolicy.maximumBackoffSeconds,
                    max(
                        retryPolicy.minimumBackoffSeconds,
                        pow(2, Double(attempt - 1)) * retryPolicy.minimumBackoffSeconds
                    )
                )
                Thread.sleep(forTimeInterval: backoff)
                if isCancelled() { throw error }
            }
        }

        throw lastError ?? CocoaError(.fileWriteUnknown)
    }

    fileprivate func finalizePreparedCopy(
        staged: StagedTransfer,
        boundary: TransferDestination,
        requestedDestinationPath: String,
        policy: NASRemoteCopyPolicy = .local,
        beforeRename: (String) throws -> Void = { _ in }
    ) throws -> (destinationPath: String, size: Int64, modificationTime: TimeInterval) {
        var lastExclusiveRenameError: Error?

        for _ in 0...Self.maxCollisionCount {
            let finalDestinationPath = try collisionResolvedPath(for: requestedDestinationPath)
            do {
                // Persist the exact collision-free destination before the
                // namespace mutation. Recovery can now distinguish a missing
                // final from a finalized copy after process termination.
                try beforeRename(finalDestinationPath)
                guard let current = try boundary.parent(of: finalDestinationPath, create: false),
                      staged.parent.sameDirectory(as: current) else { throw POSIXError(.ESTALE) }
                try renameFile(staged, to: finalDestinationPath, policy: policy)
                var attributes = stat()
                let name = (finalDestinationPath as NSString).lastPathComponent
                guard fstatat(staged.parent.fd, name, &attributes, AT_SYMLINK_NOFOLLOW) == 0 else {
                    throw currentPOSIXError()
                }
                return (
                    destinationPath: finalDestinationPath,
                    size: attributes.st_size,
                    modificationTime: TimeInterval(attributes.st_mtimespec.tv_sec)
                        + TimeInterval(attributes.st_mtimespec.tv_nsec) / 1_000_000_000
                )
            } catch {
                guard posixCode(from: error) == .EEXIST else {
                    throw error
                }
                lastExclusiveRenameError = error
            }
        }

        throw lastExclusiveRenameError ?? posixError(
            code: EEXIST,
            description: "Too many collisions for destination path: \(requestedDestinationPath)"
        )
    }

    private static func pathEntryExists(atPath path: String) -> Bool {
        var st = stat()
        return path.withCString { lstat($0, &st) == 0 }
    }

    func collisionResolvedPath(for requestedPath: String) throws -> String {
        if !Self.pathEntryExists(atPath: requestedPath) {
            return requestedPath
        }

        let requestedURL = URL(fileURLWithPath: requestedPath)
        let destinationDirectoryURL = requestedURL.deletingLastPathComponent()
        let extensionName = requestedURL.pathExtension
        let basename = requestedURL.deletingPathExtension().lastPathComponent

        for collisionIndex in 1...Self.maxCollisionCount {
            let filename: String
            if extensionName.isEmpty {
                filename = "\(basename)\(namingRules.collisionSuffixPrefix)\(collisionIndex)"
            } else {
                filename = "\(basename)\(namingRules.collisionSuffixPrefix)\(collisionIndex).\(extensionName)"
            }

            let candidatePath = destinationDirectoryURL.appendingPathComponent(filename).path
            if !Self.pathEntryExists(atPath: candidatePath) {
                return candidatePath
            }
        }

        throw posixError(code: EEXIST, description: "Too many collisions for destination path: \(requestedPath)")
    }

    private func uniqueTemporaryCopyPath(for requestedPath: String) throws -> String {
        for _ in 0...Self.maxCollisionCount {
            let candidatePath = "\(requestedPath).\(UUID().uuidString)\(Self.orphanedTemporarySuffix)"
            if !Self.pathEntryExists(atPath: candidatePath) {
                return candidatePath
            }
        }

        throw posixError(code: EEXIST, description: "Too many temporary copy collisions for destination path: \(requestedPath)")
    }

    private func checkDiskSpace(
        sourcePath: String,
        destinationDirectoryPath: String,
        isCancelled: @escaping @Sendable () -> Bool = { false },
        onIssue: @escaping @Sendable (RunIssue) -> Void = { _ in }
    ) throws -> Int64 {
        guard let sourceSize = safeFileSize(atPath: sourcePath) else {
            return 0
        }

        var warnedLowSpace = false

        while !isCancelled() {
            #if DEBUG
            let freeBytesOpt = freeDiskSpaceProvider(destinationDirectoryPath)
            #else
            var fileSystemStatus = statvfs()
            let result = destinationDirectoryPath.withCString { pointer in
                statvfs(pointer, &fileSystemStatus)
            }
            let freeBytesOpt: Int64? = (result == 0) ? (Int64(fileSystemStatus.f_bavail) * Int64(fileSystemStatus.f_frsize)) : nil
            #endif

            guard let freeBytes = freeBytesOpt else {
                if warnedLowSpace {
                    diskSpacePause.endWaiting(report: nil)
                }
                return 0
            }

            if inFlightReservations.reserve(
                sourceSize,
                freeBytes: freeBytes,
                safetyBufferBytes: Self.safetyBufferBytes
            ) {
                if warnedLowSpace {
                    diskSpacePause.endWaiting {
                        onIssue(RunIssue(severity: .warning, message: "Disk space check passed. Resuming run."))
                    }
                }
                return sourceSize
            }

            // When free space alone would be enough, only other copies' claims
            // are in the way and they release on their own: wait quietly.
            if freeBytes < sourceSize + Self.safetyBufferBytes {
                let mbFree = freeBytes / (1024 * 1024)
                let mbNeeded = (sourceSize + Self.safetyBufferBytes + inFlightReservations.heldBytes) / (1024 * 1024)
                diskSpacePause.waiting(isNewWorker: !warnedLowSpace, megabytesNeeded: mbNeeded) {
                    onIssue(RunIssue(
                        severity: .warning,
                        message: "Paused: Insufficient disk space on destination (\(mbFree) MB free, \(mbNeeded) MB needed). Free up space to resume automatically."
                    ))
                }
                warnedLowSpace = true
            }

            Thread.sleep(forTimeInterval: 2.0)
        }

        if warnedLowSpace {
            diskSpacePause.endWaiting(report: nil)
        }
        throw posixError(
            code: ENOSPC,
            description: "Run cancelled while waiting for disk space."
        )
    }

    private func fsyncFile(_ fileDescriptor: Int32, policy: NASRemoteCopyPolicy) throws {
        // F_FULLFSYNC flushes all the way to the storage device on macOS,
        // unlike fsync() which only guarantees flush to the disk controller.
        #if DEBUG
        let fullFsyncResult = fullFsync(fileDescriptor)
        #else
        let fullFsyncResult = fcntl(fileDescriptor, F_FULLFSYNC)
        #endif
        if policy.isRemote && fullFsyncResult != 0 {
            let fullFsyncErrno = errno
            guard fullFsyncErrno == ENOTSUP || fullFsyncErrno == EINVAL || fullFsyncErrno == ENOTTY else {
                throw posixError(code: fullFsyncErrno, description: String(cString: strerror(fullFsyncErrno)))
            }
            #if DEBUG
            let plainFsyncResult = plainFsync(fileDescriptor)
            #else
            let plainFsyncResult = fsync(fileDescriptor)
            #endif
            guard plainFsyncResult == 0 else {
                throw currentPOSIXError()
            }
            return
        }
        guard fullFsyncResult == 0 else {
            throw currentPOSIXError()
        }
    }

    static func systemExclusiveRename(from sourcePath: String, to destinationPath: String) -> Int32 {
        sourcePath.withCString { sourcePointer in
            destinationPath.withCString { destinationPointer in
                renamex_np(sourcePointer, destinationPointer, UInt32(RENAME_EXCL))
            }
        }
    }

    private func renameFile(_ staged: StagedTransfer, to destinationPath: String, policy: NASRemoteCopyPolicy) throws {
        let fd = staged.parent.fd
        let name = (destinationPath as NSString).lastPathComponent
        #if DEBUG
        let result = exclusiveRename?(staged.path, destinationPath)
            ?? renameatx_np(fd, staged.name, fd, name, UInt32(RENAME_EXCL))
        #else
        let result = renameatx_np(fd, staged.name, fd, name, UInt32(RENAME_EXCL))
        #endif
        if result != 0 {
            guard errno == ENOTSUP else {
                throw currentPOSIXError()
            }
            if policy.isRemote {
                throw NASRemoteCopyError.atomicNoReplaceUnsupported(destinationPath: destinationPath)
            }
            try renameClaimingDestination(from: staged.name, to: name, directory: fd)
        }
        // Phase 1 finding (P1, ranked-out from Top 10): fsync the parent
        // directory after the rename so the directory entry survives
        // power loss between rename and inode-cache flush. Without this,
        // a clean COMPLETED run could lose its destination file on
        // sudden reboot even though the file's own contents were
        // F_FULLFSYNC'd before rename. APFS is durable-enough in
        // practice that this rarely bites, but the safety contract
        // requires the parent-dir fsync to actually make a completed
        // run crash-recoverable.
        _ = fcntl(fd, F_FULLFSYNC)
    }

    /// Places a finished copy on a filesystem whose rename cannot refuse to
    /// replace an existing name (macOS 27's exFAT rejects `RENAME_EXCL` with
    /// ENOTSUP). It still never overwrites: the final name is first claimed
    /// with an exclusive, empty placeholder, which fails with EEXIST if
    /// anything is already there so the caller moves on to the next collision
    /// name, and the copy is renamed only over that placeholder, checked to be
    /// the same empty file immediately before. The check and the rename are
    /// separate syscalls, because this filesystem offers no atomic
    /// non-replacing rename or link; a writer that swaps a file in inside that
    /// gap is not detected, but Chronoframe's own writers are excluded by the
    /// destination lock. A crash between the claim and
    /// the rename leaves only the empty placeholder, which recovery treats as
    /// an unexpected destination and never removes.
    func renameClaimingDestination(
        from sourcePath: String,
        to destinationPath: String,
        directory: Int32 = AT_FDCWD,
        sourceDirectory: Int32? = nil,
        afterClaim: () -> Void = {}
    ) throws {
        let descriptor = destinationPath.withCString {
            openat(directory, $0, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, S_IRUSR | S_IWUSR)
        }
        guard descriptor >= 0 else {
            throw currentPOSIXError()
        }
        var claimed = stat()
        let statResult = fstat(descriptor, &claimed)
        close(descriptor)
        func isClaimedPlaceholder() -> Bool {
            var current = stat()
            return fstatat(directory, destinationPath, &current, AT_SYMLINK_NOFOLLOW) == 0
                && current.st_dev == claimed.st_dev
                && current.st_ino == claimed.st_ino
                && (current.st_mode & S_IFMT) == S_IFREG
                && current.st_size == 0
        }
        guard statResult == 0 else {
            // Without the placeholder's identity nothing proves the name is
            // still ours, so leave it rather than remove it.
            throw currentPOSIXError()
        }

        afterClaim()

        guard isClaimedPlaceholder() else {
            throw posixError(
                code: EEXIST,
                description: "The destination name changed before the copy could be placed: \(destinationPath)"
            )
        }
        guard renameat(sourceDirectory ?? directory, sourcePath, directory, destinationPath) == 0 else {
            let error = currentPOSIXError()
            if isClaimedPlaceholder() {
                unlinkat(directory, destinationPath, 0)
            }
            throw error
        }
    }

    private func shouldRetry(after error: Error) -> Bool {
        let code = posixCode(from: error)
        guard let code else {
            return false
        }

        return !retryPolicy.nonRetryableErrnos.contains(Int32(code.rawValue))
    }

    func safeFileSize(atPath path: String) -> Int64? {
        let attributes = try? FileManager.default.attributesOfItem(atPath: path)
        return (attributes?[.size] as? NSNumber)?.int64Value
    }

    private func totalBytesForQueuedJobs(
        database: OrganizerDatabase,
        status: CopyJobStatus,
        runID: UUID? = nil,
        orderByInsertion: Bool,
        batchSize: Int,
        noting sourceVolumes: inout SourceVolumes
    ) throws -> Int64 {
        var bytesTotal: Int64 = 0
        try database.enumerateQueuedJobBatches(
            status: status,
            runID: runID,
            orderByInsertion: orderByInsertion,
            batchSize: batchSize
        ) { batch in
            for job in batch {
                bytesTotal += safeFileSize(atPath: job.sourcePath) ?? 0
                sourceVolumes.note(fileAtPath: job.sourcePath, device: sourceDevice)
            }
        }
        return bytesTotal
    }

    private func currentPOSIXError() -> NSError {
        posixError(code: errno, description: String(cString: strerror(errno)))
    }

    private func posixError(code: Int32, description: String) -> NSError {
        NSError(
            domain: NSPOSIXErrorDomain,
            code: Int(code),
            userInfo: [NSLocalizedDescriptionKey: description]
        )
    }

    private func posixCode(from error: Error) -> POSIXErrorCode? {
        let nsError = error as NSError
        guard nsError.domain == NSPOSIXErrorDomain else {
            return nil
        }
        return POSIXErrorCode(rawValue: Int32(nsError.code))
    }

    fileprivate static let receiptTimestampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        return formatter
    }()

    /// A receipt stem that no existing receipt or spool already occupies.
    ///
    /// One run can legitimately write more than one receipt: a resumed transfer
    /// reuses the run ID of the run it resumes, on purpose, so the reservation
    /// and the queued rows stay attributable to a single run. The filename
    /// timestamp only has one-second precision, so a resume starting in the same
    /// second as the run it resumes would pick the identical
    /// `<timestamp>_<runID>` stem — and `createFile` truncates. The earlier
    /// receipt is frequently the PENDING/ABORTED record of files already copied,
    /// so overwriting it would strand those files: absent from Run History and
    /// no longer revertable.
    ///
    /// The base stem is kept whenever it is free, so the filename format is
    /// unchanged in every ordinary case; a suffix appears only on a real
    /// collision. Consumers are unaffected — `RunHistoryIndexer` reads only the
    /// leading `yyyyMMdd_HHmmss`, and crash recovery derives the spool path from
    /// whatever stem the receipt actually has.
    ///
    /// This probes and then the caller creates, so it is not atomic against a
    /// concurrent writer. Every destination-mutating surface holds
    /// `DestinationOperationLock`, so concurrent writers in one destination are
    /// not expected; this exists for the sequential resume case.
    static func uniqueReceiptStem(
        in logsDirectoryURL: URL,
        createdAt: Date,
        runID: UUID,
        fileManager: FileManager
    ) -> String {
        let baseStem = "\(EngineArtifactLayout.chronoframeDefault.auditReceiptPrefix)"
            + "\(receiptTimestampFormatter.string(from: createdAt))_\(runID.uuidString)"

        func isFree(_ stem: String) -> Bool {
            !fileManager.fileExists(atPath: logsDirectoryURL.appendingPathComponent("\(stem).json").path)
                && !fileManager.fileExists(
                    atPath: logsDirectoryURL.appendingPathComponent("\(stem).transfers.tmp").path
                )
        }

        if isFree(baseStem) { return baseStem }

        for attempt in 2...99 {
            let candidate = "\(baseStem)_\(attempt)"
            if isFree(candidate) { return candidate }
        }

        // Bounded so this can never spin. A nonce is a worse filename than a
        // counter but is still a correct one, and reaching here at all would
        // mean 99 receipts already share a run ID and a second.
        return "\(baseStem)_\(UUID().uuidString)"
    }
}

private enum TransferExecutionStopSignal: Error {
    case stopRequested
}

fileprivate enum TransferJobOutcome: Sendable {
    case prepared(StagedTransfer, verifiedHash: String?)
    case copied(destinationPath: String, size: Int64, modificationTime: TimeInterval, verifiedHash: String?)
    case failed(message: String, logMessage: String)
    /// `isReadError`: the source file is there but could not be read. Counts
    /// toward the limit on failures in a row, never toward the total (INV-11).
    case skipped(message: String, logMessage: String, isReadError: Bool)
    case runFatal(NASRemoteCopyError)
    /// The source could no longer be reached. Ends the run; the job stays
    /// pending so a later copy picks it up.
    case sourceUnreachable(folderPath: String, detail: String)
}

private final class ParallelTransferOutcomes: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [TransferJobOutcome?]

    init(count: Int) {
        storage = Array(repeating: nil, count: count)
    }

    func store(_ outcome: TransferJobOutcome, at index: Int) {
        lock.lock()
        storage[index] = outcome
        lock.unlock()
    }

    func value(at index: Int) -> TransferJobOutcome {
        lock.lock()
        let outcome = storage[index]
        lock.unlock()
        return outcome ?? .failed(message: "Copy was cancelled before it started.", logMessage: "Copy was cancelled before it started.")
    }

    func removePreparedCopies(after appliedIndex: Int, runLogger: PersistentRunLogger, executor: TransferExecutor) {
        lock.lock()
        let remaining = Array(storage.dropFirst(appliedIndex + 1))
        lock.unlock()

        for outcome in remaining {
            guard case let .prepared(staged, _) = outcome else {
                continue
            }
            executor.removeUnverifiedCopyIfNeeded(staged, runLogger: runLogger)
        }
    }
}

final class StreamingAuditReceiptWriter {
    private let finalReceiptURL: URL
    private let transferSpoolURL: URL
    private let createdAt: Date
    private let timestampString: String
    private let runID: UUID
    private let fileManager: FileManager

    private var spoolHandle: FileHandle?
    /// The spool file as opened, so the read-back in `finish()` can tell it is
    /// still the same file and not something swapped in at the same path.
    private var spoolFileID: DestinationMetadataFile.FileID?
    private var finalizationTemporaryURL: URL?
    private var transferCount = 0
    private var finished = false

    init(
        destinationRoot: URL,
        runID: UUID,
        fileManager: FileManager = .default,
        createdAt: Date = Date()
    ) throws {
        self.fileManager = fileManager
        self.createdAt = createdAt
        self.timestampString = ISO8601DateFormatter().string(from: createdAt)
        // Injected so the receipt's run ID is the same value as the execution
        // context's and the `CopyJobs` rows'. This writer used to mint a second,
        // different UUID, which left the receipt unmatchable to the run.
        self.runID = runID

        let logsDirectoryURL = destinationRoot.appendingPathComponent(
            EngineArtifactLayout.chronoframeDefault.logsDirectoryName,
            isDirectory: true
        )
        try fileManager.createDirectory(at: logsDirectoryURL, withIntermediateDirectories: true)

        // A resumed run deliberately shares its run ID with the run it resumes,
        // so the stem must be checked for collision rather than assumed unique.
        let stem = TransferExecutor.uniqueReceiptStem(
            in: logsDirectoryURL,
            createdAt: createdAt,
            runID: runID,
            fileManager: fileManager
        )
        self.finalReceiptURL = logsDirectoryURL.appendingPathComponent("\(stem).json")
        self.transferSpoolURL = logsDirectoryURL.appendingPathComponent("\(stem).transfers.tmp")

        let spoolHandle = try DestinationMetadataFile.openForAppending(at: transferSpoolURL)
        try spoolHandle.truncate(atOffset: 0)
        self.spoolHandle = spoolHandle
        self.spoolFileID = DestinationMetadataFile.fileID(of: spoolHandle)

        // Phase 1 finding #3: write a PENDING receipt header BEFORE
        // any transfer happens. If the run dies (SIGKILL, power loss,
        // app crash) before `finish()` runs, the next engine startup
        // sees this PENDING receipt + its spool and consolidates them
        // into a recoverable ABORTED receipt — so files left in the
        // destination after a crashed run are revertable from Run
        // History instead of becoming orphaned forever.
        try writePendingHeader(in: logsDirectoryURL)
    }

    private func writePendingHeader(in logsDirectoryURL: URL) throws {
        let pendingJSON: [String: Any] = [
            // v3: `runID` below is the run's reservation ID, not a UUID private
            // to this writer. `RevertReceipt.reservationRunID` keys refunds off
            // exactly that distinction.
            "schemaVersion": 3,
            "runID": runID.uuidString,
            "operation": "organize",
            "status": "PENDING",
            "timestamp": timestampString,
            "startedAt": timestampString,
            "transferSpool": transferSpoolURL.lastPathComponent,
            "transfers": [],
        ]
        let data = try JSONSerialization.data(
            withJSONObject: pendingJSON,
            options: [.prettyPrinted, .sortedKeys]
        )
        try ReceiptDurability.durablyWrite(data: data, to: finalReceiptURL)
    }

    deinit {
        discardUnfinishedFiles()
    }

    func appendTransfer(sourcePath: String, destinationPath: String, hash: String) throws {
        let payload: [String: String] = [
            "dest": destinationPath,
            "hash": hash,
            "source": sourcePath,
        ]
        let data = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])

        if transferCount > 0 {
            try spoolHandle?.write(contentsOf: Data(",\n".utf8))
        }
        try spoolHandle?.write(contentsOf: Data("    ".utf8))
        try spoolHandle?.write(contentsOf: data)
        try spoolHandle?.synchronize()
        transferCount += 1
    }

    func finish(
        status: String,
        abortReason: String?,
        attemptedJobs: Int,
        failedCount: Int,
        verifyCopies: Bool
    ) throws {
        guard !finished else {
            return
        }

        try spoolHandle?.close()
        spoolHandle = nil

        let (receiptHandle, temporaryReceiptURL) = try DestinationMetadataFile.createTemporary(beside: finalReceiptURL)
        finalizationTemporaryURL = temporaryReceiptURL

        do {
            try receiptHandle.write(contentsOf: Data("{\n".utf8))
            try receiptHandle.write(contentsOf: Data("  \"schemaVersion\" : 3,\n".utf8))
            try receiptHandle.write(contentsOf: Data("  \"runID\" : \(try Self.jsonString(runID.uuidString)),\n".utf8))
            try receiptHandle.write(contentsOf: Data("  \"operation\" : \"organize\",\n".utf8))
            try receiptHandle.write(contentsOf: Data("  \"status\" : \(try Self.jsonString(status)),\n".utf8))
            try receiptHandle.write(contentsOf: Data("  \"timestamp\" : \(try Self.jsonString(timestampString)),\n".utf8))
            try receiptHandle.write(contentsOf: Data("  \"startedAt\" : \(try Self.jsonString(timestampString)),\n".utf8))
            try receiptHandle.write(contentsOf: Data("  \"finishedAt\" : \(try Self.jsonString(ISO8601DateFormatter().string(from: Date()))),\n".utf8))
            try receiptHandle.write(contentsOf: Data("  \"attempted_jobs\" : \(attemptedJobs),\n".utf8))
            try receiptHandle.write(contentsOf: Data("  \"failed_jobs\" : \(failedCount),\n".utf8))
            try receiptHandle.write(contentsOf: Data("  \"total_jobs\" : \(transferCount),\n".utf8))
            try receiptHandle.write(contentsOf: Data("  \"verification\" : { \"enabled\" : \(verifyCopies ? "true" : "false") },\n".utf8))
            if let abortReason {
                try receiptHandle.write(contentsOf: Data("  \"abortReason\" : \(try Self.jsonString(abortReason)),\n".utf8))
            }
            try receiptHandle.write(contentsOf: Data("  \"transfers\" : [\n".utf8))
            try pipeTransferSpool(into: receiptHandle)
            try receiptHandle.write(contentsOf: Data("\n  ]\n}\n".utf8))

            try ReceiptDurability.flushFileDescriptor(receiptHandle.fileDescriptor, for: temporaryReceiptURL)
            try receiptHandle.close()

            try DestinationMetadataFile.renameReplacing(temporaryReceiptURL, with: finalReceiptURL)
            finalizationTemporaryURL = nil
            let parentPath = (finalReceiptURL.path as NSString).deletingLastPathComponent
            if !parentPath.isEmpty {
                try? ReceiptDurability.fsyncDirectory(atPath: parentPath)
            }
            try? fileManager.removeItem(at: transferSpoolURL)
            finished = true
        } catch {
            try? receiptHandle.close()
            try? fileManager.removeItem(at: temporaryReceiptURL)
            finalizationTemporaryURL = nil
            throw error
        }
    }

    func discardUnfinishedFiles() {
        guard !finished else {
            return
        }

        try? spoolHandle?.close()
        spoolHandle = nil
        // Phase 1 finding #3: do NOT delete the PENDING receipt or its
        // spool here. `deinit` runs at the end of a normal Swift
        // scope as well as on engine crash; in the crash case the
        // PENDING receipt + spool are exactly what the next startup
        // needs to recover the run. The only thing that should be
        // cleaned up here is the per-finalize temp receipt
        // (`.json.<uuid>.tmp`) that the `finish()` path may have left mid-
        // write — that's an internal artifact of finalization and
        // not the durable record of the run.
        if let finalizationTemporaryURL {
            try? fileManager.removeItem(at: finalizationTemporaryURL)
            self.finalizationTemporaryURL = nil
        }
    }

    private func pipeTransferSpool(into receiptHandle: FileHandle) throws {
        let sourceHandle = try DestinationMetadataFile.openForReading(at: transferSpoolURL, expecting: spoolFileID)
        defer {
            try? sourceHandle.close()
        }

        while true {
            let chunk = try sourceHandle.read(upToCount: 64 * 1024) ?? Data()
            if chunk.isEmpty {
                break
            }
            try receiptHandle.write(contentsOf: chunk)
        }
    }

    private static func jsonString(_ value: String) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed])
        return String(data: data, encoding: .utf8) ?? "\"\""
    }
}

private final class TransferExecutionContext {
    private let executor: TransferExecutor
    private let database: OrganizerDatabase
    fileprivate let verifyCopies: Bool
    fileprivate let runLogger: PersistentRunLogger
    fileprivate let observer: TransferExecutionObserver
    fileprivate let isCancelled: @Sendable () -> Bool
    private let totalJobs: Int
    private let bytesTotal: Int64
    private let artifacts: RunArtifactPaths
    private let receiptWriter: StreamingAuditReceiptWriter
    /// Injected, never minted here. The same value identifies this run in the
    /// `CopyJobs` rows, in the audit receipt, and in the trial reservation the
    /// gate takes before any of this starts — which is what lets crash recovery
    /// and refunds match a reservation to the work that actually happened.
    private let runID: UUID

    private var copiedCount = 0
    private var failedCount = 0
    private var skippedCount = 0
    private var consecutiveFailures = 0
    private var bytesCopied: Int64 = 0
    private var destinationUpdates: [RawFileCacheRecord]
    private var finished = false
    private var abortReason: String?
    private var stopReason: RunStopReason?
    fileprivate let policy: NASRemoteCopyPolicy
    fileprivate let destinationRoot: URL
    fileprivate let boundary: TransferDestination
    fileprivate let sourceVolumes: SourceVolumes
    private var appleDoubleCount = 0

    init(
        executor: TransferExecutor,
        database: OrganizerDatabase,
        destinationRoot: URL,
        verifyCopies: Bool,
        runLogger: PersistentRunLogger,
        observer: TransferExecutionObserver,
        isCancelled: @escaping @Sendable () -> Bool,
        totalJobs: Int,
        bytesTotal: Int64,
        sourceVolumes: SourceVolumes,
        runID: UUID,
        policy: NASRemoteCopyPolicy = .local
    ) throws {
        self.executor = executor
        self.database = database
        self.policy = policy
        self.destinationRoot = destinationRoot
        self.boundary = try TransferDestination(rootURL: destinationRoot)
        self.verifyCopies = verifyCopies
        self.runLogger = runLogger
        self.observer = observer
        self.isCancelled = isCancelled
        self.totalJobs = totalJobs
        self.bytesTotal = bytesTotal
        self.sourceVolumes = sourceVolumes
        self.runID = runID
        self.artifacts = executor.artifactPaths(destinationRoot: destinationRoot)
        self.receiptWriter = try StreamingAuditReceiptWriter(destinationRoot: destinationRoot, runID: runID)
        self.destinationUpdates = []
        self.destinationUpdates.reserveCapacity(min(TransferExecutor.destinationCacheBatchSize, totalJobs))
    }

    deinit {
        if !finished {
            receiptWriter.discardUnfinishedFiles()
        }
    }

    func start() {
        observer.onPhaseStarted(totalJobs, bytesTotal)
    }

    /// A `NASRemoteCopyError` ends the run. It is recorded through the same
    /// `abortReason` the failure-threshold abort uses, but never counts as a
    /// failed job, so it can't be mistaken for (or tip) the 5/20 thresholds.
    func abortRunFatally(_ error: NASRemoteCopyError) {
        let reason = error.errorDescription ?? "Chronoframe stopped copying to the network folder. Your originals were untouched."
        abortReason = reason
        runLogger.error(reason)
        observer.onIssue(RunIssue(severity: .error, message: reason))
    }

    /// Like `abortRunFatally`, for a source that can no longer be reached:
    /// never counted as a failed or skipped job. The system's error text goes
    /// to the run log only.
    func stopRunForUnreachableSource(folderPath: String, detail: String) {
        let message = SourceReachability.stopMessage(folderPath: folderPath)
        abortReason = message
        stopReason = .sourceUnreachable
        runLogger.error("\(message) (\(detail))")
        observer.onIssue(RunIssue(severity: .error, message: message))
    }

    func process(job: QueuedCopyJob, attemptedJobs: Int) throws -> Bool {
        let observerRef = self.observer
        // `prepareCopy` hashes the source right before copying and returns a
        // `.skipped` outcome for a modified or unreadable source; the brief
        // `.intended` mutation row written here is reconciled to `.skipped`/
        // `.failed` by `apply` and is ignored by recovery (it only acts on
        // jobs still `.pending`). Hashing inside `prepareCopy` keeps it the
        // single source read and within the pre-copy window.
        try database.updateJobMutation(
            sourcePath: job.sourcePath,
            runID: runID,
            intendedDestinationPath: job.destinationPath,
            actualDestinationPath: nil,
            mutationState: .intended
        )
        let outcome = executor.prepareCopy(
            job: job,
            verifyCopies: verifyCopies,
            policy: policy,
            destinationRoot: destinationRoot,
            boundary: boundary,
            sourceVolumes: sourceVolumes,
            runLogger: runLogger,
            isCancelled: isCancelled,
            onIssue: { issue in observerRef.onIssue(issue) }
        )
        return try apply(outcome: outcome, for: job, attemptedJobs: attemptedJobs)
    }

    func apply(
        outcome: TransferJobOutcome,
        for job: QueuedCopyJob,
        attemptedJobs: Int
    ) throws -> Bool {
        var emittedProgress = false
        var completedCopy: (destinationPath: String, actualSize: Int64, actualModificationDate: TimeInterval, verifiedHash: String?)?

        switch outcome {
        case let .prepared(staged, verifiedHash):
            do {
                try database.updateJobMutation(
                    sourcePath: job.sourcePath,
                    runID: runID,
                    intendedDestinationPath: job.destinationPath,
                    actualDestinationPath: staged.path,
                    mutationState: .temporaryWritten
                )
                let finalizedCopy = try executor.finalizePreparedCopy(
                    staged: staged,
                    boundary: boundary,
                    requestedDestinationPath: job.destinationPath,
                    policy: policy,
                    beforeRename: { finalPath in
                        try self.database.updateJobMutation(
                            sourcePath: job.sourcePath,
                            runID: self.runID,
                            intendedDestinationPath: finalPath,
                            actualDestinationPath: nil,
                            mutationState: .intended
                        )
                    }
                )
                try database.updateJobMutation(
                    sourcePath: job.sourcePath,
                    runID: runID,
                    intendedDestinationPath: finalizedCopy.destinationPath,
                    actualDestinationPath: finalizedCopy.destinationPath,
                    mutationState: .finalized
                )
                try database.updateJobStatus(sourcePath: job.sourcePath, status: .copied)
                if policy.isRemote {
                    let finalURL = URL(fileURLWithPath: finalizedCopy.destinationPath)
                    let companionPath = finalURL.deletingLastPathComponent()
                        .appendingPathComponent("._" + finalURL.lastPathComponent).path
                    var companionInfo = stat()
                    if lstat(companionPath, &companionInfo) == 0 {
                        appleDoubleCount += 1
                    }
                }
                completedCopy = (
                    destinationPath: finalizedCopy.destinationPath,
                    actualSize: finalizedCopy.size,
                    actualModificationDate: finalizedCopy.modificationTime,
                    verifiedHash: verifiedHash
                )
            } catch {
                executor.removeUnverifiedCopyIfNeeded(staged, runLogger: runLogger)
                try? database.updateJobMutation(
                    sourcePath: job.sourcePath,
                    runID: runID,
                    intendedDestinationPath: job.destinationPath,
                    actualDestinationPath: nil,
                    mutationState: .failed
                )
                if let remoteError = error as? NASRemoteCopyError {
                    abortRunFatally(remoteError)
                    return false
                }
                try database.updateJobStatus(sourcePath: job.sourcePath, status: .failed)

                let message = "Copy failed: \(job.sourcePath) -> \(job.destinationPath): \(error.localizedDescription)"
                let logMessage = "Copy failed: \(job.sourcePath) → \(job.destinationPath): \(error.localizedDescription)"
                runLogger.error(logMessage)
                observer.onIssue(RunIssue(severity: .error, message: message))

                consecutiveFailures += 1
                failedCount += 1
                observer.onPhaseProgress(attemptedJobs, totalJobs, copiedCount, bytesCopied, bytesTotal, job.sourcePath)
                emittedProgress = true

                if let reason = executor.abortReason(
                    consecutiveFailures: consecutiveFailures,
                    totalFailures: failedCount,
                    attemptedJobs: attemptedJobs
                ) {
                    abortReason = reason
                    runLogger.error(reason)
                    return false
                }
            }

        case let .copied(destinationPath, size, modificationTime, verifiedHash):
            try database.updateJobMutation(
                sourcePath: job.sourcePath,
                runID: runID,
                intendedDestinationPath: destinationPath,
                actualDestinationPath: destinationPath,
                mutationState: .finalized
            )
            try database.updateJobStatus(sourcePath: job.sourcePath, status: .copied)
            completedCopy = (
                destinationPath: destinationPath,
                actualSize: size,
                actualModificationDate: modificationTime,
                verifiedHash: verifiedHash
            )

        case let .failed(message, logMessage):
            try? database.updateJobMutation(
                sourcePath: job.sourcePath,
                runID: runID,
                intendedDestinationPath: job.destinationPath,
                actualDestinationPath: nil,
                mutationState: .failed
            )
            try database.updateJobStatus(sourcePath: job.sourcePath, status: .failed)

            runLogger.error(logMessage)
            observer.onIssue(RunIssue(severity: .error, message: message))

            consecutiveFailures += 1
            failedCount += 1
            observer.onPhaseProgress(attemptedJobs, totalJobs, copiedCount, bytesCopied, bytesTotal, job.sourcePath)
            emittedProgress = true

            if let reason = executor.abortReason(
                consecutiveFailures: consecutiveFailures,
                totalFailures: failedCount,
                attemptedJobs: attemptedJobs
            ) {
                abortReason = reason
                runLogger.error(reason)
                return false
            }

        case let .skipped(message, logMessage, isReadError):
            try? database.updateJobMutation(
                sourcePath: job.sourcePath,
                runID: runID,
                intendedDestinationPath: job.destinationPath,
                actualDestinationPath: nil,
                mutationState: .failed
            )
            try database.updateJobStatus(sourcePath: job.sourcePath, status: .skipped)

            runLogger.warn(logMessage)
            observer.onIssue(RunIssue(severity: .warning, message: message))
            skippedCount += 1
            observer.onPhaseProgress(attemptedJobs, totalJobs, copiedCount, bytesCopied, bytesTotal, job.sourcePath)
            emittedProgress = true

            if isReadError {
                consecutiveFailures += 1
                // Total 0: unreadable files here and there never stop a run.
                if let reason = executor.abortReason(
                    consecutiveFailures: consecutiveFailures,
                    totalFailures: 0,
                    attemptedJobs: attemptedJobs
                ) {
                    abortReason = reason
                    runLogger.error(reason)
                    return false
                }
            }

        case let .runFatal(error):
            try? database.updateJobMutation(
                sourcePath: job.sourcePath,
                runID: runID,
                intendedDestinationPath: job.destinationPath,
                actualDestinationPath: nil,
                mutationState: .failed
            )
            abortRunFatally(error)
            return false

        case let .sourceUnreachable(folderPath, detail):
            try? database.updateJobMutation(
                sourcePath: job.sourcePath,
                runID: runID,
                intendedDestinationPath: job.destinationPath,
                actualDestinationPath: nil,
                mutationState: .failed
            )
            stopRunForUnreachableSource(folderPath: folderPath, detail: detail)
            return false
        }

        guard let completedCopy else {
            return !isCancelled()
        }

        destinationUpdates.append(
            RawFileCacheRecord(
                namespace: .destination,
                path: completedCopy.destinationPath,
                hash: completedCopy.verifiedHash ?? job.hash,
                size: completedCopy.actualSize,
                modificationTime: completedCopy.actualModificationDate
            )
        )
        if destinationUpdates.count >= TransferExecutor.destinationCacheBatchSize {
            try executor.flushDestinationUpdates(destinationUpdates, database: database)
            destinationUpdates.removeAll(keepingCapacity: true)
        }

        try receiptWriter.appendTransfer(
            sourcePath: job.sourcePath,
            destinationPath: completedCopy.destinationPath,
            hash: completedCopy.verifiedHash ?? job.hash
        )
        bytesCopied += executor.safeFileSize(atPath: job.sourcePath) ?? completedCopy.actualSize
        consecutiveFailures = 0
        copiedCount += 1

        if !emittedProgress, totalJobs > 0 {
            observer.onPhaseProgress(attemptedJobs, totalJobs, copiedCount, bytesCopied, bytesTotal, job.sourcePath)
        }

        return !isCancelled()
    }

    func finish(attemptedJobs: Int) throws -> TransferExecutionResult {
        try executor.flushDestinationUpdates(destinationUpdates, database: database)
        if appleDoubleCount > 0 {
            observer.onIssue(RunIssue(
                severity: .info,
                message: appleDoubleCount == 1
                    ? "macOS created 1 hidden ._ metadata file beside a copy on the network folder. It isn't a photo or video and isn't counted as a copy."
                    : "macOS created \(appleDoubleCount) hidden ._ metadata files beside copies on the network folder. They aren't photos or videos and aren't counted as copies."
            ))
        }
        if abortReason == nil, isCancelled(), attemptedJobs < totalJobs {
            abortReason = "Transfer was cancelled before all queued files were processed."
        }
        let status = abortReason == nil ? "COMPLETED" : "ABORTED"
        try receiptWriter.finish(
            status: status,
            abortReason: abortReason,
            attemptedJobs: attemptedJobs,
            failedCount: failedCount,
            verifyCopies: verifyCopies
        )

        if totalJobs > 0, attemptedJobs == 0 {
            observer.onPhaseProgress(attemptedJobs, totalJobs, copiedCount, bytesCopied, bytesTotal, nil)
        }

        finished = true

        return TransferExecutionResult(
            copiedCount: copiedCount,
            failedCount: failedCount,
            skippedCount: skippedCount,
            bytesCopied: bytesCopied,
            bytesTotal: bytesTotal,
            status: status,
            abortReason: abortReason,
            stopReason: stopReason,
            artifacts: artifacts
        )
    }
}

private func isTrustedPlannedIdentity(_ rawValue: String) -> Bool {
    guard let identity = FileIdentity(rawValue: rawValue), identity.digest.count == 128 else {
        return false
    }
    return identity.digest.allSatisfy { character in
        character.isHexDigit
    }
}
