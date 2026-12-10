import Darwin
import Foundation

/// Before an Organize preview or transfer plans anything, proves that a network destination
/// supports the atomic no-replace install INV-28 requires. Local destinations are not probed.
public struct NASCopyDestinationQualifier: Sendable {
    public var classifier: NASVolumeClassifier
    /// Stands in for `renamex_np(from, to, RENAME_EXCL)`; returns 0 or an errno.
    public var exclusiveRename: @Sendable (_ from: String, _ to: String) -> Int32

    public static let live = NASCopyDestinationQualifier(
        classifier: .live,
        exclusiveRename: { from, to in
            let result = from.withCString { fromPointer in
                to.withCString { toPointer in
                    renamex_np(fromPointer, toPointer, UInt32(RENAME_EXCL))
                }
            }
            return result == 0 ? 0 : errno
        }
    )

    /// Copies into a network folder are always verified (INV-28, INV-03). Throws
    /// `NASRemoteCopyError.verificationRequired` when the destination is remote and verification is
    /// off. Classifies only: it writes nothing, so a caller can refuse before taking the lock or
    /// creating any destination file. `TransferExecutor` repeats the check as a backstop.
    public func checkVerification(destinationRoot: URL, verifyCopies: Bool) throws {
        guard !verifyCopies,
              NASRemoteCopyPolicy.resolve(destinationRoot: destinationRoot, classifier: classifier).isRemote
        else { return }
        throw NASRemoteCopyError.verificationRequired(destinationPath: destinationRoot.path)
    }

    /// Same set as `NASProbe.renameUnsupportedCodes`.
    private static let unsupportedCodes: [Int32] = [ENOTSUP, EINVAL, ENOSYS]

    /// Content of the probe file the second rename tries to install over the first.
    private static let replacementProbeBytes: [UInt8] = Array("chronoframe-no-replace-probe".utf8)

    /// Proves atomic no-replace in two steps: an exclusive rename onto a free name must succeed,
    /// then an exclusive rename onto that now-existing name must fail with EEXIST and leave the
    /// existing file's contents unchanged. Throws `NASCopyDestinationRefusal.noAtomicNoReplace`
    /// when the first rename reports ENOTSUP, EINVAL or ENOSYS, or when the second one succeeds,
    /// fails with anything but EEXIST, or changes the existing file. Any other first-step
    /// create/rename failure is rethrown as its POSIX error.
    /// The caller must hold the destination lock (INV-19).
    public func check(destinationRoot: URL) throws {
        guard NASRemoteCopyPolicy.resolve(destinationRoot: destinationRoot, classifier: classifier).isRemote else {
            return
        }

        let logsPath = destinationRoot.appendingPathComponent(".organize_logs", isDirectory: true).path
        if Darwin.mkdir(logsPath, 0o755) != 0, errno != EEXIST {
            throw Self.posixError(errno)
        }

        let token = UUID().uuidString
        let sourcePath = logsPath + "/.chronoframe-rename-check-\(token).src"
        let destinationPath = logsPath + "/.chronoframe-rename-check-\(token).dst"

        let descriptor = Darwin.open(
            sourcePath,
            O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC,
            0o600
        )
        guard descriptor >= 0 else { throw Self.posixError(errno) }
        _ = Darwin.close(descriptor)

        let code = exclusiveRename(sourcePath, destinationPath)

        // Only names this call created: the source always, the destination only if the rename
        // reported success (it is then the file we just created, renamed).
        Self.removeProbeFile(atPath: sourcePath, allowedSizes: [0])
        if code == 0 {
            try proveExistingNameIsNotReplaced(
                existingPath: destinationPath,
                replacementPath: logsPath + "/.chronoframe-rename-check-\(token).replacement",
                destinationRoot: destinationRoot
            )
            return
        }
        if Self.unsupportedCodes.contains(code) {
            throw NASCopyDestinationRefusal.noAtomicNoReplace(path: destinationRoot.path, errorCode: code)
        }
        throw Self.posixError(code)
    }

    /// `existingPath` is the empty probe file the first rename installed. Tries to rename a
    /// non-empty probe file over it with `RENAME_EXCL`; a filesystem that honours the flag answers
    /// EEXIST and leaves the existing file empty. Removes every probe file it touched.
    private func proveExistingNameIsNotReplaced(
        existingPath: String,
        replacementPath: String,
        destinationRoot: URL
    ) throws {
        // Both names carry this call's random token. A filesystem that misbehaves may have changed
        // their contents, so they are removed whatever their size.
        defer {
            Self.removeProbeFile(atPath: replacementPath, allowedSizes: nil)
            Self.removeProbeFile(atPath: existingPath, allowedSizes: nil)
        }

        let descriptor = Darwin.open(
            replacementPath,
            O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC,
            0o600
        )
        guard descriptor >= 0 else { throw Self.posixError(errno) }
        let written = Self.replacementProbeBytes.withUnsafeBytes { Darwin.write(descriptor, $0.baseAddress, $0.count) }
        let writeError = errno
        _ = Darwin.close(descriptor)
        guard written == Self.replacementProbeBytes.count else { throw Self.posixError(writeError) }

        let code = exclusiveRename(replacementPath, existingPath)

        var status = Darwin.stat()
        let existingIsUnchanged = Darwin.lstat(existingPath, &status) == 0
            && (status.st_mode & S_IFMT) == S_IFREG
            && status.st_size == 0
        guard code == EEXIST, existingIsUnchanged else {
            throw NASCopyDestinationRefusal.noAtomicNoReplace(path: destinationRoot.path, errorCode: code)
        }
    }

    private static func posixError(_ code: Int32) -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
    }

    /// `unlink` only after `lstat` confirms a regular file, and, when `allowedSizes` is given, one of
    /// those sizes. Failure is ignored: cleanup never changes the result.
    private static func removeProbeFile(atPath path: String, allowedSizes: [Int]?) {
        var status = Darwin.stat()
        guard Darwin.lstat(path, &status) == 0,
              (status.st_mode & S_IFMT) == S_IFREG,
              allowedSizes?.contains(Int(status.st_size)) ?? true
        else { return }
        _ = Darwin.unlink(path)
    }
}
