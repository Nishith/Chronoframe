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

/// The Fix Camera Clock table at the sheet's smallest width and
/// at a 1019 pt window (chronoframe-planning#117). These lay out the real
/// views offscreen and read the frames; they do not look at pixels.
@MainActor
final class BatchClockSheetLayoutTests: XCTestCase {
    /// The sheet is the smallest width in a 1019 pt window.
    private static let widths: [CGFloat] = [BatchClockSheet.minimumWidth, 1_019]
    private static let locales = ["en_US", "en_GB", "de_DE", "de_US", "de_CH", "de_AT"]
    /// What `NSTableView` adds around five columns: the gaps between them and the row insets.
    private static let tableChrome: CGFloat = 100
    private static let legacyScrollerWidth: CGFloat = 17

    // MARK: - Measurements

    /// No month, day or time is wider than the width reserved for a date.
    func testReservedDateWidthHoldsEveryDate() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
        for identifier in Self.locales {
            let locale = Locale(identifier: identifier)
            let reserved = BatchClockColumnWidths.fitting(locale: locale).date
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

    /// The columns' minimum widths fit the sheet without scrolling sideways, even
    /// with an always-visible scroll bar, so the sheet need not grow.
    func testColumnMinimumsFitTheNarrowestSheet() {
        let available = BatchClockSheet.minimumWidth - 2 * DesignTokens.Layout.contentPadding
        for identifier in Self.locales {
            let columns = BatchClockColumnWidths.fitting(locale: Locale(identifier: identifier))
            // New Folder has no minimum of its own here; it takes what is left.
            let needed = columns.file + 2 * columns.date + 2 * columns.folderNow
                + Self.tableChrome + Self.legacyScrollerWidth
            XCTAssertLessThanOrEqual(needed, available, "\(identifier): \(columns)")
        }
    }

    // MARK: - The real table

    func testTableColumnsHoldEnglishDates() async throws {
        try await assertTableFits(dateLocale: "en_US")
    }

    func testTableColumnsHoldGermanDates() async throws {
        for identifier in ["de_DE", "de_US"] {
            try await assertTableFits(dateLocale: identifier)
        }
    }

    private func assertTableFits(dateLocale: String) async throws {
        let locale = Locale(identifier: dateLocale)
        let required = BatchClockColumnWidths.fitting(locale: locale)
        let model = await preparedModel()
        for width in Self.widths {
            let sheet = BatchClockSheet(model: model, dateLocale: locale)
                .environment(\.locale, locale)
            let tables = try await tableViews(in: sheet, width: width, name: dateLocale)
            let table = try XCTUnwrap(tables.first { $0.numberOfColumns == 5 }, "no preview table")
            let columns = table.tableColumns.map(\.width)
            let note = "\(dateLocale) at \(width): \(columns)"
            XCTAssertGreaterThanOrEqual(columns[0], required.file, "File, \(note)")
            XCTAssertGreaterThanOrEqual(columns[1], required.date, "Date Now, \(note)")
            XCTAssertGreaterThanOrEqual(columns[2], required.date, "New Date, \(note)")
            XCTAssertGreaterThanOrEqual(columns[3], required.folderNow, "Folder Now, \(note)")
            let visible = try XCTUnwrap(table.enclosingScrollView).contentView.bounds.width
            XCTAssertLessThanOrEqual(table.frame.width, visible + 0.5, "scrolls sideways, \(note)")
        }
    }

    /// A long camera name with a five-digit count fits the camera list.
    func testCameraListHoldsALongNameWithAFiveDigitCount() async throws {
        let model = await preparedModel()
        let sheet = BatchClockSheet(model: model, dateLocale: Locale(identifier: "en_US"))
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
    private func tableViews(in view: some View, width: CGFloat, name: String = "sheet") async throws -> [NSTableView] {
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
        // Off unless a directory is named: a picture for a person to look at.
        if let directory = ProcessInfo.processInfo.environment["BATCH_CLOCK_RENDER_DIR"],
           let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let columns = found.first { $0.numberOfColumns == 5 }?.tableColumns.map(\.width) ?? []
            print("RENDER \(name)-\(Int(width)) columns \(columns)")
            try bitmap.representation(using: .png, properties: [:])?
                .write(to: URL(fileURLWithPath: directory).appendingPathComponent("\(name)-\(Int(width)).png"))
        }
        withExtendedLifetime(window) {}
        return found
    }

    private static func tables(in node: NSView) -> [NSTableView] {
        ((node as? NSTableView).map { [$0] } ?? []) + node.subviews.flatMap { tables(in: $0) }
    }
}
