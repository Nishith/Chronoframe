#if canImport(ChronoframeCore)
import ChronoframeCore
#endif
import Foundation

// MARK: - Deduplicate folder rules persistence
//
// One small JSON file per dedupe root under Application Support, never inside the root.
// Unlike the saved-review store, a file that exists but cannot be used is reported as
// `.unreadable`, never as "no rules": the fallback for a protection list is to protect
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

    public func load(folderPath: String) -> DeduplicateFolderRulesLoad {
        let url = fileURL(forFolderPath: folderPath)
        // Same lstat primitive as recovery: only "no such file" is `.none`; a file that cannot
        // be checked is never read as absent.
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

    public func save(_ rules: DeduplicateFolderRules) throws {
        guard !rules.isEmpty else {
            remove(folderPath: rules.folderPath)
            return
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try Self.makeEncoder().encode(rules)
        try data.write(to: fileURL(forFolderPath: rules.folderPath), options: .atomic)
    }

    public func remove(folderPath: String) {
        try? FileManager.default.removeItem(at: fileURL(forFolderPath: folderPath))
    }

    private func fileURL(forFolderPath folderPath: String) -> URL {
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
