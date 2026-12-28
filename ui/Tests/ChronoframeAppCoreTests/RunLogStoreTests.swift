import Combine
import XCTest
@testable import ChronoframeAppCore

@MainActor
final class RunLogStoreTests: XCTestCase {
    func testRingBufferDropsOldestLines() {
        let store = RunLogStore(capacity: PreferencesStore.minimumLogCapacity)

        for index in 0...PreferencesStore.minimumLogCapacity {
            store.append("line \(index)")
        }

        XCTAssertEqual(store.lines.count, PreferencesStore.minimumLogCapacity)
        XCTAssertEqual(store.lines.first, "line 1")
        XCTAssertEqual(store.lines.last, "line \(PreferencesStore.minimumLogCapacity)")
    }

    /// chronoframe-planning#95: each change redraws the Run screen, so a burst of
    /// warnings is announced a few times, not once per line. No line is lost.
    func testABurstOfWarningsIsAnnouncedAFewTimesAndKeepsEveryLine() async throws {
        let store = RunLogStore(capacity: 2_000)
        var changes = 0
        let observation = store.objectWillChange.sink { changes += 1 }
        defer { observation.cancel() }

        for index in 1...1_500 {
            store.append(issue: RunIssue(severity: .warning, message: "Kept file \(index)"))
        }
        XCTAssertEqual(store.warningCount, 1_500)
        XCTAssertEqual(store.lines.count, 1_500)
        XCTAssertTrue(store.lines.last?.contains("1500") == true)
        let duringBurst = changes
        XCTAssertGreaterThan(duringBurst, 0, "The first line shows at once")
        XCTAssertLessThan(duringBurst, 150)

        // The last lines are announced without waiting for another one.
        for _ in 0..<100 where changes == duringBurst {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertGreaterThan(changes, duringBurst)
    }

    func testFirstLineAfterClearAnnouncesImmediately() {
        let store = RunLogStore(capacity: 200)
        store.append("previous run")
        store.clear()

        var changes = 0
        let observation = store.objectWillChange.sink { changes += 1 }
        defer { observation.cancel() }

        store.append("first line of next run")
        XCTAssertEqual(changes, 1)
    }

    func testSeverityCountersTrackRenderedLines() {
        let store = RunLogStore(capacity: PreferencesStore.minimumLogCapacity)

        store.append(issue: RunIssue(severity: .info, message: "Discovery started"))
        store.append(issue: RunIssue(severity: .warning, message: "Slow destination scan"))
        store.append(issue: RunIssue(severity: .error, message: "Verification failed"))

        XCTAssertEqual(store.infoCount, 1)
        XCTAssertEqual(store.warningCount, 1)
        XCTAssertEqual(store.errorCount, 1)
    }

    func testIssueMessagesAreRenderedWithUserFacingGuidance() {
        let store = RunLogStore(capacity: PreferencesStore.minimumLogCapacity)

        store.append(
            issue: RunIssue(
                severity: .error,
                message: "Copy failed: /Volumes/Card/IMG_0001.JPG -> /Volumes/Archive/IMG_0001.JPG: Permission denied"
            )
        )

        XCTAssertEqual(store.errorCount, 1)
        XCTAssertEqual(store.warningCount, 0)
        XCTAssertEqual(store.infoCount, 0)
        XCTAssertEqual(store.lines.count, 1)
        XCTAssertTrue(store.lines[0].hasPrefix("ERROR: Chronoframe could not copy this file"), store.lines[0])
        XCTAssertTrue(store.lines[0].contains("source was left untouched"), store.lines[0])
        XCTAssertTrue(store.lines[0].contains("Permission denied"), store.lines[0])
    }

    /// chronoframe-planning#101: Problems is a total for the run, so dropping an
    /// old line from the log doesn't take it off the count.
    func testSeverityCountersCountTheWholeRunAfterOldLinesTrim() {
        let capacity = PreferencesStore.minimumLogCapacity
        let store = RunLogStore(capacity: capacity)

        store.append(issue: RunIssue(severity: .info, message: "Undo started"))
        for index in 0..<capacity {
            store.append(issue: RunIssue(severity: .warning, message: "warning \(index)"))
        }
        for index in 0..<capacity {
            store.append(issue: RunIssue(severity: .error, message: "error \(index)"))
        }

        XCTAssertEqual(store.lines.count, capacity, "The log itself stays within its limit")
        XCTAssertEqual(store.warningCount, capacity)
        XCTAssertEqual(store.errorCount, capacity)
        XCTAssertEqual(store.infoCount, 0, "Info lines are counted as kept")

        store.clear()
        XCTAssertEqual(store.warningCount, 0)
        XCTAssertEqual(store.errorCount, 0)
    }

    func testByteBudgetAlsoTrimsOversizedBuffers() {
        let store = RunLogStore(capacity: 1_000)
        let payload = String(repeating: "x", count: 1_024)

        for index in 0..<600 {
            store.append("line \(index) \(payload)")
        }

        XCTAssertLessThan(store.lines.count, 600)
        XCTAssertEqual(store.lines.last?.hasPrefix("line 599 "), true)
    }
}
