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
/// A missing or unreadable file reads as a fresh state (never
/// scheduled), so a corrupt schedule can only cost a catch-up run, never data.
public struct GuardianVerifyFileSchedulePersistence: GuardianSchedulePersisting {
    private let stateDirectory: @Sendable (GuardianLibraryIdentity) -> URL

    public init() {
        self.init(stateDirectory: { GuardianPaths.stateDirectory(for: $0) })
    }

    init(stateDirectory: @escaping @Sendable (GuardianLibraryIdentity) -> URL) {
        self.stateDirectory = stateDirectory
    }

    public static let fileName = "verify_schedule.json"

    public func load(for identity: GuardianLibraryIdentity) -> GuardianScheduleState {
        let own = stateDirectory(identity).appendingPathComponent(Self.fileName)
        return Self.read(own) ?? GuardianScheduleState()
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
