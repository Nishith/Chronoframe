#if canImport(ChronoframeCore)
import ChronoframeCore
#endif
import AppKit
import SwiftUI
import XCTest
@testable import ChronoframeApp

#if DEBUG
/// Discarding a saved review throws away every choice in it, so it asks first
/// (chronoframe-planning#112).
@MainActor
final class DeduplicateSavedReviewCardTests: XCTestCase {
    func testOneClickOnDiscardDoesNotDiscardTheSavedReview() async throws {
        var resumed = 0
        var discarded = 0
        let card = DeduplicateSavedReviewCard(
            snapshot: snapshot(choices: 382),
            resume: { resumed += 1 },
            discard: { discarded += 1 }
        )
        let size = CGSize(width: 600, height: 160)
        let hosting = NSHostingView(rootView: card.frame(width: size.width, height: size.height))
        hosting.sizingOptions = []
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        defer {
            if let sheet = window.attachedSheet { window.endSheet(sheet) }
            window.orderOut(nil)
            window.contentView = nil
        }
        // SwiftUI buttons take clicks only in an ordered window; keep it off every display.
        _ = NSApplication.shared
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        window.orderFrontRegardless()
        hosting.layoutSubtreeIfNeeded()
        try await Task.sleep(nanoseconds: 300_000_000)

        // The click has to be seen to work, or "nothing was discarded" proves nothing.
        try await click(.deduplicateResumeSavedReview, in: window)
        XCTAssertEqual(resumed, 1)

        try await click(.deduplicateDiscardSavedReview, in: window)
        XCTAssertEqual(discarded, 0, "Discard asks before it drops anything")
    }

    func testConfirmationSaysHowManyChoicesAreDropped() {
        XCTAssertEqual(DeduplicateReviewCopy.discardTitle(choices: 1), "Discard 1 saved choice?")
        XCTAssertEqual(DeduplicateReviewCopy.discardTitle(choices: 382), "Discard 382 saved choices?")
        XCTAssertEqual(DeduplicateReviewCopy.discardTitle(choices: 0), "Discard the saved review?")
    }

    func testConfirmationIsTranslated() throws {
        let german = try germanAppBundle()
        for (key, translation) in [
            ("Discard 1 saved choice?", "1 gespeicherte Entscheidung verwerfen?"),
            ("Discard %lld saved choices?", "%lld gespeicherte Entscheidungen verwerfen?"),
            ("Discard the saved review?", "Gespeicherte Prüfung verwerfen?"),
            (DeduplicateReviewCopy.discardMessage,
             "Deine Fotos bleiben unverändert. Der nächste Scan beginnt wieder mit den Vorschlägen von Chronoframe."),
        ] {
            XCTAssertEqual(AppLocalization.string(key, bundle: german), translation)
        }
    }

    private func click(_ name: LayoutProbeName, in window: NSWindow) async throws {
        func find(_ view: NSView) -> LayoutProbeView? {
            if let probe = view as? LayoutProbeView, probe.name == name { return probe }
            for child in view.subviews {
                if let found = find(child) { return found }
            }
            return nil
        }
        let probe = try XCTUnwrap(window.contentView.flatMap(find), "\(name.rawValue) is not on screen")
        let frame = probe.convert(probe.bounds, to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try XCTUnwrap(NSEvent.mouseEvent(
                with: type,
                location: NSPoint(x: frame.midX, y: frame.midY),
                modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 0,
                clickCount: 1,
                pressure: type == .leftMouseDown ? 1 : 0
            ))
            window.sendEvent(event)
        }
        try await Task.sleep(nanoseconds: 200_000_000)
    }

    private func snapshot(choices: Int) -> DeduplicateReviewSnapshot {
        DeduplicateReviewSnapshot(
            folderPath: "/dest",
            savedAt: Date(timeIntervalSince1970: 1_700_000_000),
            configurationFingerprint: "fp",
            decisions: (0..<choices).map {
                DeduplicateSavedDecision(
                    path: "/dest/\($0).jpg",
                    identity: FileIdentity(size: 1, digest: "d\($0)"),
                    decision: .keep
                )
            },
            approvals: [],
            focusGroupKey: nil
        )
    }
}
#endif
