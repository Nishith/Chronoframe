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

#if CHRONOFRAME_UI_FIXTURES
/// The date buttons of a preview review row keep their whole titles at every row width
/// (chronoframe-planning#189). These lay out the real row offscreen and read the frames.
@MainActor
final class PreviewReviewRowLayoutTests: XCTestCase {
    private static let buttons: [LayoutProbeName] = [.previewReviewUseAlternativeDate, .previewReviewKeepDate]

    func testGermanDateButtonsAreNeverCutOff() throws {
        let german = try germanAppBundle()
        let useDate = AppLocalization.format("Use %@ Date", "Google Takeout", bundle: german)
        XCTAssertNotEqual(useDate, "Use Google Takeout Date")
        // A key with no translation is drawn as it is, so this lays out the German words.
        try assertButtonsKeepTheirWidth(titles: PreviewReviewRow.Titles(
            useAlternative: LocalizedStringKey(useDate),
            keep: LocalizedStringKey(AppLocalization.string("Keep This Date", bundle: german)),
            save: LocalizedStringKey(AppLocalization.string("Save", bundle: german))
        ), locale: "de_DE")
    }

    func testEnglishDateButtonsAreNeverCutOff() throws {
        try assertButtonsKeepTheirWidth(titles: PreviewReviewRow.Titles(), locale: "en_US")
    }

    private func assertButtonsKeepTheirWidth(titles: PreviewReviewRow.Titles, locale: String) throws {
        let store = PreviewReviewStore()
        let item = PreviewReviewItem(
            sourcePath: "/src/PXL_00006.jpg",
            identityRawValue: "1_digest",
            resolvedDate: Date(timeIntervalSince1970: 1_549_843_200),
            dateSource: .photoMetadata,
            dateConfidence: .high,
            plannedDestinationPath: "/dst/2019/02/11/2019-02-11_001.jpg",
            status: .ready,
            issues: [.conflictingDates],
            alternativeDate: DateReviewAlternative(
                date: Date(timeIntervalSince1970: 1_546_387_200), source: .takeoutMetadata
            )
        )
        func widths(at rowWidth: CGFloat) throws -> [CGFloat] {
            let row = PreviewReviewRow(item: item, store: store, isSelected: false, titles: titles, onSelect: {})
                .environment(\.locale, Locale(identifier: locale))
                .frame(width: rowWidth)
            let host = NSHostingView(rootView: row)
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: rowWidth, height: 500),
                styleMask: [.borderless], backing: .buffered, defer: false
            )
            window.isReleasedWhenClosed = false
            window.contentView = host
            defer {
                window.contentView = nil
                window.close()
            }
            host.layoutSubtreeIfNeeded()
            let probes = Self.probes(in: host)
            return try Self.buttons.map { name in
                try XCTUnwrap(probes.first { $0.name == name }, "\(name) at \(rowWidth)").bounds.width
            }
        }

        let whole = try widths(at: 2_000)
        for rowWidth in stride(from: CGFloat(500), through: 1_400, by: 20) {
            for (index, width) in try widths(at: rowWidth).enumerated() {
                XCTAssertGreaterThanOrEqual(
                    width, whole[index] - 0.5, "\(Self.buttons[index].rawValue) in a \(rowWidth) pt row, \(locale)"
                )
            }
        }
    }

    private static func probes(in view: NSView) -> [LayoutProbeView] {
        ((view as? LayoutProbeView).map { [$0] } ?? []) + view.subviews.flatMap { probes(in: $0) }
    }
}
#endif
