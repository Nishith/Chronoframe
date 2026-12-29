import Darwin
import Foundation

/// A transfer can follow the user's selected root (including a bookmarked alias),
/// but never a redirect inside it. Hold the root for the run and the final parent
/// from temporary creation through verification, cleanup and installation.
final class TransferDirectory: Sendable {
    let fd: Int32

    init(_ descriptor: Int32) throws {
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        fd = descriptor
    }

    deinit { close(fd) }

    func sameDirectory(as other: TransferDirectory) -> Bool {
        var a = stat(), b = stat()
        return fstat(fd, &a) == 0 && fstat(other.fd, &b) == 0
            && a.st_dev == b.st_dev && a.st_ino == b.st_ino
    }
}

public struct TransferDestination: Sendable {
    private let root: TransferDirectory
    private let prefixes: [String]

    public init(rootURL: URL) throws {
        // Foundation can strip /private from the real path of a temporary
        // directory. The planner also uses realpath, so retain both spellings.
        guard let canonical = realpath(rootURL.path, nil) else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        defer { free(canonical) }
        root = try TransferDirectory(open(canonical, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC))
        prefixes = [rootURL.path, rootURL.standardizedFileURL.path,
                    rootURL.resolvingSymlinksInPath().path, String(cString: canonical)]
            .map { $0 == "/" ? "/" : $0 + "/" }
    }

    /// Reject old absolute queue paths, including sibling prefixes and '..',
    /// before creating even the first missing directory.
    func parent(of path: String, create: Bool) throws -> TransferDirectory? {
        guard !path.utf8.contains(0), let prefix = prefixes.first(where: path.hasPrefix) else {
            throw POSIXError(.EINVAL)
        }
        let parts = path.dropFirst(prefix.count).split(separator: "/", omittingEmptySubsequences: false)
        guard !parts.isEmpty, parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
            throw POSIXError(.EINVAL)
        }
        var directory = root
        let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        for component in parts.dropLast() {
            let name = String(component)
            var child = openat(directory.fd, name, flags)
            if child < 0 && errno == ENOENT {
                guard create else { return nil }
                guard mkdirat(directory.fd, name, 0o755) == 0 || errno == EEXIST else {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
                child = openat(directory.fd, name, flags)
            }
            directory = try TransferDirectory(child)
        }
        return directory
    }

    public func permits(_ job: QueuedCopyJob) -> Bool {
        do {
            for path in Set([job.destinationPath, job.intendedDestinationPath, job.actualDestinationPath].compactMap({ $0 })) {
                _ = try parent(of: path, create: false)
            }
            return true
        } catch {
            return false
        }
    }
}

extension TransferDirectory {
    func identity(of path: String, using hasher: FileIdentityHasher) throws -> FileIdentity {
        let file = openat(fd, (path as NSString).lastPathComponent, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard file >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(file) }
        var info = stat()
        guard fstat(file, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw POSIXError(.EINVAL) }
        return try hasher.hashIdentity(descriptor: file, size: info.st_size)
    }
}

/// The pathname is for the journal and diagnostics. File operations use only
/// the held parent and the single, generated leaf name.
struct StagedTransfer: Sendable {
    let parent: TransferDirectory
    let path: String
    var name: String { (path as NSString).lastPathComponent }

    func remove() throws {
        guard unlinkat(parent.fd, name, 0) == 0 || errno == ENOENT else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    /// Keep the original clone-first policy locally. A network copy flushes
    /// data before applying read-only permissions or best-effort metadata.
    func copy(
        from sourcePath: String,
        remote: Bool,
        flush: (Int32) throws -> Void,
        metadataWarning: () -> Void
    ) throws {
        let source = open(sourcePath, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        guard source >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(source) }
        let cloned = !remote && fclonefileat(source, parent.fd, name, 0) == 0
        let target: Int32
        if cloned {
            var file = openat(parent.fd, name, O_RDWR | O_NOFOLLOW | O_CLOEXEC)
            if file < 0 && errno == EACCES {
                file = openat(parent.fd, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
            }
            target = file
        } else {
            target = openat(parent.fd, name, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        }
        guard target >= 0 else {
            let code = errno
            if cloned { try? remove() }
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        defer { close(target) }
        do {
            if !cloned {
                let flags = copyfile_flags_t(remote ? COPYFILE_DATA : COPYFILE_ALL)
                guard fcopyfile(source, target, nil, flags) == 0 else {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
            }
            let metadata = copyfile_flags_t(COPYFILE_STAT | COPYFILE_XATTR | COPYFILE_ACL)
            if cloned { _ = fcopyfile(source, target, nil, metadata) }
            try flush(target)
            if remote && fcopyfile(source, target, nil, metadata) != 0 { metadataWarning() }
        } catch {
            try? remove()
            throw error
        }
    }
}
