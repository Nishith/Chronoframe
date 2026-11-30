#if canImport(ChronoframeCore)
import ChronoframeCore
#endif
import Foundation

/// Whether a destination's copy queue still reads from a staging folder.
public enum PhotosStagingReference: Equatable, Sendable {
    /// A pending copy job names a file inside the folder: the copy needs it.
    case referenced
    /// The queue was read (or provably does not exist) and no pending job names the folder.
    case unreferenced
    /// The destination or its queue could not be read, so nothing is proven.
    case undetermined
}

/// Answers "does an unfinished copy still read from this staging folder?"
/// for launch cleanup. Pending jobs in the destination's `.organize_cache.db`
/// carry their source path, and a Photos import's source is its staging
/// folder, so a pending job under the folder means a resume needs it.
public protocol PhotosStagingReferenceChecking: Sendable {
    func reference(toStagingDirectory stagingDirectory: URL, destinationPath: String) -> PhotosStagingReference
}

/// Reads the destination's copy queue without writing anything: the same
/// read-only open the run preflight uses to count pending jobs, which takes no
/// destination lease because it mutates nothing. Anything it cannot read is
/// `.undetermined`, never "nothing pending": an unmounted or unreachable
/// destination, a denied path, an unreadable database.
public struct PendingCopyJobStagingReferenceChecker: PhotosStagingReferenceChecking {
    private let presenceChecker: any FilesystemPresenceChecking

    public init(presenceChecker: any FilesystemPresenceChecking = POSIXFilesystemPresenceChecker()) {
        self.presenceChecker = presenceChecker
    }

    private struct FoundReference: Error {}

    public func reference(toStagingDirectory stagingDirectory: URL, destinationPath: String) -> PhotosStagingReference {
        guard !destinationPath.isEmpty else { return .undetermined }
        let root = URL(fileURLWithPath: destinationPath, isDirectory: true)
        // A destination root that is not there may be an unmounted volume.
        guard presenceChecker.presence(at: root.path) == .exists else { return .undetermined }

        let databaseURL = root.appendingPathComponent(EngineArtifactLayout.chronoframeDefault.queueDatabaseFilename)
        switch presenceChecker.presence(at: databaseURL.path) {
        case .inaccessible:
            return .undetermined
        case .missing:
            // The run preflight reads a missing queue as zero pending jobs, so
            // there is no copy to resume from this destination.
            return .unreferenced
        case .exists:
            break
        }

        guard let database = try? OrganizerDatabase(url: databaseURL, readOnly: true) else { return .undetermined }
        defer { database.close() }

        // Job paths are whatever string the run was given as its source, so
        // match both the folder as named and with symlinks (/var) resolved.
        let prefixes = Set([
            stagingDirectory.standardizedFileURL.path,
            stagingDirectory.resolvingSymlinksInPath().standardizedFileURL.path
        ]).map { $0.hasSuffix("/") ? $0 : $0 + "/" }

        do {
            try database.enumerateQueuedJobBatches(status: .pending) { batch in
                if batch.contains(where: { job in prefixes.contains(where: job.sourcePath.hasPrefix) }) {
                    throw FoundReference()
                }
            }
        } catch is FoundReference {
            return .referenced
        } catch {
            return .undetermined
        }
        return .unreferenced
    }
}
