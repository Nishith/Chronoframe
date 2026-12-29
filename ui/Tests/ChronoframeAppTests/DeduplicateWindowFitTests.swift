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
/// Where the Deduplicate controls really end up at the two window sizes the agent run
/// reported (chronoframe-planning#112, #125). `MainWindowMinimumSizeTests` shows that a
/// screen fits the window; these lay one out at that size and check that nothing cuts a
/// control off.
@MainActor
final class DeduplicateWindowFitTests: XCTestCase {
    /// Title bar and toolbar: what a window of a given height does not give the screen.
    private static let toolbarHeight: CGFloat = 52

    /// The screen's share of a window: beside an ideal or a widest sidebar.
    private static func screenSizes() -> [(name: String, size: CGSize)] {
        [(CGSize(width: DesignTokens.Window.mainMinWidth, height: DesignTokens.Window.mainMinHeight)),
         CGSize(width: 1_019, height: 1_043)].flatMap { window in
            [DesignTokens.Sidebar.idealWidth, DesignTokens.Sidebar.maxWidth].map { sidebar in
                (
                    name: "\(Int(window.width))x\(Int(window.height)) window, \(Int(sidebar))pt sidebar",
                    size: CGSize(width: window.width - sidebar, height: window.height - toolbarHeight)
                )
            }
        }
    }

    func testReviewControlsAreFullyVisible() async throws {
        try await assertReviewControlsAreFullyVisible(language: "en")
    }

    func testGermanReviewControlsAreFullyVisible() async throws {
        try requireCompiledGermanStrings()
        try await assertReviewControlsAreFullyVisible(language: "de")
    }

    /// `deduplicateReviewSmallestWindow` focuses its first group; the second carries the
    /// warning banner, which takes more of the same height.
    private func assertReviewControlsAreFullyVisible(language: String) async throws {
        let appState = UITestAppStateFactory.make(scenario: .deduplicateReviewSmallestWindow)
        let ready = await waitForCondition(timeoutNanoseconds: 15_000_000_000) {
            appState.deduplicateSessionStore.status == .readyToReview
        }
        XCTAssertTrue(ready)
        // A root above the files' folder, so "Protect This Folder" is offered.
        appState.preferencesStore.lastDeduplicateDestinationPath = "/Volumes/Archive"

        for (sizeName, size) in Self.screenSizes() {
            let layout = await layOut(DeduplicateView(appState: appState), size: size, language: language)
            let context = "\(sizeName), \(language)"
            guard let detail = layout.frame(.deduplicateDetail),
                  let footer = layout.frame(.deduplicateCommitFooter) else {
                XCTFail("No review on screen: \(context) \(layout.names)")
                continue
            }
            XCTAssertLessThanOrEqual(detail.maxY, footer.minY + 0.5, "Detail runs into the footer: \(context)")
            for control in [LayoutProbeName.deduplicateDecision, .deduplicateProtectFolder,
                            .deduplicateCompare, .deduplicateAcceptAndNext] {
                layout.assertFullyVisible(control, inside: detail, context)
            }
            if let list = layout.frame(.deduplicateClusterList) {
                layout.assertFullyVisible(.deduplicateFilter, inside: list, context)
            } else {
                XCTFail("No group list: \(context)")
            }
            layout.assertSegmentedControlsAreNotCut(context)
        }
    }

    /// Window sizes at which the review stacks the group list over the detail pane.
    private static func stackedScreenSizes() -> [(name: String, size: CGSize)] {
        [
            (CGSize(width: 900, height: 700), DesignTokens.Sidebar.idealWidth),
            (CGSize(width: 900, height: 700), DesignTokens.Sidebar.maxWidth),
            (CGSize(width: DesignTokens.Window.mainMinWidth, height: DesignTokens.Window.mainMinHeight),
             DesignTokens.Sidebar.maxWidth),
        ].map { window, sidebar in
            (
                name: "\(Int(window.width))x\(Int(window.height)) window, \(Int(sidebar))pt sidebar",
                size: CGSize(width: window.width - sidebar, height: window.height - toolbarHeight)
            )
        }
    }

    /// planning#148: stacked, the warning box was cut off at the top and nothing named the file
    /// Keep and Delete acted on. This scenario opens on the group with warnings.
    func testStackedReviewKeepsTheWarningBoxWholeAndNamesTheSelectedFile() async throws {
        let appState = UITestAppStateFactory.make(scenario: .deduplicateReviewProtected)
        let ready = await waitForCondition(timeoutNanoseconds: 15_000_000_000) {
            appState.deduplicateSessionStore.status == .readyToReview
        }
        XCTAssertTrue(ready)

        for (sizeName, size) in Self.stackedScreenSizes() {
            let layout = await layOut(DeduplicateView(appState: appState), size: size, language: "en")
            guard let list = layout.frame(.deduplicateClusterList),
                  let detail = layout.frame(.deduplicateDetail),
                  let banner = layout.frame(.deduplicateWarningBanner),
                  let decision = layout.frame(.deduplicateDecision) else {
                XCTFail("No review on screen: \(sizeName) \(layout.names)")
                continue
            }
            XCTAssertLessThanOrEqual(list.maxY, detail.minY + 0.5, "Not stacked: \(sizeName)")
            XCTAssertGreaterThanOrEqual(
                banner.minY, detail.minY + DesignTokens.Spacing.sm - 0.5,
                "The warning box starts above its padding: \(sizeName)"
            )
            layout.assertFullyVisible(.deduplicateSelectedFile, inside: detail, sizeName)
            if let file = layout.frame(.deduplicateSelectedFile) {
                XCTAssertLessThanOrEqual(file.maxY, decision.minY + 0.5, "Below Keep and Delete: \(sizeName)")
            }
            layout.assertFullyVisible(.deduplicateDecision, inside: detail, sizeName)
            layout.assertFullyVisible(.deduplicateAcceptAndNext, inside: detail, sizeName)
        }

        // With the preview and the details side by side, the details name the file already.
        let large = CGSize(width: 1_400, height: 1_043 - Self.toolbarHeight)
        let layout = await layOut(DeduplicateView(appState: appState), size: large, language: "en")
        XCTAssertNotNil(layout.frame(.deduplicateDecision))
        XCTAssertNil(layout.frame(.deduplicateSelectedFile))
    }

    /// planning#148: the group list cut its caption off after one line.
    func testGroupCaptionWrapsToASecondLine() async throws {
        let members = ["/dest/a.jpg", "/dest/b.jpg"].map { PhotoCandidate(path: $0, size: 100, modificationTime: 0) }
        let cluster = DuplicateCluster(
            kind: .burst,
            members: members,
            suggestedKeeperIDs: [members[0].id],
            bytesIfPruned: 100,
            annotation: ClusterAnnotation(confidence: .medium, matchReason: MatchReason(kind: .burst))
        )
        let store = DeduplicateSessionStore(engine: MockDeduplicateEngine())

        var heights: [CGFloat] = []
        for width in [DesignTokens.DeduplicateLayout.clusterListMaxWidth, 150] {
            let layout = await layOut(
                ClusterListHost(store: store, cluster: cluster),
                size: CGSize(width: width, height: 300),
                language: "en"
            )
            heights.append(try XCTUnwrap(layout.frame(.deduplicateGroupCaption), "\(width)pt").height)
        }

        XCTAssertGreaterThan(heights[1], heights[0] * 1.5, "The narrow column shows one line: \(heights)")
    }

    private struct ClusterListHost: View {
        let store: DeduplicateSessionStore
        let cluster: DuplicateCluster
        @AccessibilityFocusState private var focused: UUID?

        var body: some View {
            ClusterListPane(
                sessionStore: store,
                clusters: [cluster],
                decisions: DedupeDecisions(),
                approvedClusterIDs: [],
                deletionPlan: DeduplicationPlan(items: []),
                focusedClusterID: .constant(nil),
                focusedMemberPath: .constant(nil),
                thumbnailLoader: DedupeThumbnailLoader(),
                confidenceFilter: .constant(.all),
                accessibilityFocusedClusterID: $focused
            )
        }
    }

    /// Segments are as wide as their titles, whatever width SwiftUI lays them out in, so
    /// the AppKit control is measured. German is the longer case, and `AppLocalization`
    /// follows the process language, so its titles are passed in.
    func testGroupFilterFitsEveryColumnWidth() async throws {
        let columns: [CGFloat] = [
            DesignTokens.DeduplicateLayout.clusterListMinWidth,
            DesignTokens.DeduplicateLayout.clusterListIdealWidth,
            DesignTokens.DeduplicateLayout.clusterListMaxWidth,
        ]
        for (language, bundle) in [("en", AppLocalization.resourceBundle), ("de", try germanAppBundle())] {
            for column in columns {
                let width = column - 2 * DesignTokens.Spacing.sm
                let control = DeduplicateClusterFilterControl(
                    selection: .constant(.all),
                    count: { $0 == .all ? 1_234 : 0 },
                    bundle: bundle
                )
                let layout = await layOut(control, size: CGSize(width: width, height: 40), language: language)
                layout.assertSegmentedControlsAreNotCut("\(language), \(column)pt column")
            }
        }
    }

    /// A few recent folders put Start Scan below the fold when it scrolled with them.
    func testStartScanStaysOnScreenBelowTheRecentFolders() async throws {
        let harness = AppStateHarness()
        harness.setupStore.destinationPath = "/Volumes/Archive/Chronoframe Library"
        let history = UserDefaultsDeduplicateRunHistoryStore(defaults: harness.defaults)
        for index in 1...5 {
            _ = history.recordRun(
                destinationPath: "/Volumes/Archive/Folder \(index)",
                summary: DeduplicateCommitSummary(
                    deletedCount: 1, failedCount: 0, bytesReclaimed: 1_024,
                    receiptPath: nil, hardDelete: false
                ),
                completedAt: Date(timeIntervalSince1970: 1_700_000_000)
            )
        }
        let snapshots = FileManager.default.temporaryDirectory
            .appendingPathComponent("DeduplicateWindowFit-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: snapshots) }
        let store = DeduplicateSessionStore(
            engine: harness.deduplicateEngine,
            runHistoryStore: history,
            reviewSnapshotStore: DeduplicateReviewFileSnapshotStore(directory: snapshots)
        )
        let appState = harness.makeAppState(deduplicateSessionStore: store, performInitialBootstrap: false)

        for (sizeName, size) in Self.screenSizes() {
            let layout = await layOut(DeduplicateView(appState: appState), size: size, language: "en")
            layout.assertFullyVisible(.deduplicateStartScan, inside: CGRect(origin: .zero, size: size), sizeName)
        }
    }

    private func layOut(_ view: some View, size: CGSize, language: String) async -> Layout {
        let hosting = NSHostingView(rootView: view
            .environment(\.locale, Locale(identifier: language))
            .frame(width: size.width, height: size.height))
        hosting.sizingOptions = []
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        // `HSplitView` and `GeometryReader` settle over a few turns of the run loop.
        try? await Task.sleep(nanoseconds: 400_000_000)
        hosting.layoutSubtreeIfNeeded()
        let layout = Layout(root: hosting)
        window.contentView = nil
        return layout
    }

    /// Frames in top-left coordinates of the screen being laid out.
    private struct Layout {
        private var probes: [LayoutProbeName: (frame: CGRect, visible: CGRect)] = [:]
        private var segmented: [(titles: String, frame: CGRect, visible: CGRect)] = []
        private let bounds: CGRect

        var names: [String] { probes.keys.map(\.rawValue).sorted() }

        @MainActor
        init(root: NSView) {
            bounds = CGRect(origin: .zero, size: root.bounds.size)
            func topLeft(_ rect: CGRect) -> CGRect {
                guard !root.isFlipped else { return rect }
                return CGRect(x: rect.minX, y: root.bounds.height - rect.maxY, width: rect.width, height: rect.height)
            }
            func walk(_ view: NSView) {
                if let probe = view as? LayoutProbeView, let name = probe.name, !probe.isHiddenOrHasHiddenAncestor {
                    probes[name] = (
                        topLeft(probe.convert(probe.bounds, to: root)),
                        topLeft(probe.convert(probe.visibleRect, to: root))
                    )
                }
                if let control = view as? NSSegmentedControl, !control.isHiddenOrHasHiddenAncestor {
                    // Use the control's alignment rect rather than raw bounds: on macOS 15,
                    // NSSegmentedControl's Aqua bezel/focus-ring insets extend 2pt past the
                    // alignment rect that SwiftUI lays out inside the container.
                    let contentRect = control.alignmentRect(forFrame: control.bounds)
                    segmented.append((
                        (0..<control.segmentCount).compactMap { control.label(forSegment: $0) }.joined(separator: " | "),
                        topLeft(control.convert(contentRect, to: root)),
                        topLeft(control.convert(control.visibleRect, to: root))
                    ))
                }
                view.subviews.forEach(walk)
            }
            walk(root)
        }

        func assertSegmentedControlsAreNotCut(
            _ context: String,
            file: StaticString = #filePath,
            line: UInt = #line
        ) {
            for control in segmented {
                XCTAssertTrue(
                    bounds.insetBy(dx: -0.5, dy: -0.5).contains(control.frame)
                        && control.visible.insetBy(dx: -0.5, dy: -0.5).contains(control.frame),
                    "Segments “\(control.titles)” \(control.frame) are cut, \(control.visible) shows in \(bounds): \(context)",
                    file: file, line: line
                )
            }
        }

        func frame(_ name: LayoutProbeName) -> CGRect? { probes[name]?.frame }

        /// The whole control is inside `container` and the screen, and no scroll view hides any of it.
        func assertFullyVisible(
            _ name: LayoutProbeName,
            inside container: CGRect,
            _ context: String,
            file: StaticString = #filePath,
            line: UInt = #line
        ) {
            guard let probe = probes[name] else {
                XCTFail("\(name.rawValue) is not on screen: \(context)", file: file, line: line)
                return
            }
            let allowed = container.intersection(bounds).insetBy(dx: -0.5, dy: -0.5)
            XCTAssertTrue(
                allowed.contains(probe.frame),
                "\(name.rawValue) \(probe.frame) leaves its container \(container) in \(bounds): \(context)",
                file: file, line: line
            )
            XCTAssertTrue(
                probe.visible.insetBy(dx: -0.5, dy: -0.5).contains(probe.frame),
                "\(name.rawValue) is cut off, only \(probe.visible) of \(probe.frame) shows: \(context)",
                file: file, line: line
            )
        }
    }
}
#endif
