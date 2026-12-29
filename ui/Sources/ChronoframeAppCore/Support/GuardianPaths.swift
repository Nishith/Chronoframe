#if canImport(ChronoframeCore)
import ChronoframeCore
#endif
import Foundation

// MARK: - Guardian state locations (Phase 4)
//
// All Guardian state lives in Application Support, keyed by a stable library
// identity — NEVER inside the protected library. This is what lets scrub and
// mirror-read treat the library's own bytes (and its `.organize_logs`) as strictly
// read-only: Guardian's own mutable manifest, receipts, journals, and schedule
// state never touch the library folder.

public enum GuardianPaths {
    /// The per-library Guardian state directory:
    /// `…/Application Support/Chronoframe/guardian/<libraryUUID>/`.
    public static func stateDirectory(for identity: GuardianLibraryIdentity) -> URL {
        RuntimePaths.applicationSupportDirectory()
            .appendingPathComponent("guardian", isDirectory: true)
            .appendingPathComponent(identity.libraryUUID, isDirectory: true)
    }

    /// `stateDirectory(for:)` as the shipped engines and schedule files resolve it.
    /// A test run must give them a temporary directory instead: reaching this from
    /// XCTest would write into the real Application Support folder, so a debug
    /// build stops there (chronoframe-planning#131).
    public static func defaultStateDirectory(for identity: GuardianLibraryIdentity) -> URL {
        #if DEBUG
        precondition(
            NSClassFromString("XCTestCase") == nil,
            "A test resolved the real Guardian state directory. Give the engine and its schedule file a temporary one."
        )
        #endif
        return stateDirectory(for: identity)
    }

    /// The versioned trusted-digest manifest database.
    public static func manifestURL(for identity: GuardianLibraryIdentity) -> URL {
        stateDirectory(for: identity).appendingPathComponent("manifest.db")
    }

    /// Persisted next-run / last-attempted / last-succeeded scheduling state.
    public static func scheduleURL(for identity: GuardianLibraryIdentity) -> URL {
        stateDirectory(for: identity).appendingPathComponent("schedule.json")
    }

    /// Verify's own scheduling state, apart from `scheduleURL` (the hidden Guardian
    /// workspace's), so the two never overwrite each other's dates.
    public static func verifyScheduleURL(for identity: GuardianLibraryIdentity) -> URL {
        stateDirectory(for: identity).appendingPathComponent("verify_schedule.json")
    }

    /// The Verify change log ("change found" dates), beside the manifest.
    public static func verifyChangeLogURL(for identity: GuardianLibraryIdentity) -> URL {
        stateDirectory(for: identity).appendingPathComponent("verify_changes.json")
    }

    /// The lock-file location for a read-only library root. It lives in the
    /// library's Guardian state directory (Application Support), so acquiring the
    /// lock never writes into the library itself.
    public static func libraryLockFileURL(for identity: GuardianLibraryIdentity) -> URL {
        stateDirectory(for: identity).appendingPathComponent("library.lock")
    }

    /// Ensure the per-library state directory exists.
    public static func ensureStateDirectory(for identity: GuardianLibraryIdentity) throws {
        try FileManager.default.createDirectory(
            at: stateDirectory(for: identity),
            withIntermediateDirectories: true
        )
    }
}
