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
/// The Quick Review sheet as the real Deduplicate screen opens it, read the way VoiceOver reads it.
@MainActor
final class QuickReviewSheetTests: XCTestCase {
    /// chronoframe-planning#190: the first press opened the look-alike groups on either row.
    /// The old code can pass here: without a real VoiceOver session, the review's accessibility
    /// focus redraws the screen before the sheet opens, which hid the stale lane.
    func testTheFirstPressOnTheNearlyIdenticalRowOpensItsGroups() async throws {
        try await assertFirstPress(
            on: AccessibilityIdentifiers.dedupeLanesQuickReviewNearlyIdentical, opens: .nearlyIdentical
        )
    }

    func testTheFirstPressOnTheLookAlikeRowOpensItsGroups() async throws {
        try await assertFirstPress(on: AccessibilityIdentifiers.dedupeLanesQuickReview, opens: .lookAtEach)
    }

    private func assertFirstPress(on identifier: String, opens lane: DeduplicateReviewLane) async throws {
        let appState = UITestAppStateFactory.make(scenario: .deduplicateReviewLanes)
        let store = appState.deduplicateSessionStore
        let ready = await waitForCondition(timeoutNanoseconds: 15_000_000_000) { store.status == .readyToReview }
        XCTAssertTrue(ready)
        let expected = store.laneSummaries[lane]?.groups ?? 0
        XCTAssertGreaterThan(expected, 0)
        XCTAssertNotEqual(
            store.laneSummaries[.nearlyIdentical]?.groups, store.laneSummaries[.lookAtEach]?.groups,
            "The two rows need different counts to be told apart"
        )

        let window = show(DeduplicateView(appState: appState))
        var button: NSObject?
        _ = await waitForCondition(timeoutNanoseconds: 5_000_000_000) {
            window.layoutIfNeeded()
            button = Self.elements(in: window).first { Self.read($0, "accessibilityIdentifier") == identifier }
            return button != nil
        }
        let pressed = try XCTUnwrap(button, "No \(identifier) on screen")
        XCTAssertEqual((pressed as AnyObject).accessibilityPerformPress?(), true)

        var counter: String?
        _ = await waitForCondition(timeoutNanoseconds: 5_000_000_000) {
            guard let sheet = window.requestedSheet else { return false }
            sheet.layoutIfNeeded()
            counter = Self.elements(in: sheet).compactMap { Self.read($0, "accessibilityValue") }
                .first { $0.hasPrefix("0 of ") }
            return counter != nil
        }
        XCTAssertEqual(counter, "0 of \(expected) reviewed")
    }

    /// chronoframe-planning#191: German heard "Suggested keeper" and "Suggested for removal".
    func testTheSmallPhotosReadTheirSuggestionInGerman() async throws {
        try requireCompiledGermanStrings()
        let store = UITestAppStateFactory.make(scenario: .deduplicateReviewLanes).deduplicateSessionStore
        let ready = await waitForCondition(timeoutNanoseconds: 15_000_000_000) { store.status == .readyToReview }
        XCTAssertTrue(ready)
        let cluster = try XCTUnwrap(store.clusters.first { store.lane(for: $0) == .nearlyIdentical })

        let window = show(
            RapidTriageView(
                sessionStore: store, thumbnailLoader: DedupeThumbnailLoader(),
                lane: .nearlyIdentical, clustersToReview: [cluster]
            )
            .environment(\.locale, Locale(identifier: "de_DE"))
        )
        let german = try germanAppBundle()
        let names = cluster.members.map {
            AccessibilityPathFormatter.formatFilename(URL(fileURLWithPath: $0.path).lastPathComponent)
        }
        let expected = cluster.members.map {
            AppLocalization.string(
                store.suggestedDecision(for: $0, in: cluster) == .keep ? "Suggested keeper" : "Suggested for removal",
                bundle: german
            )
        }
        XCTAssertEqual(Set(expected), ["Zum Behalten vorgeschlagen", "Zum Entfernen vorgeschlagen"])

        var spoken: [String?] = []
        _ = await waitForCondition(timeoutNanoseconds: 5_000_000_000) {
            window.layoutIfNeeded()
            let elements = Self.elements(in: window)
            spoken = names.map { name in
                elements.first { Self.read($0, "accessibilityLabel")?.hasPrefix(name) == true }
                    .flatMap { Self.read($0, "accessibilityValue") }
            }
            return !spoken.contains(nil)
        }
        XCTAssertEqual(spoken, expected)
    }

    // MARK: Support

    /// Stays outside every display. Showing a sheet would pull the window and the sheet onto
    /// the display, so a sheet is only kept, never shown; its content is there to read.
    private final class OffscreenWindow: NSWindow {
        private(set) var requestedSheet: NSWindow?

        override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

        override func beginSheet(
            _ sheetWindow: NSWindow, completionHandler handler: ((NSApplication.ModalResponse) -> Void)? = nil
        ) {
            requestedSheet = sheetWindow
        }
    }

    /// `view` in a window outside every display from the start, so nothing flashes on screen.
    /// SwiftUI fills in accessibility values only while an assistive app is asking, and only
    /// for a window that is ordered in.
    private func show(_ view: some View) -> OffscreenWindow {
        HeadlessScreen.setAssistiveClient(true)
        let window = OffscreenWindow(
            contentRect: NSRect(x: -5_000, y: -5_000, width: 1_180, height: 820),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        addTeardownBlock { @MainActor in
            window.requestedSheet?.contentView = nil
            window.requestedSheet?.close()
            window.contentView = nil
            window.close()
            HeadlessScreen.setAssistiveClient(false)
        }
        window.orderFrontRegardless()
        return window
    }

    /// SwiftUI's accessibility nodes answer the `NSAccessibility` selectors without adopting
    /// the protocol, so they are asked by name.
    private static func read(_ object: NSObject, _ name: String) -> String? {
        value(object, name) as? String
    }

    private static func value(_ object: NSObject, _ name: String) -> Any? {
        let selector = NSSelectorFromString(name)
        guard object.responds(to: selector) else { return nil }
        return object.perform(selector)?.takeUnretainedValue()
    }

    private static func elements(in window: NSWindow) -> [NSObject] {
        var found: [NSObject] = []
        func collect(_ object: NSObject, depth: Int) {
            guard depth < 80 else { return }
            found.append(object)
            for child in value(object, "accessibilityChildren") as? [Any] ?? [] {
                if let child = child as? NSObject { collect(child, depth: depth + 1) }
            }
        }
        if let content = window.contentView { collect(content, depth: 0) }
        return found
    }
}
#endif
