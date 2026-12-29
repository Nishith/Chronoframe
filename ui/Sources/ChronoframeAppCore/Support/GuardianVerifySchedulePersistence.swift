#if canImport(ChronoframeCore)
import ChronoframeCore
#endif
import Foundation

/// Verify's own next-run / last-attempted / last-succeeded file, beside the manifest:
/// `verify_schedule.json` under the library's Guardian state directory (Application
/// Support). It is separate from `schedule.json`, which the hidden Guardian workspace
/// writes for the same library identity, so the two never overwrite each other's
/// dates once Guardian is switched on.
///
/// A folder checked before this file existed carried its dates in `schedule.json`;
/// until `verify_schedule.json` is written, `load` reads those once (the next `save`
/// moves them over). A missing or unreadable file reads as a fresh state (never
/// scheduled), so a corrupt schedule can only cost a catch-up run, never data.
public struct GuardianVerifyFileSchedulePersistence: GuardianSchedulePersisting {
    private let stateDirectory: @Sendable (GuardianLibraryIdentity) -> URL

    public init() {
        self.init(stateDirectory: { GuardianPaths.defaultStateDirectory(for: $0) })
    }

    init(stateDirectory: @escaping @Sendable (GuardianLibraryIdentity) -> URL) {
        self.stateDirectory = stateDirectory
    }

    public static let fileName = "verify_schedule.json"
    /// The file Verify shared with the hidden Guardian workspace before it had its own.
    static let legacySharedFileName = "schedule.json"

    public func load(for identity: GuardianLibraryIdentity) -> GuardianScheduleState {
        let directory = stateDirectory(identity)
        let own = directory.appendingPathComponent(Self.fileName)
        if FileManager.default.fileExists(atPath: own.path) {
            return Self.read(own) ?? GuardianScheduleState()
        }
        return Self.read(directory.appendingPathComponent(Self.legacySharedFileName)) ?? GuardianScheduleState()
    }

    public func save(_ state: GuardianScheduleState, for identity: GuardianLibraryIdentity) {
        let directory = stateDirectory(identity)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard let data = try? Self.encoder.encode(state) else { return }
        try? data.write(to: directory.appendingPathComponent(Self.fileName), options: .atomic)
    }

    private static func read(_ url: URL) -> GuardianScheduleState? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? decoder.decode(GuardianScheduleState.self, from: data)
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}
