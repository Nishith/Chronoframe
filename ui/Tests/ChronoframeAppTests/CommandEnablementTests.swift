#if canImport(ChronoframeAppCore)
@testable import ChronoframeAppCore
#endif
import AppKit
import SwiftUI
import XCTest
@testable import ChronoframeApp

/// Each menu command with a button on screen shares one rule with it
/// (chronoframe-planning#165). The rules are checked once across their inputs, and each pair is
/// checked at both call sites: by reading a hosted button where AppKit exposes it, and
/// otherwise by reading what each `.disabled` in the source asks.
@MainActor
final class CommandEnablementTests: XCTestCase {
    private static let bools = [false, true]

    // MARK: - Rules

    func testRunInProgressIsRunningOrStopping() {
        for isRunning in Self.bools {
            for isCancelling in Self.bools {
                XCTAssertEqual(
                    CommandEnablement.isRunInProgress(isRunning: isRunning, isCancelling: isCancelling),
                    isRunning || isCancelling,
                    "running \(isRunning) cancelling \(isCancelling)"
                )
            }
        }
    }

    func testSetupCanChangeOnlyBetweenRuns() {
        XCTAssertTrue(CommandEnablement.canChangeSetup(isRunInProgress: false))
        XCTAssertFalse(CommandEnablement.canChangeSetup(isRunInProgress: true))
    }

    // MARK: - Add Folders…, Choose Destination…, Refresh Profiles

    /// The two folder buttons are AppKit buttons, so the hosted screen says whether they are on.
    /// The menu reads `appState.canChangeSetup`.
    func testSetupFolderButtonsAreOnExactlyWhenTheMenuCommandsAre() async {
        let harness = AppStateHarness()
        let appState = harness.makeAppState()
        harness.setupStore.sourcePath = "/tmp/source"
        harness.setupStore.destinationPath = "/tmp/destination"
        harness.engine.startMode = .pending

        XCTAssertTrue(appState.canChangeSetup)
        assertSetupFolderButtons(of: appState, areEnabled: true)

        await appState.startPreview()
        let started = await waitForCondition { appState.runSessionStore.isRunning }
        XCTAssertTrue(started)
        XCTAssertFalse(appState.canChangeSetup)
        assertSetupFolderButtons(of: appState, areEnabled: false)

        appState.cancelOrganizeRun()
    }

    func testAddFoldersChooseDestinationAndRefreshProfilesAskOneRuleAtEveryCallSite() throws {
        for command in ["Button(LocalizedStringKey(Self.addFoldersCommandTitle))", "Button(\"Choose Destination…\")", "Button(\"Refresh Profiles\")"] {
            try assertDisabled(in: "App/AppCommands.swift", after: command, is: ["!appState.canChangeSetup"])
        }
        let sections = "Views/Setup/SetupSectionViews.swift"
        try assertDisabled(in: sections, after: "title: \"Add Folders…\"", is: ["!model.canChangeSetup"])
        try assertDisabled(in: sections, after: "title: \"Choose Destination…\"", is: ["!model.canChangeSetup", "!model.canChangeSetup"])
        try assertDisabled(in: sections, after: "Button(\"Refresh Profiles\"", is: ["!model.canChangeSetup", "!model.canChangeSetup"])
    }

    // MARK: - Preview Plan

    func testFoldersCanRunWithAProfileOrWithBothFoldersInReach() {
        for usingProfile in Self.bools {
            for sourcePath in ["", "/source"] {
                for destinationPath in ["", "/destination"] {
                    for unreachable in Self.bools {
                        XCTAssertEqual(
                            CommandEnablement.hasRunnableFolders(
                                usingProfile: usingProfile,
                                sourcePath: sourcePath,
                                destinationPath: destinationPath,
                                hasUnreachableSource: unreachable
                            ),
                            usingProfile || (sourcePath == "/source" && destinationPath == "/destination" && !unreachable),
                            "profile \(usingProfile) source '\(sourcePath)' destination '\(destinationPath)' unreachable \(unreachable)"
                        )
                    }
                }
            }
        }
    }

    func testPreviewNeedsFoldersAndNoRunInProgress() {
        for hasFolders in Self.bools {
            for isRunInProgress in Self.bools {
                XCTAssertEqual(
                    CommandEnablement.canPreview(hasFolders: hasFolders, isRunInProgress: isRunInProgress),
                    hasFolders && !isRunInProgress,
                    "folders \(hasFolders) running \(isRunInProgress)"
                )
            }
        }
    }

    /// Setup's button reads its screen model and the menu reads `appState.canPreviewFromSetup`.
    func testSetupPreviewButtonModelAgreesWithTheMenuCommand() async {
        let harness = AppStateHarness()
        let appState = harness.makeAppState()
        func modelSays() -> Bool {
            SetupScreenModel(
                setupStore: harness.setupStore,
                preferencesStore: harness.preferencesStore,
                isRunInProgress: appState.isRunInProgress
            ).canPreview
        }

        XCTAssertFalse(appState.canPreviewFromSetup)
        XCTAssertFalse(modelSays())

        harness.setupStore.sourcePath = "/tmp/source"
        harness.setupStore.destinationPath = "/tmp/destination"
        XCTAssertTrue(appState.canPreviewFromSetup)
        XCTAssertTrue(modelSays())

        harness.engine.startMode = .pending
        await appState.startPreview()
        let started = await waitForCondition { appState.runSessionStore.isRunning }
        XCTAssertTrue(started)
        XCTAssertFalse(appState.canPreviewFromSetup)
        XCTAssertFalse(appState.canPreview)
        XCTAssertFalse(modelSays())
        appState.cancelOrganizeRun()
    }

    func testEveryPreviewButtonAndTheMenuCommandAskOneRule() throws {
        try assertDisabled(
            in: "App/AppCommands.swift",
            after: "Button(LocalizedStringKey(Self.previewCommandTitle))",
            is: ["!isOrganizeSelected || !(appState.organizeSubSelection == .setup ? appState.canPreviewFromSetup : appState.canPreview)"]
        )
        try assertDisabled(
            in: "Views/Setup/SetupSectionViews.swift",
            after: "private var previewButton: some View {",
            is: ["!model.canPreview || model.context.isCheckingSourceFolders"]
        )
        try assertDisabled(
            in: "Views/Run/RunSectionViews.swift",
            after: "Label(\"Preview Plan\", systemImage: \"eye\")",
            is: ["!appState.canPreview"]
        )
        try assertDisabled(
            in: "Views/Run/PreviewReviewPanel.swift",
            after: "Label(\"Rebuild Preview\", systemImage",
            is: ["!appState.canPreview"]
        )
        try assertDisabled(
            in: "Views/Run/RunOutcomeDetailSheet.swift",
            after: "Label(\"Rebuild Preview\", systemImage",
            is: ["!appState.canPreviewFromSetup"]
        )
    }

    // MARK: - Start Copying

    func testStartCopyingNeedsSomethingPlannedFoldersAndAPreviewThatIsCurrent() {
        for plannedCount in [0, 1, 40] {
            for hasFolders in Self.bools {
                for previewIsStale in Self.bools {
                    XCTAssertEqual(
                        CommandEnablement.canStartCopying(
                            plannedCount: plannedCount, hasFolders: hasFolders, previewIsStale: previewIsStale
                        ),
                        plannedCount > 0 && hasFolders && !previewIsStale,
                        "planned \(plannedCount) folders \(hasFolders) stale \(previewIsStale)"
                    )
                }
            }
        }
    }

    /// The command and the Run screen's model, both read from the same stores after a preview.
    func testStartCopyingMenuAndButtonAgreeAfterAPreview() async {
        let harness = AppStateHarness()
        let appState = harness.makeAppState()
        appState.selection = .organize
        harness.setupStore.sourcePath = "/tmp/source"
        harness.setupStore.destinationPath = "/tmp/destination"
        await appState.startPreview()
        let finished = await waitForCondition { appState.runSessionStore.status == .dryRunFinished }
        XCTAssertTrue(finished)

        assertStartCopying(of: appState, harness: harness, is: true)
        appState.previewReviewStore.markStale()
        assertStartCopying(of: appState, harness: harness, is: false)
    }

    /// An import brings its own source, so both stay on with nothing listed in Setup
    /// (chronoframe-planning#99).
    func testStartCopyingMenuAndButtonAgreeForAPendingImportWithoutSetupFolders() async throws {
        let parent = FileManager.default.temporaryDirectory
            .appendingPathComponent("command-enablement-\(UUID().uuidString)", isDirectory: true)
        let folder = parent.appendingPathComponent("Watched", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: parent) }

        let harness = AppStateHarness()
        let store = WatchedSourcesStore()
        let source = WatchedSource(path: folder.path, label: "watched")
        store.insert(source)
        store.setAvailability(id: source.id, .available)
        harness.preferencesStore.storeBookmark(FolderBookmark(
            key: SourceWatchCoordinator.bookmarkKey(for: source.id), path: folder.path, data: Data(folder.path.utf8)
        ))
        harness.setupStore.destinationPath = parent.appendingPathComponent("library").path
        let appState = harness.makeAppState(watchedSourcesStore: store, performInitialBootstrap: false)
        appState.selection = .organize
        await appState.reviewAndImportWatchedSource(id: source.id)
        let ready = await waitForCondition { appState.runSessionStore.status == .dryRunFinished }
        XCTAssertTrue(ready && appState.hasActiveWatchedImport)
        XCTAssertEqual(harness.setupStore.sourcePath, "")

        XCTAssertFalse(appState.canPreviewFromSetup)
        XCTAssertTrue(appState.canPreview)
        assertStartCopying(of: appState, harness: harness, is: true)
    }

    /// The preview says nothing needs copying: the button and the command are both off
    /// (chronoframe-planning#89).
    func testStartCopyingCommandAndButtonAreBothOffWhenNothingIsPlanned() async {
        let harness = AppStateHarness()
        harness.engine.startMode = .events([
            .complete(RunSummary(
                status: .dryRunFinished,
                title: "Preview complete",
                metrics: RunMetrics(discoveredCount: 3, alreadyInDestinationCount: 3),
                artifacts: RunArtifactPaths(destinationRoot: "/tmp/destination")
            )),
        ])
        let appState = harness.makeAppState()
        appState.selection = .organize
        harness.setupStore.sourcePath = "/tmp/source"
        harness.setupStore.destinationPath = "/tmp/destination"
        await appState.startPreview()
        let finished = await waitForCondition { appState.runSessionStore.status == .dryRunFinished }
        XCTAssertTrue(finished)

        let button = runModel(of: appState, harness: harness).canStartTransferFromPreview
        XCTAssertFalse(button)
        XCTAssertEqual(AppCommands.canStartCopyingCommand(for: appState), button)
    }

    func testStartCopyingButtonAndMenuCommandAskOneRule() throws {
        try assertDisabled(
            in: "App/AppCommands.swift",
            after: "Button(LocalizedStringKey(Self.startCopyingCommandTitle))",
            is: ["!Self.canStartCopyingCommand(for: appState)"]
        )
        try assertDisabled(
            in: "Views/Run/RunSectionViews.swift",
            after: "Label(\"Start Copying\", systemImage",
            is: ["!model.canStartTransferFromPreview"]
        )
    }

    // MARK: - Stop

    func testStopNeedsARunThatIsNotAlreadyStopping() {
        for isRunning in Self.bools {
            for isCancelling in Self.bools {
                XCTAssertEqual(
                    CommandEnablement.canStop(isRunning: isRunning, isCancelling: isCancelling),
                    isRunning && !isCancelling,
                    "running \(isRunning) cancelling \(isCancelling)"
                )
            }
        }
    }

    func testStopMenuToolbarAndRunScreenButtonsAskOneRule() throws {
        try assertDisabled(in: "App/AppCommands.swift", after: "Button(\"Stop\")", is: ["!appState.canStopRun"])
        try assertDisabled(in: "Views/RootSplitView.swift", after: "Label(\"Stop\", systemImage", is: ["!appState.canStopRun"])
        try assertDisabled(in: "Views/Run/RunSectionViews.swift", after: "appState.cancelRun()", is: ["!appState.canStopRun"])
    }

    // MARK: - Helpers

    private func runModel(of appState: AppState, harness: AppStateHarness) -> RunWorkspaceModel {
        RunWorkspaceModel(
            runSessionStore: harness.runSessionStore,
            runLogStore: harness.runLogStore,
            historyStore: harness.historyStore,
            canStartRun: appState.canStartRun,
            previewReviewStore: appState.previewReviewStore
        )
    }

    private func assertStartCopying(
        of appState: AppState,
        harness: AppStateHarness,
        is expected: Bool,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertEqual(AppCommands.canStartCopyingCommand(for: appState), expected, "menu command", file: file, line: line)
        XCTAssertEqual(
            runModel(of: appState, harness: harness).canStartTransferFromPreview,
            expected,
            "button",
            file: file,
            line: line
        )
    }

    private func assertSetupFolderButtons(
        of appState: AppState,
        areEnabled expected: Bool,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let host = NSHostingView(rootView: SetupView(appState: appState, didOnboard: .constant(true)))
        host.frame = NSRect(x: 0, y: 0, width: 900, height: 2_000)
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer {
            window.contentView = nil
            window.close()
        }
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))

        let buttons = Self.buttons(in: host)
        for identifier in ["chooseSourceButton", "chooseDestinationButton"] {
            let matching = buttons.filter { $0.identifier?.rawValue == identifier }
            XCTAssertFalse(matching.isEmpty, "\(identifier) is not on screen", file: file, line: line)
            for button in matching {
                XCTAssertEqual(button.isEnabled, expected, identifier, file: file, line: line)
            }
        }
    }

    private static func buttons(in view: NSView) -> [NSButton] {
        ((view as? NSButton).map { [$0] } ?? []) + view.subviews.flatMap { buttons(in: $0) }
    }

    /// For every place `anchor` appears in the source file, the argument of the first
    /// `.disabled(…)` that follows it, compared with what that call site is expected to ask.
    private func assertDisabled(
        in relativePath: String,
        after anchor: String,
        is expected: [String],
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()      // ChronoframeAppTests
            .deletingLastPathComponent()      // Tests
            .deletingLastPathComponent()      // ui
            .appendingPathComponent("Sources/ChronoframeApp")
            .appendingPathComponent(relativePath)
        let source = try String(contentsOf: url, encoding: .utf8)
        let found = source.components(separatedBy: anchor).dropFirst().map {
            Self.firstDisabledArgument(in: $0, after: anchor)
        }
        XCTAssertEqual(found, expected, "\(relativePath) after \(anchor)", file: file, line: line)
    }

    private static func firstDisabledArgument(in text: String, after anchor: String) -> String {
        // Bound the scan to this control's modifier chain so removing `.disabled(...)` from one
        // button cannot silently match a following sibling control's `.disabled(...)`.
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        var braceDepth = anchor.filter { $0 == "{" }.count - anchor.filter { $0 == "}" }.count
        var endLine = lines.count
        for (index, line) in lines.enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if index > 0, braceDepth <= 0,
               trimmed.hasPrefix("Button(")
                || trimmed.hasPrefix("SetupStepActionButton(")
                || trimmed.hasPrefix("Divider()")
                || trimmed.hasPrefix("CommandMenu(")
                || trimmed.hasPrefix("CommandGroup(") {
                endLine = index
                break
            }
            for ch in line {
                if ch == "{" { braceDepth += 1 }
                else if ch == "}" { braceDepth -= 1 }
            }
        }
        let scoped = lines.prefix(endLine).joined(separator: "\n")[...]
        guard let open = scoped.range(of: ".disabled(") else { return "" }
        var depth = 1
        var argument = ""
        for character in scoped[open.upperBound...] {
            if character == "(" { depth += 1 }
            if character == ")" { depth -= 1 }
            if depth == 0 { break }
            argument.append(character)
        }
        return argument.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
