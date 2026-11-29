#if canImport(ChronoframeCore)
import ChronoframeCore
#endif
import XCTest
@testable import ChronoframeApp

/// C-25: the folder picture on the preview. Counts come from `newFilesByMonth`,
/// never from the histogram, and undated files are left out.
@MainActor
final class LayoutPictureModelTests: XCTestCase {
    private let months: [String: Int] = [
        "2026-10": 212,
        "2026-09": 148,
        "2025-12": 40,
    ]

    func testCardsForThreeDateLayouts() {
        let cards = LayoutPictureModel.cards(newFilesByMonth: months, selected: .yyyyMM)

        XCTAssertEqual(LayoutPictureModel.offered, [.yyyyMM, .yyyyMMDD, .yyyy])
        XCTAssertEqual(cards.map(\.structure), [.yyyyMM, .yyyyMMDD, .yyyy])
        XCTAssertEqual(cards.map(\.id), [.yyyyMM, .yyyyMMDD, .yyyy])
        XCTAssertEqual(cards.map(\.title), LayoutPictureModel.offered.map(FolderLayoutPresentation.title))
    }

    func testLinesUseNewFilesByMonthNewestFirst() {
        let cards = LayoutPictureModel.cards(newFilesByMonth: months, selected: .yyyyMM)

        let monthCard = cards[0]
        XCTAssertEqual(monthCard.lines, [
            "2026/", "  10/  · 212", "  09/  · 148",
            "2025/", "  12/  · 40",
        ])

        let dayCard = cards[1]
        XCTAssertEqual(dayCard.lines, [
            "2026/", "  10/  · 212", "    one folder per day", "  09/  · 148",
            "2025/", "  12/  · 40",
        ])

        let yearCard = cards[2]
        XCTAssertEqual(yearCard.lines, ["2026/  · 360", "2025/  · 40"])

        // Undated files are left out, not folded into a month.
        let withUnknown = LayoutPictureModel.cards(newFilesByMonth: months.merging(["Unknown": 99]) { $1 }, selected: .yyyyMM)
        XCTAssertEqual(withUnknown[0].lines, monthCard.lines)
        XCTAssertEqual(withUnknown[2].lines, yearCard.lines)
    }

    func testNoCardsWithoutMonthCounts() {
        XCTAssertTrue(LayoutPictureModel.cards(newFilesByMonth: [:], selected: .yyyyMM).isEmpty)
        XCTAssertTrue(LayoutPictureModel.cards(newFilesByMonth: ["Unknown": 12], selected: .yyyyMM).isEmpty)
    }

    func testFooterCounts() {
        let cards = LayoutPictureModel.cards(newFilesByMonth: months, selected: .yyyyMM)
        XCTAssertEqual(cards[0].footer, "3 folders")
        XCTAssertEqual(cards[1].footer, "One folder for each day")
        XCTAssertEqual(cards[2].footer, "2 folders")

        let single = LayoutPictureModel.cards(newFilesByMonth: ["2026-10": 5], selected: .yyyyMM)
        XCTAssertEqual(single[0].footer, "1 folder")
        XCTAssertEqual(single[2].footer, "1 folder")
    }

    func testSelectedCardMatchesPreference() {
        for selected in LayoutPictureModel.offered {
            let cards = LayoutPictureModel.cards(newFilesByMonth: months, selected: selected)
            XCTAssertEqual(cards.filter(\.isSelected).map(\.structure), [selected])
        }

        // A layout that is not offered selects no card.
        let none = LayoutPictureModel.cards(newFilesByMonth: months, selected: .flat)
        XCTAssertTrue(none.allSatisfy { !$0.isSelected })
    }

    func testAtMostSixLines() {
        var many: [String: Int] = [:]
        for year in 2020...2026 {
            for month in 1...12 {
                many[String(format: "%04d-%02d", year, month)] = 10
            }
        }
        let cards = LayoutPictureModel.cards(newFilesByMonth: many, selected: .yyyyMM)

        for card in cards {
            XCTAssertLessThanOrEqual(card.lines.count, 6, card.title)
        }
        XCTAssertEqual(cards[0].lines, ["2026/", "  12/  · 10", "  11/  · 10", "  10/  · 10", "  09/  · 10", "  08/  · 10"])
        XCTAssertEqual(cards[1].lines, ["2026/", "  12/  · 10", "    one folder per day", "  11/  · 10", "  10/  · 10", "  09/  · 10"])
        XCTAssertEqual(cards[2].lines.count, 6)
        XCTAssertEqual(cards[2].footer, "7 folders")
        XCTAssertEqual(cards[0].footer, "84 folders")
    }

    // MARK: - Section behavior

    private func restart(
        current: FolderStructure = .yyyyMM,
        chosen: FolderStructure = .yyyy,
        isRunning: Bool = false,
        isDedupeWorking: Bool = false,
        hasActiveImport: Bool = false,
        canStartPreview: Bool = true
    ) -> Bool {
        RunLayoutPictureSection.shouldRestartPreview(
            current: current,
            chosen: chosen,
            isRunning: isRunning,
            isDedupeWorking: isDedupeWorking,
            hasActiveImport: hasActiveImport,
            canStartPreview: canStartPreview
        )
    }

    func testSectionStartsAPreviewOnlyForADifferentIdleChoice() {
        // A normal ready preview restarts.
        XCTAssertTrue(restart())
        // The same card is a no-op.
        XCTAssertFalse(restart(chosen: .yyyyMM))
        // A run in progress blocks it.
        XCTAssertFalse(restart(isRunning: true))
    }

    func testSectionDoesNotChangeLayoutWhenThePreviewCannotBeRebuilt() {
        // Duplicate cleanup in flight: startPreview() would return early.
        XCTAssertFalse(restart(isDedupeWorking: true))
        // Setup paths not ready: startPreview() would return early.
        XCTAssertFalse(restart(canStartPreview: false))
        // An import preview would be discarded and replaced by a Setup preview.
        XCTAssertFalse(restart(hasActiveImport: true))
    }

    func testSectionShowsTheOneLineInsteadOfCardsForAnImportPreview() {
        XCTAssertNil(RunLayoutPictureSection.layoutLine(for: .yyyyMM, hasActiveImport: false))
        XCTAssertEqual(
            RunLayoutPictureSection.layoutLine(for: .yyyyMM, hasActiveImport: true),
            "Layout: Year / Month. Change it in Settings."
        )
        XCTAssertEqual(
            RunLayoutPictureSection.layoutLine(for: .flat, hasActiveImport: true),
            "Layout: One folder. Change it in Settings."
        )
    }

    func testSectionShowsOneLineForLayoutsThatAreNotOffered() {
        XCTAssertEqual(
            RunLayoutPictureSection.layoutLine(for: .flat),
            "Layout: One folder. Change it in Settings."
        )
        XCTAssertEqual(
            RunLayoutPictureSection.layoutLine(for: .yyyyMonEvent),
            "Layout: Year / Month / Event. Change it in Settings."
        )
        XCTAssertNil(RunLayoutPictureSection.layoutLine(for: .yyyyMM))
        XCTAssertEqual(RunLayoutPictureSection.duplicateCaption(count: 1_204), "\((1_204).formatted()) exact copies go to a separate Duplicate folder.")
        XCTAssertEqual(RunLayoutPictureSection.duplicateCaption(count: 1), "1 exact copy goes to a separate Duplicate folder.")
    }
}
