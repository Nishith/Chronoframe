#if canImport(ChronoframeCore)
import ChronoframeCore
#endif
#if canImport(ChronoframeAppCore)
import ChronoframeAppCore
#endif
import XCTest
@testable import ChronoframeApp

/// The Problems tab after an Organize copy stopped because its source
/// disconnected (Nishith/chronoframe-planning#80). The keyword rules matched
/// "/Volumes/…" as "volume" and suggested freeing destination space.
@MainActor
final class SourceDisconnectSuggestedFixTests: XCTestCase {
    private let entries = [
        RunIssueLineModel(
            id: 0,
            text: "[ERROR] Chronoframe can't reach the source folder any more, so it stopped copying: /Volumes/photo/chronoframe-h6-source. Reconnect the NAS or drive, then preview again to copy the rest. Copies made so far are kept, and your originals were left untouched.",
            tone: .danger
        ),
    ]

    func testADisconnectedSourceGetsOnlyTheReconnectFix() {
        XCTAssertEqual(
            RunIssuesPanel.suggestedFixes(for: entries, stopReason: .sourceUnreachable),
            [
                "Reconnect the NAS or drive that holds your source folder, then preview again to copy the rest.",
                "Your originals are not changed while you resolve these problems.",
            ]
        )
    }

    func testTheReconnectFixIsTranslated() throws {
        let german = try germanAppBundle()
        let translated = RunIssuesPanel.suggestedFixes(for: entries, stopReason: .sourceUnreachable, bundle: german)
        XCTAssertEqual(translated.count, 2)
        XCTAssertEqual(
            translated.first,
            "Verbinde das NAS oder Laufwerk mit deinem Quellordner erneut und erstelle die Vorschau noch einmal, um den Rest zu kopieren."
        )
    }

    func testTheWorkspaceModelReadsTheStopReasonFromTheSummary() {
        XCTAssertEqual(model(stopReason: .sourceUnreachable).stopReason, .sourceUnreachable)
        XCTAssertNil(model(stopReason: nil).stopReason)
    }

    private func model(stopReason: RunStopReason?) -> RunWorkspaceModel {
        RunWorkspaceModel(
            context: RunWorkspaceContext(
                status: .failed,
                currentMode: .transfer,
                currentTaskTitle: "",
                currentPhase: nil,
                progress: 1,
                metrics: RunMetrics(),
                summary: RunSummary(
                    status: .failed,
                    title: "Transfer stopped",
                    metrics: RunMetrics(),
                    artifacts: RunArtifactPaths(),
                    stopReason: stopReason
                ),
                lastErrorMessage: nil,
                warningCount: 0,
                errorCount: 1,
                issueCount: 1,
                logEntries: [],
                historyDestinationRoot: "",
                currentSourceRoot: "",
                canStartRun: true
            )
        )
    }
}
