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

    /// Setup's own folders can be previewed or copied: a profile, or a folder to read and a
    /// destination with no listed folder out of reach.
    static func hasRunnableFolders(
        usingProfile: Bool,
        sourcePath: String,
        destinationPath: String,
        hasUnreachableSource: Bool
    ) -> Bool {
        usingProfile || (!sourcePath.isEmpty && !destinationPath.isEmpty && !hasUnreachableSource)
    }

    /// Preview Plan and Rebuild Preview. `hasFolders` is for the source that would be previewed.
    static func canPreview(hasFolders: Bool, isRunInProgress: Bool) -> Bool {
        hasFolders && !isRunInProgress
    }

    /// Start Copying: there is something to read, and the preview on screen is still the plan
    /// that would run. The button also needs something planned, which the menu command does not
    /// ask yet (chronoframe-planning#89).
    static func canStartCopying(hasFolders: Bool, previewIsStale: Bool) -> Bool {
        hasFolders && !previewIsStale
    }

    /// Stop. A run that is already stopping can't be stopped again.
    static func canStop(isRunning: Bool, isCancelling: Bool) -> Bool {
        isRunning && !isCancelling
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

    var canStopRun: Bool {
        CommandEnablement.canStop(
            isRunning: runSessionStore.isRunning,
            isCancelling: runSessionStore.isCancelling
        )
    }

    var canChangeSetup: Bool {
        CommandEnablement.canChangeSetup(isRunInProgress: isRunInProgress)
    }

    /// Previewing what the Run screen shows, which may be a pending import.
    var canPreview: Bool {
        CommandEnablement.canPreview(hasFolders: canStartRun, isRunInProgress: isRunInProgress)
    }

    /// Previewing the folders listed in Setup.
    var canPreviewFromSetup: Bool {
        CommandEnablement.canPreview(hasFolders: canStartSetupRun, isRunInProgress: isRunInProgress)
    }
}
