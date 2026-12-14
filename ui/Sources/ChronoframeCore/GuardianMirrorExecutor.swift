import Darwin
import Foundation

// MARK: - Guardian verified-mirror executor (Phase 2)
//
// Writes the copies in a `GuardianMirrorPlan` into the mirror as verified copies,
// and nothing else. The safety rules it enforces at execution time:
//
//   * copy only from a currently-verified primary — the primary is re-hashed
//     immediately before each copy and must still equal the trusted identity the
//     plan recorded; any mismatch/unreadable blocks that item (the existing mirror
//     copy is preserved);
//   * verified copy — write to a temp file, F_FULLFSYNC it, re-hash it against the
//     expected identity, then atomically rename into place with RENAME_EXCL (never
//     overwrites);
//   * quarantine, don't erase — a divergent mirror copy is moved into a mirror-side
//     quarantine before its replacement is installed, so a recoverable copy is kept;
//   * the primary library is never written — only the mirror root is mutated, under
//     the mirror's own cross-process lock.

public enum GuardianMirrorExecutorError: LocalizedError, Sendable, Equatable {
    case verificationFailed(String)
    case renameFailed(String)

    public var errorDescription: String? {
        switch self {
        case let .verificationFailed(path):
            return "Chronoframe could not verify the mirrored copy of \(path), so it did not finalize it. Your library was not changed."
        case let .renameFailed(path):
            return "Chronoframe could not finalize the mirrored copy of \(path). Your library was not changed."
        }
    }
}

public struct GuardianMirrorReceipt: Codable, Sendable, Equatable {
    public enum Status: String, Codable, Sendable { case pending, completed, aborted }

    public var version: Int
    public var status: Status
    public var createdAt: Date
    public var libraryRoot: String
    public var mirrorRoot: String
    public var copied: [String]
    public var quarantinedDivergent: [String]
    public var blocked: [GuardianMirrorBlock]

    public init(
        version: Int = 1,
        status: Status,
        createdAt: Date,
        libraryRoot: String,
        mirrorRoot: String,
        copied: [String] = [],
        quarantinedDivergent: [String] = [],
        blocked: [GuardianMirrorBlock] = []
    ) {
        self.version = version
        self.status = status
        self.createdAt = createdAt
        self.libraryRoot = libraryRoot
        self.mirrorRoot = mirrorRoot
        self.copied = copied
        self.quarantinedDivergent = quarantinedDivergent
        self.blocked = blocked
    }
}

public struct GuardianMirrorExecutionResult: Equatable, Sendable {
    public var copied: [String]
    public var quarantinedDivergent: [String]
    public var blockedAtCommit: [GuardianMirrorBlock]
    public var receiptURL: URL?

    public init(
        copied: [String],
        quarantinedDivergent: [String],
        blockedAtCommit: [GuardianMirrorBlock],
        receiptURL: URL?
    ) {
        self.copied = copied
        self.quarantinedDivergent = quarantinedDivergent
        self.blockedAtCommit = blockedAtCommit
        self.receiptURL = receiptURL
    }
}

public struct GuardianMirrorExecutor: Sendable {
    /// Directory name for quarantined divergent mirror copies, kept inside the mirror.
    public static let quarantineDirectoryName = ".guardian_quarantine"

    private let hasher: FileIdentityHasher

    public init(hasher: FileIdentityHasher = FileIdentityHasher()) {
        self.hasher = hasher
    }

    /// Execute `plan`. `stateDirectory` is the Application Support directory where
    /// the receipt is written (never inside the library). The mirror root is locked
    /// for the duration; the library is only read.
    public func execute(
        plan: GuardianMirrorPlan,
        libraryRoot: URL,
        mirrorRoot: URL,
        stateDirectory: URL,
        now: Date = Date(),
        isCancelled: @Sendable () -> Bool = { false }
    ) throws -> GuardianMirrorExecutionResult {
        let lease = try DestinationOperationLock.acquire(
            destinationRoot: mirrorRoot,
            surface: "app",
            operation: "guardian-mirror"
        )
        defer { lease.release() }

        try FileManager.default.createDirectory(at: stateDirectory, withIntermediateDirectories: true)
        let stamp = Self.timestamp(now)
        let runUnique = UUID().uuidString
        let quarantineRunID = "\(stamp)_\(runUnique)"
        let receiptURL = stateDirectory.appendingPathComponent(
            "guardian_mirror_receipt_\(quarantineRunID).json"
        )

        var receipt = GuardianMirrorReceipt(
            status: .pending,
            createdAt: now,
            libraryRoot: libraryRoot.path,
            mirrorRoot: mirrorRoot.path,
            blocked: plan.blocked
        )
        try writeReceipt(receipt, to: receiptURL)

        var copied: [String] = []
        var quarantined: [String] = []
        var blockedAtCommit: [GuardianMirrorBlock] = []
        var wasCancelled = false

        for copy in plan.copies {
            if isCancelled() {
                wasCancelled = true
                break
            }
            let primaryURL = libraryRoot.appendingPathComponent(copy.relativePath)
            let mirrorURL = mirrorRoot.appendingPathComponent(copy.relativePath)

            // A symlinked folder inside the mirror would send the copy outside the
            // locked mirror root, so refuse it before staging anything.
            guard !Self.hasSymlinkComponent(inRelativePath: copy.relativePath, under: mirrorRoot) else {
                blockedAtCommit.append(
                    GuardianMirrorBlock(relativePath: copy.relativePath, reason: .mirrorUnreadable)
                )
                continue
            }

            // Commit-time verification: open the primary O_NOFOLLOW, require a regular
            // file, and hash the SAME descriptor we will copy from. Anything else
            // preserves the mirror untouched.
            let primaryDescriptor = primaryURL.path.withCString { Darwin.open($0, O_RDONLY | O_CLOEXEC | O_NOFOLLOW) }
            guard primaryDescriptor >= 0 else {
                blockedAtCommit.append(
                    GuardianMirrorBlock(relativePath: copy.relativePath, reason: .primaryNotVerified)
                )
                continue
            }
            defer { _ = Darwin.close(primaryDescriptor) }

            var primaryStat = stat()
            guard fstat(primaryDescriptor, &primaryStat) == 0,
                  (primaryStat.st_mode & S_IFMT) == S_IFREG,
                  let currentPrimary = try? hasher.hashIdentity(descriptor: primaryDescriptor, size: Int64(primaryStat.st_size)),
                  currentPrimary == copy.expectedIdentity else {
                blockedAtCommit.append(
                    GuardianMirrorBlock(relativePath: copy.relativePath, reason: .primaryNotVerified)
                )
                continue
            }

            // Stage and verify the replacement temp file BEFORE quarantining any
            // divergent mirror file so a copy/flush/verify failure never strands the mirror.
            let temporaryURL: URL
            do {
                temporaryURL = try stageVerifiedCopy(
                    fromDescriptor: primaryDescriptor,
                    target: mirrorURL,
                    expected: copy.expectedIdentity
                )
            } catch {
                blockedAtCommit.append(
                    GuardianMirrorBlock(relativePath: copy.relativePath, reason: .primaryNotVerified)
                )
                continue
            }

            var quarantinedURL: URL?
            do {
                if copy.kind == .replaceDivergent,
                   Self.entryExists(atPath: mirrorURL.path) {
                    quarantinedURL = try quarantineDivergentMirror(
                        at: mirrorURL,
                        mirrorRoot: mirrorRoot,
                        relativePath: copy.relativePath,
                        runID: quarantineRunID
                    )
                }
                try Self.atomicRenameNoOverwrite(from: temporaryURL.path, to: mirrorURL.path)
                if quarantinedURL != nil {
                    quarantined.append(copy.relativePath)
                }
                copied.append(copy.relativePath)
            } catch {
                try? FileManager.default.removeItem(at: temporaryURL)
                if let quarantinedURL {
                    try? Self.atomicRenameNoOverwrite(from: quarantinedURL.path, to: mirrorURL.path)
                }
                blockedAtCommit.append(
                    GuardianMirrorBlock(relativePath: copy.relativePath, reason: .primaryNotVerified)
                )
            }
        }

        receipt.status = wasCancelled ? .aborted : .completed
        receipt.copied = copied
        receipt.quarantinedDivergent = quarantined
        receipt.blocked = plan.blocked + blockedAtCommit
        try writeReceipt(receipt, to: receiptURL)

        return GuardianMirrorExecutionResult(
            copied: copied,
            quarantinedDivergent: quarantined,
            blockedAtCommit: blockedAtCommit,
            receiptURL: receiptURL
        )
    }

    // MARK: - Verified copy

    private func stageVerifiedCopy(fromDescriptor sourceDescriptor: Int32, target: URL, expected: FileIdentity) throws -> URL {
        let targetDirectory = target.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: targetDirectory, withIntermediateDirectories: true)
        let temporaryURL = targetDirectory.appendingPathComponent(".guardian_tmp_\(UUID().uuidString)")

        do {
            try Self.copyFromDescriptor(sourceDescriptor, to: temporaryURL)
            let identity = try hashRegularFileNoFollow(at: temporaryURL)
            guard identity == expected else {
                try? FileManager.default.removeItem(at: temporaryURL)
                throw GuardianMirrorExecutorError.verificationFailed(target.path)
            }
            return temporaryURL
        } catch {
            try? FileManager.default.removeItem(at: temporaryURL)
            throw error
        }
    }

    /// Move a divergent mirror copy into the mirror-side quarantine, preserving its
    /// relative layout, so a potentially recoverable copy is never erased.
    private func quarantineDivergentMirror(
        at mirrorURL: URL,
        mirrorRoot: URL,
        relativePath: String,
        runID: String
    ) throws -> URL {
        let quarantineRoot = mirrorRoot
            .appendingPathComponent(Self.quarantineDirectoryName, isDirectory: true)
            .appendingPathComponent(runID, isDirectory: true)
        let destination = quarantineRoot.appendingPathComponent(relativePath)
        try FileManager.default.createDirectory(
            at: destination.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Self.atomicRenameNoOverwrite(from: mirrorURL.path, to: destination.path)
        return destination
    }

    // MARK: - Low-level

    private func writeReceipt(_ receipt: GuardianMirrorReceipt, to url: URL) throws {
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
            throw GuardianMirrorExecutorError.verificationFailed(url.path)
        }
        return try hasher.hashIdentity(descriptor: fd, size: Int64(st.st_size))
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
        // Keep the primary's metadata, as the former FileManager.copyItem did, so the
        // mirror is a faithful second copy: extended attributes (Finder tags) and
        // ACL, permission bits, and access, modification and creation dates. Dates
        // can be the only record of when a photo was taken.
        var sourceStat = stat()
        guard fstat(sourceDescriptor, &sourceStat) == 0 else { throw posixError() }
        guard fcopyfile(sourceDescriptor, out, nil, copyfile_flags_t(COPYFILE_ACL | COPYFILE_XATTR)) == 0 else {
            throw posixError()
        }
        guard fchmod(out, sourceStat.st_mode & 0o7777) == 0 else { throw posixError() }
        var times = [sourceStat.st_atimespec, sourceStat.st_mtimespec]
        guard futimens(out, &times) == 0 else { throw posixError() }
        // Set last: an earlier modification date would otherwise pull it forward.
        try setCreationDate(sourceStat.st_birthtimespec, on: out)
        try ReceiptDurability.flushFileDescriptor(out, for: destinationURL)
    }

    private static func setCreationDate(_ date: timespec, on descriptor: Int32) throws {
        var attributes = attrlist()
        attributes.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        attributes.commonattr = attrgroup_t(ATTR_CMN_CRTIME)
        var value = date
        let result = withUnsafeMutablePointer(to: &attributes) { attributesPointer in
            withUnsafeMutablePointer(to: &value) { valuePointer in
                fsetattrlist(descriptor, attributesPointer, valuePointer, MemoryLayout<timespec>.size, 0)
            }
        }
        guard result == 0 else { throw posixError() }
    }

    private static func hasSymlinkComponent(inRelativePath relativePath: String, under root: URL) -> Bool {
        var current = root
        for component in relativePath.split(separator: "/") {
            current.appendPathComponent(String(component))
            var st = stat()
            guard current.path.withCString({ lstat($0, &st) }) == 0 else { break }
            if (st.st_mode & S_IFMT) == S_IFLNK { return true }
        }
        return false
    }

    private static func entryExists(atPath path: String) -> Bool {
        var st = stat()
        return path.withCString { lstat($0, &st) == 0 }
    }

    private static func atomicRenameNoOverwrite(from sourcePath: String, to destinationPath: String) throws {
        let result = sourcePath.withCString { sourcePointer in
            destinationPath.withCString { destinationPointer in
                renamex_np(sourcePointer, destinationPointer, UInt32(RENAME_EXCL))
            }
        }
        guard result == 0 else { throw GuardianMirrorExecutorError.renameFailed(destinationPath) }
    }

    private static func posixError() -> NSError {
        NSError(
            domain: NSPOSIXErrorDomain,
            code: Int(errno),
            userInfo: [NSLocalizedDescriptionKey: String(cString: strerror(errno))]
        )
    }

    private static func timestamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        return formatter.string(from: date)
    }
}
