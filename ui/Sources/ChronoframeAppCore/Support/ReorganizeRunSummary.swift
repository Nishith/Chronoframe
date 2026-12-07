#if canImport(ChronoframeCore)
import ChronoframeCore
#endif
import Foundation

/// Maps a finished Reorganize or Undo Reorganize onto the `RunSummary` the Run
/// screen shows. A run that stopped because a network folder cannot guarantee
/// no-replace moves (INV-28) is a failure, not a completed layout change.
/// A cancellation is the person's choice and is never reported as a failure.
enum ReorganizeRunSummary {
    static func make(
        result: ReorganizeExecutionResult,
        cancelled: Bool,
        completeTitle: String,
        metrics: RunMetrics? = nil,
        artifacts: RunArtifactPaths
    ) -> RunSummary {
        let metrics = metrics ?? RunMetrics(
            plannedCount: result.totalMoves,
            failedCount: result.failedCount,
            skippedCount: result.skippedCount,
            movedCount: result.movedCount
        )
        if cancelled {
            return RunSummary(
                status: .cancelled,
                title: CoreL10n.text("Cancelled"),
                metrics: metrics,
                artifacts: artifacts
            )
        }
        if result.abortReason != nil {
            return RunSummary(
                status: .failed,
                title: CoreL10n.text("Failed"),
                metrics: metrics,
                artifacts: artifacts,
                failureMessage: CoreL10n.text(
                    "This network folder can't guarantee that a move never replaces an existing file, so Chronoframe stopped. Your files were left where they were."
                )
            )
        }
        return RunSummary(
            status: .reorganized,
            title: completeTitle,
            metrics: metrics,
            artifacts: artifacts
        )
    }
}
