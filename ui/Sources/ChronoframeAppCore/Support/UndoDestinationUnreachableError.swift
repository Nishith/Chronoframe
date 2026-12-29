#if canImport(ChronoframeCore)
import ChronoframeCore
#endif
import Foundation

/// An undo refused before it starts because the folder holding the copies can't
/// be reached (chronoframe-planning#93).
///
/// The receipt is in that same folder, so the per-copy "couldn't be checked"
/// accounting in the revert executors is never reached. Without this check the
/// operation lock was the first thing to fail, with a macOS permission error,
/// or it recreated the missing folder.
public struct UndoDestinationUnreachableError: LocalizedError, Equatable, Sendable {
    public enum Operation: Sendable {
        case removeCopies
        case undoLayoutChange
        case restoreDuplicates
    }

    public let operation: Operation

    public var errorDescription: String? {
        switch operation {
        case .removeCopies:
            CoreL10n.text("The drive or folder can't be reached, so nothing was removed. Reconnect the drive or put the folder back, then choose Undo again.")
        case .undoLayoutChange:
            CoreL10n.text("The drive or folder can't be reached, so nothing was moved. Reconnect the drive or put the folder back, then choose Undo again.")
        case .restoreDuplicates:
            CoreL10n.text("The drive or folder can't be reached, so nothing was restored. Reconnect the drive or put the folder back, then choose Undo again.")
        }
    }

    /// Throws when `destinationRoot` can't be reached. Call it before taking the
    /// destination lock, which creates missing folders.
    static func check(destinationRoot: String, operation: Operation) throws {
        guard POSIXFilesystemPresenceChecker().presence(at: destinationRoot) == .exists else {
            throw UndoDestinationUnreachableError(operation: operation)
        }
    }
}
