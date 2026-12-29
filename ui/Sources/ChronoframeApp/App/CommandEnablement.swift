#if canImport(ChronoframeAppCore)
import ChronoframeAppCore
#endif
import Foundation

/// The one rule behind each menu command that also has a button on screen. The command and
/// the button both ask here, so the two can't drift apart (chronoframe-planning#165).
enum CommandEnablement {
    /// A preview, copy or undo is running or stopping.
    static func isRunInProgress(isRunning: Bool, isCancelling: Bool) -> Bool {
        isRunning || isCancelling
    }

    /// Add Folders…, Choose Destination… and Refresh Profiles.
    static func canChangeSetup(isRunInProgress: Bool) -> Bool {
        !isRunInProgress
    }
}

extension AppState {
    var isRunInProgress: Bool {
        CommandEnablement.isRunInProgress(
            isRunning: runSessionStore.isRunning,
            isCancelling: runSessionStore.isCancelling
        )
    }

    var canChangeSetup: Bool {
        CommandEnablement.canChangeSetup(isRunInProgress: isRunInProgress)
    }
}
