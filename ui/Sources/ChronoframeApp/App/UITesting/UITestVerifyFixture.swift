#if CHRONOFRAME_UI_FIXTURES
#if canImport(ChronoframeAppCore)
import ChronoframeAppCore
#endif
#if canImport(ChronoframeCore)
import ChronoframeCore
#endif
import Foundation

/// Verify after a check of a tracked folder that found one of every kind of row:
/// changed, missing, couldn't check and not tracked. Nothing here reads a folder or
/// writes Application Support: a canned engine serves the outcome and the schedule
/// is kept in memory. Dates are fixed so screenshots match from run to run.
enum UITestVerifyFixture {
    static let libraryPath = "/Volumes/Archive/Chronoframe Library"
    static let identity = GuardianLibraryIdentity(libraryUUID: "ui-test-verify-findings")

    // Daytime across US time zones, so the times read naturally in screenshots.
    /// 2026-12-14 17:30 UTC.
    static let checkedAt = Date(timeIntervalSince1970: 1_797_269_400)
    /// 2026-12-07 17:00 UTC: the previous check, when every tracked file matched.
    static let lastVerifiedAt = Date(timeIntervalSince1970: 1_796_662_800)
    /// 2026-12-11 18:20 UTC: when an earlier check first noticed the changes.
    static let firstFoundAt = Date(timeIntervalSince1970: 1_797_013_200)
    /// 2026-11-02 08:00 UTC: when the folder was first recorded.
    static let trackedAt = Date(timeIntervalSince1970: 1_793_606_400)

    static let unchangedCount = 46

    @MainActor
    static func makeStore() -> GuardianVerifyStore {
        let store = GuardianVerifyStore(
            engine: Engine(outcome: outcome()),
            schedulePersistence: InMemorySchedule()
        )
        store.configure(
            libraryIdentity: identity,
            libraryURL: URL(fileURLWithPath: libraryPath, isDirectory: true)
        )
        return store
    }

    static func outcome() -> GuardianVerifyOutcome {
        let pending = GuardianTrustState.changedPendingReview
        var findings: [GuardianIntegrityFinding] = (1...unchangedCount).map { index in
            finding(String(format: "2024/06/2024-06-15_%03d.JPG", index), .verified, .trusted)
        }
        findings += [
            finding("2024/06/2024-06-14_003.JPG", .corrupt, pending),
            finding("2024/07/2024-07-21_012.HEIC", .modified, pending),
            finding("2023/12/2023-12-24_011.HEIC", .missing, pending),
            finding("2024/08/2024-08-02_004.MOV", .dataless, .trusted),
            finding("2024/08/2024-08-02_005.JPG", .unreadable, .trusted),
            finding("2024/11/2024-11-30_001.JPG", .new, .unprotected),
            finding("2024/11/2024-11-30_002.JPG", .new, .unprotected),
        ]

        var manifest: [String: GuardianManifestEntry] = [:]
        for item in findings where item.status != .new {
            manifest[item.relativePath] = GuardianManifestEntry(
                relativePath: item.relativePath,
                size: 4_200_000,
                modificationTime: trackedAt.timeIntervalSince1970,
                digest: "fixture-\(item.relativePath)",
                trustState: item.trustState,
                firstObservedAt: trackedAt,
                lastVerifiedAt: lastVerifiedAt
            )
        }

        let report = GuardianIntegrityReport(
            generatedAt: checkedAt,
            libraryRoot: libraryPath,
            findings: findings
        )
        let changeLog = GuardianVerifyChangeLog().updated(report: report, manifest: manifest, now: firstFoundAt)
        let built = GuardianVerifyReportBuilder.build(report: report, manifest: manifest, changeLog: changeLog)
        return GuardianVerifyOutcome(
            report: report,
            summary: built.summary,
            rows: built.rows,
            baseline: GuardianVerifyBaseline.plan(report: report, manifest: manifest),
            receiptMatchCount: 0
        )
    }

    private static func finding(
        _ path: String,
        _ status: GuardianIntegrityStatus,
        _ trust: GuardianTrustState
    ) -> GuardianIntegrityFinding {
        let recorded = FileIdentity(size: 4_200_000, digest: "fixture-\(path)")
        let observed: FileIdentity?
        switch status {
        case .verified, .new: observed = recorded
        case .corrupt, .modified: observed = FileIdentity(size: 4_200_000, digest: "fixture-changed-\(path)")
        default: observed = nil
        }
        return GuardianIntegrityFinding(
            relativePath: path,
            status: status,
            trustState: trust,
            expectedIdentity: status == .new ? nil : recorded,
            observedIdentity: observed,
            observedModificationTime: observed == nil ? nil : trackedAt.timeIntervalSince1970
        )
    }

    private final class Engine: GuardianVerifyEngine, @unchecked Sendable {
        let outcome: GuardianVerifyOutcome
        init(outcome: GuardianVerifyOutcome) { self.outcome = outcome }

        func verify(
            libraryURL: URL,
            libraryIdentity: GuardianLibraryIdentity,
            isCancelled: @escaping @Sendable () -> Bool
        ) async throws -> GuardianVerifyOutcome { outcome }

        func startTracking(
            libraryURL: URL,
            outcome: GuardianVerifyOutcome,
            libraryIdentity: GuardianLibraryIdentity
        ) async throws -> GuardianVerifyTrackingResult {
            GuardianVerifyTrackingResult(
                trackedFromReceipts: 0,
                trackedAsToday: outcome.baseline.startTrackingPaths.count,
                heldForReview: 0,
                trackedAt: UITestVerifyFixture.checkedAt
            )
        }

        func markExpected(
            relativePaths: Set<String>,
            outcome: GuardianVerifyOutcome,
            libraryIdentity: GuardianLibraryIdentity
        ) async throws {}
    }

    private final class InMemorySchedule: GuardianSchedulePersisting, @unchecked Sendable {
        private var states: [String: GuardianScheduleState] = [:]
        func load(for identity: GuardianLibraryIdentity) -> GuardianScheduleState {
            states[identity.libraryUUID] ?? GuardianScheduleState()
        }
        func save(_ state: GuardianScheduleState, for identity: GuardianLibraryIdentity) {
            states[identity.libraryUUID] = state
        }
    }
}
#endif
