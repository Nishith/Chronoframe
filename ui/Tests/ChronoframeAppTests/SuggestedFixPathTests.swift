import XCTest
@testable import ChronoframeApp

/// The Problems tab picks its suggested fixes from the words of a problem, never from the file and
/// folder names in it.
@MainActor
final class SuggestedFixPathTests: XCTestCase {
    func testPathsAndQuotedNamesAreLeftOut() {
        let cases: [(text: String, rest: String)] = [
            (
                "Source: /Users/a/Old Disk Backup/x.jpg. Destination: /Volumes/Photos/2024/x.jpg. Details: Permission denied",
                "Source: . Destination: . Details: Permission denied"
            ),
            ("Copy failed: /a/Unknown date/x.jpg -> /b/x.jpg: No space left on device", "Copy failed:  -> : No space left on device"),
            ("“Disk access.jpg” couldn’t be opened", " couldn’t be opened"),
            ("„Disk access.jpg“ konnte nicht geöffnet werden", " konnte nicht geöffnet werden"),
            ("No space left on device", "No space left on device"),
            ("Check the read/write permission", "Check the read/write permission"),
        ]
        for (text, rest) in cases {
            XCTAssertEqual(RunIssuesPanel.withoutPaths(text), rest)
        }
    }

    func testTheCauseStillPicksTheFix() {
        let full = RunIssueLineModel(
            id: 0,
            text: "ERROR: Chronoframe could not copy this file. Source: /a/Access permission/x.jpg. Destination: /b/x.jpg. Details: No space left on device",
            tone: .danger
        )
        let fixes = RunIssuesPanel.suggestedFixes(for: [full])
        XCTAssertTrue(fixes.contains { $0.hasPrefix("Free space") }, "\(fixes)")
        XCTAssertFalse(fixes.contains { $0.hasPrefix("Choose the folders") }, "\(fixes)")
    }
}
