#if canImport(ChronoframeAppCore)
import ChronoframeAppCore
#endif
import AppKit
import SwiftUI

enum ChronoframeLinks {
    static let website = URL(string: "https://chronoframe.app/")!
    static let privacy = URL(string: "https://chronoframe.app/privacy.html")!
    static let support = URL(string: "https://chronoframe.app/support.html")!
}

struct AppCommands: Commands {
    @ObservedObject private var appState: AppState
    @ObservedObject private var setupStore: SetupStore
    @ObservedObject private var runSessionStore: RunSessionStore
    @ObservedObject private var previewReviewStore: PreviewReviewStore
    @Environment(\.openWindow) private var openWindow

    static let addFoldersCommandTitle = "Add Folders…"
    static let previewCommandTitle = "Preview Plan"
    static let startCopyingCommandTitle = "Start Copying"

    init(appState: AppState) {
        self._appState = ObservedObject(wrappedValue: appState)
        self._setupStore = ObservedObject(wrappedValue: appState.setupStore)
        self._runSessionStore = ObservedObject(wrappedValue: appState.runSessionStore)
        self._previewReviewStore = ObservedObject(wrappedValue: appState.previewReviewStore)
    }

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("About Chronoframe") {
                AboutPanel.show()
            }
        }

        CommandMenu("Library") {
            Button(LocalizedStringKey(Self.addFoldersCommandTitle)) {
                Task { await appState.chooseSourceFolder() }
            }
            .keyboardShortcut("o", modifiers: [.command])
            .disabled(runSessionStore.isRunning || runSessionStore.isCancelling)

            Button("Choose Destination…") {
                Task { await appState.chooseDestinationFolder() }
            }
            .keyboardShortcut("o", modifiers: [.command, .shift])
            .disabled(runSessionStore.isRunning || runSessionStore.isCancelling)

            Divider()

            Button("Refresh Profiles") {
                appState.refreshProfiles()
            }
            .keyboardShortcut("p", modifiers: [.command, .shift])
            .disabled(runSessionStore.isRunning || runSessionStore.isCancelling)
        }

        CommandMenu("Organize") {
            // Preview/Transfer act on the Organize flow only. Gate them to the
            // Organize section so their shortcuts (⌘R, ⌘↩) don't shadow the
            // primary buttons on the Deduplicate screen — ⌘↩ in particular is
            // also the Deduplicate scan/commit shortcut, and a main-menu key
            // equivalent would otherwise win and launch an organize Transfer.
            Button(LocalizedStringKey(Self.previewCommandTitle)) {
                let fromSetup = appState.organizeSubSelection == .setup
                Task { await appState.startPreview(fromSetup: fromSetup) }
            }
            .keyboardShortcut("r", modifiers: [.command])
            .disabled(!isOrganizeSelected || runSessionStore.isRunning
                || !(appState.organizeSubSelection == .setup ? appState.canStartSetupRun : appState.canStartRun))

            Button(LocalizedStringKey(Self.startCopyingCommandTitle)) {
                Task { await appState.startTransfer() }
            }
            .keyboardShortcut(.return, modifiers: [.command])
            .disabled(!Self.canStartCopyingCommand(for: appState))

            Divider()

            Button("Stop") {
                Self.stopOrganizeRun(for: appState)
            }
            .disabled(!runSessionStore.isRunning || runSessionStore.isCancelling)
        }

        CommandGroup(replacing: .help) {
            Button("Chronoframe Help") {
                openWindow(id: ChronoframeApp.helpWindowID)
            }
            .keyboardShortcut("?", modifiers: [.command])

            Button("Keyboard Shortcuts") {
                openWindow(id: ChronoframeApp.helpWindowID)
            }

            Divider()

            Button("Chronoframe Website") {
                NSWorkspace.shared.open(ChronoframeLinks.website)
            }

            Button("Privacy Policy") {
                NSWorkspace.shared.open(ChronoframeLinks.privacy)
            }

            Button("Support") {
                NSWorkspace.shared.open(ChronoframeLinks.support)
            }

            Divider()

            Button("Reveal Profiles File…") {
                let url = RuntimePaths.profilesFileURL()
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }

            Button("Reveal App Support Folder…") {
                let url = RuntimePaths.applicationSupportDirectory()
                try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }

            Divider()

            Button("Acknowledgments") {
                openWindow(id: ChronoframeApp.helpWindowID)
            }
        }
    }

    /// The menu observes every store read here.
    static func canStartCopyingCommand(for appState: AppState) -> Bool {
        canStartCopyingCommand(
            isOrganizeSelected: appState.selection == .organize,
            canStartRun: appState.canStartRun,
            runStatus: appState.runSessionStore.status,
            isRunning: appState.runSessionStore.isRunning,
            isCancelling: appState.runSessionStore.isCancelling,
            previewIsStale: appState.previewReviewStore.isStale || appState.previewReviewStore.hasPendingWrites,
            plannedCount: appState.runSessionStore.metrics.plannedCount
        )
    }

    static func canStartCopyingCommand(
        isOrganizeSelected: Bool,
        canStartRun: Bool,
        runStatus: RunStatus,
        isRunning: Bool,
        isCancelling: Bool,
        previewIsStale: Bool,
        plannedCount: Int
    ) -> Bool {
        isOrganizeSelected
            && !isRunning
            && !isCancelling
            && runStatus == .dryRunFinished
            && RunWorkspaceModel.canStartCopying(
                plannedCount: plannedCount, canStartRun: canStartRun, previewIsStale: previewIsStale
            )
    }

    /// Organize → Stop must always stop the Organize run even when the user
    /// is currently viewing Deduplicate, Verify, or another sidebar tab (CF-47).
    static func stopOrganizeRun(for appState: AppState) {
        appState.cancelOrganizeRun()
    }

    private var isOrganizeSelected: Bool {
        appState.selection == .organize
    }
}
