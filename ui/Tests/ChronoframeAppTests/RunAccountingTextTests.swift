#if canImport(ChronoframeCore)
import ChronoframeCore
#endif
import XCTest
@testable import ChronoframeApp

/// The accounted-for sentences (FRX C-02, D-FRX-09): evidence-bound, and never a
/// statement about what may be removed from the source.
@MainActor
final class RunAccountingTextTests: XCTestCase {
    // MARK: Fixtures

    /// 4,263 found = 4,163 new + 37 exact copies + 63 already there.
    private func balancedFinishedMetrics() -> RunMetrics {
        RunMetrics(
            discoveredCount: 4_263,
            plannedCount: 4_200,
            alreadyInDestinationCount: 63,
            duplicateCount: 37,
            copiedCount: 4_200
        )
    }

    private func finished(_ metrics: RunMetrics) -> RunAccounting { RunAccounting.finished(metrics) }
    private func preview(_ metrics: RunMetrics) -> RunAccounting { RunAccounting.preview(metrics) }

    // MARK: Preview

    func testPreviewBalancedLine() {
        let accounting = preview(balancedFinishedMetrics())
        XCTAssertTrue(accounting.isBalanced)
        XCTAssertEqual(
            RunAccountingText.previewLine(accounting),
            "Every one of the \(4_263.formatted()) photos and videos Chronoframe found is listed below."
        )
    }

    func testPreviewUnbalancedLineNamesTheGap() {
        // 100 found, 90 listed: 10 are missing.
        let short = preview(RunMetrics(discoveredCount: 100, plannedCount: 50, alreadyInDestinationCount: 40))
        XCTAssertEqual(short.remainder, 10)
        XCTAssertEqual(
            RunAccountingText.previewLine(short),
            "Chronoframe found \(100.formatted()) photos and videos, and \(10.formatted()) are not in this plan yet. Rebuild the preview before copying."
        )

        // A negative remainder is the other direction: the plan lists more than
        // was found, so it must not say anything is "not in this plan".
        let over = preview(RunMetrics(discoveredCount: 100, plannedCount: 70, alreadyInDestinationCount: 40))
        XCTAssertEqual(over.remainder, -10)
        XCTAssertEqual(
            RunAccountingText.previewLine(over),
            "Chronoframe found \(100.formatted()) photos and videos, but this plan lists \(10.formatted()) more. Rebuild the preview before copying."
        )

        let overByOne = preview(RunMetrics(discoveredCount: 1, plannedCount: 2))
        XCTAssertEqual(overByOne.remainder, -1)
        XCTAssertEqual(
            RunAccountingText.previewLine(overByOne),
            "Chronoframe found 1 photo or video, but this plan lists 1 more. Rebuild the preview before copying."
        )

        // Nothing found says nothing, whichever way the plan disagrees.
        XCTAssertNil(RunAccountingText.previewLine(preview(RunMetrics(plannedCount: 5))))

        // Singular forms agree on their own count.
        let one = preview(RunMetrics(discoveredCount: 1))
        XCTAssertEqual(one.remainder, 1)
        XCTAssertEqual(
            RunAccountingText.previewLine(one),
            "Chronoframe found 1 photo or video, and 1 is not in this plan yet. Rebuild the preview before copying."
        )
    }

    func testPreviewNilWhenNothingFound() {
        XCTAssertNil(RunAccountingText.previewLine(preview(RunMetrics())))
        XCTAssertNil(RunAccountingText.finishedLine(finished(RunMetrics()), isFreeBatch: false))
        XCTAssertNil(RunAccountingText.finishedLine(finished(RunMetrics()), isFreeBatch: true))
    }

    // MARK: Finished

    func testFinishedBalancedLineOmitsZeroParts() {
        XCTAssertEqual(
            RunAccountingText.finishedLine(finished(balancedFinishedMetrics()), isFreeBatch: false),
            "All \(4_263.formatted()) photos and videos Chronoframe found are accounted for: \(4_200.formatted()) copied, \(63.formatted()) already in your library."
        )

        // Nothing unreadable, nothing already there: only the copied part remains.
        let allCopied = finished(RunMetrics(discoveredCount: 20, plannedCount: 20, copiedCount: 20))
        XCTAssertEqual(
            RunAccountingText.finishedLine(allCopied, isFreeBatch: false),
            "All \(20.formatted()) photos and videos Chronoframe found are accounted for: \(20.formatted()) copied."
        )

        // Every part present, in the order copied, already there, unreadable.
        let everything = finished(RunMetrics(
            discoveredCount: 72,
            plannedCount: 42,
            alreadyInDestinationCount: 29,
            duplicateCount: 7,
            hashErrorCount: 1,
            copiedCount: 42
        ))
        XCTAssertEqual(
            RunAccountingText.finishedLine(everything, isFreeBatch: false),
            "All \(72.formatted()) photos and videos Chronoframe found are accounted for: \(42.formatted()) copied, \(29.formatted()) already in your library, 1 could not be read."
        )

        // One file found: the singular phrase and verb.
        let one = finished(RunMetrics(discoveredCount: 1, plannedCount: 1, copiedCount: 1))
        XCTAssertEqual(
            RunAccountingText.finishedLine(one, isFreeBatch: false),
            "The 1 photo or video Chronoframe found is accounted for: 1 copied."
        )
    }

    func testFinishedFreeBatchLine() {
        // 4,263 found; a free copy handled 500 of them (480 new + 20 exact copies)
        // and 3,763 are waiting.
        let metrics = RunMetrics(
            discoveredCount: 4_263,
            plannedCount: 500,
            alreadyInDestinationCount: 0,
            duplicateCount: 20,
            copiedCount: 500
        )
        let accounting = finished(metrics)
        XCTAssertEqual(accounting.remainder, 3_763)
        XCTAssertEqual(accounting.notCopied, 0)
        XCTAssertEqual(
            RunAccountingText.finishedLine(accounting, isFreeBatch: true),
            "Chronoframe found \(4_263.formatted()) photos and videos. This free copy handled \(500.formatted()); \(3_763.formatted()) are waiting for the next copy."
        )

        // The same numbers without a free batch are an unbalanced copy.
        XCTAssertEqual(
            RunAccountingText.finishedLine(accounting, isFreeBatch: false),
            "Chronoframe found \(4_263.formatted()) photos and videos, and \(3_763.formatted()) are not accounted for in this copy. Open History for the full record."
        )

        // One left over reads as one.
        let last = finished(RunMetrics(discoveredCount: 11, plannedCount: 10, copiedCount: 10))
        XCTAssertEqual(
            RunAccountingText.finishedLine(last, isFreeBatch: true),
            "Chronoframe found \(11.formatted()) photos and videos. This free copy handled \(10.formatted()); 1 is waiting for the next copy."
        )
    }

    func testFinishedNotCopiedLine() {
        // 4,263 found and fully listed, but 12 planned files were not copied.
        let metrics = RunMetrics(
            discoveredCount: 4_263,
            plannedCount: 4_200,
            alreadyInDestinationCount: 63,
            duplicateCount: 37,
            copiedCount: 4_188,
            failedCount: 12
        )
        let accounting = finished(metrics)
        XCTAssertTrue(accounting.isBalanced)
        XCTAssertEqual(accounting.notCopied, 12)
        let expected = "\(12.formatted()) planned photos and videos were not copied. Your originals were not changed. See Problems."
        XCTAssertEqual(RunAccountingText.finishedLine(accounting, isFreeBatch: false), expected)
        // Not copied outranks the free-batch wording.
        XCTAssertEqual(RunAccountingText.finishedLine(accounting, isFreeBatch: true), expected)

        let single = finished(RunMetrics(discoveredCount: 5, plannedCount: 5, copiedCount: 4, failedCount: 1))
        XCTAssertEqual(
            RunAccountingText.finishedLine(single, isFreeBatch: false),
            "1 planned photo or video was not copied. Your originals were not changed. See Problems."
        )
    }

    func testFinishedUnbalancedLine() {
        // 100 found but only 90 listed, and everything planned was copied.
        let metrics = RunMetrics(discoveredCount: 100, plannedCount: 50, alreadyInDestinationCount: 40, copiedCount: 50)
        let accounting = finished(metrics)
        XCTAssertEqual(accounting.remainder, 10)
        XCTAssertEqual(accounting.notCopied, 0)
        XCTAssertEqual(
            RunAccountingText.finishedLine(accounting, isFreeBatch: false),
            "Chronoframe found \(100.formatted()) photos and videos, and \(10.formatted()) are not accounted for in this copy. Open History for the full record."
        )

        // Negative remainder: the copy handled more than was found, so it must
        // not say anything is "not accounted for".
        let over = finished(RunMetrics(discoveredCount: 100, plannedCount: 70, alreadyInDestinationCount: 40, copiedCount: 70))
        XCTAssertEqual(over.remainder, -10)
        let overLine = "Chronoframe found \(100.formatted()) photos and videos, but this copy handled \(10.formatted()) more. Open History for the full record."
        XCTAssertEqual(RunAccountingText.finishedLine(over, isFreeBatch: true), overLine)
        XCTAssertEqual(RunAccountingText.finishedLine(over, isFreeBatch: false), overLine)

        // One more than found reads as one, and the singular found phrase agrees.
        let overByOne = finished(RunMetrics(discoveredCount: 1, plannedCount: 2, copiedCount: 2))
        XCTAssertEqual(overByOne.remainder, -1)
        XCTAssertEqual(
            RunAccountingText.finishedLine(overByOne, isFreeBatch: false),
            "Chronoframe found 1 photo or video, but this copy handled 1 more. Open History for the full record."
        )
    }

    func testNoLineEverSaysSafeToDelete() {
        let metricsSamples: [RunMetrics] = [
            RunMetrics(),
            balancedFinishedMetrics(),
            RunMetrics(discoveredCount: 1),
            RunMetrics(discoveredCount: 100, plannedCount: 50, alreadyInDestinationCount: 40, copiedCount: 50),
            RunMetrics(discoveredCount: 100, plannedCount: 70, alreadyInDestinationCount: 40),
            RunMetrics(discoveredCount: 4_263, plannedCount: 4_200, alreadyInDestinationCount: 63, duplicateCount: 37, copiedCount: 4_188, failedCount: 12),
            RunMetrics(discoveredCount: 4_263, plannedCount: 500, duplicateCount: 20, copiedCount: 500),
        ]
        var lines: [String] = []
        for metrics in metricsSamples {
            lines.append(RunAccountingText.previewLine(preview(metrics)) ?? "")
            for isFreeBatch in [false, true] {
                lines.append(RunAccountingText.finishedLine(finished(metrics), isFreeBatch: isFreeBatch) ?? "")
            }
        }
        for line in lines {
            let lowered = line.lowercased()
            XCTAssertFalse(lowered.contains("safe to delete"), line)
            XCTAssertFalse(lowered.contains("delete"), line)
            XCTAssertFalse(lowered.contains("remove"), line)
            XCTAssertFalse(lowered.contains("erase"), line)
        }
        XCTAssertTrue(lines.contains { !$0.isEmpty }, "The samples must produce real sentences")
    }

    // MARK: Unlock the rest (FRX C-07, last paragraph)

    func testUnlockRestShowsOnlyForAFreeBatchWithPhotosWaitingAndAKnownAllowance() {
        let waiting = finished(RunMetrics(discoveredCount: 4_263, plannedCount: 500, duplicateCount: 20, copiedCount: 500))
        XCTAssertTrue(RunAccountingText.showsUnlockRest(waiting, isFreeBatch: true, allowanceRemaining: 0))
        XCTAssertFalse(RunAccountingText.showsUnlockRest(waiting, isFreeBatch: true, allowanceRemaining: nil))
        XCTAssertFalse(RunAccountingText.showsUnlockRest(waiting, isFreeBatch: false, allowanceRemaining: 0))

        let done = finished(balancedFinishedMetrics())
        XCTAssertFalse(RunAccountingText.showsUnlockRest(done, isFreeBatch: true, allowanceRemaining: 0))

        let notCopied = finished(RunMetrics(
            discoveredCount: 4_263, plannedCount: 4_200, alreadyInDestinationCount: 63,
            duplicateCount: 37, copiedCount: 4_188, failedCount: 12
        ))
        XCTAssertFalse(RunAccountingText.showsUnlockRest(notCopied, isFreeBatch: true, allowanceRemaining: 0))
    }
}
