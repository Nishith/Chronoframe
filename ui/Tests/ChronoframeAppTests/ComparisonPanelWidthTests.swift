import AppKit
import SwiftUI
import XCTest
@testable import ChronoframeApp

/// The Deduplicate review shows the comparison beside the group list in an inspector column.
/// A minimum width on the comparison itself overrides the column's, and takes that room from
/// the review.
@MainActor
final class ComparisonPanelWidthTests: XCTestCase {
    func testComparisonFitsTheNarrowestPanel() {
        assertFitsTheNarrowestPanel(language: "en")
    }

    func testGermanComparisonFitsTheNarrowestPanel() throws {
        try requireCompiledGermanStrings()
        assertFitsTheNarrowestPanel(language: "de")
    }

    private func assertFitsTheNarrowestPanel(language: String, line: UInt = #line) {
        let view = ComparisonOverlayView(leftPath: "/photos/IMG_0001.jpg", rightPath: "/photos/IMG_0002.jpg")
            .environment(\.locale, Locale(identifier: language))
        let minimum = NSHostingController(rootView: view).sizeThatFits(in: .zero)
        XCTAssertLessThanOrEqual(minimum.width, 300, "minimum size \(minimum)", line: line)
    }
}
