import Foundation

public struct FolderSizeEstimate: Equatable, Sendable {
    public let fileCount: Int
    public let totalBytes: Int64
    /// False when cancelled or any entry could not be read.
    public let isComplete: Bool

    public init(fileCount: Int, totalBytes: Int64, isComplete: Bool) {
        self.fileCount = fileCount
        self.totalBytes = totalBytes
        self.isComplete = isComplete
    }
}

/// A read-only count of the regular files under a folder and their size. It lists directories
/// and reads file attributes; it never opens, creates, modifies or follows anything. It counts
/// every regular file, so callers say "files", never "photos".
public enum FolderSizeEstimator {
    private static let cancellationCheckInterval = 500

    /// Returns nil when the root cannot be enumerated at all. Hidden entries and package
    /// contents are skipped, and symbolic links are never followed (INV-15), including a
    /// root that is itself a symbolic link.
    public static func estimate(root: URL, isCancelled: @Sendable () -> Bool = { false }) -> FolderSizeEstimate? {
        let fileManager = FileManager.default
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]

        guard let rootValues = try? root.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
              rootValues.isDirectory == true,
              rootValues.isSymbolicLink != true
        else {
            return nil
        }

        var rootFailed = false
        var sawUnreadableEntry = false
        let rootPath = root.standardizedFileURL.path
        guard let enumerator = fileManager.enumerator(
            at: root,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles, .skipsPackageDescendants],
            errorHandler: { url, _ in
                if url.standardizedFileURL.path == rootPath {
                    rootFailed = true
                } else {
                    sawUnreadableEntry = true
                }
                return true
            }
        ) else {
            return nil
        }

        var fileCount = 0
        var totalBytes: Int64 = 0
        var entriesSeen = 0
        var cancelled = false

        while let next = enumerator.nextObject() {
            if entriesSeen.isMultiple(of: cancellationCheckInterval), isCancelled() {
                cancelled = true
                break
            }
            entriesSeen += 1

            guard let url = next as? URL else {
                sawUnreadableEntry = true
                continue
            }
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else {
                sawUnreadableEntry = true
                continue
            }
            if values.isSymbolicLink == true {
                continue
            }
            guard values.isRegularFile == true else {
                continue
            }
            fileCount += 1
            totalBytes += Int64(values.fileSize ?? 0)
        }

        if rootFailed {
            return nil
        }
        return FolderSizeEstimate(
            fileCount: fileCount,
            totalBytes: totalBytes,
            isComplete: !cancelled && !sawUnreadableEntry
        )
    }
}
