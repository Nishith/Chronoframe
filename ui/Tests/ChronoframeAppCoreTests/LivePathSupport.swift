import Foundation
import XCTest
@testable import ChronoframeCore

// Some tests reach the engine through entry points the app no longer uses: the synchronous
// `DryRunPlanner.plan` and `TransferExecutor.execute(queuedJobs:)` (chronoframe-planning#100).
// Each such class has a `…LivePathTests` subclass, which runs the same tests through
// `planAsync` and `executeQueuedJobs`, the entry points the app does use. When the old ones
// are removed, the subclasses and the old branches here go with them.
extension XCTestCase {
    var runsOnLivePath: Bool {
        String(describing: type(of: self)).hasSuffix("LivePathTests")
    }

    func planOnSelectedPath(
        _ planner: DryRunPlanner,
        sourceRoot: URL,
        destinationRoot: URL,
        databaseURL: URL? = nil,
        workerCount: Int = 1,
        namingRules: PlannerNamingRules = .chronoframeDefault,
        folderStructure: FolderStructure = .yyyyMMDD,
        eventSuggestionMode: EventSuggestionMode = .off,
        sourceDateHints: [String: SourceDateHint] = [:],
        isCancelled: @escaping @Sendable () -> Bool = { false },
        onEvent: (@Sendable (RunEvent) -> Void)? = nil
    ) throws -> DryRunPlanningResult {
        guard runsOnLivePath else {
            return try planner.plan(
                sourceRoot: sourceRoot, destinationRoot: destinationRoot, databaseURL: databaseURL,
                workerCount: workerCount, namingRules: namingRules, folderStructure: folderStructure,
                eventSuggestionMode: eventSuggestionMode, sourceDateHints: sourceDateHints,
                isCancelled: isCancelled, onEvent: onEvent
            )
        }
        return try blockingResult {
            try await planner.planAsync(
                sourceRoot: sourceRoot, destinationRoot: destinationRoot, databaseURL: databaseURL,
                workerCount: workerCount, namingRules: namingRules, folderStructure: folderStructure,
                eventSuggestionMode: eventSuggestionMode, sourceDateHints: sourceDateHints,
                isCancelled: isCancelled, onEvent: onEvent
            )
        }
    }

    /// Async counterpart to `planOnSelectedPath`, for async tests so they never block a
    /// cooperative pool thread (or `@MainActor`) on a semaphore. Static so `@MainActor`
    /// `XCTestCase` subclasses don't have to send `self` across isolation boundaries.
    static func planOnSelectedPathAsync(
        runsOnLivePath: Bool,
        _ planner: DryRunPlanner,
        sourceRoot: URL,
        destinationRoot: URL,
        databaseURL: URL? = nil,
        workerCount: Int = 1,
        namingRules: PlannerNamingRules = .chronoframeDefault,
        folderStructure: FolderStructure = .yyyyMMDD,
        eventSuggestionMode: EventSuggestionMode = .off,
        sourceDateHints: [String: SourceDateHint] = [:],
        isCancelled: @escaping @Sendable () -> Bool = { false },
        onEvent: (@Sendable (RunEvent) -> Void)? = nil
    ) async throws -> DryRunPlanningResult {
        guard runsOnLivePath else {
            return try planner.plan(
                sourceRoot: sourceRoot, destinationRoot: destinationRoot, databaseURL: databaseURL,
                workerCount: workerCount, namingRules: namingRules, folderStructure: folderStructure,
                eventSuggestionMode: eventSuggestionMode, sourceDateHints: sourceDateHints,
                isCancelled: isCancelled, onEvent: onEvent
            )
        }
        return try await planner.planAsync(
            sourceRoot: sourceRoot, destinationRoot: destinationRoot, databaseURL: databaseURL,
            workerCount: workerCount, namingRules: namingRules, folderStructure: folderStructure,
            eventSuggestionMode: eventSuggestionMode, sourceDateHints: sourceDateHints,
            isCancelled: isCancelled, onEvent: onEvent
        )
    }

    func executeOnSelectedPath(
        _ executor: TransferExecutor,
        queuedJobs: [QueuedCopyJob],
        database: OrganizerDatabase,
        destinationRoot: URL,
        verifyCopies: Bool,
        runLogger: PersistentRunLogger,
        maxConcurrentCopies: Int = 1,
        observer: TransferExecutionObserver = TransferExecutionObserver(),
        isCancelled: @escaping @Sendable () -> Bool = { false },
        runID: UUID
    ) throws -> TransferExecutionResult {
        guard runsOnLivePath else {
            return try executor.execute(
                queuedJobs: queuedJobs, database: database, destinationRoot: destinationRoot,
                verifyCopies: verifyCopies, runLogger: runLogger, maxConcurrentCopies: maxConcurrentCopies,
                observer: observer, isCancelled: isCancelled, runID: runID
            )
        }
        // The live path reads its jobs from the queue, so make the queue hold exactly these.
        try database.clearPendingJobs()
        try database.enqueueQueuedJobs(queuedJobs)
        return try executor.executeQueuedJobs(
            database: database, destinationRoot: destinationRoot, verifyCopies: verifyCopies,
            runLogger: runLogger, maxConcurrentCopies: maxConcurrentCopies, observer: observer,
            isCancelled: isCancelled, runID: runID
        )
    }

    /// Lets a synchronous test wait for async work that never needs the main actor.
    private func blockingResult<Value: Sendable>(
        _ work: @escaping @Sendable () async throws -> Value
    ) throws -> Value {
        let box = BlockingBox<Value>()
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            do {
                box.result = .success(try await work())
            } catch {
                box.result = .failure(error)
            }
            done.signal()
        }
        done.wait()
        return try XCTUnwrap(box.result).get()
    }
}

/// Written once before the semaphore is signalled and read only after the wait.
private final class BlockingBox<Value: Sendable>: @unchecked Sendable {
    var result: Result<Value, Error>?
}
