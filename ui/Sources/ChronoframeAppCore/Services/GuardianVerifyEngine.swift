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
    /// `startTrackingPaths` whose identity differs from their receipt. Tracking
    /// records them from the receipt and holds them for review (INV-33).
    public let receiptMismatchCount: Int

    public init(
        report: GuardianIntegrityReport,
        summary: GuardianVerifySummary,
        rows: [GuardianVerifyRow],
        baseline: GuardianVerifyBaselinePlan,
        receiptMatchCount: Int,
        receiptMismatchCount: Int = 0
    ) {
        self.report = report
        self.summary = summary
        self.rows = rows
        self.baseline = baseline
        self.receiptMatchCount = receiptMatchCount
        self.receiptMismatchCount = receiptMismatchCount
    }
}

public struct GuardianVerifyTrackingResult: Equatable, Sendable {
    public let trackedFromReceipts: Int
    public let trackedAsToday: Int
    public let heldForReview: Int
    public let trackedAt: Date
    /// Files that were already tracked before this action (still matching).
    public let alreadyTracked: Int
    /// Files whose bytes no longer match their Organize receipt. They were recorded
    /// against the receipt, not as they are today, and the next check lists them as
    /// changed (INV-33).
    public let receiptMismatches: Int

    public init(
        trackedFromReceipts: Int,
        trackedAsToday: Int,
        heldForReview: Int,
        trackedAt: Date,
        alreadyTracked: Int = 0,
        receiptMismatches: Int = 0
    ) {
        self.trackedFromReceipts = trackedFromReceipts
        self.trackedAsToday = trackedAsToday
        self.heldForReview = heldForReview
        self.trackedAt = trackedAt
        self.alreadyTracked = alreadyTracked
        self.receiptMismatches = receiptMismatches
    }

    /// Every file the next check compares against a record: those already tracked,
    /// those waiting for review, and those recorded by this action.
    public var totalTracked: Int {
        alreadyTracked + heldForReview + trackedFromReceipts + trackedAsToday + receiptMismatches
    }
}

public enum GuardianVerifyEngineError: LocalizedError, Equatable {
    /// Tracking refused after a partial scan.
    case incompleteScan
    case nothingToTrack
    /// The folder isn't there or isn't a folder right now (for example an external
    /// drive that is not connected). Nothing is reported missing.
    case folderUnavailable
    /// The folder contains Chronoframe's own records, so checking it would read
    /// (and write beside) the very records it is checked against.
    case folderContainsAppRecords
    /// Some of the folder's Organize receipts couldn't be read or understood, so what
    /// Chronoframe copied there can't be told apart from what changed later.
    case receiptsUnreadable
    /// The folder's Organize receipts exist but none of what they recorded can be
    /// placed in the folder as it is now (renamed, moved, remounted), or the place is
    /// ambiguous, so the copies can't be told apart from later changes.
    case receiptsDontMatchFolder
    /// Different receipts record different identities for the same path.
    case receiptsConflict
    /// Any I/O or store failure; never raw text.
    case failed

    public var errorDescription: String? {
        switch self {
        case .incompleteScan:
            return CoreL10n.text("Some folders couldn't be read, so Chronoframe didn't start tracking. Check that Chronoframe can open the whole folder and try again. Nothing was changed.")
        case .nothingToTrack:
            return CoreL10n.text("Every file in this folder is already tracked or waiting for your review. Nothing was changed.")
        case .folderUnavailable:
            return CoreL10n.text("Chronoframe can't open this folder right now. If it's on an external drive, connect the drive and try again. Nothing was changed.")
        case .folderContainsAppRecords:
            return CoreL10n.text("This folder holds Chronoframe's own records, so it can't be checked. Choose the folder that holds your photos and videos. Nothing was changed.")
        case .receiptsUnreadable:
            return CoreL10n.text("Some of this folder's copy receipts couldn't be read, so Chronoframe didn't start tracking. Nothing was changed.")
        case .receiptsDontMatchFolder:
            return CoreL10n.text("This folder's copy receipts don't match where its files are now, so Chronoframe didn't start tracking. Nothing was changed.")
        case .receiptsConflict:
            return CoreL10n.text("Some copy receipts disagree about the contents of the same file, so Chronoframe didn't start tracking. Nothing was changed.")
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

    /// What the stored records say about the last check, without checking anything or
    /// writing anywhere. `nil` when there is nothing to show.
    func storedCheck(
        libraryURL: URL,
        libraryIdentity: GuardianLibraryIdentity,
        lastSucceededAt: Date?
    ) async throws -> GuardianVerifyStoredCheck?
}

public extension GuardianVerifyEngine {
    func storedCheck(
        libraryURL: URL,
        libraryIdentity: GuardianLibraryIdentity,
        lastSucceededAt: Date?
    ) async throws -> GuardianVerifyStoredCheck? { nil }
}
