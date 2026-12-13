import Foundation
import Darwin

public enum ReceiptDurability {
    #if DEBUG
    public nonisolated(unsafe) static var fullFsyncProvider: @Sendable (Int32) -> Int32 = { fcntl($0, F_FULLFSYNC) }
    public nonisolated(unsafe) static var plainFsyncProvider: @Sendable (Int32) -> Int32 = { fsync($0) }
    public nonisolated(unsafe) static var remotePolicyProvider: @Sendable (URL) -> NASRemoteCopyPolicy = {
        NASRemoteCopyPolicy.resolve(destinationRoot: $0)
    }
    public nonisolated(unsafe) static var renameProvider: @Sendable (UnsafePointer<CChar>, UnsafePointer<CChar>) -> Int32 = {
        Darwin.rename($0, $1)
    }
    #endif

    /// Flushes written bytes on `fd` to durable storage (INV-02, INV-28).
    /// Local volumes require `F_FULLFSYNC` with no fallback. Remote or
    /// unclassifiable volumes fall back to `fsync` only when `F_FULLFSYNC`
    /// reports `ENOTSUP`, `EINVAL`, or `ENOTTY`; any `fsync` failure throws.
    public static func flushFileDescriptor(
        _ fd: Int32,
        for url: URL,
        policy: NASRemoteCopyPolicy? = nil
    ) throws {
        #if DEBUG
        let fullFsyncResult = fullFsyncProvider(fd)
        #else
        let fullFsyncResult = fcntl(fd, F_FULLFSYNC)
        #endif
        if fullFsyncResult == 0 {
            return
        }
        let fullFsyncErrno = errno
        let effectivePolicy: NASRemoteCopyPolicy
        if let policy {
            effectivePolicy = policy
        } else {
            #if DEBUG
            effectivePolicy = remotePolicyProvider(url)
            #else
            effectivePolicy = NASRemoteCopyPolicy.resolve(destinationRoot: url)
            #endif
        }
        if effectivePolicy.isRemote,
           fullFsyncErrno == ENOTSUP || fullFsyncErrno == EINVAL || fullFsyncErrno == ENOTTY
        {
            #if DEBUG
            let plainFsyncResult = plainFsyncProvider(fd)
            #else
            let plainFsyncResult = fsync(fd)
            #endif
            if plainFsyncResult == 0 {
                return
            }
            let plainErrno = errno
            throw DestinationMetadataFile.posixError(plainErrno, path: url.path)
        }
        throw DestinationMetadataFile.posixError(fullFsyncErrno, path: url.path)
    }

    public static func durablyWrite(data: Data, to url: URL) throws {
        let fileManager = FileManager.default
        // Receipts live in a user-selected destination, so a predictable temp
        // name could already hold a planted link. Create a uniquely named temp
        // file exclusively (O_EXCL never follows or reuses an existing entry)
        // and write and flush through that one descriptor.
        let (handle, tempURL) = try DestinationMetadataFile.createTemporary(beside: url)
        let fd = handle.fileDescriptor
        var handleClosed = false

        do {
            try data.withUnsafeBytes { rawBuffer in
                var written = 0
                while written < rawBuffer.count {
                    let result = Darwin.write(fd, rawBuffer.baseAddress!.advanced(by: written), rawBuffer.count - written)
                    if result < 0 && errno == EINTR {
                        continue
                    }
                    guard result > 0 else {
                        // A zero-byte write sets no errno; don't report a stale one.
                        let code = result == 0 ? EIO : errno
                        throw DestinationMetadataFile.posixError(code, path: tempURL.path)
                    }
                    written += result
                }
            }

            try flushFileDescriptor(fd, for: tempURL)
            // Close the descriptor BEFORE renaming so SMB shares never fail
            // with EBUSY or leave `.smbdelete*` artifacts behind.
            try handle.close()
            handleClosed = true
        } catch {
            if !handleClosed {
                try? handle.close()
            }
            try? fileManager.removeItem(at: tempURL)
            throw error
        }

        // Atomic rename
        let renameResult = tempURL.withUnsafeFileSystemRepresentation { sourcePointer in
            url.withUnsafeFileSystemRepresentation { destinationPointer in
                guard let sourcePointer, let destinationPointer else { return Int32(-1) }
                #if DEBUG
                return renameProvider(sourcePointer, destinationPointer)
                #else
                return Darwin.rename(sourcePointer, destinationPointer)
                #endif
            }
        }
        if renameResult != 0 {
            let code = errno
            try? fileManager.removeItem(at: tempURL)
            throw DestinationMetadataFile.posixError(code, path: url.path)
        }

        // Perform F_FULLFSYNC on the parent directory (best effort).
        let parentPath = (url.path as NSString).deletingLastPathComponent
        if !parentPath.isEmpty {
            try fsyncDirectory(atPath: parentPath)
        }
    }

    public static func fsyncFile(atPath path: String) throws {
        let fd = path.withCString { pointer in
            open(pointer, O_RDWR | O_CLOEXEC)
        }
        guard fd >= 0 else {
            let code = errno
            throw DestinationMetadataFile.posixError(code, path: path)
        }
        defer {
            close(fd)
        }

        try flushFileDescriptor(fd, for: URL(fileURLWithPath: path))
    }
    
    public static func fsyncDirectory(atPath path: String) throws {
        let fd = path.withCString { pointer in
            open(pointer, O_RDONLY | O_CLOEXEC)
        }
        if fd >= 0 {
            defer {
                close(fd)
            }
            _ = fcntl(fd, F_FULLFSYNC)
        }
    }
}
