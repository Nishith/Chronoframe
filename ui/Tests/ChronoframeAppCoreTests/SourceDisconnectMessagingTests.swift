import Foundation
import XCTest
@testable import ChronoframeCore
@testable import ChronoframeAppCore

/// What a person sees when an Organize copy stops because the source
/// disconnected (Nishith/chronoframe-planning#80): one plain message, no
/// system error text, no failure counts that say nothing.
final class SourceDisconnectMessagingTests: XCTestCase {
    private let folder = "/Volumes/photo/chronoframe-h6-source"

    func testStopMessageRoundTripsItsFolderEvenWithAFullStopInThePath() {
        let tricky = "/Volumes/photo/Trip. Day 2"
        XCTAssertEqual(SourceReachability.folderPath(fromStopMessage: SourceReachability.stopMessage(folderPath: tricky)), tricky)
        XCTAssertNil(SourceReachability.folderPath(fromStopMessage: "Source unreadable, skipping: \(folder)/a.mov: Device not configured"))
        XCTAssertNil(SourceReachability.folderPath(fromStopMessage: SourceReachability.stopMessagePrefix))
    }

    // AGENTS-INVARIANT: 10
    func testRunLogShowsThePlainStopMessageWithItsFolder() {
        let shown = UserFacingErrorMessage.runIssueMessage(
            SourceReachability.stopMessage(folderPath: folder),
            severity: .error
        )
        XCTAssertEqual(
            shown,
            "Chronoframe can't reach the source folder any more, so it stopped copying: \(folder). Reconnect the NAS or drive, then preview again to copy the rest. Copies made so far are kept, and your originals were left untouched."
        )
    }

    // AGENTS-INVARIANT: 10
    func testSummaryExplainsTheStopInsteadOfCountingFailures() {
        let stopped = TransferExecutionResult(
            copiedCount: 4,
            failedCount: 0,
            skippedCount: 0,
            bytesCopied: 0,
            bytesTotal: 0,
            status: "ABORTED",
            abortReason: SourceReachability.stopMessage(folderPath: folder),
            stopReason: .sourceUnreachable,
            artifacts: RunArtifactPaths()
        )
        let expected = "Chronoframe stopped copying because it can't reach the source folder. Reconnect the NAS or drive, then preview again to copy the rest. Copies made so far are kept, and your originals were left untouched."
        XCTAssertEqual(SwiftOrganizerEngine.copyFailureMessage(for: stopped, resumed: false), expected)
        XCTAssertEqual(SwiftOrganizerEngine.copyFailureMessage(for: stopped, resumed: true), expected)

        var counted = stopped
        counted.stopReason = nil
        counted.failedCount = 2
        counted.skippedCount = 1
        XCTAssertEqual(
            SwiftOrganizerEngine.copyFailureMessage(for: counted, resumed: false),
            CorePlurals.transferDidNotFinish(failed: 2, skipped: 1)
        )
        XCTAssertEqual(
            SwiftOrganizerEngine.copyFailureMessage(for: counted, resumed: true),
            CorePlurals.transferDidNotFinish(failed: 2, skipped: 1, resumed: true)
        )
        XCTAssertEqual(
            SwiftOrganizerEngine.copyFailureMessage(for: counted, unreadable: 3, resumed: false),
            CorePlurals.transferDidNotFinish(failed: 2, skipped: 4),
            "files that could not be read at planning time were skipped too"
        )
    }

    func testSummaryStopReasonSurvivesCodingAndOlderSummariesStillDecode() throws {
        let summary = RunSummary(
            status: .failed,
            title: "Transfer stopped",
            metrics: RunMetrics(),
            artifacts: RunArtifactPaths(),
            stopReason: .sourceUnreachable
        )
        let decoded = try JSONDecoder().decode(RunSummary.self, from: JSONEncoder().encode(summary))
        XCTAssertEqual(decoded.stopReason, .sourceUnreachable)

        var older = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(summary)) as? [String: Any])
        older.removeValue(forKey: "stopReason")
        let fromOlder = try JSONDecoder().decode(RunSummary.self, from: JSONSerialization.data(withJSONObject: older))
        XCTAssertNil(fromOlder.stopReason)
    }
}
