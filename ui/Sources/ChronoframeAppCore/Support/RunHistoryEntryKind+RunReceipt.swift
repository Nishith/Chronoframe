#if canImport(ChronoframeCore)
import ChronoframeCore
#endif

public extension RunHistoryEntryKind {
    /// The receipt of a run: one copy, cleanup or layout change. Reports, logs and the
    /// database are not runs.
    var isRunReceipt: Bool {
        switch self {
        case .auditReceipt, .dedupeAuditReceipt, .reorganizeAuditReceipt:
            return true
        case .dryRunReport, .runLog, .queueDatabase, .csvArtifact, .jsonArtifact, .runOutcome:
            return false
        }
    }
}
