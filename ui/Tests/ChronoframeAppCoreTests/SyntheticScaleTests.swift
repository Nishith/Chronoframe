import Combine
import Foundation
import XCTest
@testable import ChronoframeAppCore
@testable import ChronoframeCore

/// Large inputs, counted rather than timed, all in memory: how often the screen is told something
/// changed, what the totals say once the lists are full, and whether the same input gives the same
/// order twice.
@MainActor
final class SyntheticScaleTests: XCTestCase {
    private static let flood = 10_000

    private var root: URL!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("SyntheticScale-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    // MARK: - Screen updates

    private struct RunScreen {
        let session: RunSessionStore
        let log: RunLogStore
        let engine: MockOrganizerEngine
        let events: AsyncThrowingStream<RunEvent, Error>.Continuation
    }

    /// A copy that has started and is waiting for the engine's events.
    private func startedCopy() async throws -> RunScreen {
        let configuration = RunConfiguration(mode: .transfer, sourcePath: "/tmp/source", destinationPath: root.path)
        let preflight = RunPreflight(
            configuration: configuration, resolvedSourcePath: configuration.sourcePath,
            resolvedDestinationPath: configuration.destinationPath
        )
        let engine = MockOrganizerEngine(preflightResult: .success(preflight), startMode: .pending)
        let log = RunLogStore(capacity: 2_000)
        let session = RunSessionStore(engine: engine, logStore: log, historyStore: HistoryStore())
        await session.requestRun(mode: .transfer, configuration: configuration)
        session.confirmPrompt()
        let started = await waitForCondition(timeoutNanoseconds: 20_000_000_000) { engine.pendingContinuation != nil }
        XCTAssertTrue(started)
        return RunScreen(session: session, log: log, engine: engine, events: try XCTUnwrap(engine.pendingContinuation))
    }

    /// Ten thousand files copied while ten thousand warnings arrive. Publishing once per event would
    /// tell the screen tens of thousands of times; the stores merge them. The bound leaves room for a
    /// slow machine, which takes longer and so publishes more often (at most ten times a second).
    func testTenThousandProgressStepsAndWarningsUpdateTheScreenAFewTimes() async throws {
        let screen = try await startedCopy()
        var sessionChanges = 0
        var logChanges = 0
        let observations = [
            screen.session.objectWillChange.sink { _ in sessionChanges += 1 },
            screen.log.objectWillChange.sink { _ in logChanges += 1 },
        ]
        defer { observations.forEach { $0.cancel() } }

        let total = Self.flood
        screen.events.yield(.phaseStarted(phase: .copy, total: total))
        for count in 1...total {
            screen.events.yield(.phaseProgress(
                phase: .copy, completed: count, total: total, copiedCount: count, bytesCopied: count * 1_000,
                bytesTotal: total * 1_000, currentFilePath: "/tmp/source/\(count).jpg"
            ))
            screen.events.yield(.issue(RunIssue(severity: .warning, message: "Kept file \(count)")))
            if count.isMultiple(of: 100) {
                screen.events.yield(.issue(RunIssue(severity: .error, message: "Problem \(count)")))
            }
        }
        screen.events.yield(.complete(RunSummary(
            status: .finished, title: "Done",
            metrics: RunMetrics(plannedCount: total, copiedCount: total, errorCount: total / 100),
            artifacts: RunArtifactPaths(destinationRoot: root.path)
        )))
        screen.events.finish()

        let finished = await waitForCondition(timeoutNanoseconds: 120_000_000_000) { screen.session.status == .finished }
        XCTAssertTrue(finished)
        XCTAssertEqual(screen.session.metrics.copiedCount, total)
        XCTAssertEqual(screen.session.progress, 1, accuracy: 0.001)
        XCTAssertLessThan(sessionChanges, 2_000, "the Run screen was told about single events")
        XCTAssertLessThan(logChanges, 1_000, "the log was announced line by line")
        XCTAssertGreaterThan(sessionChanges, 0)
        XCTAssertGreaterThan(logChanges, 0)

        // The totals are for the run, not for the lines still kept.
        XCTAssertEqual(screen.log.warningCount, total)
        XCTAssertEqual(screen.log.errorCount, total / 100)
        XCTAssertLessThanOrEqual(screen.log.lines.count, screen.log.capacity)
        XCTAssertTrue(screen.log.lines.contains { $0.contains("Kept file \(total)") }, "the newest lines are kept")
        XCTAssertFalse(screen.log.lines.contains { $0.hasSuffix("Kept file 1") }, "the oldest lines make room")
    }

    /// What discovery left out is listed up to a limit and counted beyond it, and stays so when the
    /// record is written and read again.
    func testLeftOutFilesAreAllCountedPastTheListedLimit() throws {
        var exclusions = RunDiscoveryExclusions()
        for index in 0..<Self.flood {
            exclusions.record(RunExcludedItem(
                path: "/source/\(index).txt", reason: index.isMultiple(of: 4) ? .hidden : .unsupportedType
            ))
        }
        let reread = try JSONDecoder().decode(RunDiscoveryExclusions.self, from: JSONEncoder().encode(exclusions))

        XCTAssertLessThan(RunDiscoveryExclusions.maxListed, Self.flood, "the limit is not reached")
        XCTAssertEqual(reread.listed.count, RunDiscoveryExclusions.maxListed)
        XCTAssertEqual(reread.total, Self.flood)
        XCTAssertEqual(reread.counts[RunExclusionReason.hidden.rawValue], Self.flood / 4)
    }

    // MARK: - The same order twice

    private func write(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    /// Swift dictionaries do not keep an order from one instance to the next, so anything built from
    /// one and not sorted comes out differently the second time (chronoframe-planning#102).
    func testScanningTheSameFolderTwiceGivesTheSameOrder() async throws {
        for index in 0..<120 {
            try write("contents \(index)", to: root.appendingPathComponent("a/IMG_\(index).jpg"))
            try write("contents \(index)", to: root.appendingPathComponent("b/IMG_\(index).jpg"))
        }
        let configuration = DeduplicateConfiguration(destinationPath: root.path, workerCount: 4)

        func scan() async throws -> (groups: [[String]], keepers: [[String]], planned: [String]) {
            var clusters: [DuplicateCluster] = []
            var summary: DeduplicateSummary?
            for try await event in DeduplicateScanner().scan(configuration: configuration) {
                if case let .clusterDiscovered(cluster) = event { clusters.append(cluster) }
                if case let .complete(value) = event { summary = value }
            }
            let plan = DeduplicationPlanner.plan(
                decisions: DeduplicationPlanner.suggestedDecisions(for: clusters, configuration: configuration),
                clusters: clusters, configuration: configuration, snapshot: try XCTUnwrap(summary).scanSnapshot
            )
            return (
                clusters.map { $0.members.map(\.path) },
                clusters.map { cluster in cluster.suggestedKeeperIDs.map { String($0) } },
                plan.items.map(\.path)
            )
        }

        let first = try await scan()
        let second = try await scan()

        XCTAssertEqual(first.groups.count, 120)
        XCTAssertEqual(first.groups, second.groups)
        XCTAssertEqual(first.keepers, second.keepers)
        XCTAssertEqual(first.planned, second.planned)
    }

    func testDiscoveringAndPlanningTheSameSourceTwiceGivesTheSameOrder() async throws {
        let source = root.appendingPathComponent("source", isDirectory: true)
        // Many files on few days, so names and numbers depend on the order files are taken in.
        for index in 0..<300 {
            let day = 1 + index % 5
            try write(
                "photo \(index % 280)",
                to: source.appendingPathComponent("trip \(index % 7)/IMG_202401\(String(format: "%02d", day))_\(100_000 + index).jpg")
            )
        }

        func discovered() throws -> [String] {
            var paths: [String] = []
            try MediaDiscovery.enumerateMediaFiles(at: source) { paths.append($0) }
            return paths
        }
        func planned(destinationName: String) async throws -> [String] {
            let destination = root.appendingPathComponent(destinationName, isDirectory: true)
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
            let prefix = destination.path + "/"
            return try await DryRunPlanner().planAsync(
                sourceRoot: source, destinationRoot: destination, workerCount: 4
            ).copyJobs.map { job in
                let relative = job.destinationPath.hasPrefix(prefix)
                    ? String(job.destinationPath.dropFirst(prefix.count))
                    : job.destinationPath
                return "\(job.sourcePath) → \(relative)"
            }
        }

        XCTAssertEqual(try discovered(), try discovered())
        let first = try await planned(destinationName: "destination-1")
        let second = try await planned(destinationName: "destination-2")
        XCTAssertEqual(first, second)
        XCTAssertEqual(first.count, 300)
    }

    // MARK: - Deduplicate review

    /// One click in a large review tells the screen a handful of things, however many groups there are.
    func testADecisionInALargeReviewUpdatesTheScreenAHandfulOfTimes() async throws {
        func changesPerDecision(groups: Int) async throws -> Int {
            let clusters = (0..<groups).map { index -> DuplicateCluster in
                let paths = ["/dest/\(index)/keep.jpg", "/dest/\(index)/copy.jpg"]
                return DuplicateCluster(
                    kind: .exactDuplicate,
                    members: paths.map { PhotoCandidate(path: $0, size: 100, modificationTime: 0) },
                    suggestedKeeperIDs: [paths[0]], bytesIfPruned: 100,
                    annotation: ClusterAnnotation(confidence: .high, matchReason: MatchReason(kind: .exactDuplicate))
                )
            }
            let store = DeduplicateSessionStore(
                engine: MockDeduplicateEngine(clusters: clusters),
                runHistoryStore: UserDefaultsDeduplicateRunHistoryStore(
                    defaults: try XCTUnwrap(UserDefaults(suiteName: temporaryDefaultsSuiteName("SyntheticScale")))
                ),
                reviewSnapshotStore: InMemoryDeduplicateReviewSnapshotStore(),
                saveDebounceNanoseconds: 60_000_000_000
            )
            store.startScan(configuration: DeduplicateConfiguration(destinationPath: "/dest"))
            let ready = await waitForCondition(timeoutNanoseconds: 60_000_000_000) { store.status == .readyToReview }
            XCTAssertTrue(ready)

            var changes = 0
            let observation = store.objectWillChange.sink { _ in changes += 1 }
            defer { observation.cancel() }
            for index in 0..<10 {
                store.setDecision(.delete, forPath: "/dest/\(index)/copy.jpg", inCluster: clusters[index].id)
            }
            return changes
        }

        let small = try await changesPerDecision(groups: 20)
        let large = try await changesPerDecision(groups: 2_000)

        XCTAssertGreaterThan(small, 0)
        XCTAssertLessThanOrEqual(large, 100, "ten decisions told the screen more than ten times each")
        XCTAssertEqual(large, small, "the number of updates grows with the review")
    }
}
