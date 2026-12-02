#if canImport(ChronoframeCore)
import ChronoframeCore
#endif
import Foundation

// MARK: - Verify engine seam
//
// The AppCore boundary between the Verify store and the pure Core Guardian pieces
// (probe, classifier, updater, baseline planner, report builder). Verify is
// scrub-only: it reads the checked folder and writes only Application Support
// state. See `SwiftGuardianVerifyEngine`.

/// One finished check: the immutable report plus everything the workspace shows.
public struct GuardianVerifyOutcome: Equatable, Sendable {
    public let report: GuardianIntegrityReport
    public let summary: GuardianVerifySummary
    public let rows: [GuardianVerifyRow]
    public let baseline: GuardianVerifyBaselinePlan
    /// `startTrackingPaths` whose identity equals receipt provenance.
    public let receiptMatchCount: Int

    public init(
        report: GuardianIntegrityReport,
        summary: GuardianVerifySummary,
        rows: [GuardianVerifyRow],
        baseline: GuardianVerifyBaselinePlan,
        receiptMatchCount: Int
    ) {
        self.report = report
        self.summary = summary
        self.rows = rows
        self.baseline = baseline
        self.receiptMatchCount = receiptMatchCount
    }
}

public struct GuardianVerifyTrackingResult: Equatable, Sendable {
    public let trackedFromReceipts: Int
    public let trackedAsToday: Int
    public let heldForReview: Int
    public let trackedAt: Date

    public init(trackedFromReceipts: Int, trackedAsToday: Int, heldForReview: Int, trackedAt: Date) {
        self.trackedFromReceipts = trackedFromReceipts
        self.trackedAsToday = trackedAsToday
        self.heldForReview = heldForReview
        self.trackedAt = trackedAt
    }
}

public enum GuardianVerifyEngineError: LocalizedError, Equatable {
    /// Tracking refused after a partial scan.
    case incompleteScan
    case nothingToTrack
    /// Any I/O or store failure; never raw text.
    case failed

    public var errorDescription: String? {
        switch self {
        case .incompleteScan:
            return CoreL10n.text("Some folders couldn't be read, so Chronoframe didn't start tracking. Check that Chronoframe can open the whole folder and try again. Nothing was changed.")
        case .nothingToTrack:
            return CoreL10n.text("Every file in this folder is already tracked or waiting for your review. Nothing was changed.")
        case .failed:
            return CoreL10n.text("Chronoframe couldn't finish checking this folder. Your files were not changed.")
        }
    }
}

public protocol GuardianVerifyEngine: Sendable {
    func verify(
        libraryURL: URL,
        libraryIdentity: GuardianLibraryIdentity,
        isCancelled: @escaping @Sendable () -> Bool
    ) async throws -> GuardianVerifyOutcome

    func startTracking(
        libraryURL: URL,
        outcome: GuardianVerifyOutcome,
        libraryIdentity: GuardianLibraryIdentity
    ) async throws -> GuardianVerifyTrackingResult

    func markExpected(
        relativePaths: Set<String>,
        outcome: GuardianVerifyOutcome,
        libraryIdentity: GuardianLibraryIdentity
    ) async throws
}
