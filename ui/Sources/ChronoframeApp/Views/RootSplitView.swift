#if canImport(ChronoframeAppCore)
import ChronoframeAppCore
#endif
import SwiftUI

struct RootSplitView: View {
    @ObservedObject var appState: AppState
    @ObservedObject private var setupStore: SetupStore
    @ObservedObject private var runSessionStore: RunSessionStore
    @ObservedObject private var deduplicateSessionStore: DeduplicateSessionStore

    init(appState: AppState) {
        self.appState = appState
        self._setupStore = ObservedObject(wrappedValue: appState.setupStore)
        self._runSessionStore = ObservedObject(wrappedValue: appState.runSessionStore)
        self._deduplicateSessionStore = ObservedObject(wrappedValue: appState.deduplicateSessionStore)
    }

    /// Toolbar Stop belongs to the Organize run indicator (`runSessionStore.isRunning`)
    /// and must stop Organize regardless of which sidebar tab is visible (CF-47).
    static func stopOrganizeRun(for appState: AppState) {
        appState.cancelOrganizeRun()
    }

    // AppState's computed refusal crosses into two independent stores. The
    // presenting view must observe both, including a dedupe commit that is
    // refused after its confirmation dialog has closed.
    private var unlockRefusal: TrialAuthorizationRefusal? {
        runSessionStore.lastRefusal ?? deduplicateSessionStore.lastRefusal ?? appState.requestedUnlockRefusal
    }

    var body: some View {
        NavigationSplitView {
            SidebarView(appState: appState)
                .navigationSplitViewColumnWidth(
                    min: DesignTokens.Sidebar.minWidth,
                    ideal: DesignTokens.Sidebar.idealWidth,
                    max: DesignTokens.Sidebar.maxWidth
                )
        } detail: {
            Self.screen(for: appState.selection, appState: appState)
        }
        .navigationSplitViewStyle(.balanced)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if runSessionStore.isRunning {
                    Button(role: .destructive) {
                        Self.stopOrganizeRun(for: appState)
                    } label: {
                        Label("Stop", systemImage: "stop.fill")
                    }
                    .disabled(runSessionStore.isCancelling)
                }
            }
        }
        .alert(
            runSessionStore.prompt?.title ?? "Chronoframe",
            isPresented: Binding(
                get: { runSessionStore.prompt != nil },
                set: { isPresented in
                    if !isPresented {
                        appState.dismissRunPrompt()
                    }
                }
            )
        ) {
            switch runSessionStore.prompt?.kind {
            case .confirmTransfer:
                Button("Start Copying") {
                    appState.confirmRunPrompt()
                }
                Button("Cancel", role: .cancel) {
                    appState.dismissRunPrompt()
                }
            case .resumePendingJobs:
                Button("Resume") {
                    appState.confirmRunPrompt()
                }
                Button("Start Over") {
                    appState.confirmRunPromptStartFresh()
                }
                Button("Cancel", role: .cancel) {
                    appState.dismissRunPrompt()
                }
            case .blockingError, .none:
                Button("OK", role: .cancel) {
                    appState.dismissRunPrompt()
                }
            }
        } message: {
            Text(runSessionStore.prompt?.message ?? "")
        }
        .alert(
            "Chronoframe Needs Attention",
            isPresented: Binding(
                get: { appState.transientErrorMessage != nil },
                set: { isPresented in
                    if !isPresented {
                        appState.dismissTransientError()
                    }
                }
            )
        ) {
            Button("OK", role: .cancel) {
                appState.dismissTransientError()
            }
        } message: {
            Text(appState.transientErrorMessage ?? "")
        }
        .sheet(
            isPresented: Binding(
                get: { unlockRefusal != nil },
                set: { isPresented in
                    if !isPresented {
                        appState.dismissUnlockSheet()
                    }
                }
            )
        ) {
            if let refusal = unlockRefusal {
                UnlockSheet(
                    refusal: refusal,
                    wasRequested: appState.unlockWasRequested,
                    entitlementStore: appState.entitlementStore,
                    offeredBatch: appState.offeredFreeTestBatch,
                    onUnlocked: { Task { await appState.retryAfterUnlock() } },
                    onRunFreeTestBatch: { Task { await appState.runOfferedFreeTestBatch() } },
                    offeredDedupeBatch: appState.offeredFreeDedupeBatch,
                    onRunFreeDedupeBatch: { appState.runOfferedFreeDedupeBatch() },
                    onDismiss: { appState.dismissUnlockSheet() }
                )
            }
        }
        .onAppear {
            #if CHRONOFRAME_UI_FIXTURES
            UITestScenario.configureCurrentWindow(for: UITestScenario.current())
            #endif
        }
        .task {
            // Post-launch async hook: watched-source activation does
            // filesystem work (bookmark resolution, catch-up scans) and
            // must never run inside AppState.init.
            await appState.startWatchingSources()
        }
        .task {
            await appState.startVerifySchedule()
        }
    }

    /// The screen the detail column shows for a sidebar destination. Tests measure every
    /// one through this, so a new destination is covered without anyone remembering to.
    @ViewBuilder
    static func screen(for selection: SidebarDestination, appState: AppState) -> some View {
        switch selection {
        case .organize:
            OrganizeContainerView(appState: appState)
        case .photos:
            PhotosImportView(appState: appState,
                onResume: { Task { await appState.resumeInterruptedPhotosImport() } },
                currentDestination: { appState.currentDestinationCapture() }
            )
        case .deduplicate:
            DeduplicateView(appState: appState)
        case .verify:
            VerifyView(appState: appState)
        case .guardian:
            GuardianView(appState: appState)
        case .profiles:
            ProfilesView(appState: appState)
        case .nasLibrary:
            NASLibraryView(appState: appState)
        }
    }
}
