#if canImport(ChronoframeAppCore)
import ChronoframeAppCore
#endif
#if canImport(ChronoframeCore)
import ChronoframeCore
#endif
import AppKit
import SwiftUI
import XCTest
@testable import ChronoframeApp

/// The Fix Camera Clock table and shift fields at the sheet's smallest width and
/// at a 1019 pt window (chronoframe-planning#117 and #118). These lay out the real
/// views offscreen and read the frames; they do not look at pixels.
@MainActor
final class BatchClockSheetLayoutTests: XCTestCase {
    /// The sheet is the smallest width in a 1019 pt window.
    private static let widths: [CGFloat] = [BatchClockSheet.minimumWidth, 1_019]
    private static let locales = ["en_US", "en_GB", "de_DE", "de_US", "de_CH", "de_AT"]
    /// What `NSTableView` adds around five columns: the gaps between them and the row insets.
    private static let tableChrome: CGFloat = 100
    private static let legacyScrollerWidth: CGFloat = 17

    private func germanString(_ key: String) throws -> String {
        AppLocalization.string(key, bundle: try germanAppBundle())
    }

    // MARK: - Measurements

    /// No month, day or time is wider than the width reserved for a date.
    func testReservedDateWidthHoldsEveryDate() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
        for identifier in Self.locales {
            let locale = Locale(identifier: identifier)
            let reserved = BatchClockColumnWidths.fitting(
                locale: locale, movesTitle: "Moves", folderNowTitle: "Folder Now"
            ).date
            var widest: (width: CGFloat, text: String) = (0, "")
            for year in [2000, 2024, 2028] {
                for month in 1...12 {
                    for day in [1, 8, 11, 20, 28] {
                        for (hour, minute) in [(0, 0), (1, 11), (10, 58), (12, 44), (20, 8), (23, 59)] {
                            let date = calendar.date(from: DateComponents(
                                year: year, month: month, day: day, hour: hour, minute: minute
                            ))!
                            let text = PreviewReviewDateText.string(
                                for: date, source: .photoMetadata, bucketTimeZoneOffsetSeconds: 0,
                                includesTime: true, locale: locale
                            )
                            let width = (text as NSString).size(withAttributes: [.font: font]).width
                            if width > widest.width { widest = (width, text) }
                        }
                    }
                }
            }
            XCTAssertLessThanOrEqual(widest.width, reserved, "\(identifier): \(widest.text)")
        }
    }

    /// The reserved New Folder width holds the folder and the badge SwiftUI draws.
    func testReservedNewFolderWidthHoldsTheGermanFolderAndBadge() throws {
        let moves = try germanString("Moves")
        XCTAssertNotEqual(moves, "Moves")
        let cell = HStack(spacing: BatchClockColumnWidths.badgeSpacing) {
            Text(verbatim: "2028/08/28")
            MeridianStatusBadge(title: moves, tint: .blue)
        }
        .fixedSize()
        let drawn = NSHostingController(rootView: cell)
            .sizeThatFits(in: CGSize(width: 2_000, height: 200)).width
        let reserved = BatchClockColumnWidths.fitting(
            locale: Locale(identifier: "de_DE"), movesTitle: moves, folderNowTitle: try germanString("Folder Now")
        )
        XCTAssertLessThanOrEqual(drawn, reserved.newFolder)
    }

    /// The columns' minimum widths fit the sheet without scrolling sideways, even
    /// with an always-visible scroll bar, so the sheet need not grow.
    func testColumnMinimumsFitTheNarrowestSheet() throws {
        let available = BatchClockSheet.minimumWidth - 2 * DesignTokens.Layout.contentPadding
        for language in [nil, try germanAppBundle()] {
            let moves = language.map { AppLocalization.string("Moves", bundle: $0) } ?? "Moves"
            let folderNow = language.map { AppLocalization.string("Folder Now", bundle: $0) } ?? "Folder Now"
            for identifier in Self.locales {
                let columns = BatchClockColumnWidths.fitting(
                    locale: Locale(identifier: identifier), movesTitle: moves, folderNowTitle: folderNow
                )
                let needed = columns.file + 2 * columns.date + columns.folderNow + columns.newFolder
                    + Self.tableChrome + Self.legacyScrollerWidth
                XCTAssertLessThanOrEqual(needed, available, "\(identifier), \(moves): \(columns)")
            }
        }
    }

    // MARK: - The real table

    func testTableColumnsHoldEnglishDates() async throws {
        try await assertTableFits(dateLocale: "en_US", movesTitle: "Moves", folderNowTitle: "Folder Now")
    }

    /// The widest dates beside the widest titles, a pair no single language has: the
    /// Folder Now title gives way, and the table still does not scroll sideways.
    func testTableColumnsHoldEnglishDatesBesideGermanTitles() async throws {
        try await assertTableFits(
            dateLocale: "en_US", movesTitle: try germanString("Moves"),
            folderNowTitle: try germanString("Folder Now")
        )
    }

    func testTableColumnsHoldGermanDatesAndBadge() async throws {
        for identifier in ["de_DE", "de_US"] {
            try await assertTableFits(
                dateLocale: identifier, movesTitle: try germanString("Moves"),
                folderNowTitle: try germanString("Folder Now")
            )
        }
    }

    private func assertTableFits(dateLocale: String, movesTitle: String, folderNowTitle: String) async throws {
        let locale = Locale(identifier: dateLocale)
        let required = BatchClockColumnWidths.fitting(
            locale: locale, movesTitle: movesTitle, folderNowTitle: folderNowTitle
        )
        let model = await preparedModel()
        for width in Self.widths {
            let sheet = BatchClockSheet(
                model: model, dateLocale: locale, movesTitle: movesTitle, folderNowTitle: folderNowTitle
            )
                .environment(\.locale, locale)
            let tables = try await tableViews(in: sheet, width: width)
            let table = try XCTUnwrap(tables.first { $0.numberOfColumns == 5 }, "no preview table")
            let columns = table.tableColumns.map(\.width)
            let note = "\(dateLocale) at \(width): \(columns)"
            XCTAssertGreaterThanOrEqual(columns[0], required.file, "File, \(note)")
            XCTAssertGreaterThanOrEqual(columns[1], required.date, "Date Now, \(note)")
            XCTAssertGreaterThanOrEqual(columns[2], required.date, "New Date, \(note)")
            XCTAssertGreaterThanOrEqual(columns[3], required.folderNow, "Folder Now, \(note)")
            XCTAssertGreaterThanOrEqual(columns[4], required.newFolder, "New Folder, \(note)")
            let visible = try XCTUnwrap(table.enclosingScrollView).contentView.bounds.width
            XCTAssertLessThanOrEqual(table.frame.width, visible + 0.5, "scrolls sideways, \(note)")
        }
    }

    /// Every German column title is drawn in full in the narrowest sheet
    /// (chronoframe-planning#189). The header cells are the real table's own.
    func testTableColumnsHoldTheirGermanTitles() async throws {
        let titles = try ["File", "Date Now", "New Date", "Folder Now", "New Folder"].map { try germanString($0) }
        XCTAssertNotEqual(titles[3], "Folder Now")
        let model = await preparedModel()
        for identifier in ["de_DE", "de_US"] {
            let locale = Locale(identifier: identifier)
            let sheet = BatchClockSheet(
                model: model, dateLocale: locale,
                movesTitle: try germanString("Moves"), folderNowTitle: titles[3]
            )
            .environment(\.locale, locale)
            let tables = try await tableViews(in: sheet, width: BatchClockSheet.minimumWidth)
            let table = try XCTUnwrap(tables.first { $0.numberOfColumns == 5 }, "no preview table")
            XCTAssertEqual(table.tableColumns[3].title, titles[3])
            for (column, title) in zip(table.tableColumns, titles) {
                let cell = try XCTUnwrap(column.headerCell.copy() as? NSTableHeaderCell)
                cell.stringValue = title
                XCTAssertGreaterThanOrEqual(column.width, cell.cellSize.width, "\(title), \(identifier)")
            }
        }
    }

    /// A long camera name with a five-digit count fits the camera list.
    func testCameraListHoldsALongNameWithAFiveDigitCount() async throws {
        let model = await preparedModel()
        let sheet = BatchClockSheet(model: model, dateLocale: Locale(identifier: "en_US"), movesTitle: "Moves")
        let lists = try await tableViews(in: sheet, width: BatchClockSheet.minimumWidth)
            .filter { $0.numberOfColumns == 1 }
        XCTAssertEqual(lists.count, 2)
        let font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
        func measure(_ text: String) -> CGFloat {
            ceil((text as NSString).size(withAttributes: [.font: font]).width)
        }
        // Name, the row's two gaps and spacer, then the count.
        let needed = measure("Canon EOS 5D Mark IV") + 8 + 4 + 8 + measure("20,000")
        for list in lists {
            XCTAssertGreaterThanOrEqual(list.tableColumns[0].width, needed)
        }
    }

    // MARK: - Shift fields

    private var shiftRowWidth: CGFloat {
        BatchClockSheet.minimumWidth - 2 * DesignTokens.Layout.contentPadding
    }

    private func germanShiftRow() throws -> BatchClockShiftRow {
        // A key with no translation is drawn as it is, so these lay out the German words.
        var titles = BatchClockShiftRow.Titles()
        titles.days = LocalizedStringKey(try germanString("Days"))
        titles.hours = LocalizedStringKey(try germanString("Hours"))
        titles.minutes = LocalizedStringKey(try germanString("Minutes"))
        titles.seconds = LocalizedStringKey(try germanString("Seconds"))
        return BatchClockShiftRow(
            direction: .constant(.later), days: .constant(3650), hours: .constant(23),
            minutes: .constant(59), seconds: .constant(59), titles: titles
        )
    }

    private func height(of view: some View, width: CGFloat) -> CGFloat {
        NSHostingController(rootView: view).sizeThatFits(in: CGSize(width: width, height: 10_000)).height
    }

    func testShiftFieldsWithGermanUnitsFitOneLineInTheNarrowestSheet() throws {
        let row = try germanShiftRow()
        XCTAssertEqual(height(of: row, width: shiftRowWidth), height(of: row, width: 2_000))
    }

    /// With less room, whole fields move down; no unit name breaks.
    func testShiftFieldsWrapBetweenFields() throws {
        let row = try germanShiftRow()
        let oneLine = height(of: row, width: 2_000)
        let twoLines = height(of: row, width: 600)
        XCTAssertEqual(twoLines, 2 * oneLine + BatchClockShiftRow.lineSpacing, accuracy: 1)
        let drawn = NSHostingController(rootView: row).sizeThatFits(in: CGSize(width: 600, height: 10_000)).width
        XCTAssertLessThanOrEqual(drawn, 600)
    }

    // MARK: - Helpers

    private func preparedModel() async -> BatchClockSheetModel {
        let items = (1...30).map { number in
            PreviewReviewItem(
                sourcePath: "/src/trip/NIKON_\(String(format: "%04d", number)).JPG",
                identityRawValue: "\(1_000 + number)_digest\(number)",
                resolvedDate: Date(timeIntervalSince1970: 1_759_100_000 + Double(number) * 100),
                dateSource: .photoMetadata,
                dateConfidence: .high,
                plannedDestinationPath: nil,
                status: .ready,
                issues: [],
                bucketTimeZoneOffsetSeconds: 0,
                cameraModel: "Canon EOS 5D Mark IV"
            )
        }
        let model = BatchClockSheetModel(
            items: items,
            context: BatchClockContext(sourceRoot: "/src", destinationRoot: "/dst", folderStructure: .yyyyMMDD),
            applier: BatchClockSheetModel.Applier(apply: { _, _ in nil }, failureMessage: { nil }),
            loadPartners: { _ in [:] },
            debounce: .milliseconds(1)
        )
        await model.prepare()
        // Three days later, so every row moves and carries the badge.
        model.days = 3
        await model.waitUntilIdle()
        return model
    }

    /// Lays the view out in an offscreen window and returns its table views once
    /// the preview table has rows.
    private func tableViews(in view: some View, width: CGFloat) async throws -> [NSTableView] {
        let host = NSHostingView(rootView: view)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: width, height: 780),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.contentView = host
        let laidOut = await waitForCondition(timeoutNanoseconds: 10_000_000_000) {
            host.layoutSubtreeIfNeeded()
            return Self.tables(in: host).contains { $0.numberOfColumns == 5 && $0.numberOfRows > 0 }
        }
        XCTAssertTrue(laidOut, "the preview table never appeared")
        // Column widths settle one pass after the rows arrive.
        try await Task.sleep(nanoseconds: 300_000_000)
        host.layoutSubtreeIfNeeded()
        let found = Self.tables(in: host)
        withExtendedLifetime(window) {}
        return found
    }

    private static func tables(in node: NSView) -> [NSTableView] {
        ((node as? NSTableView).map { [$0] } ?? []) + node.subviews.flatMap { tables(in: $0) }
    }
}
