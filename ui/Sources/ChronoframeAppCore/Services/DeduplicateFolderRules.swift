#if canImport(ChronoframeCore)
import ChronoframeCore
#endif
import Darwin
import Foundation

// MARK: - Deduplicate folder rules
//
// The folders a person has marked as protected for one dedupe root (INV-35, working id).
// Paths are stored relative to the root, and the file is keyed by the root's identity (volume
// UUID and inode, see `DeduplicateFolderRulesFileStore`), so a renamed or remounted root keeps its rules.
// This is app-side state under Application Support, never a record inside the root.

public struct DeduplicateFolderRules: Codable, Equatable, Sendable {
    public static let version = 1

    public var version: Int
    /// Standardized dedupe root when saved.
    public var folderPath: String
    /// "Albums/Best Of": no leading "/", no "." or ".." component, sorted.
    public var protectedRelativePaths: [String]
    /// Stage 2. Decoded with a default so a file written before it existed still loads.
    public var preferredRelativePaths: [String]
    public var savedAt: Date

    public init(
        version: Int = DeduplicateFolderRules.version,
        folderPath: String,
        protectedRelativePaths: [String] = [],
        preferredRelativePaths: [String] = [],
        savedAt: Date
    ) {
        self.version = version
        self.folderPath = folderPath
        self.protectedRelativePaths = protectedRelativePaths
        self.preferredRelativePaths = preferredRelativePaths
        self.savedAt = savedAt
    }

    private enum CodingKeys: String, CodingKey {
        case version
        case folderPath
        case protectedRelativePaths
        case preferredRelativePaths
        case savedAt
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.version = try container.decode(Int.self, forKey: .version)
        self.folderPath = try container.decode(String.self, forKey: .folderPath)
        self.protectedRelativePaths = try container.decode([String].self, forKey: .protectedRelativePaths)
        self.preferredRelativePaths = try container.decodeIfPresent([String].self, forKey: .preferredRelativePaths) ?? []
        self.savedAt = try container.decode(Date.self, forKey: .savedAt)
    }

    /// Both lists are empty.
    public var isEmpty: Bool {
        protectedRelativePaths.isEmpty && preferredRelativePaths.isEmpty
    }
}

public enum DeduplicateFolderRulesLoad: Equatable, Sendable {
    case none
    case loaded(DeduplicateFolderRules)
    /// The file exists but cannot be used. Never treated as "no rules".
    case unreadable
    /// The Deduplicate folder itself cannot be checked (drive unplugged, no access), so whether it
    /// has a list cannot be told. Still a block, but nothing on disk is known to be broken.
    case rootUnreachable
}

// MARK: - Resolution

public struct ResolvedDeduplicateFolderRules: Equatable, Sendable {
    /// Absolute, standardized paths. A listed folder that is missing or unavailable is still included.
    public var protectedFolders: [String]
    /// Stage 2: absolute, standardized, existing.
    public var preferredFolders: [String]
    public var problems: [DeduplicateFolderRulesProblem]

    public init(
        protectedFolders: [String],
        preferredFolders: [String],
        problems: [DeduplicateFolderRulesProblem]
    ) {
        self.protectedFolders = protectedFolders
        self.preferredFolders = preferredFolders
        self.problems = problems
    }
}

public enum DeduplicateFolderRulesProblem: Equatable, Sendable {
    /// The file exists but cannot be used.
    case unreadable
    /// The folder cannot be reached, so its list cannot be read. Waiting or choosing the folder
    /// again fixes it; starting a new list does not.
    case rootUnreachable
    case protectedFolderMissing(relativePath: String)
    /// The folder's presence could not be checked (never read as missing).
    case protectedFolderUnavailable(relativePath: String)
}

public enum DeduplicateFolderRulesResolver {
    public static func resolve(
        _ load: DeduplicateFolderRulesLoad,
        root: String,
        presence: FilesystemPresenceChecking = POSIXFilesystemPresenceChecker()
    ) -> ResolvedDeduplicateFolderRules {
        switch load {
        case .none:
            return ResolvedDeduplicateFolderRules(protectedFolders: [], preferredFolders: [], problems: [])
        case .unreadable:
            return ResolvedDeduplicateFolderRules(protectedFolders: [], preferredFolders: [], problems: [.unreadable])
        case .rootUnreachable:
            return ResolvedDeduplicateFolderRules(protectedFolders: [], preferredFolders: [], problems: [.rootUnreachable])
        case .loaded(let rules):
            let rootURL = URL(fileURLWithPath: root).standardizedFileURL
            var protectedFolders: [String] = []
            var problems: [DeduplicateFolderRulesProblem] = []
            for relativePath in rules.protectedRelativePaths {
                let absolutePath = absolutePath(of: relativePath, under: rootURL)
                protectedFolders.append(absolutePath)
                switch protectedFolderPresence(of: relativePath, under: rootURL, presence: presence) {
                case .exists:
                    break
                case .missing:
                    problems.append(.protectedFolderMissing(relativePath: relativePath))
                case .inaccessible:
                    problems.append(.protectedFolderUnavailable(relativePath: relativePath))
                }
            }
            var preferredFolders: [String] = []
            for relativePath in rules.preferredRelativePaths {
                let absolutePath = absolutePath(of: relativePath, under: rootURL)
                if presence.presence(at: absolutePath) == .exists {
                    preferredFolders.append(absolutePath)
                }
            }
            return ResolvedDeduplicateFolderRules(
                protectedFolders: protectedFolders,
                preferredFolders: preferredFolders,
                problems: problems
            )
        }
    }

    /// A protected folder is there only when every step down from the root is a real folder. The
    /// scan does not follow links (INV-15), so photos behind a link are listed under another path
    /// and nothing at this one would protect them (INV-35).
    private static func protectedFolderPresence(
        of relativePath: String,
        under rootURL: URL,
        presence: FilesystemPresenceChecking
    ) -> FilesystemPresence {
        let found = presence.presence(at: absolutePath(of: relativePath, under: rootURL))
        guard found == .exists else { return found }
        var step = rootURL
        for component in relativePath.split(separator: "/") {
            step.appendPathComponent(String(component))
            var status = stat()
            guard lstat(step.path, &status) == 0 else {
                return errno == ENOENT || errno == ENOTDIR ? .missing : .inaccessible
            }
            guard (status.st_mode & S_IFMT) == S_IFDIR else { return .missing }
        }
        return .exists
    }

    private static func absolutePath(of relativePath: String, under rootURL: URL) -> String {
        rootURL.appendingPathComponent(relativePath).standardizedFileURL.path
    }
}

// MARK: - Editing

public enum DeduplicateFolderRulesError: Error, Equatable, Sendable {
    case notAFolder
    case isALink
    case outsideRoot
    case isTheRoot
    case alreadyProtected
}

public extension DeduplicateFolderRules {
    /// Adds `candidate` to the protected list. Validation order: a real directory, not a
    /// symbolic link (Chronoframe never follows links to decide what to protect, INV-15),
    /// strictly inside `root` by `DeduplicationProtection.comparisonKey`, not already covered
    /// by an existing entry. Entries the new folder covers are replaced by it. The relative
    /// path keeps the candidate's own spelling and normalization form.
    mutating func addProtectedFolder(_ candidate: URL, root: String, now: Date) throws {
        let candidateURL = candidate.standardizedFileURL
        let candidatePath = candidateURL.path

        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: candidatePath, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw DeduplicateFolderRulesError.notAFolder
        }
        var status = stat()
        guard lstat(candidatePath, &status) == 0 else {
            throw DeduplicateFolderRulesError.notAFolder
        }
        if (status.st_mode & S_IFMT) == S_IFLNK {
            throw DeduplicateFolderRulesError.isALink
        }

        let rootURL = URL(fileURLWithPath: root).standardizedFileURL
        let rootKey = DeduplicationProtection.comparisonKey(rootURL.path)
        let candidateKey = DeduplicationProtection.comparisonKey(candidatePath)
        if candidateKey == rootKey {
            throw DeduplicateFolderRulesError.isTheRoot
        }
        let rootPrefix = rootKey.hasSuffix("/") ? rootKey : rootKey + "/"
        guard candidateKey.hasPrefix(rootPrefix) else {
            throw DeduplicateFolderRulesError.outsideRoot
        }

        // Component counts survive case folding and normalization, so the candidate's own
        // spelling of the part below the root is kept as given.
        let rootComponentCount = rootURL.pathComponents.count
        let relativeComponents = candidateURL.pathComponents.dropFirst(rootComponentCount)
        let relativePath = relativeComponents.joined(separator: "/")
        guard !relativePath.isEmpty else {
            throw DeduplicateFolderRulesError.isTheRoot
        }

        var covered = false
        var kept: [String] = []
        for existing in protectedRelativePaths {
            let existingKey = DeduplicationProtection.comparisonKey(
                rootURL.appendingPathComponent(existing).path
            )
            if candidateKey == existingKey || candidateKey.hasPrefix(existingKey + "/") {
                covered = true
            }
            if existingKey.hasPrefix(candidateKey + "/") {
                continue
            }
            kept.append(existing)
        }
        if covered {
            throw DeduplicateFolderRulesError.alreadyProtected
        }

        kept.append(relativePath)
        protectedRelativePaths = kept.sorted()
        savedAt = now
    }

    mutating func removeProtectedFolder(relativePath: String, now: Date) {
        let remaining = protectedRelativePaths.filter { $0 != relativePath }
        guard remaining.count != protectedRelativePaths.count else { return }
        protectedRelativePaths = remaining.sorted()
        savedAt = now
    }
}
