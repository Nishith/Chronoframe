#if canImport(ChronoframeAppCore)
import ChronoframeAppCore
#endif
#if canImport(ChronoframeCore)
import ChronoframeCore
#endif
import XCTest
@testable import ChronoframeApp

/// The menu bar item and Dock icon are redrawn only when this value changes
/// (chronoframe-planning#87).
final class MenuBarStatusTests: XCTestCase {
    private func status(
        _ run: RunStatus = .running,
        progress: Double = 0,
        phase: RunPhase? = .copy,
        deduplicate: DeduplicateSessionStore.Status = .idle,
        pending: Int = 0
    ) -> MenuBarStatus {
        MenuBarStatus(runStatus: run, progress: progress, phase: phase, deduplicateStatus: deduplicate, pendingEstimate: pending)
    }

    func testProgressWithinOnePercentIsTheSameStatus() {
        XCTAssertEqual(status(progress: 0.5010), status(progress: 0.5011))
        XCTAssertNotEqual(status(progress: 0.50), status(progress: 0.51))
    }

    func testWhatTheMenuShowsChangesTheStatus() {
        XCTAssertNotEqual(status(phase: .sourceHashing), status(phase: .copy))
        XCTAssertNotEqual(status(), status(.finished))
        XCTAssertNotEqual(status(.finished), status(.finished, deduplicate: .committing))
        XCTAssertNotEqual(status(.finished, pending: 1), status(.finished, pending: 2))
        XCTAssertEqual(status(.finished, progress: 0.2), status(.idle, progress: 1), "Idle looks the same after any run")
    }

    func testNonFiniteOrOutOfRangeProgressIsClamped() {
        XCTAssertEqual(status(progress: .nan), status(progress: 0))
        XCTAssertEqual(status(progress: .infinity), status(progress: 0))
        XCTAssertEqual(status(progress: -0.5), status(progress: 0))
        XCTAssertEqual(status(progress: 1.5), status(progress: 1))
    }
}
