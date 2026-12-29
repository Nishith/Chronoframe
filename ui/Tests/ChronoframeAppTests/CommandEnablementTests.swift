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

    // MARK: - Helpers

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
        defer { window.close() }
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
        let found = source.components(separatedBy: anchor).dropFirst().map(Self.firstDisabledArgument)
        XCTAssertEqual(found, expected, "\(relativePath) after \(anchor)", file: file, line: line)
    }

    private static func firstDisabledArgument(in text: String) -> String {
        guard let open = text.range(of: ".disabled(") else { return "" }
        var depth = 1
        var argument = ""
        for character in text[open.upperBound...] {
            if character == "(" { depth += 1 }
            if character == ")" { depth -= 1 }
            if depth == 0 { break }
            argument.append(character)
        }
        return argument.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
