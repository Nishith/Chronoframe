#if canImport(ChronoframeCore)
import ChronoframeCore
#endif
import Foundation

/// What has become of a saved folder, once its bookmark has been resolved.
///
/// One definition of the cases each entry point has to handle. A bookmark follows its folder, so
/// "it resolved" alone says nothing about where it now is (chronoframe-planning#165, gap D).
public enum SavedFolderCondition: Equatable, Sendable {
    /// The folder is where it was saved.
    case present
    /// Nothing is there any more.
    case missing
    /// It was on a drive or share that isn't connected.
    case volumeGone
    /// The bookmark followed it into a Trash. A folder chosen from a Trash is not this.
    case inTrash(path: String)
    /// It overlaps the destination, so it can't be organized from (INV-21).
    case overlapsDestination
    /// The bookmark followed it to another place or name.
    case moved(to: String)
    /// The saved path now leads to the folder through a symbolic link.
    case reachedThroughLink(target: String)
    /// It may be there, but the app has no access to it.
    case noSecurityScope

    /// What was seen on disk. Gathering it and deciding are separate, so the decision is pure.
    public struct Observation: Equatable, Sendable {
        public var savedPath: String
        /// Where the bookmark leads; nil when it did not resolve.
        public var resolvedPath: String?
        /// Presence of where the bookmark leads, or of the saved path when it did not resolve.
        public var presence: FilesystemPresence
        /// False when what is there is not a folder.
        public var isFolder: Bool
        /// False only for a path on a volume that isn't mounted.
        public var volumeIsMounted: Bool
        /// Whether the saved path goes through a symbolic link.
        public var savedPathHasLink: Bool
        /// Whether the saved path and the resolved one name the same place, links followed.
        public var isSamePlace: Bool
        public var overlapsDestination: Bool
        /// nil when no scope was asked for.
        public var scopeStarted: Bool?

        public init(
            savedPath: String,
            resolvedPath: String?,
            presence: FilesystemPresence = .exists,
            isFolder: Bool = true,
            volumeIsMounted: Bool = true,
            savedPathHasLink: Bool = false,
            isSamePlace: Bool = true,
            overlapsDestination: Bool = false,
            scopeStarted: Bool? = nil
        ) {
            self.savedPath = savedPath
            self.resolvedPath = resolvedPath
            self.presence = presence
            self.isFolder = isFolder
            self.volumeIsMounted = volumeIsMounted
            self.savedPathHasLink = savedPathHasLink
            self.isSamePlace = isSamePlace
            self.overlapsDestination = overlapsDestination
            self.scopeStarted = scopeStarted
        }

        /// Looks at the disk. Changes nothing and mounts nothing.
        public static func looking(
            savedPath: String,
            resolvedPath: String?,
            destinationPath: String? = nil,
            scopeStarted: Bool? = nil,
            presenceChecker: any FilesystemPresenceChecking = POSIXFilesystemPresenceChecker()
        ) -> Observation {
            let path = resolvedPath ?? savedPath
            let destination = destinationPath?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return Observation(
                savedPath: savedPath,
                resolvedPath: resolvedPath,
                presence: presenceChecker.presence(at: path),
                isFolder: !isSomethingElse(path),
                volumeIsMounted: volumeRoot(of: path).map { presenceChecker.presence(at: $0) != .missing } ?? true,
                savedPathHasLink: hasLink(savedPath),
                isSamePlace: canonical(savedPath) == canonical(path),
                overlapsDestination: !destination.isEmpty
                    && SourceDestinationDisjointness.conflict(sourcePath: path, destinationPath: destination) != nil,
                scopeStarted: scopeStarted
            )
        }

        /// "/Volumes/Name" for a path on a mounted or ejected volume, nil otherwise.
        static func volumeRoot(of path: String) -> String? {
            let parts = URL(fileURLWithPath: path).standardizedFileURL.pathComponents
            guard parts.count > 2, parts[1] == "Volumes" else { return nil }
            return "/Volumes/" + parts[2]
        }

        /// Whether something that isn't a folder, links followed, is at `path`.
        private static func isSomethingElse(_ path: String) -> Bool {
            var isDirectory: ObjCBool = false
            return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && !isDirectory.boolValue
        }

        private static func canonical(_ path: String) -> String {
            URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
                .precomposedStringWithCanonicalMapping
        }

        private static func hasLink(_ path: String) -> Bool {
            let url = URL(fileURLWithPath: path).standardizedFileURL
            return url.resolvingSymlinksInPath().path != url.path
        }
    }

    /// The most serious thing that is true of the folder. A folder that can't be looked at is
    /// never called missing (INV-30).
    public init(_ observation: Observation) {
        let path = observation.resolvedPath ?? observation.savedPath
        if observation.resolvedPath == nil || observation.presence != .exists || !observation.isFolder {
            if !observation.volumeIsMounted {
                self = .volumeGone
            } else if observation.presence == .missing || !observation.isFolder {
                self = .missing
            } else {
                self = .noSecurityScope
            }
        } else if Self.isInTrash(path), !Self.isInTrash(observation.savedPath) {
            self = .inTrash(path: path)
        } else if observation.overlapsDestination {
            self = .overlapsDestination
        } else if !observation.isSamePlace {
            self = .moved(to: path)
        } else if observation.savedPathHasLink {
            self = .reachedThroughLink(target: URL(fileURLWithPath: path).resolvingSymlinksInPath().path)
        } else if observation.scopeStarted == false {
            self = .noSecurityScope
        } else {
            self = .present
        }
    }

    /// The person's `~/.Trash` or a volume's `.Trashes`, by path component.
    public static func isInTrash(_ path: String) -> Bool {
        URL(fileURLWithPath: path).pathComponents.contains { $0 == ".Trash" || $0 == ".Trashes" }
    }
}
