import AppKit
import UserNotifications
import XCTest
@testable import ChronoframeApp

/// The catch-up check runs as the app opens, so the app is normally in front when
/// Verify posts its notification. macOS shows no banner for the front app unless its
/// delegate asks for one (chronoframe-planning#187).
@MainActor
final class VerifyNotificationPresentationTests: XCTestCase {
    func testAppDelegateAnswersHowToPresentANotificationWhileInFront() {
        let selector = NSSelectorFromString("userNotificationCenter:willPresentNotification:withCompletionHandler:")
        let answers = ChronoframeAppDelegate().responds(to: selector)
        XCTAssertTrue(answers, "Without willPresent, macOS shows no banner while the app is in front")
    }

    func testVerifyFindingsShowABannerWhileTheAppIsInFront() {
        let identifier = VerifyFindingsNotification.makeIdentifier()
        let options = VerifyFindingsNotification.presentationWhileInFront(identifier: identifier)
        XCTAssertEqual(options, [.banner, .list, .sound])
    }

    func testEachVerifyNotificationHasItsOwnIdentifier() {
        let first = VerifyFindingsNotification.makeIdentifier()
        let second = VerifyFindingsNotification.makeIdentifier()
        XCTAssertNotEqual(first, second, "A repeated identifier would replace the earlier notification")
    }

    func testOtherNotificationsStayQuietWhileTheAppIsInFront() {
        // A finished run uses a bare UUID; Guardian uses its own prefix.
        for identifier in [UUID().uuidString, "guardian.bitrot.\(UUID().uuidString)"] {
            let options = VerifyFindingsNotification.presentationWhileInFront(identifier: identifier)
            XCTAssertEqual(options, [], identifier)
        }
    }
}
