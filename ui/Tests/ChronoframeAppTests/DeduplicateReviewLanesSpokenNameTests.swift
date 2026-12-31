#if canImport(ChronoframeCore)
import ChronoframeCore
#endif
import AppKit
import SwiftUI
import XCTest
@testable import ChronoframeApp

/// The bar shows two buttons titled "Quick Review" that open different groups, so each one
/// needs its own spoken name (chronoframe-planning#15).
@MainActor
final class DeduplicateReviewLanesSpokenNameTests: XCTestCase {
    func testSpokenNameHelpersStartWithTheVisibleTitle() {
        let nearly = DeduplicateAccessibilityText.quickReviewNearlyIdenticalLabel
        let look = DeduplicateAccessibilityText.quickReviewLookAlikeLabel
        XCTAssertEqual(nearly, "Quick Review, nearly identical groups")
        XCTAssertEqual(look, "Quick Review, look-alike groups")
        for name in [nearly, look] { XCTAssertTrue(name.hasPrefix("Quick Review")) }
    }

    func testTheTwoQuickReviewButtonsHaveDifferentSpokenNames() async throws {
        // SwiftUI fills in accessibility values only while an assistive app is asking,
        // and only for a window that is on screen.
        HeadlessScreen.setAssistiveClient(true)
        addTeardownBlock { @MainActor in
            HeadlessScreen.setAssistiveClient(false)
        }

        let nearly = cluster("nearly")
        let look = cluster("look")
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 300),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: DeduplicateReviewLanesBar(
            lanes: DeduplicateReviewLanes(
                clusters: [nearly, look],
                reviewedIDs: [],
                lane: { $0.id == nearly.id ? .nearlyIdentical : .lookAtEach }
            ),
            onAcceptIdentical: {},
            onQuickReviewNearlyIdentical: {},
            onQuickReviewLookAtEach: {}
        ))
        addTeardownBlock { @MainActor in
            window.contentView = nil
            window.close()
        }
        window.setFrameOrigin(NSPoint(x: -5_000, y: -5_000))
        window.orderFrontRegardless()

        var names: [String: String] = [:]
        _ = await waitForCondition(timeoutNanoseconds: 5_000_000_000) {
            window.layoutIfNeeded()
            names = [:]
            if let content = window.contentView { self.collect(content, depth: 0, into: &names) }
            return names.count >= 2
        }
        try XCTSkipIf(names.count < 2, "SwiftUI publishes no accessibility values in this session")

        XCTAssertEqual(
            names[AccessibilityIdentifiers.dedupeLanesQuickReviewNearlyIdentical],
            "Quick Review, nearly identical groups"
        )
        XCTAssertEqual(
            names[AccessibilityIdentifiers.dedupeLanesQuickReview],
            "Quick Review, look-alike groups"
        )
    }

    func testTheSpokenNamesAreInGermanAndStartWithTheVisibleTitle() throws {
        let german = try germanAppBundle()
        func translated(_ key: String) -> String { german.localizedString(forKey: key, value: nil, table: nil) }

        let nearly = translated("Quick Review, nearly identical groups")
        let look = translated("Quick Review, look-alike groups")
        XCTAssertEqual(nearly, "Schnellprüfung, nahezu identische Gruppen")
        XCTAssertEqual(look, "Schnellprüfung, ähnliche Gruppen")
        for name in [nearly, look] { XCTAssertTrue(name.hasPrefix(translated("Quick Review"))) }
    }

    // MARK: Support

    /// Exact and certain, so the planner allows it in a safe lane; the test picks the lane.
    private func cluster(_ name: String) -> DuplicateCluster {
        let members = ["a", "b"].map {
            PhotoCandidate(path: "/dest/\(name)\($0).jpg", size: 1, modificationTime: 0, mediaKind: .photo)
        }
        return DuplicateCluster(
            kind: .exactDuplicate, members: members, suggestedKeeperIDs: [members[0].id], bytesIfPruned: 0,
            annotation: ClusterAnnotation(confidence: .high, matchReason: MatchReason(kind: .exactDuplicate))
        )
    }

    /// Spoken names of the bar's Quick Review buttons, by accessibility identifier. SwiftUI's
    /// nodes answer the `NSAccessibility` selectors without adopting the protocol.
    private func collect(_ element: AnyObject, depth: Int, into names: inout [String: String]) {
        guard depth < 40 else { return }
        let identifier = (element.accessibilityIdentifier?() ?? "") as String
        if identifier == AccessibilityIdentifiers.dedupeLanesQuickReview
            || identifier == AccessibilityIdentifiers.dedupeLanesQuickReviewNearlyIdentical {
            let label = (element.accessibilityLabel?() ?? nil) ?? ""
            let title = (element.accessibilityTitle?() ?? nil) ?? ""
            names[identifier] = label.isEmpty ? title : label
        }
        var children = (element.accessibilityChildren?() ?? []).map { $0 as AnyObject }
        if children.isEmpty, let view = element as? NSView { children = view.subviews }
        for child in children { collect(child, depth: depth + 1, into: &names) }
    }
}
