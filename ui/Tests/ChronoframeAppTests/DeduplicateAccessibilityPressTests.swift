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
/// VoiceOver's press (VO-Space) runs an element's default accessibility action. A group row
/// and a photo thumbnail are announced as buttons, so a press must select them
/// (chronoframe-planning#186).
@MainActor
final class DeduplicateAccessibilityPressTests: XCTestCase {
    private final class Selection: ObservableObject {
        @Published var clusterID: UUID?
        @Published var memberPath: String?
    }

    private struct Host: View {
        @ObservedObject var selection: Selection
        @ObservedObject var store: DeduplicateSessionStore
        @StateObject private var loader = DedupeThumbnailLoader()
        @State private var filter: DedupeClusterConfidenceFilter = .all
        @AccessibilityFocusState private var accessibilityFocus: UUID?

        var body: some View {
            HStack(spacing: 0) {
                ClusterListPane(
                    sessionStore: store,
                    clusters: DedupeReviewOrder.sorted(store.clusters),
                    decisions: store.decisions,
                    approvedClusterIDs: store.approvedClusterIDs,
                    deletionPlan: store.reviewedDeletionPlan(),
                    focusedClusterID: $selection.clusterID,
                    focusedMemberPath: $selection.memberPath,
                    thumbnailLoader: loader,
                    confidenceFilter: $filter,
                    accessibilityFocusedClusterID: $accessibilityFocus
                )
                .frame(width: 320)
                ClusterDetailPane(
                    cluster: store.clusters.first { $0.id == selection.clusterID },
                    focusedMemberPath: $selection.memberPath,
                    sessionStore: store,
                    thumbnailLoader: loader,
                    showingComparisonOverlay: .constant(false)
                )
            }
        }
    }

    private struct FixtureUnavailableError: Error {}

    func testPressingAGroupRowSelectsTheGroup() async throws {
        let (selection, clusters, window) = try await makeReview()
        let hint = AppLocalization.string("Selects this duplicate group for review")

        let rows = try await elements(in: window, atLeast: clusters.count) { $0.accessibilityHelp?() == hint }
        XCTAssertEqual(rows[1].accessibilityPerformPress?(), true)

        let selected = await waitForCondition { selection.clusterID == clusters[1].id }
        XCTAssertTrue(selected, "A press on the second group row left the first group selected")
    }

    func testPressingAThumbnailSelectsThePhoto() async throws {
        try await assertPressSelectsSecondPhoto(hint: DeduplicateAccessibilityText.selectsForComparisonHint)
    }

    /// The large side-by-side photos combine their children, which keeps the button's own press.
    func testPressingALargePhotoSelectsThePhoto() async throws {
        try await assertPressSelectsSecondPhoto(hint: DeduplicateAccessibilityText.selectsForKeyboardActionsHint)
    }

    private func assertPressSelectsSecondPhoto(hint: (PhotoCandidate) -> String) async throws {
        let (selection, clusters, window) = try await makeReview()
        let member = clusters[0].members[1]
        let help = hint(member)
        let name = AccessibilityPathFormatter.formatFilename(URL(fileURLWithPath: member.path).lastPathComponent)

        let photos = try await elements(in: window, atLeast: 1) {
            $0.accessibilityHelp?() == help && (($0.accessibilityLabel?() ?? nil) ?? "").contains(name)
        }
        XCTAssertEqual(photos[0].accessibilityPerformPress?(), true)

        let selected = await waitForCondition { selection.memberPath == member.path }
        XCTAssertTrue(selected, "A press on the second photo left the first photo selected")
    }

    // MARK: Support

    /// The review with its first group and first photo selected, in a window outside every display.
    private func makeReview() async throws -> (Selection, [DuplicateCluster], NSWindow) {
        // SwiftUI fills in accessibility values only while an assistive app is asking,
        // and only for a window that is on screen.
        HeadlessScreen.setAssistiveClient(true)
        addTeardownBlock { @MainActor in
            HeadlessScreen.setAssistiveClient(false)
        }

        let store = UITestAppStateFactory.make(scenario: .deduplicateReviewWide).deduplicateSessionStore
        let ready = await waitForCondition(timeoutNanoseconds: 15_000_000_000) { store.status == .readyToReview }
        let clusters = DedupeReviewOrder.sorted(store.clusters)
        guard ready, clusters.count >= 2, clusters[0].members.count >= 2 else {
            XCTFail("Deduplicate fixture did not load at least two groups with two photos")
            throw FixtureUnavailableError()
        }

        let selection = Selection()
        selection.clusterID = clusters[0].id
        selection.memberPath = clusters[0].members[0].path
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1_100, height: 800),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: Host(selection: selection, store: store))
        addTeardownBlock { @MainActor in
            window.contentView = nil
            window.close()
        }
        window.orderFrontRegardless()
        window.setFrameOrigin(NSPoint(x: -5_000, y: -5_000))
        return (selection, clusters, window)
    }

    /// SwiftUI's accessibility nodes answer the `NSAccessibility` selectors without adopting
    /// the protocol, so they are asked dynamically. A list's rows publish nothing this way;
    /// their contents are reached through the cell views.
    private func elements(
        in window: NSWindow,
        atLeast count: Int,
        where matches: @escaping @MainActor (AnyObject) -> Bool
    ) async throws -> [AnyObject] {
        func collect(_ element: AnyObject, depth: Int, into found: inout [AnyObject]) {
            guard depth < 40 else { return }
            if matches(element) { found.append(element) }
            if let table = element as? NSTableView {
                for row in 0..<table.numberOfRows {
                    if let cell = table.view(atColumn: 0, row: row, makeIfNecessary: true) {
                        collect(cell, depth: depth + 1, into: &found)
                    }
                }
                return
            }
            var children = (element.accessibilityChildren?() ?? []).map { $0 as AnyObject }
            if children.isEmpty, let view = element as? NSView { children = view.subviews }
            for child in children { collect(child, depth: depth + 1, into: &found) }
        }
        var found: [AnyObject] = []
        _ = await waitForCondition(timeoutNanoseconds: 5_000_000_000) {
            window.layoutIfNeeded()
            found = []
            if let content = window.contentView { collect(content, depth: 0, into: &found) }
            return found.count >= count
        }
        try XCTSkipIf(found.count < count, "SwiftUI publishes no accessibility values in this session")
        return found
    }
}
#endif
