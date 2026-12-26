#if canImport(ChronoframeCore)
import ChronoframeCore
#endif
#if canImport(ChronoframeAppCore)
import ChronoframeAppCore
#endif
import XCTest
@testable import ChronoframeApp

/// The Preview & Copy screen after Chronoframe refuses to organize into a
/// network folder (Nishith/chronoframe-planning#81). It used to show folder
/// placeholders, an empty timeline, a fix for another problem, and the message
/// three times.
@MainActor
final class DestinationRefusalScreenTests: XCTestCase {
    private let source = "/Users/test/Unsorted"
    private let destination = "/Volumes/Share/Photos"

    func testARefusedPreviewShowsTheChosenFoldersNotPlaceholders() async {
        let model = await refusedPreviewModel()

        XCTAssertEqual(model.sourceSummaryValue, source)
        XCTAssertEqual(model.destinationSummaryValue, destination)
    }

    func testARefusedPreviewHidesTheTimeline() async {
        let model = await refusedPreviewModel()

        XCTAssertFalse(model.showsTimeline)
    }

    func testTheRefusalTextAppearsOnlyInTheHero() async {
        let model = await refusedPreviewModel()

        XCTAssertEqual(model.heroState.message, refusal.errorDescription)
        XCTAssertEqual(model.issueEntries.count, 1, "Problems still lists the refusal")
        XCTAssertEqual(model.problemCount, 1)
        for text in model.issueEntries.map(\.text) + model.consoleEntries.map(\.text) {
            XCTAssertFalse(text.contains("This network folder"), text)
        }
    }

    func testARefusedPreviewLeadsToChoosingAnotherFolder() async {
        let model = await refusedPreviewModel()

        XCTAssertEqual(model.heroState.primaryAction, .setup)
        XCTAssertEqual(
            RunIssuesPanel.suggestedFixes(for: model.issueEntries, stopReason: model.stopReason),
            [
                "Choose a destination on this Mac or an attached drive, then preview again.",
                "Your originals are not changed while you resolve these problems.",
            ]
        )
    }

    func testTheRefusalFixIsTranslated() throws {
        let german = try germanAppBundle()
        XCTAssertEqual(
            RunIssuesPanel.suggestedFixes(for: [], stopReason: .destinationRefused, bundle: german).first,
            "Wähle ein Ziel auf diesem Mac oder einem angeschlossenen Laufwerk und erstelle die Vorschau dann noch einmal."
        )
    }

    /// Any other failure while getting ready keeps "See Problems" and its full
    /// message in the log, and shows the folders too.
    func testAnotherPreflightFailureKeepsItsLogMessageAndShowsTheFolders() async {
        let model = await model(failingWith: AppTestFailure.expectedFailure("boom"))

        XCTAssertNil(model.stopReason)
        XCTAssertEqual(model.heroState.primaryAction, .showIssues)
        XCTAssertEqual(model.sourceSummaryValue, source)
        XCTAssertEqual(model.destinationSummaryValue, destination)
        XCTAssertTrue(model.issueEntries.contains { $0.text.contains("boom") })
    }

    func testOpenDestinationOpensTheFolderShownAfterARefusal() async {
        let harness = AppStateHarness()
        harness.engine.preflightResult = .failure(refusal)
        await harness.runSessionStore.requestRun(
            mode: .preview,
            configuration: RunConfiguration(mode: .preview, sourcePath: source, destinationPath: destination)
        )
        let coordinator = RunCoordinator(
            preferencesStore: harness.preferencesStore,
            setupStore: harness.setupStore,
            historyStore: harness.historyStore,
            runSessionStore: harness.runSessionStore,
            finderService: harness.finderService,
            showSettingsWindowAction: {},
            navigate: { _ in },
            canStartRun: { true }
        )

        coordinator.openDestination()

        XCTAssertEqual(harness.finderService.openedPaths, [destination])
    }

    private var refusal: NASCopyDestinationRefusal {
        .noAtomicNoReplace(path: destination, errorCode: ENOTSUP)
    }

    private func refusedPreviewModel() async -> RunWorkspaceModel {
        await model(failingWith: refusal)
    }

    private func model(failingWith error: Error) async -> RunWorkspaceModel {
        let harness = AppStateHarness()
        harness.engine.preflightResult = .failure(error)
        await harness.runSessionStore.requestRun(
            mode: .preview,
            configuration: RunConfiguration(mode: .preview, sourcePath: source, destinationPath: destination)
        )
        XCTAssertEqual(harness.runSessionStore.status, .failed)
        return RunWorkspaceModel(
            runSessionStore: harness.runSessionStore,
            runLogStore: harness.runLogStore,
            historyStore: harness.historyStore,
            canStartRun: true
        )
    }
}
