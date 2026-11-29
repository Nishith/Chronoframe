import Foundation

/// The numbers behind "every photo is accounted for" (FRX C-01, D-FRX-09).
///
/// Every discovered media file lands in exactly one of: new, exact copy,
/// already in the destination, or unreadable. `remainder` is what is left of
/// `found` after those four, so zero means every file found is listed. It is
/// never rounded or clamped: a negative remainder is a real disagreement and
/// must read as unbalanced.
public struct RunAccounting: Equatable, Sendable {
    /// `metrics.discoveredCount`.
    public let found: Int
    /// `max(0, plannedCount - duplicateCount - plannedCompanionCount)`.
    public let new: Int
    /// `duplicateCount`.
    public let extraCopies: Int
    /// `alreadyInDestinationCount`.
    public let alreadyThere: Int
    /// `hashErrorCount`.
    public let unreadable: Int
    /// `max(0, copiedCount - copiedCompanionCount)`; 0 for a preview.
    public let copiedMedia: Int
    /// Finished only: `max(0, (new + extraCopies) - copiedMedia)`; 0 for a preview.
    public let notCopied: Int
    /// `found - (new + extraCopies + alreadyThere + unreadable)`. Zero means
    /// every file found is listed.
    public let remainder: Int

    public var isBalanced: Bool { remainder == 0 }

    private init(metrics: RunMetrics, isFinished: Bool) {
        let new = max(0, metrics.plannedCount - metrics.duplicateCount - metrics.plannedCompanionCount)
        let copiedMedia = isFinished ? max(0, metrics.copiedCount - metrics.copiedCompanionCount) : 0

        self.found = metrics.discoveredCount
        self.new = new
        self.extraCopies = metrics.duplicateCount
        self.alreadyThere = metrics.alreadyInDestinationCount
        self.unreadable = metrics.hashErrorCount
        self.copiedMedia = copiedMedia
        self.notCopied = isFinished ? max(0, (new + metrics.duplicateCount) - copiedMedia) : 0
        self.remainder = metrics.discoveredCount
            - (new + metrics.duplicateCount + metrics.alreadyInDestinationCount + metrics.hashErrorCount)
    }

    public static func preview(_ metrics: RunMetrics) -> RunAccounting {
        RunAccounting(metrics: metrics, isFinished: false)
    }

    public static func finished(_ metrics: RunMetrics) -> RunAccounting {
        RunAccounting(metrics: metrics, isFinished: true)
    }
}
