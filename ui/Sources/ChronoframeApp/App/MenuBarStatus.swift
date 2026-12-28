#if canImport(ChronoframeAppCore)
import ChronoframeAppCore
#endif
#if canImport(ChronoframeCore)
import ChronoframeCore
#endif

/// Everything the menu bar item, its menu and the Dock icon show, so they are
/// redrawn only when it changes.
enum MenuBarStatus: Equatable {
    case organizing(percent: Int, phase: RunPhase?)
    case trashing
    case idle(pendingEstimate: Int)

    init(
        runStatus: RunStatus,
        progress: Double,
        phase: RunPhase?,
        deduplicateStatus: DeduplicateSessionStore.Status,
        pendingEstimate: Int
    ) {
        if runStatus == .running {
            let clamped = progress.isFinite ? min(max(progress, 0), 1) : 0
            self = .organizing(percent: Int((clamped * 100).rounded()), phase: phase)
        } else if deduplicateStatus == .committing {
            self = .trashing
        } else {
            self = .idle(pendingEstimate: pendingEstimate)
        }
    }
}
