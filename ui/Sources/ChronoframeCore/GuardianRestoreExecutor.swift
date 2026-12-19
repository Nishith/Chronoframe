import Darwin
import Foundation

// MARK: - Guardian verified-restore executor (Phase 3)
//
// Heals selected corrupt/missing library files from the mirror. This is the only
// Guardian surface that writes into the library, so it is the most defensive:
//
//   * commit-time re-verification (the immutable plan is necessary but not
//     sufficient against races): the mirror file is opened O_NOFOLLOW and the bytes
//     that are hashed are the same descriptor that is then used as the copy source,
//     so a symlink swap or content change between plan and commit cannot slip
//     through; a corrupt primary must still have its expected corrupt identity, and
//     a missing primary must still be absent (a file that reappeared is refused);
//   * preserve, don't erase: a corrupt primary is moved into a same-directory
//     quarantine BEFORE the replacement is installed — never Trashed first (Trash
//     naming/volume availability must not be a rollback dependency);
//   * durable crash state machine: every transition is journaled so an interrupted
//     restore can be reconciled — a run killed after quarantine but before install
//     rolls the original back into place rather than leaving the library missing;
//   * the whole run holds both the library and mirror locks (multi-root, canonical
//     order) and is receipt-backed.

public enum GuardianRestoreState: String, Codable, Sendable {
    /// The replacement temp file's name is journaled before the file is created, so
    /// recovery can remove it if the run dies before the replacement is installed.
    case replacementStaging
    case intentRecorded
    case originalQuarantined
    case replacementInstalled
    case finalized
    case rolledBack
}

public enum GuardianRestoreExecutorError: LocalizedError, Sendable, Equatable {
    /// Installing a verified replacement failed AND moving the quarantined original
    /// back into the library also failed. The original remains in quarantine and
    /// the journal remains pending recovery.
    case rollbackFailed(relativePath: String, quarantinePath: String)

    public var errorDescription: String? {
        switch self {
        case let .rollbackFailed(relativePath, quarantinePath):
            return "Chronoframe couldn't restore \(relativePath) or automatically return its original copy from quarantine (\(quarantinePath)). Recovery will retry on the next restore."
        }
    }
}

public enum GuardianRestoreCommitBlockReason: String, Codable, Sendable {
    /// The mirror copy no longer hashes to the trusted digest at commit time.
    case mirrorChangedSincePlanning
    /// A corrupt primary changed again since planning.
    case primaryChangedSincePlanning
    /// A primary that was missing has reappeared; refuse to overwrite it.
    case primaryReappeared
    /// An I/O error prevented the restore of this item; the library was not changed.
    case ioError
}

public struct GuardianRestoreCommitBlock: Equatable, Codable, Sendable {
    public var relativePath: String
    public var reason: GuardianRestoreCommitBlockReason

    public init(relativePath: String, reason: GuardianRestoreCommitBlockReason) {
        self.relativePath = relativePath
        self.reason = reason
    }
}

public struct GuardianRestoreReceipt: Codable, Sendable, Equatable {
    public enum Status: String, Codable, Sendable { case pending, completed, aborted }
    public var version: Int
    public var status: Status
    public var createdAt: Date
    public var libraryRoot: String
    public var mirrorRoot: String
    public var restored: [String]
    public var blocked: [GuardianRestoreCommitBlock]

    public init(
        version: Int = 1,
        status: Status,
        createdAt: Date,
        libraryRoot: String,
        mirrorRoot: String,
        restored: [String] = [],
        blocked: [GuardianRestoreCommitBlock] = []
    ) {
        self.version = version
        self.status = status
        self.createdAt = createdAt
        self.libraryRoot = libraryRoot
        self.mirrorRoot = mirrorRoot
        self.restored = restored
        self.blocked = blocked
    }
}

public struct GuardianRestoreExecutionResult: Equatable, Sendable {
    public var restored: [String]
    public var blockedAtCommit: [GuardianRestoreCommitBlock]
    public var receiptURL: URL?
    public var journalURL: URL?

    public init(
        restored: [String],
        blockedAtCommit: [GuardianRestoreCommitBlock],
        receiptURL: URL?,
        journalURL: URL?
    ) {
        self.restored = restored
        self.blockedAtCommit = blockedAtCommit
        self.receiptURL = receiptURL
        self.journalURL = journalURL
    }
}

public struct GuardianRestoreExecutor: Sendable {
    public static let quarantineDirectoryName = ".guardian_restore_quarantine"
    static let temporaryNamePrefix = ".guardian_restore_tmp_"

    private struct JournalEntry: Codable {
        var relativePath: String
        var state: GuardianRestoreState
        var quarantinePath: String?
        /// File name of the staged replacement, in the primary's own folder.
        var temporaryName: String?
    }

    private let hasher: FileIdentityHasher

    #if DEBUG
    /// Test-only seams for fault injection inside the quarantine/install/rollback
    /// window without touching production code paths.
    public var afterQuarantineBeforeJournal: (@Sendable (String) throws -> Void)?
    /// Runs once the verified replacement is staged and before the intent is
    /// journaled. A throw simulates a crash: the staged temp file is left behind.
    public var afterStagingBeforeIntent: (@Sendable (String) throws -> Void)?
    public var beforeInstallRename: (@Sendable (String, URL) throws -> Void)?
    public var beforeRollbackRename: (@Sendable (String, URL) throws -> Void)?
    #endif

    public init(hasher: FileIdentityHasher = FileIdentityHasher()) {
        self.hasher = hasher
    }

    /// Restore the actions in `plan` whose relative path is in `selectedPaths`
    /// (review-gated). `stateDirectory` holds the receipt and journal (Application
    /// Support). `afterState` is a test seam invoked after each journaled
    /// transition; a throw simulates a crash and leaves the on-disk state for
    /// `recover(...)` to reconcile. In production it is a no-op.
    public func execute(
        plan: GuardianRestorePlan,
        selectedPaths: Set<String>,
        libraryRoot: URL,
        mirrorRoot: URL,
        stateDirectory: URL,
        now: Date = Date(),
        isCancelled: @Sendable () -> Bool = { false },
        afterState: (GuardianRestoreState, String) throws -> Void = { _, _ in }
    ) throws -> GuardianRestoreExecutionResult {
        // Restore is the one Guardian surface that writes the library, so an in-root
        // `.organize_logs` lock on the library is honest — and it is what makes a
        // restore mutually exclusive with a concurrent organize/dedupe/reorganize on
        // the same folder, which all lock that same path. The mirror is a writable
        // volume, so its in-root lock is likewise correct. (Read-only surfaces —
        // scrub, mirror-read — never lock the library; see GuardianMultiRootLock.)
        let lease = try GuardianMultiRootLock.acquire([
            GuardianLockRoot.inRoot(libraryRoot, surface: "app", operation: "guardian-restore"),
            GuardianLockRoot.inRoot(mirrorRoot, surface: "app", operation: "guardian-restore"),
        ])
        defer { lease.release() }

        try FileManager.default.createDirectory(at: stateDirectory, withIntermediateDirectories: true)

        // Reconcile any interrupted prior restore journals for this library under the
        // lock before beginning a new restore run (INV-25).
        _ = try recoverPendingRestoresLocked(in: stateDirectory, libraryRoot: libraryRoot)

        let stamp = Self.timestamp(now)
        let unique = UUID().uuidString
        let runID = "\(stamp)_\(unique)"
        let receiptURL = stateDirectory.appendingPathComponent("guardian_restore_receipt_\(runID).json")
        let journalURL = stateDirectory.appendingPathComponent("guardian_restore_journal_\(runID).jsonl")
        try Self.createEmptyJournal(at: journalURL)

        var receipt = GuardianRestoreReceipt(
            status: .pending, createdAt: now, libraryRoot: libraryRoot.path, mirrorRoot: mirrorRoot.path
        )
        try writeReceipt(receipt, to: receiptURL)

        var restored: [String] = []
        var blocked: [GuardianRestoreCommitBlock] = []
        var wasCancelled = false

        for action in plan.restorable where selectedPaths.contains(action.relativePath) {
            if isCancelled() {
                wasCancelled = true
                break
            }
            switch try restoreOne(
                action: action,
                libraryRoot: libraryRoot,
                mirrorRoot: mirrorRoot,
                journalURL: journalURL,
                runID: runID,
                afterState: afterState
            ) {
            case .restored:
                restored.append(action.relativePath)
            case let .blocked(reason):
                blocked.append(GuardianRestoreCommitBlock(relativePath: action.relativePath, reason: reason))
            }
        }

        receipt.status = wasCancelled ? .aborted : .completed
        receipt.restored = restored
        receipt.blocked = blocked
        try writeReceipt(receipt, to: receiptURL)

        return GuardianRestoreExecutionResult(
            restored: restored, blockedAtCommit: blocked, receiptURL: receiptURL, journalURL: journalURL
        )
    }

    private enum ItemOutcome {
        case restored
        case blocked(GuardianRestoreCommitBlockReason)
    }

    private func restoreOne(
        action: GuardianRestoreAction,
        libraryRoot: URL,
        mirrorRoot: URL,
        journalURL: URL,
        runID: String,
        afterState: (GuardianRestoreState, String) throws -> Void
    ) throws -> ItemOutcome {
        guard Self.isSafeRelativePath(action.relativePath) else {
            return .blocked(.primaryChangedSincePlanning)
        }
        let primaryURL = libraryRoot.appendingPathComponent(action.relativePath)
        let mirrorURL = mirrorRoot.appendingPathComponent(action.relativePath)

        // Commit-time verification: open the mirror O_NOFOLLOW, require a regular
        // file, and hash the SAME descriptor we will copy from.
        guard !Self.hasSymlinkComponent(inRelativePath: action.relativePath, under: mirrorRoot) else {
            return .blocked(.mirrorChangedSincePlanning)
        }
        let mirrorDescriptor = mirrorURL.path.withCString { Darwin.open($0, O_RDONLY | O_CLOEXEC | O_NOFOLLOW) }
        guard mirrorDescriptor >= 0 else { return .blocked(.ioError) }
        defer { _ = Darwin.close(mirrorDescriptor) }

        var mirrorStat = stat()
        guard fstat(mirrorDescriptor, &mirrorStat) == 0,
              (mirrorStat.st_mode & S_IFMT) == S_IFREG else {
            return .blocked(.ioError)
        }
        guard let mirrorIdentity = try? hasher.hashIdentity(descriptor: mirrorDescriptor, size: Int64(mirrorStat.st_size)),
              mirrorIdentity == action.trustedIdentity else {
            return .blocked(.mirrorChangedSincePlanning)
        }

        // Reject any symlink ancestor under the library root before inspecting or
        // touching the primary path (INV-25).
        if Self.hasSymlinkComponent(inRelativePath: action.relativePath, under: libraryRoot) {
            return .blocked(action.reason == .primaryMissing ? .primaryReappeared : .primaryChangedSincePlanning)
        }

        // Revalidate the primary's expected state without following symlinks.
        switch action.reason {
        case .primaryMissing:
            if Self.entryExists(atPath: primaryURL.path) {
                return .blocked(.primaryReappeared)
            }
        case .primaryCorrupt:
            guard let expected = action.expectedCurrentPrimaryIdentity,
                  let current = try? hashRegularFileNoFollow(at: primaryURL),
                  current == expected else {
                return .blocked(.primaryChangedSincePlanning)
            }
        }

        // Stage and verify the replacement temp file BEFORE moving/quarantining the
        // primary so a copy/flush/verify error never touches the library file.
        // The temp file's name is journaled first so a crash before install cannot
        // strand a full-size hidden copy in the library.
        let temporaryURL: URL
        let temporaryName = "\(Self.temporaryNamePrefix)\(UUID().uuidString)"
        try appendJournal(
            JournalEntry(relativePath: action.relativePath, state: .replacementStaging, temporaryName: temporaryName),
            to: journalURL
        )
        do {
            try FileManager.default.createDirectory(at: primaryURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let candidate = primaryURL.deletingLastPathComponent().appendingPathComponent(temporaryName)
            do {
                try Self.copyFromDescriptor(mirrorDescriptor, to: candidate)
                let installedIdentity = try hashRegularFileNoFollow(at: candidate)
                guard installedIdentity == action.trustedIdentity else {
                    try? FileManager.default.removeItem(at: candidate)
                    return .blocked(.ioError)
                }
                temporaryURL = candidate
            } catch {
                try? FileManager.default.removeItem(at: candidate)
                return .blocked(.ioError)
            }
        } catch {
            return .blocked(.ioError)
        }

        #if DEBUG
        try afterStagingBeforeIntent?(action.relativePath)
        #endif

        // Pre-compute the collision-proof quarantine destination and record it in the
        // durable intent journal BEFORE moving the primary out, eliminating the
        // move-before-journal crash window.
        let plannedQuarantineURL: URL? = action.reason == .primaryCorrupt
            ? quarantineDestinationURL(libraryRoot: libraryRoot, relativePath: action.relativePath, runID: runID)
            : nil

        do {
            try appendJournal(
                JournalEntry(
                    relativePath: action.relativePath,
                    state: .intentRecorded,
                    quarantinePath: plannedQuarantineURL?.path
                ),
                to: journalURL
            )
            try afterState(.intentRecorded, action.relativePath)
        } catch {
            try? FileManager.default.removeItem(at: temporaryURL)
            throw error
        }

        var quarantinedURL: URL?
        if let destination = plannedQuarantineURL {
            do {
                try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Self.atomicRenameNoOverwrite(from: primaryURL.path, to: destination.path)
                quarantinedURL = destination
            } catch {
                try? FileManager.default.removeItem(at: temporaryURL)
                return .blocked(.ioError)
            }

            #if DEBUG
            if let afterQuarantineBeforeJournal {
                do {
                    try afterQuarantineBeforeJournal(action.relativePath)
                } catch {
                    try? FileManager.default.removeItem(at: temporaryURL)
                    throw error
                }
            }
            #endif

            do {
                try appendJournal(
                    JournalEntry(
                        relativePath: action.relativePath,
                        state: .originalQuarantined,
                        quarantinePath: destination.path
                    ),
                    to: journalURL
                )
            } catch {
                // The journal write failed with the original already in quarantine:
                // put it straight back rather than leaving the library file missing
                // until the next restore or launch (INV-25).
                try? FileManager.default.removeItem(at: temporaryURL)
                do {
                    try Self.atomicRenameNoOverwrite(from: destination.path, to: primaryURL.path)
                } catch {
                    throw GuardianRestoreExecutorError.rollbackFailed(
                        relativePath: action.relativePath,
                        quarantinePath: destination.path
                    )
                }
                throw error
            }
            do {
                try afterState(.originalQuarantined, action.relativePath)
            } catch {
                try? FileManager.default.removeItem(at: temporaryURL)
                throw error
            }

            // Another app may have changed the primary while the replacement was being
            // staged. Check what was actually moved aside: if it is not the corrupt
            // file that was reviewed, put it back and refuse (INV-25).
            let quarantinedIdentity = try? hashRegularFileNoFollow(at: destination)
            if quarantinedIdentity == nil || quarantinedIdentity != action.expectedCurrentPrimaryIdentity {
                try? FileManager.default.removeItem(at: temporaryURL)
                do {
                    try Self.atomicRenameNoOverwrite(from: destination.path, to: primaryURL.path)
                } catch {
                    throw GuardianRestoreExecutorError.rollbackFailed(
                        relativePath: action.relativePath,
                        quarantinePath: destination.path
                    )
                }
                try? appendJournal(
                    JournalEntry(relativePath: action.relativePath, state: .rolledBack, quarantinePath: destination.path),
                    to: journalURL
                )
                return .blocked(.primaryChangedSincePlanning)
            }
        }

        // Atomically install the already-verified replacement without overwriting.
        do {
            #if DEBUG
            try beforeInstallRename?(action.relativePath, temporaryURL)
            #endif
            try Self.atomicRenameNoOverwrite(from: temporaryURL.path, to: primaryURL.path)
        } catch {
            try? FileManager.default.removeItem(at: temporaryURL)
            if let quarantinedURL {
                do {
                    #if DEBUG
                    try beforeRollbackRename?(action.relativePath, quarantinedURL)
                    #endif
                    try Self.atomicRenameNoOverwrite(from: quarantinedURL.path, to: primaryURL.path)
                } catch {
                    throw GuardianRestoreExecutorError.rollbackFailed(
                        relativePath: action.relativePath,
                        quarantinePath: quarantinedURL.path
                    )
                }
                try? appendJournal(
                    JournalEntry(
                        relativePath: action.relativePath,
                        state: .rolledBack,
                        quarantinePath: quarantinedURL.path
                    ),
                    to: journalURL
                )
            }
            return .blocked(.ioError)
        }

        try appendJournal(
            JournalEntry(relativePath: action.relativePath, state: .replacementInstalled, quarantinePath: quarantinedURL?.path),
            to: journalURL
        )
        try afterState(.replacementInstalled, action.relativePath)

        try appendJournal(
            JournalEntry(relativePath: action.relativePath, state: .finalized, quarantinePath: quarantinedURL?.path),
            to: journalURL
        )
        try afterState(.finalized, action.relativePath)
        return .restored
    }

    // MARK: - Recovery

    /// Reconcile every interrupted restore journal in `stateDirectory` for
    /// `libraryRoot`, acquiring the library lock first. Safe to call on launch or
    /// before starting a restore (never called from read-only scrub/Verify).
    @discardableResult
    public func recoverPendingRestores(in stateDirectory: URL, libraryRoot: URL) throws -> [String] {
        guard Self.entryExists(atPath: stateDirectory.path) else { return [] }
        let lease = try GuardianMultiRootLock.acquire([
            GuardianLockRoot.inRoot(libraryRoot, surface: "app", operation: "guardian-restore-recovery"),
        ])
        defer { lease.release() }
        return try recoverPendingRestoresLocked(in: stateDirectory, libraryRoot: libraryRoot)
    }

    /// Reconcile every interrupted restore journal in `stateDirectory` for
    /// `libraryRoot` while the caller already holds the library lock.
    @discardableResult
    public func recoverPendingRestoresLocked(in stateDirectory: URL, libraryRoot: URL) throws -> [String] {
        guard Self.entryExists(atPath: stateDirectory.path) else { return [] }
        let names = try FileManager.default.contentsOfDirectory(atPath: stateDirectory.path).sorted()
        let journalPrefix = "guardian_restore_journal_"
        let journalSuffix = ".jsonl"
        var allRolledBack: [String] = []

        for name in names where name.hasPrefix(journalPrefix) && name.hasSuffix(journalSuffix) {
            let journalURL = stateDirectory.appendingPathComponent(name)
            let rolledBack = try recover(journalURL: journalURL, libraryRoot: libraryRoot)
            allRolledBack.append(contentsOf: rolledBack)

            let runSuffix = String(name.dropFirst(journalPrefix.count).dropLast(journalSuffix.count))
            let receiptURL = stateDirectory.appendingPathComponent("guardian_restore_receipt_\(runSuffix).json")
            try reconcilePendingReceiptIfNeeded(receiptURL: receiptURL, journalURL: journalURL)
        }
        return allRolledBack
    }

    /// Reconcile an interrupted restore from its journal. A file left in
    /// `intentRecorded` (with a recorded quarantine destination) or
    /// `originalQuarantined` without a following `replacementInstalled` is rolled
    /// back (the quarantined original is moved into place without overwriting) so
    /// the library is never left missing. Returns the relative paths rolled back.
    @discardableResult
    public func recover(journalURL: URL, libraryRoot: URL) throws -> [String] {
        guard Self.entryExists(atPath: journalURL.path) else { return [] }
        let data = try Self.readRegularFileNoFollow(at: journalURL)
        guard !data.isEmpty else { return [] }

        let parsed = Self.parseJournal(data)
        let quarantineRootCanonical = GuardianMultiRootLock.canonicalPath(
            libraryRoot.appendingPathComponent(Self.quarantineDirectoryName, isDirectory: true)
        )

        for (path, name) in parsed.temporaryNames {
            removeStagedTemporary(named: name, relativePath: path, libraryRoot: libraryRoot)
        }

        var rolledBack: [String] = []
        for path in parsed.order {
            guard let state = parsed.lastState[path],
                  state == .originalQuarantined || state == .intentRecorded,
                  let quarantinePath = parsed.quarantineByPath[path],
                  Self.isSafeRelativePath(path) else { continue }

            let quarantineURL = URL(fileURLWithPath: quarantinePath)
            let quarantineCanonical = GuardianMultiRootLock.canonicalPath(quarantineURL)
            guard quarantineCanonical.hasPrefix(quarantineRootCanonical + "/") else { continue }

            let primaryURL = libraryRoot.appendingPathComponent(path)
            guard !Self.hasSymlinkComponent(inRelativePath: path, under: libraryRoot),
                  Self.entryExists(atPath: quarantineURL.path),
                  !Self.entryExists(atPath: primaryURL.path) else { continue }

            try FileManager.default.createDirectory(at: primaryURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Self.atomicRenameNoOverwrite(from: quarantineURL.path, to: primaryURL.path)
            try appendJournal(
                JournalEntry(relativePath: path, state: .rolledBack, quarantinePath: quarantinePath),
                to: journalURL
            )
            rolledBack.append(path)
        }
        return rolledBack
    }

    private struct ParsedJournal {
        var order: [String]
        var lastState: [String: GuardianRestoreState]
        var quarantineByPath: [String: String]
        var temporaryNames: [(relativePath: String, name: String)]
    }

    /// Remove a replacement temp file a crashed run left behind. Only a regular file
    /// with the journaled name, in the primary's own folder reached without
    /// symlinks, is removed; anything else is left alone.
    private func removeStagedTemporary(named name: String, relativePath: String, libraryRoot: URL) {
        guard name.hasPrefix(Self.temporaryNamePrefix),
              !name.contains("/"),
              name != Self.temporaryNamePrefix,
              Self.isSafeRelativePath(relativePath) else { return }
        let parentComponents = relativePath.split(separator: "/").dropLast()
        let parentRelative = parentComponents.joined(separator: "/")
        if !parentRelative.isEmpty,
           Self.hasSymlinkComponent(inRelativePath: parentRelative, under: libraryRoot) {
            return
        }
        let folder = parentComponents.reduce(libraryRoot) { $0.appendingPathComponent(String($1), isDirectory: true) }
        let temporaryURL = folder.appendingPathComponent(name)
        var st = stat()
        guard temporaryURL.path.withCString({ lstat($0, &st) }) == 0,
              (st.st_mode & S_IFMT) == S_IFREG else { return }
        _ = temporaryURL.path.withCString { Darwin.unlink($0) }
    }

    private static func parseJournal(_ data: Data) -> ParsedJournal {
        let decoder = JSONDecoder()
        var lastState: [String: GuardianRestoreState] = [:]
        var quarantineByPath: [String: String] = [:]
        var temporaryNames: [(relativePath: String, name: String)] = []
        var order: [String] = []
        for line in data.split(separator: UInt8(ascii: "\n")) {
            guard let entry = try? decoder.decode(JournalEntry.self, from: Data(line)) else { continue }
            if let name = entry.temporaryName {
                temporaryNames.append((entry.relativePath, name))
            }
            // A staging entry only names the temp file; it is not a restore state.
            guard entry.state != .replacementStaging else { continue }
            if lastState[entry.relativePath] == nil { order.append(entry.relativePath) }
            lastState[entry.relativePath] = entry.state
            if let q = entry.quarantinePath { quarantineByPath[entry.relativePath] = q }
        }
        return ParsedJournal(
            order: order,
            lastState: lastState,
            quarantineByPath: quarantineByPath,
            temporaryNames: temporaryNames
        )
    }

    private func reconcilePendingReceiptIfNeeded(receiptURL: URL, journalURL: URL) throws {
        guard Self.entryExists(atPath: receiptURL.path) else { return }
        let receiptData = try Self.readRegularFileNoFollow(at: receiptURL)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard var receipt = try? decoder.decode(GuardianRestoreReceipt.self, from: receiptData),
              receipt.status == .pending else { return }

        let journalData = try Self.readRegularFileNoFollow(at: journalURL)
        let parsed = Self.parseJournal(journalData)
        var installedPaths: [String] = []
        for path in parsed.order {
            if let state = parsed.lastState[path],
               state == .replacementInstalled || state == .finalized {
                installedPaths.append(path)
            }
        }
        receipt.status = .aborted
        receipt.restored = installedPaths
        try writeReceipt(receipt, to: receiptURL)
    }

    // MARK: - Helpers

    private func quarantineDestinationURL(libraryRoot: URL, relativePath: String, runID: String) -> URL {
        libraryRoot
            .appendingPathComponent(Self.quarantineDirectoryName, isDirectory: true)
            .appendingPathComponent(runID, isDirectory: true)
            .appendingPathComponent(relativePath)
    }

    private static func createEmptyJournal(at url: URL) throws {
        let fd = url.path.withCString {
            Darwin.open($0, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, S_IRUSR | S_IWUSR)
        }
        guard fd >= 0 else { throw posixError() }
        defer { _ = Darwin.close(fd) }
        try ReceiptDurability.flushFileDescriptor(fd, for: url)
    }

    private func appendJournal(_ entry: JournalEntry, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var line = try encoder.encode(entry)
        line.append(UInt8(ascii: "\n"))
        let fd = url.path.withCString { Darwin.open($0, O_WRONLY | O_APPEND | O_CLOEXEC | O_NOFOLLOW) }
        guard fd >= 0 else { throw Self.posixError() }
        defer { _ = Darwin.close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_nlink <= 1 else {
            throw DestinationMetadataFile.posixError(ELOOP, path: url.path)
        }
        try line.withUnsafeBytes { rawBuffer in
            var written = 0
            while written < rawBuffer.count {
                let result = Darwin.write(fd, rawBuffer.baseAddress!.advanced(by: written), rawBuffer.count - written)
                if result < 0 && errno == EINTR { continue }
                guard result > 0 else { throw Self.posixError() }
                written += result
            }
        }
        try ReceiptDurability.flushFileDescriptor(fd, for: url)
    }

    private func writeReceipt(_ receipt: GuardianRestoreReceipt, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        let data = try encoder.encode(receipt)
        try ReceiptDurability.durablyWrite(data: data, to: url)
    }

    private func hashRegularFileNoFollow(at url: URL) throws -> FileIdentity {
        let fd = url.path.withCString { Darwin.open($0, O_RDONLY | O_CLOEXEC | O_NOFOLLOW) }
        guard fd >= 0 else { throw Self.posixError() }
        defer { _ = Darwin.close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
            throw DestinationMetadataFile.posixError(ELOOP, path: url.path)
        }
        return try hasher.hashIdentity(descriptor: fd, size: Int64(st.st_size))
    }

    private static func readRegularFileNoFollow(at url: URL) throws -> Data {
        let fd = url.path.withCString { Darwin.open($0, O_RDONLY | O_CLOEXEC | O_NOFOLLOW) }
        guard fd >= 0 else { throw posixError() }
        defer { _ = Darwin.close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
            throw DestinationMetadataFile.posixError(ELOOP, path: url.path)
        }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let count = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if count == 0 { break }
            if count < 0 {
                if errno == EINTR { continue }
                throw posixError()
            }
            data.append(contentsOf: buffer.prefix(count))
        }
        return data
    }

    private static func isSafeRelativePath(_ relativePath: String) -> Bool {
        guard !relativePath.isEmpty, !relativePath.hasPrefix("/") else { return false }
        let components = relativePath.split(separator: "/", omittingEmptySubsequences: false)
        return !components.contains { $0.isEmpty || $0 == "." || $0 == ".." }
    }

    private static func hasSymlinkComponent(inRelativePath relativePath: String, under root: URL) -> Bool {
        let components = relativePath.split(separator: "/").map(String.init)
        var current = root
        for component in components {
            current.appendPathComponent(component)
            var st = stat()
            if current.path.withCString({ lstat($0, &st) }) == 0 {
                if (st.st_mode & S_IFMT) == S_IFLNK {
                    return true
                }
            } else {
                break
            }
        }
        return false
    }

    private static func entryExists(atPath path: String) -> Bool {
        var st = stat()
        return path.withCString { lstat($0, &st) == 0 }
    }

    private static func copyFromDescriptor(_ sourceDescriptor: Int32, to destinationURL: URL) throws {
        guard lseek(sourceDescriptor, 0, SEEK_SET) >= 0 else { throw posixError() }
        let out = destinationURL.path.withCString {
            Darwin.open($0, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, S_IRUSR | S_IWUSR)
        }
        guard out >= 0 else { throw posixError() }
        defer { _ = Darwin.close(out) }

        let capacity = 1 << 20
        var buffer = [UInt8](repeating: 0, count: capacity)
        while true {
            let readCount = buffer.withUnsafeMutableBytes { Darwin.read(sourceDescriptor, $0.baseAddress, capacity) }
            if readCount == 0 { break }
            if readCount < 0 {
                if errno == EINTR { continue }
                throw posixError()
            }
            try buffer.withUnsafeBytes { rawBuffer in
                var written = 0
                while written < readCount {
                    let result = Darwin.write(out, rawBuffer.baseAddress!.advanced(by: written), readCount - written)
                    if result < 0 && errno == EINTR { continue }
                    guard result > 0 else { throw posixError() }
                    written += result
                }
            }
        }
        // Bring back the mirror copy's dates, permissions and Finder tags, not just
        // its bytes: the restored file may have no other record of its date.
        try GuardianFileMetadata.copy(from: sourceDescriptor, to: out, into: .library)
        try ReceiptDurability.flushFileDescriptor(out, for: destinationURL)
    }

    private static func atomicRenameNoOverwrite(from sourcePath: String, to destinationPath: String) throws {
        let result = sourcePath.withCString { sourcePointer in
            destinationPath.withCString { destinationPointer in
                renamex_np(sourcePointer, destinationPointer, UInt32(RENAME_EXCL))
            }
        }
        guard result == 0 else { throw posixError() }
    }

    private static func posixError() -> NSError {
        NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSLocalizedDescriptionKey: String(cString: strerror(errno))])
    }

    private static func timestamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        return formatter.string(from: date)
    }
}
