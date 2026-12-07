import Foundation
import XCTest
@testable import ChronoframeAppCore
@testable import ChronoframeCore

/// A Reorganize or Undo Reorganize that stops because a network folder cannot
/// prove atomic no-replace moved nothing, so the run must end as a failure
/// rather than "Reorganize complete" / "Reorganize undone".
final class ReorganizeRemoteAbortOutcomeTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ReorganizeRemoteAbortOutcomeTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let root { try? FileManager.default.removeItem(at: root) }
        root = nil
        try super.tearDownWithError()
    }

    // AGENTS-INVARIANT: 28
    @MainActor
    func testRemoteReorganizeThatStopsOnUnsupportedRenameEndsAsFailed() async throws {
        try Data("photo".utf8).write(to: root.appendingPathComponent("2026-04-08_001.jpg"))
        let executor = ReorganizeExecutor(
            fileOperations: UnsupportedRenameOperations(),
            remotePolicyProvider: { _ in Self.remotePolicy() }
        )
        let engine = SwiftOrganizerEngine(authorizer: UnrestrictedTrialAuthorizer(), reorganizeExecutor: executor)

        let stream = try engine.reorganize(destinationRoot: root.path, targetStructure: .yyyyMMDD)
        var summary: RunSummary?
        for try await event in stream {
            if case let .complete(value) = event { summary = value }
        }

        let finished = try XCTUnwrap(summary)
        XCTAssertEqual(finished.status, .failed)
        XCTAssertEqual(finished.title, "Failed")
        XCTAssertGreaterThanOrEqual(finished.metrics.failedCount, 1)
        XCTAssertEqual(finished.metrics.movedCount, 0)
        XCTAssertNotNil(finished.failureMessage)
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("2026-04-08_001.jpg").path))
    }

    // AGENTS-INVARIANT: 28
    @MainActor
    func testRemoteUndoThatStopsOnUnsupportedRenameEndsAsFailed() async throws {
        try Data("photo".utf8).write(to: root.appendingPathComponent("2026-04-08_001.jpg"))
        let local = ReorganizeExecutor()
        let plan = try local.plan(destinationRoot: root, targetStructure: .yyyyMMDD)
        let receipt = URL(fileURLWithPath: try XCTUnwrap(try local.execute(plan: plan).receiptPath))

        let configuration = RunConfiguration(mode: .preview, sourcePath: "", destinationPath: root.path)
        let engine = MockOrganizerEngine(preflightResult: .success(RunPreflight(
            configuration: configuration, resolvedSourcePath: "", resolvedDestinationPath: root.path
        )))
        let store = RunSessionStore(engine: engine, logStore: RunLogStore(), historyStore: HistoryStore())
        store.reorganizeRevertExecutor = ReorganizeExecutor(
            fileOperations: UnsupportedRenameOperations(),
            remotePolicyProvider: { _ in Self.remotePolicy() }
        )
        engine.copyDestinationQualifier = NASCopyDestinationQualifier(
            classifier: NASVolumeClassifier { _ in
                NASStatfsSnapshot(
                    fileSystemType: "smbfs", mountedOn: "/Volumes/Share",
                    mountedFrom: "//user@nas.local/Share", flags: 0, fileSystemID: 1
                )
            },
            exclusiveRename: { from, to in TransferExecutor.systemExclusiveRename(from: from, to: to) == 0 ? 0 : errno }
        )

        store.requestReorganizeRevert(receiptURL: receipt, destinationRoot: root.path)
        let finished = await waitForCondition { store.lastRunCompletion != nil }
        XCTAssertTrue(finished)

        XCTAssertEqual(store.status, .failed)
        XCTAssertEqual(store.summary?.title, "Failed")
        XCTAssertGreaterThanOrEqual(store.summary?.metrics.failedCount ?? 0, 1)
        XCTAssertNotNil(store.summary?.failureMessage)
        XCTAssertEqual(store.lastErrorMessage, store.summary?.failureMessage)
    }

    func testStatusMappingKeepsCancellationAheadOfAnAbort() {
        let aborted = ReorganizeExecutionResult(
            movedCount: 0, skippedCount: 0, failedCount: 1, totalMoves: 2, abortReason: "stopped"
        )
        let cancelled = ReorganizeRunSummary.make(
            result: aborted, cancelled: true, completeTitle: "Done", artifacts: RunArtifactPaths(destinationRoot: "/x")
        )
        XCTAssertEqual(cancelled.status, .cancelled)
        XCTAssertNil(cancelled.failureMessage)

        let clean = ReorganizeRunSummary.make(
            result: ReorganizeExecutionResult(movedCount: 2, skippedCount: 0, failedCount: 0, totalMoves: 2),
            cancelled: false, completeTitle: "Done", artifacts: RunArtifactPaths(destinationRoot: "/x")
        )
        XCTAssertEqual(clean.status, .reorganized)
        XCTAssertEqual(clean.title, "Done")
    }

    private static func remotePolicy() -> NASRemoteCopyPolicy {
        NASRemoteCopyPolicy(
            isRemote: true,
            volume: NASVolumeObservation(
                kind: .remote, fileSystemType: "smbfs", mountPoint: "/Volumes/Photos",
                serverHost: "nas.local", shareName: "Photos", fileSystemID: 1, observedPath: "/Volumes/Photos"
            )
        )
    }
}

/// Real filesystem operations, except that every exclusive rename reports ENOTSUP.
private struct UnsupportedRenameOperations: ReorganizeFileOperations {
    func fileExists(atPath path: String) -> Bool { FileManager.default.fileExists(atPath: path) }
    func fileExists(atPath path: String, isDirectory: UnsafeMutablePointer<ObjCBool>?) -> Bool {
        FileManager.default.fileExists(atPath: path, isDirectory: isDirectory)
    }
    func createDirectory(at url: URL, withIntermediateDirectories createIntermediates: Bool) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: createIntermediates)
    }
    func moveItem(at sourceURL: URL, to destinationURL: URL) throws {
        try FileManager.default.moveItem(at: sourceURL, to: destinationURL)
    }
    func exclusiveRename(from sourcePath: String, to destinationPath: String) -> Int32 { ENOTSUP }
    func contentsOfDirectory(atPath path: String) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: path)
    }
    func removeItem(at url: URL) throws { try FileManager.default.removeItem(at: url) }
    func enumerator(
        at url: URL,
        includingPropertiesForKeys keys: [URLResourceKey]?,
        options mask: FileManager.DirectoryEnumerationOptions
    ) -> FileManager.DirectoryEnumerator? {
        FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys, options: mask)
    }
}
