#if canImport(ChronoframeCore)
import ChronoframeCore
#endif
import SwiftUI
import XCTest
@testable import ChronoframeApp

/// Discarding a saved review throws away every choice in it, so it asks first
/// (chronoframe-planning#112).
@MainActor
final class DeduplicateSavedReviewCardTests: XCTestCase {
    /// Drives the card's two handlers directly. A synthetic mouse click can put
    /// AppKit into a button tracking loop that never returns in a test.
    func testTheCardsDiscardButtonOnlyAsksAndTheDialogsButtonDiscards() {
        var isAsking = false
        var discarded = 0
        let step = DeduplicateDiscardStep(
            isAsking: Binding(get: { isAsking }, set: { isAsking = $0 }),
            discard: { discarded += 1 }
        )

        step.cardButtonPressed()
        XCTAssertTrue(isAsking)
        XCTAssertEqual(discarded, 0, "Discard asks before it drops anything")

        step.confirmed()
        XCTAssertEqual(discarded, 1)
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
}
