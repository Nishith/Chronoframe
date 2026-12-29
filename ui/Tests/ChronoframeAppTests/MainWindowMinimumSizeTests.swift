#if canImport(ChronoframeAppCore)
import ChronoframeAppCore
#endif
#if canImport(ChronoframeCore)
import ChronoframeCore
#endif
import AppKit
import Foundation
import SwiftUI
import XCTest
@testable import ChronoframeApp

#if CHRONOFRAME_UI_FIXTURES
/// Every screen must fit the main window at its smallest: the screen each UI-test fixture
/// opens, with its sidebar, and every destination at least once.
///
/// A screen whose minimum size is larger than the window does not scroll or clip: the
/// split view honours the minimum, pushes the sidebar and the screen outside the window,
/// and the whole window looks blank. The usual cause is wrapping text pinned with
/// `fixedSize(horizontal: false, vertical: true)` outside a scroll view, because the
/// window measures its minimum at zero width, where such a line is thousands of points
/// tall. It happened to NAS Library and then to Verify (chronoframe-planning#78), each
/// time in a state no test had laid out.
@MainActor
final class MainWindowMinimumSizeTests: XCTestCase {
    /// The detail column's share of the smallest main window, with the sidebar at its widest.
    private let maxScreenWidth = DesignTokens.Window.mainMinWidth - DesignTokens.Sidebar.maxWidth
    private let maxHeight = DesignTokens.Window.mainMinHeight

    /// The measurement must still see the failure it guards against, or the test below
    /// would pass on any SDK that stopped reporting minimum sizes this way.
    func testMeasurementCatchesPinnedWrappingText() {
        let pinned = VStack {
            Text(String(repeating: "A line that wraps at zero width. ", count: 8))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        let minimum = NSHostingController(rootView: pinned).sizeThatFits(in: .zero)
        XCTAssertGreaterThan(minimum.height, maxHeight, "minimum size \(minimum)")
    }

    func testEveryScreenFitsTheMainWindowInEveryFixtureState() async {
        await assertEveryScreenFitsTheMainWindow(language: "en")
    }

    /// The other shipped language: the tab strip and the filter are wider in one or the other.
    func testEveryGermanScreenFitsTheMainWindowInEveryFixtureState() async throws {
        try requireCompiledGermanStrings()
        await assertEveryScreenFitsTheMainWindow(language: "de")
    }

    private func assertEveryScreenFitsTheMainWindow(language: String) async {
        let states = UITestScenario.allCases.map { ($0, UITestAppStateFactory.make(scenario: $0)) }
        // Some fixtures finish loading on the main actor after `make` returns. Measuring
        // one too early would pass without ever laying out the state it stands for.
        for (scenario, appState) in states {
            let loaded = await waitForCondition(timeoutNanoseconds: 15_000_000_000) {
                Self.hasFinishedLoading(scenario, appState)
            }
            XCTAssertTrue(loaded, "\(scenario.rawValue) never finished loading")
        }

        var overflows: [String] = []
        func measure(_ destination: SidebarDestination, _ scenario: UITestScenario, _ appState: AppState) {
            let view = RootSplitView.screen(for: destination, appState: appState)
            let minimum = minimumSize(view, language: language)
            if minimum.height > maxHeight || minimum.width > maxScreenWidth {
                overflows.append("\(destination.rawValue) in \(scenario.rawValue), \(language): \(minimum)")
            }
        }

        var measured = Set<SidebarDestination>()
        for (scenario, appState) in states {
            measure(appState.selection, scenario, appState)
            measured.insert(appState.selection)
            let sidebar = minimumSize(SidebarView(appState: appState), language: language)
            if sidebar.height > maxHeight {
                overflows.append("sidebar in \(scenario.rawValue), \(language): \(sidebar)")
            }
        }
        // A destination no fixture opens is still laid out once.
        if let (scenario, appState) = states.first(where: { $0.0 == .setupReady }) {
            for destination in SidebarDestination.allCases where !measured.contains(destination) {
                measure(destination, scenario, appState)
                measured.insert(destination)
            }
        }
        XCTAssertEqual(measured, Set(SidebarDestination.allCases), "every destination is measured at least once")
        XCTAssertEqual(
            overflows, [],
            "Minimum size larger than the main window (\(maxScreenWidth) × \(maxHeight) for a screen)"
        )
    }

    /// No fixture sets the Watched Folders notice, and it wraps outside the scroll view.
    func testWatchedFoldersNoticeFitsTheMainWindow() {
        let appState = UITestAppStateFactory.make(scenario: .watchedSources)
        appState.watchedSourcesStore.setStoreNotice(
            String(repeating: "The records were damaged and had to be rebuilt. ", count: 5)
        )
        XCTAssertEqual(appState.organizeSubSelection, .sources)
        let minimum = minimumSize(RootSplitView.screen(for: .organize, appState: appState), language: "en")
        XCTAssertLessThanOrEqual(minimum.height, maxHeight, "minimum size \(minimum)")
        XCTAssertLessThanOrEqual(minimum.width, maxScreenWidth, "minimum size \(minimum)")
    }

    private func minimumSize(_ view: some View, language: String) -> CGSize {
        NSHostingController(rootView: view.environment(\.locale, Locale(identifier: language))).sizeThatFits(in: .zero)
    }

    /// Whether the work `UITestAppStateFactory.make` starts for a scenario is done. No
    /// `default`, so a new scenario has to say what it waits for.
    private static func hasFinishedLoading(_ scenario: UITestScenario, _ appState: AppState) -> Bool {
        switch scenario {
        case .runPreviewReview, .runPreviewOverAllowance, .previewDateConflict:
            return appState.runSessionStore.status == .dryRunFinished
        case .runCopyComplete, .seeEveryFile:
            return appState.runSessionStore.status == .finished
        case .cameraClockSheet:
            return appState.runSessionStore.status == .dryRunFinished && !appState.previewReviewStore.items.isEmpty
        case .findAPhoto:
            return appState.organizeSubSelection == .history && !appState.mediaLookupStore.hits.isEmpty
        case .verifyFindings:
            return appState.verifyStore.outcome != nil && appState.verifyStore.phase == .idle
        case .deduplicateReviewWide, .deduplicateReviewCompact, .deduplicateReviewSmallestWindow, .deduplicateReviewProtected:
            return appState.deduplicateSessionStore.status == .readyToReview
        case .deduplicateReviewLanes:
            // The scenario accepts some groups once its scan is done.
            return appState.deduplicateSessionStore.status == .readyToReview
                && !appState.deduplicateSessionStore.approvedClusterIDs.isEmpty
        case .setupIncompleteRun, .setupReady, .setupMultiFolder, .healthDashboard, .watchedSources,
             .photosImport, .historyPopulated, .profilesPopulated, .settingsSections, .settingsLayout,
             .settingsPerformance, .settingsDeduplicate, .settingsLicense, .settingsDiagnostics, .guidedFirstRun:
            return true
        }
    }
}
#endif
