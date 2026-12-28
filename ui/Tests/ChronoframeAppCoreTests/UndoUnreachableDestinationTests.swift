import Foundation
import XCTest
@testable import ChronoframeAppCore
@testable import ChronoframeCore

/// chronoframe-planning#93: the receipt is on the same drive as the copies, so
/// with the drive unplugged Undo has to notice before it takes the lock.
@MainActor
final class UndoUnreachableDestinationTests: XCTestCase {
    private var base: URL!
    private var missing: URL!

    override func setUp() async throws {
        base = FileManager.default.temporaryDirectory
            .appendingPathComponent("UndoUnreachable-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        missing = base.appendingPathComponent("Unplugged", isDirectory: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: base)
    }

    private var receiptURL: URL { missing.appendingPathComponent(".organize_logs/audit_receipt_x.json") }

    private func makeStore() -> (RunSessionStore, MockOrganizerEngine) {
        let engine = MockOrganizerEngine(
            preflightResult: .success(
                RunPreflight(
                    configuration: RunConfiguration(mode: .preview, sourcePath: "", destinationPath: missing.path),
                    resolvedSourcePath: "",
                    resolvedDestinationPath: missing.path
                )
            )
        )
        let logStore = RunLogStore(capacity: 50)
        return (RunSessionStore(engine: engine, logStore: logStore, historyStore: HistoryStore()), engine)
    }

    // AGENTS-INVARIANT: 30
    func testUndoCopyWithUnreachableDestinationSaysNothingWasRemoved() {
        let (store, engine) = makeStore()
        store.requestRevert(receiptURL: receiptURL, destinationRoot: missing.path)

        XCTAssertEqual(store.status, .failed)
        XCTAssertEqual(store.summary?.stopReason, .undoDestinationUnreachable)
        XCTAssertEqual(store.summary?.artifacts.destinationRoot, missing.path)
        XCTAssertEqual(
            store.lastErrorMessage,
            "The drive or folder can't be reached, so nothing was removed. Reconnect the drive or put the folder back, then choose Undo again."
        )
        XCTAssertTrue(engine.revertRequests.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: missing.path), "Undo must not create the missing folder")
    }

    // AGENTS-INVARIANT: 30
    func testUndoLayoutChangeWithUnreachableDestinationSaysNothingWasMoved() {
        let (store, _) = makeStore()
        store.requestReorganizeRevert(receiptURL: receiptURL, destinationRoot: missing.path)

        XCTAssertEqual(store.status, .failed)
        XCTAssertEqual(store.summary?.stopReason, .undoDestinationUnreachable)
        XCTAssertEqual(
            store.lastErrorMessage,
            "The drive or folder can't be reached, so nothing was moved. Reconnect the drive or put the folder back, then choose Undo again."
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: missing.path))
    }

    // AGENTS-INVARIANT: 30
    func testUndoDeduplicateWithUnreachableDestinationSaysNothingWasRestored() {
        let engine = NativeDeduplicateEngine(authorizer: UnrestrictedTrialAuthorizer())
        XCTAssertThrowsError(try engine.revert(receiptURL: receiptURL, destinationRoot: missing.path)) { error in
            XCTAssertEqual(
                error.localizedDescription,
                "The drive or folder can't be reached, so nothing was restored. Reconnect the drive or put the folder back, then choose Undo again."
            )
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: missing.path))
    }

    func testUserFacingErrorMessagePreservesUndoUnreachableWording() {
        let error = UndoDestinationUnreachableError(operation: .removeCopies)
        XCTAssertEqual(
            UserFacingErrorMessage.message(for: error, context: .run),
            error.errorDescription
        )
    }
}
