import Darwin
import Foundation

// MARK: - Plan model

/// One file move that the executor will perform. Source and destination are
/// always **inside** the same destination root (this is an in-place layout
/// migration, not a copy across volumes).
public struct ReorganizeMove: Equatable, Sendable {
    public let sourcePath: String
    public let destinationPath: String

    public init(sourcePath: String, destinationPath: String) {
        self.sourcePath = sourcePath
        self.destinationPath = destinationPath
    }
}

public struct ReorganizePlan: Equatable, Sendable {
    public let destinationRoot: String
    public let targetStructure: FolderStructure
    public let moves: [ReorganizeMove]
    /// Files that were inspected but already conformed to the target layout.
    public let unchangedCount: Int
    /// Files that were inspected but whose filenames did not match the
    /// `YYYY-MM-DD_*` or `Unknown_*` patterns Chronoframe writes — left alone.
    public let unrecognizedCount: Int

    public init(
        destinationRoot: String,
        targetStructure: FolderStructure,
        moves: [ReorganizeMove],
        unchangedCount: Int,
        unrecognizedCount: Int
    ) {
        self.destinationRoot = destinationRoot
        self.targetStructure = targetStructure
        self.moves = moves
        self.unchangedCount = unchangedCount
        self.unrecognizedCount = unrecognizedCount
    }

    public var isEmpty: Bool { moves.isEmpty }
}

// MARK: - Result + observer

public struct ReorganizeExecutionResult: Equatable, Sendable {
    public var movedCount: Int
    public var skippedCount: Int
    public var failedCount: Int
    public var totalMoves: Int
    public var receiptPath: String?
    /// Why the run stopped before finishing its moves (a cancellation, or a
    /// network folder that cannot guarantee no-replace moves), or nil when it
    /// ran to the end.
    public var abortReason: String?

    public init(
        movedCount: Int,
        skippedCount: Int,
        failedCount: Int,
        totalMoves: Int,
        receiptPath: String? = nil,
        abortReason: String? = nil
    ) {
        self.movedCount = movedCount
        self.skippedCount = skippedCount
        self.failedCount = failedCount
        self.totalMoves = totalMoves
        self.receiptPath = receiptPath
        self.abortReason = abortReason
    }
}

public enum ReorganizeRevertError: LocalizedError, Equatable, Sendable {
    case missingDestinationBoundary(receiptPath: String)

    public var errorDescription: String? {
        switch self {
        case let .missingDestinationBoundary(receiptPath):
            return "Chronoframe could not determine the destination library for this reorganize receipt (\(receiptPath)), so nothing was moved."
        }
    }
}

public struct ReorganizeAuditReceipt: Codable, Equatable, Sendable {
    public enum MutationState: String, Codable, Sendable {
        case intended = "INTENDED"
        case moved = "MOVED"
        case skipped = "SKIPPED"
        case failed = "FAILED"
    }

    public struct Item: Codable, Equatable, Sendable {
        public var sourcePath: String
        public var destinationPath: String
        public var hash: String
        public var completed: Bool
        public var mutationState: MutationState?

        public init(
            sourcePath: String,
            destinationPath: String,
            hash: String,
            completed: Bool,
            mutationState: MutationState? = nil
        ) {
            self.sourcePath = sourcePath
            self.destinationPath = destinationPath
            self.hash = hash
            self.completed = completed
            self.mutationState = mutationState
        }
    }

    public var schemaVersion: Int
    public var runID: UUID
    public var operation: String
    public var status: String
    public var startedAt: Date
    public var finishedAt: Date?
    public var destinationRoot: String
    public var items: [Item]
    public var abortReason: String?
}

public struct ReorganizeExecutionObserver: Sendable {
    public var onTaskStart: @Sendable (_ total: Int) -> Void
    public var onTaskProgress: @Sendable (_ completed: Int, _ total: Int) -> Void
    public var onIssue: @Sendable (_ issue: RunIssue) -> Void

    public init(
        onTaskStart: @escaping @Sendable (_ total: Int) -> Void = { _ in },
        onTaskProgress: @escaping @Sendable (_ completed: Int, _ total: Int) -> Void = { _, _ in },
        onIssue: @escaping @Sendable (_ issue: RunIssue) -> Void = { _ in }
    ) {
        self.onTaskStart = onTaskStart
        self.onTaskProgress = onTaskProgress
        self.onIssue = onIssue
    }
}

// MARK: - Errors

public enum ReorganizeExecutorError: LocalizedError, Equatable {
    case destinationNotFound(path: String)
    case destinationNotADirectory(path: String)

    public var errorDescription: String? {
        switch self {
        case let .destinationNotFound(path):
            return "The destination folder is no longer available. Reconnect the drive or choose the destination again. Path: \(path)."
        case let .destinationNotADirectory(path):
            return "The selected destination is not a folder. Choose a folder as the destination. Path: \(path)."
        }
    }
}

// MARK: - Executor

/// Only the selected root may be a link. Resolve each descendant relative
/// to a held directory and use the same parent for hashing and renaming.
struct ReorganizeLocation {
    let path: String
    let parent: TransferDirectory
    var name: String { (path as NSString).lastPathComponent }

    init(_ path: String, in library: TransferDestination, createParent: Bool) throws {
        guard let parent = try library.parent(of: path, create: createParent) else { throw POSIXError(.ENOENT) }
        self.parent = parent
        self.path = path
    }

    func checkParent(in library: TransferDestination) throws {
        guard let current = try library.parent(of: path, create: false),
              parent.sameDirectory(as: current) else { throw POSIXError(.ENOENT) }
    }

    func exclusiveRename(to destination: ReorganizeLocation) -> Int32 {
        renameatx_np(parent.fd, name, destination.parent.fd, destination.name, UInt32(RENAME_EXCL)) == 0 ? 0 : errno
    }

    func moveClaimingName(to destination: ReorganizeLocation) throws {
        try TransferExecutor().renameClaimingDestination(
            from: name, to: destination.name, directory: destination.parent.fd, sourceDirectory: parent.fd
        )
    }
}

protocol ReorganizeFileOperations: Sendable {
    func fileExists(atPath path: String) -> Bool
    func fileExists(atPath path: String, isDirectory: UnsafeMutablePointer<ObjCBool>?) -> Bool
    func createDirectory(at url: URL, withIntermediateDirectories createIntermediates: Bool) throws
    func moveItem(at source: ReorganizeLocation, to destination: ReorganizeLocation) throws
    /// Returns 0, or the errno on failure.
    func exclusiveRename(from source: ReorganizeLocation, to destination: ReorganizeLocation) -> Int32
    func enumerator(
        at url: URL,
        includingPropertiesForKeys keys: [URLResourceKey]?,
        options mask: FileManager.DirectoryEnumerationOptions
    ) -> FileManager.DirectoryEnumerator?
}

private struct FileManagerReorganizeFileOperations: ReorganizeFileOperations {
    func fileExists(atPath path: String) -> Bool {
        FileManager.default.fileExists(atPath: path)
    }

    func fileExists(atPath path: String, isDirectory: UnsafeMutablePointer<ObjCBool>?) -> Bool {
        FileManager.default.fileExists(atPath: path, isDirectory: isDirectory)
    }

    func createDirectory(at url: URL, withIntermediateDirectories createIntermediates: Bool) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: createIntermediates)
    }

    func moveItem(at source: ReorganizeLocation, to destination: ReorganizeLocation) throws {
        try source.moveClaimingName(to: destination)
    }

    func exclusiveRename(from source: ReorganizeLocation, to destination: ReorganizeLocation) -> Int32 {
        source.exclusiveRename(to: destination)
    }

    func enumerator(
        at url: URL,
        includingPropertiesForKeys keys: [URLResourceKey]?,
        options mask: FileManager.DirectoryEnumerationOptions
    ) -> FileManager.DirectoryEnumerator? {
        FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: keys,
            options: mask
        )
    }
}

public struct ReorganizeExecutor: Sendable {
    private let namingRules: PlannerNamingRules
    private let hasher: FileIdentityHasher
    private let fileOperations: any ReorganizeFileOperations
    private let remotePolicyProvider: @Sendable (URL) -> NASRemoteCopyPolicy

    public init(
        namingRules: PlannerNamingRules = .chronoframeDefault,
        hasher: FileIdentityHasher = FileIdentityHasher()
    ) {
        self.namingRules = namingRules
        self.hasher = hasher
        self.fileOperations = FileManagerReorganizeFileOperations()
        self.remotePolicyProvider = { NASRemoteCopyPolicy.resolve(destinationRoot: $0) }
    }

    init(
        namingRules: PlannerNamingRules = .chronoframeDefault,
        hasher: FileIdentityHasher = FileIdentityHasher(),
        fileOperations: any ReorganizeFileOperations,
        remotePolicyProvider: @escaping @Sendable (URL) -> NASRemoteCopyPolicy = { NASRemoteCopyPolicy.resolve(destinationRoot: $0) }
    ) {
        self.namingRules = namingRules
        self.hasher = hasher
        self.fileOperations = fileOperations
        self.remotePolicyProvider = remotePolicyProvider
    }

    private enum MoveOutcome {
        case moved
        case destinationExists
        /// The filesystem has no `RENAME_EXCL` and the destination is remote (INV-28): nothing was moved.
        case atomicNoReplaceUnsupportedRemote
    }

    /// Both rename paths use only the held parent descriptors. On a local
    /// filesystem lacking RENAME_EXCL, claim the destination name first.
    private func moveWithoutReplacing(
        from source: ReorganizeLocation,
        to path: String,
        in library: TransferDestination,
        policy: NASRemoteCopyPolicy
    ) throws -> MoveOutcome {
        let destination = try ReorganizeLocation(path, in: library, createParent: true)
        let code = fileOperations.exclusiveRename(from: source, to: destination)
        switch code {
        case 0:
            return .moved
        case EEXIST:
            return .destinationExists
        case ENOTSUP, EINVAL:
            if policy.isRemote { return .atomicNoReplaceUnsupportedRemote }
            try source.checkParent(in: library)
            try destination.checkParent(in: library)
            var info = stat()
            guard fstatat(destination.parent.fd, destination.name, &info, AT_SYMLINK_NOFOLLOW) != 0 else {
                return .destinationExists
            }
            do {
                try fileOperations.moveItem(at: source, to: destination)
                return .moved
            } catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == EEXIST {
                return .destinationExists
            }
        default:
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
    }

    /// Walk the destination root and produce a plan that describes every file
    /// that needs to move under `targetStructure`. Pure: makes no filesystem
    /// changes. Skips artifact directories (`.organize_logs`, hidden dirs) and
    /// artifact files (`.organize_cache.db`, `.organize_log.txt`, audit
    /// receipts, dry-run reports).
    public func plan(
        destinationRoot: URL,
        targetStructure: FolderStructure
    ) throws -> ReorganizePlan {
        guard fileOperations.fileExists(atPath: destinationRoot.path) else {
            throw ReorganizeExecutorError.destinationNotFound(path: destinationRoot.path)
        }
        var isDir: ObjCBool = false
        _ = fileOperations.fileExists(atPath: destinationRoot.path, isDirectory: &isDir)
        guard isDir.boolValue else {
            throw ReorganizeExecutorError.destinationNotADirectory(path: destinationRoot.path)
        }

        let rootURL = destinationRoot.standardizedFileURL
        var moves: [ReorganizeMove] = []
        var unchanged = 0
        var unrecognized = 0

        let enumerator = fileOperations.enumerator(
            at: rootURL,
            includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .isPackageKey],
            options: [.skipsPackageDescendants]
        )

        while let item = enumerator?.nextObject() as? URL {
            // Prune artifact directories — never recurse into them.
            if item.hasDirectoryPath {
                if Self.shouldSkipDirectory(name: item.lastPathComponent) {
                    enumerator?.skipDescendants()
                }
                continue
            }

            let values = try? item.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .isPackageKey])
            if values?.isSymbolicLink == true || values?.isPackage == true || values?.isRegularFile == false {
                continue
            }

            // Skip artifact files at any level.
            let filename = item.lastPathComponent
            if Self.isArtifactFile(filename: filename) {
                continue
            }
            if filename.hasPrefix(".") {
                continue
            }

            guard let parsed = parseFileBucket(filename: filename) else {
                unrecognized += 1
                continue
            }

            let currentRelativePath = item.standardizedFileURL.path
                .replacingOccurrences(of: rootURL.path + "/", with: "")
            let inDuplicate = currentRelativePath.hasPrefix(namingRules.duplicateDirectoryName + "/")
            let duplicateName = inDuplicate ? namingRules.duplicateDirectoryName : nil

            // Detect the existing event subpath for yyyyMonEvent migrations,
            // so reorganizing INTO yyyyMonEvent preserves the event folder
            // when present in the source layout.
            let detectedEvent = Self.detectEventFolder(
                inRelativePath: currentRelativePath,
                duplicateDirectoryName: namingRules.duplicateDirectoryName
            )

            let newPath = computeDestinationPath(
                sourceFilename: filename,
                rootURL: rootURL,
                bucket: parsed.bucket,
                duplicateName: duplicateName,
                eventFolder: detectedEvent,
                targetStructure: targetStructure
            )

            if newPath == item.standardizedFileURL.path {
                unchanged += 1
            } else {
                moves.append(
                    ReorganizeMove(
                        sourcePath: item.standardizedFileURL.path,
                        destinationPath: newPath
                    )
                )
            }
        }

        // Stable, deterministic order so callers (and tests) can rely on it.
        moves.sort { $0.sourcePath < $1.sourcePath }

        return ReorganizePlan(
            destinationRoot: rootURL.path,
            targetStructure: targetStructure,
            moves: moves,
            unchangedCount: unchanged,
            unrecognizedCount: unrecognized
        )
    }

    /// Execute every move in `plan`. Skips moves whose destination path already
    /// exists (avoids clobbering). Cleans up parent directories that become
    /// empty after a move, mirroring the same best-effort behaviour as
    /// `RevertExecutor`.
    @discardableResult
    public func execute(
        plan: ReorganizePlan,
        observer: ReorganizeExecutionObserver = ReorganizeExecutionObserver(),
        isCancelled: @escaping @Sendable () -> Bool = { false }
    ) throws -> ReorganizeExecutionResult {
        let activity = ProcessInfo.processInfo.beginActivity(
            options: [.idleSystemSleepDisabled, .userInitiated],
            reason: "Chronoframe: active reorganize execute"
        )
        defer {
            ProcessInfo.processInfo.endActivity(activity)
        }

        observer.onTaskStart(plan.moves.count)

        var movedCount = 0
        var skippedCount = 0
        var failedCount = 0
        let rootURL = URL(fileURLWithPath: plan.destinationRoot, isDirectory: true).standardizedFileURL
        let policy = remotePolicyProvider(rootURL)
        let library = try TransferDestination(rootURL: rootURL)
        let logsDirectoryURL = rootURL.appendingPathComponent(
            EngineArtifactLayout.chronoframeDefault.logsDirectoryName,
            isDirectory: true
        )
        try fileOperations.createDirectory(at: logsDirectoryURL, withIntermediateDirectories: true)

        var executableMoves: [ReorganizeMove] = []
        var receiptItems: [ReorganizeAuditReceipt.Item] = []

        for move in plan.moves {
            let sourceURL = URL(fileURLWithPath: move.sourcePath)
            let destinationURL = URL(fileURLWithPath: move.destinationPath)
            guard Self.isContained(sourceURL, in: rootURL), Self.isContained(destinationURL, in: rootURL) else {
                skippedCount += 1
                observer.onIssue(RunIssue(severity: .warning, message: "Move escaped the destination root, skipping: \(move.sourcePath)"))
                observer.onTaskProgress(movedCount + skippedCount + failedCount, plan.moves.count)
                continue
            }
            guard fileOperations.fileExists(atPath: move.sourcePath) else {
                skippedCount += 1
                observer.onIssue(RunIssue(severity: .warning, message: "Source no longer exists: \(move.sourcePath)"))
                observer.onTaskProgress(movedCount + skippedCount + failedCount, plan.moves.count)
                continue
            }
            guard !fileOperations.fileExists(atPath: move.destinationPath) else {
                skippedCount += 1
                observer.onIssue(RunIssue(severity: .warning, message: "Destination exists, skipping: \(move.destinationPath)"))
                observer.onTaskProgress(movedCount + skippedCount + failedCount, plan.moves.count)
                continue
            }
            do {
                let source = try ReorganizeLocation(move.sourcePath, in: library, createParent: false)
                let identity = try source.parent.identity(of: source.path, using: hasher)
                executableMoves.append(move)
                receiptItems.append(
                    ReorganizeAuditReceipt.Item(
                        sourcePath: move.sourcePath,
                        destinationPath: move.destinationPath,
                        hash: identity.rawValue,
                        completed: false,
                        mutationState: .intended
                    )
                )
            } catch {
                skippedCount += 1
                observer.onIssue(RunIssue(severity: .warning, message: "Could not prepare \(move.sourcePath): \(error.localizedDescription)"))
                observer.onTaskProgress(movedCount + skippedCount + failedCount, plan.moves.count)
            }
        }

        let runID = UUID()
        let startedAt = Date()
        let receiptURL = Self.reorganizeReceiptURL(logsDirectory: logsDirectoryURL, runID: runID, createdAt: startedAt)
        try Self.writeReorganizeReceipt(
            to: receiptURL,
            runID: runID,
            status: "PENDING",
            startedAt: startedAt,
            finishedAt: nil,
            destinationRoot: plan.destinationRoot,
            items: receiptItems,
            abortReason: nil
        )

        var abortReason: String?

        // Checkpoint after every move so an interrupted reorganize receipt
        // faithfully records each completed rename. This reintroduces a
        // full-receipt write per move; a future append-only spool can optimize
        // large reorganizes without weakening crash fidelity.
        let receiptCheckpointInterval = 1

        for (index, move) in executableMoves.enumerated() {
            if isCancelled() {
                abortReason = "Reorganize was cancelled before all planned moves completed."
                break
            }

            let sourceURL = URL(fileURLWithPath: move.sourcePath)

            do {
                let source = try ReorganizeLocation(move.sourcePath, in: library, createParent: false)
                let liveHash = try source.parent.identity(of: source.path, using: hasher)
                guard liveHash.rawValue == receiptItems[index].hash else {
                    skippedCount += 1
                    receiptItems[index].mutationState = .skipped
                    observer.onIssue(RunIssue(
                        severity: .warning,
                        message: "The source changed after reorganize was planned, so it was left untouched: \(move.sourcePath)"
                    ))
                    observer.onTaskProgress(movedCount + skippedCount + failedCount, plan.moves.count)
                    continue
                }
                switch try moveWithoutReplacing(from: source, to: move.destinationPath, in: library, policy: policy) {
                case .moved:
                    break
                case .destinationExists:
                    skippedCount += 1
                    receiptItems[index].mutationState = .skipped
                    observer.onIssue(RunIssue(severity: .warning, message: "Destination exists, skipping: \(move.destinationPath)"))
                    observer.onTaskProgress(movedCount + skippedCount + failedCount, plan.moves.count)
                    continue
                case .atomicNoReplaceUnsupportedRemote:
                    let message = "This network folder can't guarantee that a move never replaces an existing file, so Chronoframe stopped before moving: \(move.destinationPath). Your files were left where they were."
                    abortReason = message
                    failedCount += 1
                    observer.onIssue(RunIssue(severity: .error, message: message))
                }
                if abortReason != nil { break }
                movedCount += 1
                receiptItems[index].completed = true
                receiptItems[index].mutationState = .moved
                let shouldCheckpoint = (movedCount % receiptCheckpointInterval == 0)
                if shouldCheckpoint {
                    try Self.writeReorganizeReceipt(
                        to: receiptURL,
                        runID: runID,
                        status: "PENDING",
                        startedAt: startedAt,
                        finishedAt: nil,
                        destinationRoot: plan.destinationRoot,
                        items: receiptItems,
                        abortReason: nil
                    )
                }

                // Remove only an empty directory below the held root, never
                // a link or anything reached through a substituted ancestor.
                let parentURL = sourceURL.deletingLastPathComponent()
                if let grandparent = try? library.parent(of: parentURL.path, create: false) {
                    _ = unlinkat(grandparent.fd, parentURL.lastPathComponent, AT_REMOVEDIR)
                }
            } catch {
                failedCount += 1
                receiptItems[index].mutationState = .failed
                observer.onIssue(
                    RunIssue(
                        severity: .error,
                        message: "Could not move \(move.sourcePath): \(error.localizedDescription)"
                    )
                )
            }

            observer.onTaskProgress(movedCount + skippedCount + failedCount, plan.moves.count)
        }

        try Self.writeReorganizeReceipt(
            to: receiptURL,
            runID: runID,
            status: abortReason == nil ? "COMPLETED" : "ABORTED",
            startedAt: startedAt,
            finishedAt: Date(),
            destinationRoot: plan.destinationRoot,
            items: receiptItems,
            abortReason: abortReason
        )

        return ReorganizeExecutionResult(
            movedCount: movedCount,
            skippedCount: skippedCount,
            failedCount: failedCount,
            totalMoves: plan.moves.count,
            receiptPath: receiptURL.path,
            abortReason: abortReason
        )
    }

    @discardableResult
    public func revert(
        receiptURL: URL,
        destinationBoundary: URL? = nil,
        observer: ReorganizeExecutionObserver = ReorganizeExecutionObserver(),
        isCancelled: @escaping @Sendable () -> Bool = { false }
    ) throws -> ReorganizeExecutionResult {
        let activity = ProcessInfo.processInfo.beginActivity(
            options: [.idleSystemSleepDisabled, .userInitiated],
            reason: "Chronoframe: active reorganize revert"
        )
        defer {
            ProcessInfo.processInfo.endActivity(activity)
        }

        // INV-08 / INV-28: Never trust `receipt.destinationRoot` from the
        // user-writable JSON file for either path containment or remote-volume
        // policy classification. Require an explicit caller boundary or infer
        // it only when the receipt resides directly inside `.organize_logs/`.
        let resolvedBoundary: URL
        if let destinationBoundary {
            resolvedBoundary = destinationBoundary
        } else if let inferred = Self.inferredDestinationBoundary(for: receiptURL) {
            resolvedBoundary = inferred
        } else {
            throw ReorganizeRevertError.missingDestinationBoundary(receiptPath: receiptURL.path)
        }

        let data = try Data(contentsOf: receiptURL)
        let receipt = try JSONDecoder().decode(ReorganizeAuditReceipt.self, from: data)
        let rootURL = resolvedBoundary.standardizedFileURL
        let policy = remotePolicyProvider(rootURL)
        let library = try TransferDestination(rootURL: rootURL)
        let completedItems = receipt.items.filter(\.completed).reversed()
        observer.onTaskStart(completedItems.count)

        var movedCount = 0
        var skippedCount = 0
        var failedCount = 0
        var abortedRestore = false
        var restoreAbortReason: String?

        for item in completedItems {
            if isCancelled() { break }
            let currentURL = URL(fileURLWithPath: item.destinationPath)
            let originalURL = URL(fileURLWithPath: item.sourcePath)

            guard Self.isContained(currentURL, in: rootURL), Self.isContained(originalURL, in: rootURL) else {
                skippedCount += 1
                observer.onIssue(RunIssue(severity: .warning, message: "Receipt path escaped the destination root, skipping: \(item.destinationPath)"))
                observer.onTaskProgress(movedCount + skippedCount + failedCount, completedItems.count)
                continue
            }
            guard fileOperations.fileExists(atPath: item.destinationPath) else {
                skippedCount += 1
                observer.onIssue(RunIssue(severity: .warning, message: "Moved file is no longer present: \(item.destinationPath)"))
                observer.onTaskProgress(movedCount + skippedCount + failedCount, completedItems.count)
                continue
            }
            guard !fileOperations.fileExists(atPath: item.sourcePath) else {
                skippedCount += 1
                observer.onIssue(RunIssue(severity: .warning, message: "Original path already exists, skipping: \(item.sourcePath)"))
                observer.onTaskProgress(movedCount + skippedCount + failedCount, completedItems.count)
                continue
            }

            do {
                let current = try ReorganizeLocation(item.destinationPath, in: library, createParent: false)
                let currentIdentity = try current.parent.identity(of: current.path, using: hasher)
                guard currentIdentity.rawValue == item.hash else {
                    skippedCount += 1
                    observer.onIssue(RunIssue(severity: .info, message: "Preserved reorganized file because it changed: \(item.destinationPath)"))
                    observer.onTaskProgress(movedCount + skippedCount + failedCount, completedItems.count)
                    continue
                }
                switch try moveWithoutReplacing(from: current, to: item.sourcePath, in: library, policy: policy) {
                case .moved:
                    movedCount += 1
                    // The folders the layout change made: each goes only while empty, never
                    // through a link, and `parent(of:)` refuses the root itself.
                    var folder = currentURL.deletingLastPathComponent()
                    while let parent = try? library.parent(of: folder.path, create: false),
                          unlinkat(parent.fd, folder.lastPathComponent, AT_REMOVEDIR) == 0 {
                        folder.deleteLastPathComponent()
                    }
                case .destinationExists:
                    skippedCount += 1
                    observer.onIssue(RunIssue(severity: .warning, message: "Original path already exists, skipping: \(item.sourcePath)"))
                case .atomicNoReplaceUnsupportedRemote:
                    failedCount += 1
                    let message = "This network folder can't guarantee that a move never replaces an existing file, so Chronoframe stopped before restoring: \(item.sourcePath). Your files were left where they were."
                    observer.onIssue(RunIssue(severity: .error, message: message))
                    restoreAbortReason = message
                    abortedRestore = true
                }
                if abortedRestore { break }
            } catch {
                failedCount += 1
                observer.onIssue(RunIssue(severity: .error, message: "Could not restore \(item.destinationPath): \(error.localizedDescription)"))
            }
            observer.onTaskProgress(movedCount + skippedCount + failedCount, completedItems.count)
        }

        return ReorganizeExecutionResult(
            movedCount: movedCount,
            skippedCount: skippedCount,
            failedCount: failedCount,
            totalMoves: completedItems.count,
            receiptPath: receiptURL.path,
            abortReason: restoreAbortReason
        )
    }

    // MARK: - Helpers

    /// Filenames Chronoframe writes follow either:
    /// - `YYYY-MM-DD_NNN.ext` (or wider sequence) — dated bucket
    /// - `Unknown_NNN.ext` — unknown-date bucket
    private func parseFileBucket(filename: String) -> (bucket: String, isUnknown: Bool)? {
        var stem = (filename as NSString).deletingPathExtension

        // Appended-form companion (`<managed name>.<media ext>.xmp`, or a copied
        // Takeout sidecar `<managed name>.<media ext>.json` / `.supplemental-metadata.json`):
        // bucket it with its photo by dropping the photo's extension as well.
        if MediaLibraryRules.isCopiedCompanionFile(path: filename) {
            var photoName = stem
            let supplemental = TakeoutSidecarResolver.supplementalSuffix
            if MediaLibraryRules.isTakeoutSidecarCandidate(path: filename),
               photoName.lowercased().hasSuffix(supplemental) {
                photoName = String(photoName.dropLast(supplemental.count))
            }
            if MediaLibraryRules.isSupportedMediaFile(path: photoName) {
                stem = (photoName as NSString).deletingPathExtension
            }
        }

        // Unknown_ prefix
        if stem.hasPrefix(namingRules.unknownFilenamePrefix) {
            let sequencePart = String(stem.dropFirst(namingRules.unknownFilenamePrefix.count))
            guard !sequencePart.isEmpty, sequencePart.allSatisfy(\.isNumber) else {
                return nil
            }
            return (namingRules.unknownDateDirectoryName, true)
        }

        // YYYY-MM-DD_<seq>
        let parts = stem.split(separator: "_", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        let datePart = String(parts[0])
        let sequencePart = String(parts[1])
        guard !sequencePart.isEmpty, sequencePart.allSatisfy(\.isNumber) else {
            return nil
        }

        // Validate YYYY-MM-DD shape
        let dateComponents = datePart.split(separator: "-")
        guard dateComponents.count == 3,
              dateComponents[0].count == 4, dateComponents[0].allSatisfy(\.isNumber),
              dateComponents[1].count == 2, dateComponents[1].allSatisfy(\.isNumber),
              dateComponents[2].count == 2, dateComponents[2].allSatisfy(\.isNumber) else {
            return nil
        }
        return (datePart, false)
    }

    static func inferredDestinationBoundary(for receiptURL: URL) -> URL? {
        let logsDirectory = receiptURL.deletingLastPathComponent()
        guard logsDirectory.lastPathComponent == EngineArtifactLayout.chronoframeDefault.logsDirectoryName else {
            return nil
        }
        return logsDirectory.deletingLastPathComponent()
    }

    private func computeDestinationPath(
        sourceFilename filename: String,
        rootURL: URL,
        bucket: String,
        duplicateName: String?,
        eventFolder: String?,
        targetStructure: FolderStructure
    ) -> String {
        var path = rootURL
        if let duplicateName {
            path.appendPathComponent(duplicateName, isDirectory: true)
        }

        if bucket == namingRules.unknownDateDirectoryName {
            path.appendPathComponent(namingRules.unknownDateDirectoryName, isDirectory: true)
            if targetStructure == .yyyyMonEvent, let eventFolder, !eventFolder.isEmpty {
                path.appendPathComponent(eventFolder, isDirectory: true)
            }
            return path.appendingPathComponent(filename).path
        }

        let components = bucket.split(separator: "-")
        switch targetStructure {
        case .yyyyMMDD where components.count == 3:
            path.appendPathComponent(String(components[0]), isDirectory: true)
            path.appendPathComponent(String(components[1]), isDirectory: true)
            path.appendPathComponent(String(components[2]), isDirectory: true)
        case .yyyyMM where components.count == 3:
            path.appendPathComponent(String(components[0]), isDirectory: true)
            path.appendPathComponent(String(components[1]), isDirectory: true)
        case .yyyy where components.count == 3:
            path.appendPathComponent(String(components[0]), isDirectory: true)
        case .yyyyMonEvent where components.count == 3:
            if let monthInt = Int(components[1]), (1...12).contains(monthInt) {
                path.appendPathComponent(String(components[0]), isDirectory: true)
                path.appendPathComponent(Self.monthAbbreviations[monthInt - 1], isDirectory: true)
                if let eventFolder, !eventFolder.isEmpty {
                    path.appendPathComponent(eventFolder, isDirectory: true)
                }
            }
        case .flat:
            break
        default:
            break
        }

        return path.appendingPathComponent(filename).path
    }

    /// If the file is currently nested under a `YYYY/Mon/Event/` layout, return
    /// the event folder name. Returns nil for any non-Event source layout.
    private static func detectEventFolder(
        inRelativePath relativePath: String,
        duplicateDirectoryName: String
    ) -> String? {
        var components = relativePath.split(separator: "/").map(String.init)
        // Strip the leading Duplicate/ if present.
        if components.first == duplicateDirectoryName {
            components.removeFirst()
        }
        // Drop the filename — we only care about parent folders.
        guard components.count >= 2 else { return nil }
        components.removeLast()

        // Layout: YYYY / Mon / Event / file → 3 components remaining
        // Layout: Unknown_Date / Event / file → 2 components, first is Unknown_Date
        if components.count == 3,
           components[0].count == 4, components[0].allSatisfy(\.isNumber),
           monthAbbreviationSet.contains(components[1]) {
            return components[2]
        }
        if components.count == 2,
           components[0] == "Unknown_Date" {
            return components[1]
        }
        return nil
    }

    private static let monthAbbreviations = [
        "Jan", "Feb", "Mar", "Apr", "May", "Jun",
        "Jul", "Aug", "Sep", "Oct", "Nov", "Dec",
    ]
    private static let monthAbbreviationSet = Set(monthAbbreviations)

    private static func shouldSkipDirectory(name: String) -> Bool {
        // Don't recurse into Chronoframe artifact directories or hidden dirs.
        return name.hasPrefix(".")
    }

    private static func isArtifactFile(filename: String) -> Bool {
        let layout = EngineArtifactLayout.chronoframeDefault
        if filename == layout.queueDatabaseFilename { return true }
        if filename == layout.runLogFilename { return true }
        if filename.hasPrefix(layout.dryRunReportPrefix) { return true }
        if filename.hasPrefix(layout.auditReceiptPrefix) { return true }
        if filename.hasPrefix("reorganize_audit_receipt_") { return true }
        return false
    }

    private static func reorganizeReceiptURL(logsDirectory: URL, runID: UUID, createdAt: Date) -> URL {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        let timestamp = formatter.string(from: createdAt)
        return logsDirectory.appendingPathComponent("reorganize_audit_receipt_\(timestamp)_\(runID.uuidString).json")
    }

    private static func writeReorganizeReceipt(
        to url: URL,
        runID: UUID,
        status: String,
        startedAt: Date,
        finishedAt: Date?,
        destinationRoot: String,
        items: [ReorganizeAuditReceipt.Item],
        abortReason: String?
    ) throws {
        let receipt = ReorganizeAuditReceipt(
            schemaVersion: 2,
            runID: runID,
            operation: "reorganize",
            status: status,
            startedAt: startedAt,
            finishedAt: finishedAt,
            destinationRoot: destinationRoot,
            items: items,
            abortReason: abortReason
        )
        let data = try JSONEncoder().encode(receipt)
        try ReceiptDurability.durablyWrite(data: data, to: url)
    }

    private static func isContained(_ url: URL, in rootURL: URL) -> Bool {
        SafePathContainment.isContained(url, in: rootURL)
    }
}
