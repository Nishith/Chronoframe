import XCTest
#if canImport(ChronoframeCore)
import ChronoframeCore
#endif
@testable import ChronoframeAppCore

final class RunReceiptKindTests: XCTestCase {
    /// The sidebar's run count, History's receipt list, its Undo command and Spotlight all
    /// ask this one rule.
    func testOnlyCopyCleanupAndLayoutReceiptsAreRuns() {
        XCTAssertEqual(
            RunHistoryEntryKind.allCases.filter(\.isRunReceipt),
            [.auditReceipt, .dedupeAuditReceipt, .reorganizeAuditReceipt]
        )
    }
}
