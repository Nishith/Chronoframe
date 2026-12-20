#if canImport(ChronoframeCore)
import ChronoframeCore
#endif
import CryptoKit
import Darwin
import Foundation

// MARK: - Deduplicate folder rules persistence
//
// One small JSON file per dedupe root under Application Support, never inside the root.
// The file is keyed by the root's identity (volume UUID plus the folder's inode), so a root
// that is renamed or remounted under another name keeps its rules (D-PRF-135). A root whose
// identity cannot be read falls back to a key made from its path, and files written by earlier
// builds (path-keyed) are still found and move to the identity key on first load.
// Unlike the saved-review store, a file that exists but cannot be used is reported as
// `.unreadable` (or `.rootUnreachable` when the root itself cannot be checked), never as
// "no rules": the fallback for a protection list is to protect
// more, never to protect nothing (D-PRF-13).

public protocol DeduplicateFolderRulesStoring: Sendable {
    func load(folderPath: String) -> DeduplicateFolderRulesLoad
    /// An empty value removes the file.
    func save(_ rules: DeduplicateFolderRules) throws
    func remove(folderPath: String)
}

public struct DeduplicateFolderRulesFileStore: DeduplicateFolderRulesStoring {
    private let directory: URL

    public static func defaultDirectory() -> URL {
        // Unit tests construct stores with the default directory. Give each one a private
        // temporary directory so a test run never reads or writes the user's real rules.
        if NSClassFromString("XCTestCase") != nil {
            return FileManager.default.temporaryDirectory
                .appendingPathComponent("chronoframe-dedupe-folder-rules-tests", isDirectory: true)
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
        }
        return RuntimePaths.applicationSupportDirectory()
            .appendingPathComponent("dedupe_folder_rules", isDirectory: true)
    }

    public init(directory: URL = DeduplicateFolderRulesFileStore.defaultDirectory()) {
        self.directory = directory
    }

    private enum RootIdentityLookup {
        case identity(String)
        case volumeHasNoUUID
        case rootUnavailable
    }

    /// Opaque key for the root's identity, or nil when the root cannot be examined (not mounted,
    /// no scope, or a volume without a UUID). Stable across a rename of the folder or its volume.
    public static func folderIdentityKey(for folderPath: String) -> String? {
        guard case let .identity(key) = lookupRootIdentity(for: folderPath) else { return nil }
        return key
    }

    private static func lookupRootIdentity(for folderPath: String) -> RootIdentityLookup {
        let url = URL(fileURLWithPath: folderPath, isDirectory: true)
        var status = stat()
        guard stat(url.path, &status) == 0, (status.st_mode & S_IFMT) == S_IFDIR else {
            return .rootUnavailable
        }
        let values: URLResourceValues
        do {
            values = try url.resourceValues(forKeys: [.volumeUUIDStringKey])
        } catch {
            return .rootUnavailable
        }
        guard let uuid = values.volumeUUIDString, !uuid.isEmpty else {
            return .volumeHasNoUUID
        }
        let identity = "\(uuid)|\(status.st_ino)"
        let hash = SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
        return .identity(hash)
    }

    public func load(folderPath: String) -> DeduplicateFolderRulesLoad {
        let lookup = Self.lookupRootIdentity(for: folderPath)
        let identityURL: URL?
        switch lookup {
        case let .identity(key):
            let url = directory.appendingPathComponent("id-\(key)").appendingPathExtension("json")
            let result = Self.followingTheRoot(read(url), folderPath: folderPath)
            if result != .none { return result }
            identityURL = url
        case .volumeHasNoUUID, .rootUnavailable:
            identityURL = nil
        }

        // No identity-keyed file matched: check the legacy path-keyed file (for earlier builds
        // or volumes without a UUID).
        let legacyURL = pathFileURL(forFolderPath: folderPath)
        let legacy = Self.followingTheRoot(read(legacyURL), folderPath: folderPath)
        if let identityURL, case .loaded(let rules) = legacy {
            // Move it to the identity key so a later rename keeps it. Only retire the old file
            // once the new one is written; if that fails the old one keeps protecting.
            if (try? write(rules, to: identityURL)) != nil {
                try? FileManager.default.removeItem(at: legacyURL)
            }
        }
        if legacy != .none {
            return legacy
        }

        // INV-35 (CF-21): When the root cannot be examined (unmounted volume, EACCES, closed
        // sandbox scope) and identity-keyed rules exist (or the rules directory itself cannot be
        // inspected), we cannot prove this root has no protected folders — fail closed. Reported
        // as `.rootUnreachable`, not `.unreadable`: the file found may belong to another library,
        // and "start a new list" cannot fix an unplugged drive.
        if case .rootUnavailable = lookup, mayContainIdentityKeyedRules() {
            return .rootUnreachable
        }
        return .none
    }

    private func mayContainIdentityKeyedRules() -> Bool {
        switch POSIXFilesystemPresenceChecker().presence(at: directory.path) {
        case .missing:
            return false
        case .inaccessible:
            return true
        case .exists:
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else {
                return true
            }
            return names.contains { $0.hasPrefix("id-") && $0.hasSuffix(".json") }
        }
    }

    public func save(_ rules: DeduplicateFolderRules) throws {
        guard !rules.isEmpty else {
            remove(folderPath: rules.folderPath)
            return
        }
        if let identityURL = identityFileURL(forFolderPath: rules.folderPath) {
            try write(rules, to: identityURL)
            try? FileManager.default.removeItem(at: pathFileURL(forFolderPath: rules.folderPath))
        } else {
            try write(rules, to: pathFileURL(forFolderPath: rules.folderPath))
        }
    }

    public func remove(folderPath: String) {
        if let identityURL = identityFileURL(forFolderPath: folderPath) {
            try? FileManager.default.removeItem(at: identityURL)
        }
        try? FileManager.default.removeItem(at: pathFileURL(forFolderPath: folderPath))
    }

    /// Same lstat primitive as recovery: only "no such file" is `.none`; a file that cannot
    /// be checked is never read as absent.
    private func read(_ url: URL) -> DeduplicateFolderRulesLoad {
        switch POSIXFilesystemPresenceChecker().presence(at: url.path) {
        case .missing:
            return .none
        case .inaccessible:
            return .unreadable
        case .exists:
            break
        }
        guard
            let data = try? Data(contentsOf: url),
            let rules = try? Self.makeDecoder().decode(DeduplicateFolderRules.self, from: data),
            rules.version == DeduplicateFolderRules.version
        else {
            return .unreadable
        }
        return .loaded(rules)
    }

    private func write(_ rules: DeduplicateFolderRules, to url: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try Self.makeEncoder().encode(rules)
        try data.write(to: url, options: .atomic)
    }

    /// The saved `folderPath` is where the root was when the list was written; after a rename it
    /// is stale. Rules always carry the root's current path so the next save stays with it.
    private static func followingTheRoot(
        _ load: DeduplicateFolderRulesLoad,
        folderPath: String
    ) -> DeduplicateFolderRulesLoad {
        guard case .loaded(var rules) = load else { return load }
        rules.folderPath = folderPath
        return .loaded(rules)
    }

    private func identityFileURL(forFolderPath folderPath: String) -> URL? {
        guard let key = Self.folderIdentityKey(for: folderPath) else { return nil }
        return directory.appendingPathComponent("id-\(key)").appendingPathExtension("json")
    }

    private func pathFileURL(forFolderPath folderPath: String) -> URL {
        directory
            .appendingPathComponent(DeduplicateReviewKeys.folderKey(for: folderPath))
            .appendingPathExtension("json")
    }

    private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        return encoder
    }

    private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
