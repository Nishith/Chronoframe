import Darwin
import Foundation

// MARK: - Guardian library probe (Phase 1)
//
// The I/O half of a scrub. It walks the library, hashes each media file, and emits
// raw `GuardianFileObservation`s for the pure `GuardianIntegrityClassifier` to
// judge. Keeping the walking/hashing here (and classification separate) means the
// decision logic stays pure and unit-testable.
//
// Read-only: the probe only reads. It never writes into the library.
//
// Edge cases handled here, per the Guardian design:
//   * symlinks / packages / hidden system files are skipped (MediaDiscovery,
//     safety invariant #20);
//   * an unreadable subtree marks the scan partial rather than reporting its files
//     as missing;
//   * iCloud-dataless files are recorded as `.dataless`, never corruption;
//   * a file whose size or mtime changes while it is being hashed is recorded as
//     `.changedDuringScan`, never corruption;
//   * hard links are hashed once per inode: every other name for the same inode
//     is still an observation, reusing the first name's reading, so a tracked
//     path is never reported missing because another name was seen first.

public struct GuardianLibraryProbe: Sendable {
    public struct Result: Sendable {
        public var observations: [GuardianFileObservation]
        /// True if any subtree could not be fully read; the classifier then does not
        /// treat manifest entries as missing.
        public var partialScan: Bool

        public init(observations: [GuardianFileObservation], partialScan: Bool) {
            self.observations = observations
            self.partialScan = partialScan
        }
    }

    /// Thread-safe flag the `@Sendable` directory-issue callback can set.
    private final class PartialFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var flagged = false
        func mark() { lock.lock(); flagged = true; lock.unlock() }
        var isSet: Bool { lock.lock(); defer { lock.unlock() }; return flagged }
    }

    /// Device + inode identity of a file on disk (`st_dev`, `st_ino`). Keying
    /// hard-link deduplication on both prevents a nested mount point with a
    /// colliding inode from reusing another filesystem's digest (CF-43, INV-23).
    struct FileNodeKey: Hashable, Sendable {
        var device: Int64
        var inode: UInt64
    }

    private let hasher: FileIdentityHasher
    private let fileNodeKeyProvider: @Sendable (URL) -> FileNodeKey?

    public init(hasher: FileIdentityHasher = FileIdentityHasher()) {
        self.hasher = hasher
        self.fileNodeKeyProvider = Self.defaultFileNodeKey(of:)
    }

    init(
        hasher: FileIdentityHasher = FileIdentityHasher(),
        fileNodeKeyProvider: @escaping @Sendable (URL) -> FileNodeKey?
    ) {
        self.hasher = hasher
        self.fileNodeKeyProvider = fileNodeKeyProvider
    }

    /// A probed file plus the `(st_dev, st_ino)` key used to de-duplicate hard
    /// links. `nodeKey` is nil when the file could not be stat'd.
    private struct Probed {
        var observation: GuardianFileObservation
        var nodeKey: FileNodeKey?
    }

    public func probe(
        libraryRoot: URL,
        useDropManifest: Bool = true,
        isCancelled: @Sendable () -> Bool = { false }
    ) throws -> Result {
        var observations: [GuardianFileObservation] = []
        var firstByNodeKey: [FileNodeKey: GuardianFileObservation] = [:]
        let partial = PartialFlag()
        // The chosen folder may be a link, which can't be listed as it is. Only the
        // root is followed: links found inside it are still skipped (INV-15).
        let libraryRoot = libraryRoot.resolvingSymlinksInPath()

        try MediaDiscovery.enumerateMediaFiles(
            at: libraryRoot,
            useDropManifest: useDropManifest,
            isCancelled: isCancelled,
            onDirectoryIssue: { _ in partial.mark() },
            onExcluded: { excluded in
                switch excluded.reason {
                case .cloudDataless:
                    let url = URL(fileURLWithPath: excluded.path)
                    let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
                    let fileType = attributes?[.type] as? FileAttributeType
                    if fileType == .typeRegular {
                        guard MediaLibraryRules.isSupportedMediaFile(path: excluded.path) else { return }
                        guard let key = GuardianPathNormalization.relativeKey(of: url, underRoot: libraryRoot) else {
                            partial.mark()
                            return
                        }
                        let size = (attributes?[.size] as? NSNumber)?.int64Value ?? 0
                        let mtime = (attributes?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
                        observations.append(
                            GuardianFileObservation(
                                relativePath: key,
                                size: size,
                                modificationTime: mtime,
                                digest: nil,
                                outcome: .dataless
                            )
                        )
                    } else {
                        // An evicted directory (or an entry whose type could not be read) may hide
                        // tracked files beneath it; mark the scan partial so none read as missing.
                        partial.mark()
                    }
                case .attributesUnreadable:
                    partial.mark()
                    let url = URL(fileURLWithPath: excluded.path)
                    if MediaLibraryRules.isSupportedMediaFile(path: excluded.path),
                       let key = GuardianPathNormalization.relativeKey(of: url, underRoot: libraryRoot) {
                        observations.append(
                            GuardianFileObservation(
                                relativePath: key,
                                size: 0,
                                modificationTime: 0,
                                digest: nil,
                                outcome: .unreadable
                            )
                        )
                    }
                case .hidden, .symlinkOrPackage, .skipRule, .unsupportedType, .outsideRoot:
                    break
                }
            }
        ) { path in
            let url = URL(fileURLWithPath: path)
            guard let key = GuardianPathNormalization.relativeKey(of: url, underRoot: libraryRoot) else {
                return
            }
            // A further name for an inode already read on the same device is not
            // hashed again; it takes the first name's reading (same bytes, same
            // size and modification time). The dictionary is mutated here rather
            // than passed as inout across the closure boundary.
            let nodeKey = fileNodeKeyProvider(url)
            if let nodeKey, let first = firstByNodeKey[nodeKey] {
                observations.append(
                    GuardianFileObservation(
                        relativePath: key,
                        size: first.size,
                        modificationTime: first.modificationTime,
                        digest: first.digest,
                        outcome: first.outcome
                    )
                )
                return
            }
            let probed = observe(url: url, relativeKey: key, nodeKey: nodeKey)
            if let probedKey = probed.nodeKey {
                firstByNodeKey[probedKey] = probed.observation
            }
            observations.append(probed.observation)
        }

        return Result(observations: observations, partialScan: partial.isSet)
    }

    private static func defaultFileNodeKey(of url: URL) -> FileNodeKey? {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return nil }
        return FileNodeKey(device: Int64(info.st_dev), inode: UInt64(info.st_ino))
    }

    private func observe(url: URL, relativeKey: String, nodeKey: FileNodeKey?) -> Probed {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) else {
            return Probed(
                observation: GuardianFileObservation(
                    relativePath: relativeKey,
                    size: 0,
                    modificationTime: 0,
                    digest: nil,
                    outcome: .unreadable
                ),
                nodeKey: nil
            )
        }

        let size = (attributes[.size] as? NSNumber)?.int64Value ?? 0
        let mtime = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0

        func probed(digest: String?, outcome: GuardianProbeOutcome) -> Probed {
            Probed(
                observation: GuardianFileObservation(
                    relativePath: relativeKey,
                    size: size,
                    modificationTime: mtime,
                    digest: digest,
                    outcome: outcome
                ),
                nodeKey: nodeKey
            )
        }

        if Self.isICloudDataless(url) {
            return probed(digest: nil, outcome: .dataless)
        }

        let identity: FileIdentity
        do {
            identity = try hasher.hashIdentity(at: url, knownSize: size)
        } catch {
            return probed(digest: nil, outcome: .unreadable)
        }

        // If size or mtime changed while we were hashing, the reading is untrustworthy.
        if let after = try? FileManager.default.attributesOfItem(atPath: url.path) {
            let sizeAfter = (after[.size] as? NSNumber)?.int64Value ?? size
            let mtimeAfter = (after[.modificationDate] as? Date)?.timeIntervalSince1970 ?? mtime
            if sizeAfter != size || abs(mtimeAfter - mtime) >= GuardianIntegrityClassifier.modificationTimeTolerance {
                return probed(digest: nil, outcome: .changedDuringScan)
            }
        }

        return probed(digest: identity.digest, outcome: .hashed)
    }

    /// Production iCloud-dataless check (an evicted ubiquitous item has no local
    /// bytes to hash). Mirrors the non-DEBUG path in `MediaDiscovery`; we read the
    /// resource value directly rather than through that type's `#if DEBUG`-only
    /// test provider, which does not exist in Release builds.
    private static func isICloudDataless(_ url: URL) -> Bool {
        guard
            let values = try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]),
            let status = values.ubiquitousItemDownloadingStatus
        else { return false }
        return status == .notDownloaded
    }
}
