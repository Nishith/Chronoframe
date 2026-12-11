import Foundation

/// Protected folders for Deduplicate (INV-35, working id; see the protected-folders plan C-10).
///
/// A path inside a protected folder is never a Deduplicate mutation target. This type is
/// the single matcher every layer shares (planner, free batch, session store, engine
/// guard), so they cannot disagree about what "inside" means.
///
/// Matching is lexical only: it never touches the filesystem and never resolves links.
/// It fails closed: an entry that is empty or not absolute cannot be interpreted, so the
/// whole list then protects every path.
public struct DeduplicationProtection: Sendable, Equatable {
    public static let none = DeduplicationProtection(folders: [])

    /// Absolute folder paths exactly as given. Matching is on the comparison key below.
    public let folders: [String]

    /// True when any entry is empty or not absolute: such a list cannot be interpreted, so it
    /// protects every path (fail closed). Production never builds one (C-05).
    public let protectsEverything: Bool

    /// Comparison keys of `folders`, computed once.
    private let folderKeys: [String]

    public init(folders: [String]) {
        self.folders = folders
        self.protectsEverything = folders.contains { $0.isEmpty || !$0.hasPrefix("/") }
        self.folderKeys = folders.map { DeduplicationProtection.comparisonKey($0) }
    }

    /// No folders and not `protectsEverything`.
    public var isEmpty: Bool {
        folders.isEmpty && !protectsEverything
    }

    /// True when `path` is a protected folder or lies inside one.
    public func contains(_ path: String) -> Bool {
        if protectsEverything { return true }
        // No folders: nothing is protected, and the planner asks for every candidate path.
        if folderKeys.isEmpty { return false }
        let key = DeduplicationProtection.comparisonKey(path)
        for folderKey in folderKeys {
            // "/" is the component boundary: "/lib/Album" does not protect "/lib/Album2".
            if key == folderKey || key.hasPrefix(folderKey + "/") {
                return true
            }
        }
        return false
    }

    /// The protected folder, exactly as given in `folders`, that `path` is or lies inside: the first
    /// match in list order. Nil when none matches, and for a list that protects everything because an
    /// entry could not be interpreted (there is no folder to name). Same lexical matching as `contains`.
    public func matchingFolder(for path: String) -> String? {
        if protectsEverything || folderKeys.isEmpty { return nil }
        let key = DeduplicationProtection.comparisonKey(path)
        for (index, folderKey) in folderKeys.enumerated() where key == folderKey || key.hasPrefix(folderKey + "/") {
            return folders[index]
        }
        return nil
    }

    /// Standardized path (resolves `.` and `..` lexically, drops a trailing slash), then
    /// Unicode NFC, then lowercased. Case-folding is deliberate even on case-sensitive
    /// volumes: over-protection fails closed.
    public static func comparisonKey(_ path: String) -> String {
        // `isDirectory: false` is what keeps this lexical: without it `URL(fileURLWithPath:)`
        // stats the path to decide, once per call, and the planner calls this per member.
        URL(fileURLWithPath: path, isDirectory: false).standardizedFileURL.path
            .precomposedStringWithCanonicalMapping
            .lowercased()
    }
}
