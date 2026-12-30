import XCTest
@testable import ChronoframeApp
#if canImport(ChronoframeAppCore)
import ChronoframeAppCore
#endif

/// The words around a count, at each place that used to format the number itself. These
/// strings must not change when the formatting is shared (chronoframe-planning#165).
@MainActor
final class CountTextTests: XCTestCase {
    private let english = Locale(identifier: "en_US")
    private let german = Locale(identifier: "de_DE")

    func testRunScreenFigures() {
        let model = RunWorkspaceModel(context: RunWorkspaceContext(
            status: .dryRunFinished, currentMode: .preview, currentTaskTitle: "", currentPhase: nil,
            progress: 1, metrics: RunMetrics(), summary: nil, lastErrorMessage: nil,
            warningCount: 10_100, errorCount: 0, issueCount: 0, logEntries: [],
            historyDestinationRoot: "", currentSourceRoot: "", canStartRun: true
        ))
        let expected = 10_100.formatted(.number)
        XCTAssertEqual(model.warningCountText, expected)
        XCTAssertEqual(model.problemCountText, expected)
        XCTAssertEqual(model.errorCountText, "0")
    }

    func testPreviewHeadline() {
        let metrics = RunMetrics(plannedCount: 20_000)
        XCTAssertEqual(
            RunPreviewHeadline(metrics: metrics, review: PreviewReviewSummary(), isStale: false, locale: english).sentence,
            "20,000 photos and videos will be copied. Nothing has been copied yet."
        )
        XCTAssertEqual(
            RunPreviewHeadline(metrics: metrics, review: PreviewReviewSummary(), isStale: false, locale: german).sentence,
            "20.000 photos and videos will be copied. Nothing has been copied yet."
        )
    }

    func testPhotosImportCounts() {
        XCTAssertEqual(
            PhotosImportEditsSummaryText.countsLine(originals: 20_000, edited: 1_250, couldNotSave: 0, locale: english),
            "Originals: 20,000 · Edited versions: 1,250 · Could not save: 0"
        )
        XCTAssertEqual(
            PluralPhrases.editedPhotosWillAlsoBeSaved(1_250, locale: german),
            "1.250 edited photos will also be saved"
        )
        XCTAssertEqual(
            PhotosPreparationText.supersedeMessage(readyCount: 20_000, locale: english),
            "Starting a new import discards the 20,000 prepared items from the interrupted one. Your Photos library is not affected either way."
        )
        XCTAssertEqual(
            PhotosPreparationText.supersedeMessage(readyCount: 20_000, locale: german),
            "Starting a new import discards the 20.000 prepared items from the interrupted one. Your Photos library is not affected either way."
        )
    }

    /// Photos preparation used `NumberFormatter`; the shared text must write what it wrote.
    func testSharedCountTextMatchesTheDecimalNumberFormatter() {
        for identifier in ["en_US", "de_DE", "de_CH", "fr_FR", "es_ES", "en_IN", "pl_PL", "pt_PT", "ar_EG", "hi_IN"] {
            let locale = Locale(identifier: identifier)
            let formatter = NumberFormatter()
            formatter.numberStyle = .decimal
            formatter.locale = locale
            for value in [0, 7, 999, 1_000, 1_250, 10_100, 100_000, 1_234_567] {
                XCTAssertEqual(
                    value.formatted(.number.locale(locale)),
                    formatter.string(from: NSNumber(value: value)),
                    "\(identifier) \(value)"
                )
            }
        }
    }
}
