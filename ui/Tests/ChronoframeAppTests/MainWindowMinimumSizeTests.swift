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

#if DEBUG
/// Every screen must fit the main window at its smallest, in every state the UI-test
/// fixtures can put it in.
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
    /// The detail column's share of the smallest main window.
    private let maxScreenWidth = DesignTokens.Window.mainMinWidth - DesignTokens.Sidebar.minWidth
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

    func testEveryScreenFitsTheMainWindowInEveryFixtureState() async throws {
        let states = UITestScenario.allCases.map { ($0, UITestAppStateFactory.make(scenario: $0)) }
        // Some fixtures finish loading on the main actor after `make` returns.
        try await Task.sleep(nanoseconds: 1_000_000_000)

        var overflows: [String] = []
        for (scenario, appState) in states {
            for destination in SidebarDestination.allCases {
                let view = RootSplitView.screen(for: destination, appState: appState)
                let minimum = NSHostingController(rootView: view).sizeThatFits(in: .zero)
                if minimum.height > maxHeight || minimum.width > maxScreenWidth {
                    overflows.append("\(destination.rawValue) in \(scenario.rawValue): \(minimum)")
                }
            }
            let sidebar = NSHostingController(rootView: SidebarView(appState: appState)).sizeThatFits(in: .zero)
            if sidebar.height > maxHeight {
                overflows.append("sidebar in \(scenario.rawValue): \(sidebar)")
            }
        }
        XCTAssertEqual(
            overflows, [],
            "Minimum size larger than the main window (\(maxScreenWidth) × \(maxHeight) for a screen)"
        )
    }
}
#endif
