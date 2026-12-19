import AppKit

/// Finds the app's main window for "Open Chronoframe", a notification click and a Dock reopen.
@MainActor
enum MainWindowLocator {
    /// By scene identifier, which SwiftUI sets on a `Window` scene's window. The title cannot be
    /// used: it is the current screen's navigation title ("Deduplicate", "History", …).
    static func mainWindow(in windows: [NSWindow]) -> NSWindow? {
        windows.first { $0.identifier?.rawValue == ChronoframeApp.mainWindowID }
            ?? windows.first { $0.canBecomeMain }
            ?? windows.first
    }
}
